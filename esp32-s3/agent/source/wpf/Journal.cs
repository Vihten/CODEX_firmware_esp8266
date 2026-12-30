using System;
using System.Collections;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Text;

using System.Windows.Controls;

using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        Window inboxToast;
        bool replacingToast;
        Window attachmentMenuOwner;
        TextBlock toastProgress;
        long progressRevision=Int64.MinValue;
        string progressToastId;
        ProgressBar toastTransferBar;
        TransferIndicator toastTransferIndicator;
        List<IncomingTransfer> transfers=new List<IncomingTransfer>();
        readonly HashSet<string> dismissedTransfers=new HashSet<string>();
        string shownPending;
        bool inboxPolling, journalDragging;
        // Toasts stack upwards from the screen corner: inboxToast is the newest, at the bottom,
        // and stackedToasts holds the older ones, oldest first. Each keeps its own deadline.
        const int ToastStackLimit=3;
        readonly List<Window> stackedToasts=new List<Window>();
        readonly Dictionary<Window,DateTime> toastDeadlines=new Dictionary<Window,DateTime>();
        readonly HashSet<Window> composingToasts=new HashSet<Window>();
        readonly Dictionary<Window,double> toastTops=new Dictionary<Window,double>();
        readonly Dictionary<Window,int> toastTargets=new Dictionary<Window,int>(), toastLefts=new Dictionary<Window,int>();
        IntPtr toastMonitor;
        bool toastGliding;
        TimeSpan toastGlideStamp;

        static string[] JournalStrings(Dictionary<string,object> map, string key) {
            object value;
            if (!map.TryGetValue(key,out value) || value == null) return new string[0];
            if (value is string) return new[] {(string)value};
            var items = value as IEnumerable;
            return items == null ? new string[0] : items.Cast<object>().Select(Convert.ToString).ToArray();
        }

        sealed class JournalItem {
            public string Name, Key;
            public long? Size;
            public bool Directory, Legacy;
            public bool Actionable { get { return Legacy || !String.IsNullOrEmpty(Key); } }
        }

        sealed class JournalEntry {
            public string Id, Sender, Text, RawText, File, Stamp, ConversationKey;
            public string SenderId,SenderPin;
            public bool AirDrop;
            // A reply carries the quoted message's id and a one-line "Name: snippet"; a forward names its author.
            public string QuoteId="", QuoteLine="", ForwardFrom="";
            public string[] States;
            public JournalItem[] Items;
            public bool Unread, HasFile, CanReply, MissingText, Anonymous, Urgent, BoardNotice;
            public DateTimeOffset Time;

            public JournalEntry(Dictionary<string,object> row) {
                ConversationKey = Detail(row,"conversation_id");
                Id = Detail(row,"id"); Sender = Detail(row,"sender_name");
                Text = Detail(row,"text").Replace("\r\n","\n").Replace('\r','\n').Replace("\n",Environment.NewLine);
                RawText = Text;
                // A tapback reads as its plain tail ("Реагує ❤️") wherever it is shown as text, e.g. in a toast.
                var mark = ReactionMark.Match(Text);
                if (mark.Success) Text = Text.Substring(mark.Length);
                Text = StripFlags(Text,out Anonymous,out Urgent);
                string noticeHeader=BoardNoticeMark+BoardNoticeTitle;
                BoardNotice=Text==noticeHeader;
                if(BoardNotice) Text=Text.Substring(BoardNoticeMark.Length);
                Text = StripContext(Text,out QuoteId,out QuoteLine,out ForwardFrom);
                // The real author stays hidden everywhere: name, avatar, and the chat a click opens.
                if (Anonymous && !Yes(row,"outgoing")) { Sender = "Анонім"; ConversationKey = AnonThread; }
                if(!Anonymous) {
                    SenderId=Detail(row,"sender_id");SenderPin=Detail(row,"sender_fingerprint");
                    AirDrop=Yes(row,"airdrop");
                }
                object fileName;
                File = row.TryGetValue("attachment_name",out fileName) ? (fileName as string ?? "") : "";
                States = JournalStrings(row,"status");
                Unread = Yes(row,"unread"); HasFile = Yes(row,"has_file");
                Items = DetailRows(row,"items").Select(item=>new JournalItem {
                    Name=Detail(item,"name"), Key=Detail(item,"key"), Size=ReadSize(item,"size"), Directory=Detail(item,"kind")=="directory"
                }).Where(item=>item.Name.Length>0).ToArray();
                if(Items.Length==0 && File.Length>0 && (HasFile || Yes(row,"outgoing")))
                    Items=new[] {new JournalItem {Name=File,Legacy=HasFile && !Yes(row,"outgoing"),Size=ReadSize(row,"attachment_size")}};
                CanReply = !Anonymous && Yes(row,"can_reply"); MissingText = Yes(row,"missingText");
                Stamp = Detail(row,"received");
                if (DateTimeOffset.TryParse(Stamp,CultureInfo.InvariantCulture,DateTimeStyles.AssumeLocal,out Time))
                    Stamp = Time.LocalDateTime.ToString("dd.MM.yyyy HH:mm");
            }
            static long? ReadSize(Dictionary<string,object> row,string key) {
                long bytes;
                return long.TryParse(Detail(row,key),NumberStyles.None,CultureInfo.InvariantCulture,out bytes)
                    ? (long?)bytes : null;
            }
            static bool Yes(Dictionary<string,object> row,string key) {
                return String.Equals(Detail(row,key),"true",StringComparison.OrdinalIgnoreCase);
            }
        }

        static T JournalId<T>(T control,string id) where T : FrameworkElement {
            AutomationProperties.SetAutomationId(control,id);
            return control;
        }

        TextBlock JournalLabel(string text, Brush color) {
            return new TextBlock {Text=text,Foreground=color,TextWrapping=TextWrapping.Wrap};
        }

        TextBlock JournalFeedback() {
            var label=JournalLabel("",Muted);
            var style=new Style(typeof(TextBlock));
            var empty=new Trigger{Property=TextBlock.TextProperty,Value=""};
            empty.Setters.Add(new Setter(UIElement.VisibilityProperty,Visibility.Collapsed));
            style.Triggers.Add(empty);label.Style=style;
            return label;
        }

        static readonly FontFamily ReadingFace=new FontFamily("Segoe UI Variable Text, Segoe UI, Segoe UI Emoji, Segoe UI Symbol");
        // Keep notification surfaces on the same light sky / marine material system as the shell.
        // These are shared brushes rather than a second lavender palette so toast, files and
        // transfer progress retain the same contrast and depth as the conversation window.
        static readonly Brush JournalOpal=AeroTheme.Glass;
        static readonly Brush JournalCobalt=AeroTheme.LagoonGlass;
        static readonly Brush JournalEdge=Tone("#79AEBB",SystemColors.WindowTextBrush);
        static readonly Brush JournalFileTint=AeroTheme.Ice;
        static readonly Brush JournalTransferTint=AeroTheme.Meadow;
        static readonly Brush JournalTrack=Tone("#9EC8D0",SystemColors.ControlBrush);

        static Brush JournalWash(string start,string end,Brush accessible) {
            if(SystemParameters.HighContrast) return accessible;
            var wash=new LinearGradientBrush((Color)ColorConverter.ConvertFromString(start),
                (Color)ColorConverter.ConvertFromString(end),35);
            wash.Freeze();
            return wash;
        }

        // Text with emoji is laid out with the colour emoji art, since WPF draws font emoji as grey outlines.
        System.Windows.Controls.Primitives.TextBoxBase JournalBody(string text) {
            var art=EmojiBody(text);
            if (art!=null) return art;
            return PlainBody(text);
        }

        static ImageSource EmojiArtFor(string element) {
            bool candidate=false;
            foreach (char c in element) if (Char.IsSurrogate(c) || (c>=0x2190 && c<=0x2BFF) || c==0x00A9 || c==0x00AE || c==0x203C || c==0x2049 || c==0x2122 || c==0x2139) {candidate=true; break;}
            if (!candidate) return null;
            var image=CachedEmojiArt(element);
            if (image==null && element.IndexOf((char)0xFE0F)>=0) image=CachedEmojiArt(element.Replace(((char)0xFE0F).ToString(),""));
            return image;
        }

        RichTextBox EmojiBody(string text) {
            var parts=new List<object>();
            var run=new StringBuilder();
            bool any=false;
            var walker=System.Globalization.StringInfo.GetTextElementEnumerator(text);
            while (walker.MoveNext()) {
                string element=walker.GetTextElement();
                var image=EmojiArtFor(element);
                if (image==null) {run.Append(element); continue;}
                any=true;
                if (run.Length>0) {parts.Add(run.ToString()); run.Clear();}
                parts.Add(image);
            }
            if (!any) return null;
            if (run.Length>0) parts.Add(run.ToString());
            // A message of only a few emoji shows them large, like a sticker.
            bool solo=parts.All(x=>!(x is string) || String.IsNullOrWhiteSpace((string)x)) && parts.Count(x=>!(x is string))<=3;
            double size=solo ? 40 : 20;
            var paragraph=new Paragraph {Margin=new Thickness(0)};
            var plain=new StringBuilder();
            int pictures=0;
            foreach (var part in parts) {
                var piece=part as string;
                if (piece!=null) {paragraph.Inlines.Add(new Run(piece)); plain.Append(piece); continue;}
                var picture=new Image {Source=(ImageSource)part,Width=size,Height=size,Margin=new Thickness(1,1,1,1)};
                RenderOptions.SetBitmapScalingMode(picture,BitmapScalingMode.HighQuality);
                paragraph.Inlines.Add(new InlineUIContainer(picture) {BaselineAlignment=BaselineAlignment.Center});
                pictures++;
            }
            var document=new FlowDocument(paragraph) {PagePadding=new Thickness(0),FontFamily=ReadingFace,FontSize=15};
            // Size to the text like the plain body does, so short messages keep compact bubbles.
            double widest=0;
            foreach (var line in plain.ToString().Split((char)10)) {
                var measure=new FormattedText(line,System.Globalization.CultureInfo.CurrentCulture,FlowDirection.LeftToRight,
                    new Typeface(ReadingFace,FontStyles.Normal,FontWeights.Normal,FontStretches.Normal),15,Brushes.Black);
                widest=Math.Max(widest,measure.WidthIncludingTrailingWhitespace);
            }
            double width=widest+pictures*(size+3)+8;
            width+=12;
            if (width<480) document.PageWidth=width;
            var box=new RichTextBox {Document=document,IsReadOnly=true,Background=Brushes.Transparent,Foreground=Ink,
                BorderThickness=new Thickness(0),Padding=new Thickness(0),IsReadOnlyCaretVisible=false,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,FocusVisualStyle=null};
            if (width<480) box.Width=width+8;
            box.Tag=text; // the original text, emoji included, for copying
            return box;
        }

        TextBox PlainBody(string text) {
            return new TextBox {Text=text,FontFamily=ReadingFace,FontSize=15,IsReadOnly=true,AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,
                Background=Brushes.Transparent,Foreground=Ink,BorderThickness=new Thickness(0),Padding=new Thickness(0),
                IsReadOnlyCaretVisible=false,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
        }



        Border ToastFrame(FrameworkElement content,Window owner) {
            // Dense frosted glass: readable over any window behind it, still with the Aero sheen.
            Brush frost=JournalOpal;
            if (!SystemParameters.HighContrast) {
                var g=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(0,1)};
                g.GradientStops.Add(new GradientStop(Color.FromArgb(222,0xF2,0xFA,0xFF),0));
                g.GradientStops.Add(new GradientStop(Color.FromArgb(208,0xC8,0xE9,0xFB),0.5));
                g.GradientStops.Add(new GradientStop(Color.FromArgb(214,0x9C,0xD6,0xF6),1));
                g.Freeze(); frost=g;
            }
            if (!SystemParameters.HighContrast) {
                var shell=new Grid();
                var gloss=new LinearGradientBrush(Color.FromArgb(170,255,255,255),Color.FromArgb(0,255,255,255),90); gloss.Freeze();
                shell.Children.Add(new Border {Background=gloss,CornerRadius=new CornerRadius(17,17,40,40),Height=34,
                    VerticalAlignment=VerticalAlignment.Top,Margin=new Thickness(1),IsHitTestVisible=false});
                var parent=content.Parent as Panel; if (parent!=null) parent.Children.Remove(content);
                shell.Children.Add(content);
                AddGreySurface(shell,owner,2);
                return new Border {Child=shell,Background=frost,CornerRadius=new CornerRadius(18),
                    BorderBrush=new SolidColorBrush(Color.FromArgb(230,0x7C,0xC8,0xF2)),BorderThickness=new Thickness(1.2),Margin=new Thickness(10),
                    Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=22,ShadowDepth=3,Opacity=0.3,Color=Color.FromRgb(0x0B,0x3F,0x6E)}};
            }
            return new Border {Child=WithGreySurface(content,owner,2),Background=frost,
                CornerRadius=new CornerRadius(18),BorderBrush=JournalEdge,BorderThickness=new Thickness(1),Margin=new Thickness(10),
                Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=22,ShadowDepth=3,Opacity=0.28,Color=Color.FromRgb(0x0B,0x3F,0x6E)}};
        }

        // Keep the shared button's native input, automation and high-contrast template.
        void JournalActionFace(Button button) {
            button.MinHeight=32;
            button.Margin=new Thickness(0);
            button.Padding=new Thickness(6,2,6,2);
            if(SystemParameters.HighContrast) return;
            button.Background=Brushes.Transparent;
            button.Foreground=Accent;
            button.BorderBrush=Accent;
            button.BorderThickness=new Thickness(0);
        }

        static System.Windows.Shapes.Path JournalGlyph(Button button,string geometry) {
            var path=new System.Windows.Shapes.Path {Data=MaterialIcons.Outline(geometry),Width=18,Height=18,
                Stretch=Stretch.Uniform,StrokeThickness=1.6,StrokeLineJoin=PenLineJoin.Round,
                StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,IsHitTestVisible=false};
            path.SetBinding(System.Windows.Shapes.Shape.StrokeProperty,
                new System.Windows.Data.Binding("Foreground"){Source=button});
            return path;
        }

        Button JournalClipboardButton(string label,Action copy,double glyphSize=16) {
            Button button = null;
            FrameworkElement normal=null,done=null;
            var reset = new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(1200)};
            reset.Tick += delegate { reset.Stop();button.Content=normal; };
            button = ActionButton(label,delegate {
                copy();
                button.Content=done;
                reset.Stop();reset.Start();
            });
            JournalActionFace(button);
            normal=JournalGlyph(button,MaterialIcons.Copy);
            done=JournalGlyph(button,MaterialIcons.Check);
            normal.Width=normal.Height=done.Width=done.Height=glyphSize;
            button.Content=normal;button.Width=32;button.Height=32;button.ToolTip=label;
            button.Unloaded+=delegate {reset.Stop();button.Content=normal;};
            return button;
        }

        Button JournalCopy(System.Windows.Controls.Primitives.TextBoxBase body,double glyphSize=16) {
            var button = JournalClipboardButton("Копіювати",delegate {
                var plain=body as TextBox;
                if (plain!=null) {Clipboard.SetText(plain.SelectionLength == 0 ? plain.Text : plain.SelectedText); return;}
                var rich=(RichTextBox)body;
                string all=rich.Tag as string ?? "";
                Clipboard.SetText(rich.Selection.IsEmpty ? all : rich.Selection.Text);
            },glyphSize);
            button.ToolTip = "Копіювати виділений текст або все повідомлення";
            return button;
        }

        string JournalFilePath(string id,JournalItem item) {
            var result=item.Legacy ? Call("FilePath",id) : Call("ItemPath",id,item.Key);
            string path=Detail(result,"path");
            if(!(item.Directory ? Directory.Exists(path) : File.Exists(path)))
                throw new IOException("Вкладення недоступне.");
            return path;
        }

        DataObject AttachmentDragData(string id,JournalItem item) {
            return new DataObject(DataFormats.FileDrop,new string[] {JournalFilePath(id,item)});
        }

        FrameworkElement JournalItemName(JournalItem item) {
            var panel=new DockPanel {Margin=new Thickness(4,3,4,3)};
            // Offer a line break before the extension (including compound tar extensions) without changing the name used by file actions.
            string displayName=item.Name;
            if(!item.Directory) {
                int suffix=displayName.LastIndexOf('.');
                int archive=displayName.LastIndexOf(".tar.",StringComparison.OrdinalIgnoreCase);
                if(archive>=0 && archive+4==suffix) suffix=archive;
                if(suffix>0) displayName=displayName.Insert(suffix,"\u200B");
            }
            var name=JournalId(new TextBlock {Text=displayName,TextWrapping=TextWrapping.Wrap,
                FontWeight=FontWeights.Medium},"AttachmentName");
            AutomationProperties.SetName(name,item.Name);
            var glyph=JournalId(new System.Windows.Shapes.Path {
                Data=MaterialIcons.Outline(item.Directory ? MaterialIcons.Folder : MaterialIcons.File),
                Width=17,Height=17,Stretch=Stretch.Uniform,StrokeThickness=1.3,
                VerticalAlignment=VerticalAlignment.Center,IsHitTestVisible=false
            },item.Directory ? "FolderGlyph" : "FileGlyph");
            glyph.SetBinding(System.Windows.Shapes.Shape.StrokeProperty,new System.Windows.Data.Binding("Foreground"){Source=name});
            var iconPlate=new Border {Child=glyph,Width=26,Height=26,CornerRadius=new CornerRadius(8),
                Background=JournalOpal,VerticalAlignment=VerticalAlignment.Top,Margin=new Thickness(0,1,6,0)};
            DockPanel.SetDock(iconPlate,Dock.Left);
            panel.Children.Add(iconPlate);
            var labels=new StackPanel {VerticalAlignment=VerticalAlignment.Center};
            labels.Children.Add(name);
            if(item.Size.HasValue) {
                var size=JournalId(new TextBlock {Text=FormatByteSize(item.Size.Value,"0.##"),FontSize=12},"AttachmentSize");
                if(!SystemParameters.HighContrast) size.Foreground=Muted;
                labels.Children.Add(size);
            }
            panel.Children.Add(labels);
            return panel;
        }

        sealed class JournalFileRow : DockPanel {
            public bool Plain;
            protected override void OnRender(DrawingContext drawing) {
                if(!Plain) drawing.DrawRoundedRectangle(JournalFileTint,null,new Rect(RenderSize),9,9);
            }
        }

        void CopyAttachment(string id,JournalItem item) {
            Clipboard.SetFileDropList(new StringCollection {JournalFilePath(id,item)});
        }

        void RevealAttachment(string id,JournalItem item) {
            string path=JournalFilePath(id,item);
            Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                "explorer.exe"),"/select,\""+path+"\"") {UseShellExecute=false});
        }

        FrameworkElement JournalFile(string id,JournalItem item,bool toast,Action<JournalItem> previewReady,bool urgent) {
            bool inlineImage=HistoryImage(item);
            bool cleanImage=inlineImage && (!toast || urgent);
            var caption=cleanImage ? JournalId(JournalLabel("Зображення недоступне",Muted),"ImageUnavailable") : JournalItemName(item);
            var face=inlineImage ? HistoryImageCaption(id,item,caption,toast ? null : threadScroll,toast,previewReady,urgent) : caption;
            if(!item.Actionable) {
                if(!cleanImage) caption.ToolTip=item.Name;
                caption.SetValue(TextBlock.ForegroundProperty,Ink);
                caption.SetValue(Panel.BackgroundProperty,JournalFileTint);
                return face;
            }
            var row = new JournalFileRow {Margin=new Thickness(0,3,0,1)};
            Func<string> path=delegate { return JournalFilePath(id,item); };
            Button copy=null,reveal=null;
            if(!toast) {
                copy=JournalClipboardButton(item.Directory ? "Копіювати папку" : "Копіювати файл",delegate {CopyAttachment(id,item);});
                reveal=ActionButton("Показати в папці",delegate {RevealAttachment(id,item);});
                JournalActionFace(reveal);
                reveal.Width=reveal.Height=32;
                reveal.ToolTip="Показати в папці";
                reveal.Content=JournalGlyph(reveal,MaterialIcons.FolderOpen);
                JournalId(reveal,"RevealAttachment");
                if(!cleanImage) {
                    DockPanel.SetDock(copy,Dock.Right); row.Children.Add(copy);
                    DockPanel.SetDock(reveal,Dock.Right); row.Children.Add(reveal);
                }
            }
            bool dragged = false;
            var open = ActionButton(item.Name,delegate {
                if (!dragged) Process.Start(new ProcessStartInfo(path()) {UseShellExecute=true,Verb="open"});
                dragged = false;
            });
            JournalActionFace(open);
            open.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            open.Padding=new Thickness(8,0,2,0);
            open.Content=face;
            if(cleanImage) {
                row.Plain=true;
                open.Padding=new Thickness(0);
                if(!SystemParameters.HighContrast) open.Template=ToastImageTemplate.Value;
                AutomationProperties.SetName(open,IsGif(item) ? "Відкрити GIF" : "Відкрити зображення");
                open.ToolTip=null;
            }
            if(toast && inlineImage && !SystemParameters.HighContrast) {
                // A decoded picture fills the whole card. The tinted filename row returns only if decoding fails.
                var picture=((Panel)face).Children[0];
                open.Template=ToastImageTemplate.Value;
                row.Margin=new Thickness(0,6,0,2);
                Action fitRow=delegate {
                    row.Plain=picture.IsVisible;
                    open.Padding=row.Plain ? new Thickness(0) : new Thickness(8,0,2,0);
                    row.InvalidateVisual();
                };
                picture.IsVisibleChanged+=delegate {fitRow();};
                fitRow();
            }
            JournalId(open,"OpenAttachment");
            if(item.Size.HasValue && !cleanImage) AutomationProperties.SetHelpText(open,FormatByteSize(item.Size.Value,"0.##"));
            Action availability = delegate {
                try {
                    path();
                    open.IsEnabled=true;
                    if(!toast) copy.IsEnabled=reveal.IsEnabled=true;
                    row.ToolTip=open.ToolTip=item.Name+(toast ? " · Відкрити розмову або перетягнути" : " · Відкрити або перетягнути");
                } catch(Exception ex) {
                    open.IsEnabled=false;
                    if(!toast) copy.IsEnabled=reveal.IsEnabled=false;
                    row.ToolTip=item.Name+" · "+ex.Message;
                }
            };
            // Automatic image rendering uses only the local preview resolver.
            // Keep the interactive resolver on the actual buttons for images.
            // Resolving a received file verifies its bytes. Never scan large files on hover.
            bool probeOnHover=!inlineImage && (item.Directory || item.Size<=16L*1024*1024);
            if (probeOnHover)
                row.MouseEnter+=delegate {if(!journalDragging) availability();};
            open.PreviewKeyDown+=delegate {dragged=false;};
            if(item.Legacy && probeOnHover) availability();
            Point? down = null;
            open.PreviewMouseLeftButtonDown += delegate(object sender,MouseButtonEventArgs e) {
                down = e.GetPosition(open); dragged = false;
            };
            open.PreviewMouseLeftButtonUp += delegate(object sender,MouseButtonEventArgs e) {
                down = null;
                if (dragged) e.Handled = true;
            };
            open.PreviewMouseMove += delegate(object sender,MouseEventArgs e) {
                if (!down.HasValue || e.LeftButton != MouseButtonState.Pressed) return;
                var delta = e.GetPosition(open) - down.Value;
                if (Math.Abs(delta.X) < SystemParameters.MinimumHorizontalDragDistance &&
                    Math.Abs(delta.Y) < SystemParameters.MinimumVerticalDragDistance) return;
                down = null; dragged = true; journalDragging = true;
                try {
                    var data = AttachmentDragData(id,item);
                    open.ReleaseMouseCapture();
                    DragDrop.DoDragDrop(open,data,DragDropEffects.Copy);
                } catch (Exception ex) { open.ToolTip = ex.Message; } finally { journalDragging = false; }
            };
            row.Children.Add(open);
            if(toast || !cleanImage) return row;
            var media=new Grid();
            media.Children.Add(row);
            var actions=JournalId(new StackPanel {Orientation=Orientation.Horizontal,Opacity=0,IsHitTestVisible=false,
                HorizontalAlignment=HorizontalAlignment.Right,VerticalAlignment=VerticalAlignment.Top,Margin=new Thickness(0,3,0,0)},"ChatImageActions");
            actions.Children.Add(reveal);
            actions.Children.Add(copy);
            media.Children.Add(actions);
            Action updateActions=delegate {
                bool show=media.IsMouseOver || media.IsKeyboardFocusWithin;
                actions.Opacity=show ? 1 : 0;
                actions.IsHitTestVisible=show;
            };
            media.MouseEnter+=delegate {updateActions();};
            media.MouseLeave+=delegate {updateActions();};
            media.IsKeyboardFocusWithinChanged+=delegate {updateActions();};
            return media;
        }

        // Generate controls only for visible roots, even for large selections.
        sealed class JournalItemsList : ListBox {
            public Func<JournalItem,FrameworkElement> MakeRow;
            protected override void PrepareContainerForItemOverride(DependencyObject element,object item) {
                base.PrepareContainerForItemOverride(element,item);
                var container=(ListBoxItem)element;
                container.HorizontalContentAlignment=HorizontalAlignment.Stretch;
                container.Padding=new Thickness(0); container.Focusable=false;
                container.Content=MakeRow((JournalItem)item);
            }
        }

        FrameworkElement JournalFiles(JournalEntry msg,bool toast,Action<JournalItem> previewReady=null,bool urgent=false) {
            Func<JournalItem,FrameworkElement> make=item=>JournalFile(msg.Id,item,toast,previewReady,urgent);
            if(msg.Items.Length==1) return make(msg.Items[0]);
            bool images=msg.Items.Any(HistoryImage);
            if((images || urgent) && msg.Items.Length<=(toast && !urgent ? 4 : 12)) {
                var stack=new StackPanel();
                foreach(var item in msg.Items) stack.Children.Add(make(item));
                return stack;
            }
            var list=new JournalItemsList {ItemsSource=msg.Items,MaxHeight=toast ? Math.Min(240,SystemParameters.WorkArea.Height/3) : images ? 420 : 210,
                Background=Brushes.Transparent,Foreground=Ink,BorderThickness=new Thickness(0),MakeRow=make};
            VirtualizingPanel.SetScrollUnit(list,ScrollUnit.Pixel);
            ScrollViewer.SetHorizontalScrollBarVisibility(list,ScrollBarVisibility.Disabled);
            AutomationProperties.SetName(list,"Вкладення");
            return list;
        }

        string JournalRevision() {
            // Worker publishes via atomic replacement. A roster heartbeat alone does not invalidate history.
            string receipts=Path.Combine(Root,"peer-read");
            var readerFolders=Directory.Exists(receipts) ? Directory.GetDirectories(receipts) : new string[0];
            return String.Join("/",readerFolders.OrderBy(path=>path,StringComparer.Ordinal)
                .Select(path=>Path.GetFileName(path)+":"+Directory.GetLastWriteTimeUtc(path).Ticks))+"/"+String.Join("/",new[] {"inbox","seen","read","unread","failed","outbox","deliveries","recovered","trusted"}
                .Select(dir=>Directory.GetLastWriteTimeUtc(Path.Combine(Root,dir)).Ticks.ToString(CultureInfo.InvariantCulture)));
        }

        string unreadRevision, emptyInboxRevision;
        int lastUnreadCount;

        public int UnreadCount() {
            string revision=String.Join("/",new[] {"read","unread","inbox"}.Select(dir=>
                Directory.GetLastWriteTimeUtc(Path.Combine(Root,dir)).Ticks.ToString(CultureInfo.InvariantCulture)));
            if(revision!=unreadRevision) {
                int count;
                if(Int32.TryParse(Detail(Call("UnreadCount"),"count"),out count)) {
                    lastUnreadCount=count;
                    unreadRevision=revision;
                }
            }
            return lastUnreadCount;
        }

        sealed class IncomingTransfer {
            public string Id, Sender, Peer, Description, Conversation;
            public double Percentage;
            public bool Indeterminate;
            public long Completed, Total;
            public bool Confirmed;
            public string Filename;

            public IncomingTransfer(Dictionary<string,object> row) {
                Id=Detail(row,"id"); Peer=Detail(row,"sender_id"); Sender=Detail(row,"sender_name");
                Conversation=Detail(row,"conversation_id");
                if(String.IsNullOrEmpty(Conversation)) Conversation=Peer;
                if(String.IsNullOrWhiteSpace(Sender)) Sender=Peer;
                long completed,total;
                double speed;
                long.TryParse(Detail(row,"file_bytes"),out completed);
                long.TryParse(Detail(row,"file_total"),out total);
                Completed=Math.Max(0,completed); Total=Math.Max(0,total);
                Filename=Detail(row,"file_name");
                if(Filename.Length==0) Filename=Detail(row,"filename");
                object rate;
                double.TryParse(row.TryGetValue("bytes_per_second",out rate) ? Convert.ToString(rate,CultureInfo.InvariantCulture) : "",
                    NumberStyles.Float,CultureInfo.InvariantCulture,out speed);
                string phase;
                Indeterminate=total<=0;
                Percentage=total>0 ? Math.Min(100,Math.Max(0,completed*100.0/total)) : 0;
                Confirmed=Detail(row,"state")=="delivered" && Detail(row,"file_phase")=="receipt";
                switch(Detail(row,"phase")) {
                    case "waiting": phase="Очікування"; break;
                    case "verifying": phase="Перевірка"; break;
                    case "saving": phase="Збереження"; break;
                    case "receipt": phase="Підтвердження"; break;
                    default: phase="Отримання"; break;
                }
                Description=(String.IsNullOrEmpty(Filename) ? "" : Filename+" · ")+phase+" · "+FormatTransferProgress(completed,total,speed);
            }
        }

        void PaintIncomingTransfers() {
            if(toastProgress==null) return;
            var active=transfers.FirstOrDefault(t=>t.Id==progressToastId);
            if(active==null) inboxToast.Close();
            else {
                toastProgress.Text=active.Description;
                if(toastTransferBar!=null) {
                    toastTransferBar.IsIndeterminate=active.Indeterminate;
                    toastTransferBar.Value=active.Percentage;
                }
                if(toastTransferIndicator!=null)
                    toastTransferIndicator.Update(active.Completed,active.Total,active.Confirmed,false,active.Filename);
            }
        }

        void RefreshIncomingTransfers() {
            string path=Path.Combine(Root,"incoming-progress.json");
            long revision=File.GetLastWriteTimeUtc(path).Ticks;
            if(revision==progressRevision) return;
            Guid id;
            transfers=File.Exists(path) ? DetailRows(Call("IncomingProgress"),"transfers")
                .Select(row=>new IncomingTransfer(row)).Where(t=>Guid.TryParseExact(t.Id,"D",out id) &&
                    !File.Exists(Path.Combine(Root,"seen",t.Id+".json"))).ToList() : new List<IncomingTransfer>();
            dismissedTransfers.IntersectWith(transfers.Select(t=>t.Id));
            progressRevision=revision;
            PaintIncomingTransfers();
        }

        public void PollInbox() {
            if(inboxPolling) return;
            inboxPolling=true;
            try {
                // A transient failure after Show must retry acknowledgement, not display the same toast twice.
                if(shownPending!=null) { Call("InboxShown",shownPending); shownPending=null; }
                try { RefreshIncomingTransfers(); }
                catch(Exception ex) { Trace.TraceWarning("Office Chat transfer progress: {0}",ex.Message); }
                ExpireToasts();
                string revision=Directory.GetLastWriteTimeUtc(Path.Combine(Root,"inbox")).Ticks.ToString(CultureInfo.InvariantCulture);
                if(revision!=emptyInboxRevision) {
                    object raw;
                    var next=Call("InboxNext");
                    var row=next.TryGetValue("message",out raw) ? raw as Dictionary<string,object> : null;
                    if(row!=null) {
                        var msg=new JournalEntry(row);
                        if(String.IsNullOrEmpty(msg.Id)) return;
                        bool side=TryShowReceipt(msg);
                        if(inboxToast!=null && toastProgress!=null && (!side || progressToastId==msg.Id)) {
                            // An unrelated transfer may still be in progress beside a receipt.
                            replacingToast=true;
                            try {inboxToast.Close();} finally {replacingToast=false;}
                        }
                        if(transfers.RemoveAll(t=>t.Id==msg.Id)>0) PaintIncomingTransfers();
                        if(!side) ShowInboxToast(msg);
                        shownPending=msg.Id;
                        Call("InboxShown",msg.Id);
                        shownPending=null;
                        return;
                    }
                    emptyInboxRevision=revision;
                }
                if(inboxToast==null) {
                    var active=transfers.FirstOrDefault(t=>!dismissedTransfers.Contains(t.Id));
                    if(active!=null && !(composerWindow!=null && composerWindow.IsVisible && composerWindow.IsActive &&
                        !showingMap && threadPeer==active.Conversation)) ShowTransferToast(active);
                }
            } catch(Exception ex) {
                Trace.TraceWarning("Office Chat inbox: {0}",ex.Message);
            } finally {inboxPolling=false;}
        }

        // Use the pointer monitor's physical work area, including negative monitor origins.
        [StructLayout(LayoutKind.Sequential)] struct ToastPoint {public int X,Y;}
        [StructLayout(LayoutKind.Sequential)] struct ToastRect {public int Left,Top,Right,Bottom;}
        [StructLayout(LayoutKind.Sequential)] struct ToastMonitor {
            public int Size; public ToastRect Monitor,Work; public int Flags;
        }
        [DllImport("user32.dll")] static extern bool GetCursorPos(out ToastPoint point);
        [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(ToastPoint point,uint flags);
        [DllImport("user32.dll",CharSet=CharSet.Unicode,EntryPoint="GetMonitorInfoW")]
        static extern bool GetToastMonitor(IntPtr monitor,ref ToastMonitor info);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd,out ToastRect rect);
        [DllImport("user32.dll",EntryPoint="SetWindowPos")]
        static extern bool PositionToast(IntPtr hwnd,IntPtr after,int x,int y,int width,int height,uint flags);

        // Bottom first: the newest toast, then older ones upwards.
        List<Window> ToastStack() {
            var stack=new List<Window>();
            if(inboxToast!=null) stack.Add(inboxToast);
            for(int i=stackedToasts.Count-1;i>=0;i--) stack.Add(stackedToasts[i]);
            return stack;
        }

        // Hovering, focusing or using any card pauses the whole stack, so nothing moves under the pointer.
        bool ToastHeld(Window toast) {
            return composingToasts.Contains(toast) || attachmentMenuOwner==toast || toast.IsKeyboardFocusWithin ||
                toast.IsMouseOver || toast.IsMouseCaptureWithin || journalDragging;
        }

        void ExpireToasts() {
            var messages=ToastStack().Where(toast=>toast!=inboxToast || toastProgress==null).ToList();
            if(messages.Count==0) return;
            var now=DateTime.UtcNow;
            if(messages.Any(ToastHeld)) {
                foreach(var toast in messages) toastDeadlines[toast]=now.AddSeconds(8);
                return;
            }
            foreach(var toast in messages) {
                DateTime deadline;
                if(!toastDeadlines.TryGetValue(toast,out deadline) || now>=deadline) toast.Close();
            }
        }

        // Leave the stack at once and fade out; the cards above slide down into the gap.
        void RetireToast(Window toast) {
            stackedToasts.Remove(toast);
            if(toast==inboxToast) inboxToast=null;
            toast.Close();
            AnchorStack(null);
        }

        // Place every card from the corner upwards. `snap` (and any card not placed yet) moves at once;
        // the rest glide to their new places. A card that no longer fits on the screen is retired.
        void AnchorStack(Window snap) {
            var info=new ToastMonitor{Size=Marshal.SizeOf(typeof(ToastMonitor))};
            if(!GetToastMonitor(toastMonitor,ref info)) return;
            int bottom=info.Work.Bottom-12;
            var overflow=new List<Window>();
            bool glide=false;
            foreach(var toast in ToastStack()) {
                IntPtr hwnd=new WindowInteropHelper(toast).Handle;
                ToastRect rect;
                if(hwnd==IntPtr.Zero || !GetWindowRect(hwnd,out rect)) continue;
                int x=Math.Max(info.Work.Left,info.Work.Right-12-(rect.Right-rect.Left));
                int y=bottom-(rect.Bottom-rect.Top);
                if(y<info.Work.Top) {
                    if(toast!=inboxToast) {overflow.Add(toast); continue;}
                    y=info.Work.Top;
                }
                toastTargets[toast]=y; toastLefts[toast]=x;
                double top;
                if(toast==snap || !toastTops.TryGetValue(toast,out top) || !Motion.Enabled) {
                    toastTops[toast]=y;
                    PositionToast(hwnd,IntPtr.Zero,x,y,0,0,0x0015); // NOSIZE | NOZORDER | NOACTIVATE
                } else if(Math.Abs(top-y)>0.5 || rect.Left!=x) glide=true;
                bottom=y;
            }
            foreach(var toast in overflow) {stackedToasts.Remove(toast); toast.Close();}
            if(glide && !toastGliding) {
                toastGliding=true; toastGlideStamp=TimeSpan.Zero;
                CompositionTarget.Rendering+=GlideToasts;
            }
        }

        void GlideToasts(object sender,EventArgs e) {
            var time=((RenderingEventArgs)e).RenderingTime;
            double elapsed=toastGlideStamp==TimeSpan.Zero ? 16 : Math.Max(1,Math.Min(64,(time-toastGlideStamp).TotalMilliseconds));
            toastGlideStamp=time;
            bool moving=false;
            foreach(var toast in ToastStack()) {
                double top; int target;
                if(!toastTops.TryGetValue(toast,out top) || !toastTargets.TryGetValue(toast,out target)) continue;
                double next=top+(target-top)*(1-Math.Exp(-elapsed/55));
                if(Math.Abs(target-next)<0.6) next=target; else moving=true;
                toastTops[toast]=next;
                IntPtr hwnd=new WindowInteropHelper(toast).Handle;
                if(hwnd!=IntPtr.Zero) PositionToast(hwnd,IntPtr.Zero,toastLefts[toast],(int)Math.Round(next),0,0,0x0015);
            }
            if(!moving) {toastGliding=false; CompositionTarget.Rendering-=GlideToasts;}
        }

        // Ctrl+Shift+T in the chat window shows a sample incoming toast, to review how notifications look.
        internal void ShowSampleToast() {
            var row=new Dictionary<string,object> {
                {"sender_name","Олексій (тест)"},{"conversation_id",""},{"id","sample"},
                {"text","Привіт! Це тестове сповіщення 😀 Глянь, будь ласка, файл, який я надіслав 👍"}};
            var sample=new JournalEntry(row);
            sample.CanReply=true;
            ShowInboxToast(sample);
        }

        // Ctrl+Shift+U shows a sample URGENT banner.
        internal void ShowSampleUrgent() {
            var sample=new JournalEntry(new Dictionary<string,object> {{"sender_name","Олексій (тест)"},{"conversation_id",""},{"id","sample"},
                {"text","⁣⟦u⟧⁣Негайно зайдіть у переговорну — клієнт уже тут! 🔥"}});
            ShowInboxToast(sample);
        }

        static bool ToastNavigationSurface(DependencyObject node,FrameworkElement frame,System.Windows.Controls.Primitives.TextBoxBase body) {
            while(node!=null && node!=frame) {
                // The picture and file row are the message itself: a click opens the conversation,
                // dragging still hands the file out, and the keyboard still opens the file.
                bool attachment=node is UIElement && AutomationProperties.GetAutomationId((UIElement)node)=="OpenAttachment";
                if((node is System.Windows.Controls.Primitives.ButtonBase && !attachment) || node is System.Windows.Controls.Primitives.ScrollBar ||
                   node is Hyperlink || (node is System.Windows.Controls.Primitives.TextBoxBase && node!=body)) return false;
                var content=node as FrameworkContentElement;
                node=content!=null ? content.Parent ?? ContentOperations.GetParent(content) :
                    node is Visual ? VisualTreeHelper.GetParent(node) : LogicalTreeHelper.GetParent(node);
            }
            return node==frame;
        }

        internal static void WireToastNavigation(FrameworkElement frame,System.Windows.Controls.Primitives.TextBoxBase body,Action open) {
            Point? start=null;
            Func<Point,bool> moved=p=>start.HasValue &&
                (Math.Abs(p.X-start.Value.X)>=SystemParameters.MinimumHorizontalDragDistance ||
                 Math.Abs(p.Y-start.Value.Y)>=SystemParameters.MinimumVerticalDragDistance);
            frame.PreviewMouseLeftButtonDown+=delegate(object s,MouseButtonEventArgs e) {
                start=ToastNavigationSurface(e.OriginalSource as DependencyObject,frame,body) ? (Point?)e.GetPosition(frame) : null;
            };
            frame.PreviewMouseMove+=delegate(object s,MouseEventArgs e) {
                if(start.HasValue && moved(e.GetPosition(frame))) start=null;
            };
            frame.MouseLeave+=delegate {start=null;};
            frame.PreviewMouseLeftButtonUp+=delegate(object s,MouseButtonEventArgs e) {
                bool clicked=start.HasValue && !moved(e.GetPosition(frame));
                start=null;
                if(!clicked || !ToastNavigationSurface(e.OriginalSource as DependencyObject,frame,body)) return;
                var text=body as TextBox;
                var rich=body as RichTextBox;
                if(body.IsMouseOver && ((text!=null && text.SelectionLength>0) || (rich!=null && !rich.Selection.IsEmpty))) return;
                e.Handled=true;
                open();
            };
        }

        // A picture button has no chrome of its own: the image itself is the surface.
        static readonly Lazy<ControlTemplate> ToastImageTemplate=new Lazy<ControlTemplate>(() =>
            (ControlTemplate)System.Windows.Markup.XamlReader.Parse(@"
            <ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'
                 xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' TargetType='{x:Type Button}'>
              <Grid Background='Transparent'>
                <ContentPresenter Margin='{TemplateBinding Padding}' HorizontalAlignment='Stretch' VerticalAlignment='Stretch'/>
                <Border x:Name='Focus' BorderThickness='2' CornerRadius='12' BorderBrush='#2E9BE0' Visibility='Collapsed' IsHitTestVisible='False'/>
              </Grid>
              <ControlTemplate.Triggers>
                <Trigger Property='IsKeyboardFocused' Value='True'><Setter TargetName='Focus' Property='Visibility' Value='Visible'/></Trigger>
              </ControlTemplate.Triggers>
            </ControlTemplate>"));

        // A round key for the hover rail. It tints on hover and dips on press.
        static readonly Lazy<ControlTemplate> ToastRailTemplate=new Lazy<ControlTemplate>(() =>
            (ControlTemplate)System.Windows.Markup.XamlReader.Parse(@"
            <ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'
                 xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' TargetType='{x:Type Button}'>
              <Grid x:Name='Root' RenderTransformOrigin='.5,.5' Background='Transparent'>
                <Grid.RenderTransform><ScaleTransform/></Grid.RenderTransform>
                <Ellipse x:Name='Wash' Fill='{TemplateBinding Background}' Opacity='0'/>
                <Ellipse x:Name='Focus' Stroke='#2E9BE0' StrokeThickness='2' Visibility='Collapsed'/>
                <ContentPresenter HorizontalAlignment='Center' VerticalAlignment='Center'/>
              </Grid>
              <ControlTemplate.Triggers>
                <Trigger Property='IsMouseOver' Value='True'>
                  <Trigger.EnterActions><BeginStoryboard><Storyboard>
                    <DoubleAnimation Storyboard.TargetName='Wash' Storyboard.TargetProperty='Opacity' To='1' Duration='0:0:0.12'/>
                  </Storyboard></BeginStoryboard></Trigger.EnterActions>
                  <Trigger.ExitActions><BeginStoryboard><Storyboard>
                    <DoubleAnimation Storyboard.TargetName='Wash' Storyboard.TargetProperty='Opacity' To='0' Duration='0:0:0.18'/>
                  </Storyboard></BeginStoryboard></Trigger.ExitActions>
                </Trigger>
                <Trigger Property='IsPressed' Value='True'>
                  <Trigger.EnterActions><BeginStoryboard><Storyboard>
                    <DoubleAnimation Storyboard.TargetName='Root' Storyboard.TargetProperty='RenderTransform.ScaleX' To='.88' Duration='0:0:0.07'/>
                    <DoubleAnimation Storyboard.TargetName='Root' Storyboard.TargetProperty='RenderTransform.ScaleY' To='.88' Duration='0:0:0.07'/>
                  </Storyboard></BeginStoryboard></Trigger.EnterActions>
                  <Trigger.ExitActions><BeginStoryboard><Storyboard>
                    <DoubleAnimation Storyboard.TargetName='Root' Storyboard.TargetProperty='RenderTransform.ScaleX' To='1' Duration='0:0:0.24'>
                      <DoubleAnimation.EasingFunction><BackEase EasingMode='EaseOut' Amplitude='.5'/></DoubleAnimation.EasingFunction>
                    </DoubleAnimation>
                    <DoubleAnimation Storyboard.TargetName='Root' Storyboard.TargetProperty='RenderTransform.ScaleY' To='1' Duration='0:0:0.24'>
                      <DoubleAnimation.EasingFunction><BackEase EasingMode='EaseOut' Amplitude='.5'/></DoubleAnimation.EasingFunction>
                    </DoubleAnimation>
                  </Storyboard></BeginStoryboard></Trigger.ExitActions>
                </Trigger>
                <Trigger Property='IsKeyboardFocused' Value='True'><Setter TargetName='Focus' Property='Visibility' Value='Visible'/></Trigger>
                <Trigger Property='IsEnabled' Value='False'><Setter Property='Opacity' Value='.4'/></Trigger>
              </ControlTemplate.Triggers>
            </ControlTemplate>"));

        static readonly Brush ToastRailWash=Tone("#2E2E9BE0",SystemColors.HighlightBrush);
        static readonly Brush ToastRailInk=Tone("#1B4F72",SystemColors.WindowTextBrush);

        Button ToastRailButton(string label,string glyph,string id,Action action) {
            var button=JournalId(ActionButton(label,action),id);
            JournalActionFace(button);
            button.Width=button.Height=button.MinHeight=32;
            button.Margin=new Thickness(0,1,0,1);
            button.Padding=new Thickness(0);
            button.ToolTip=label;
            if(!SystemParameters.HighContrast) {
                button.Template=ToastRailTemplate.Value;
                button.Background=ToastRailWash;
                button.Foreground=ToastRailInk;
            }
            var glyphPath=JournalGlyph(button,glyph);
            // The cross is drawn edge to edge, so it gets a smaller box to match the weight of the other glyphs.
            glyphPath.Width=glyphPath.Height=glyph==MaterialIcons.Close ? 13 : 17;
            button.Content=glyphPath;
            return button;
        }

        // The sender's figure as the chat rail shows it, from the roster the chat already holds.
        // An anonymous message or a peer the roster has not seen yet gets a plain figure.
        FrameworkElement ToastAvatar(JournalEntry msg) {
            var view=MakeAvatar(28,false);
            Dictionary<string,object> seat=null;
            if(!msg.Anonymous && IsPeerId(msg.ConversationKey))
                seat=liveComposerRoster.Concat(historyComposerRoster).FirstOrDefault(row=>Detail(row,"id")==msg.ConversationKey);
            if(seat!=null) PaintAvatar(view,msg.Sender,Detail(seat,"color"),Detail(seat,"avatar_style"),Detail(seat,"avatar_palette"));
            else PaintAvatar(view,msg.Sender,null,"","");
            JournalId(view.Root,"ToastAvatar");
            view.Root.IsHitTestVisible=false;
            return view.Root;
        }

        // The hover rail floats over the card's right edge instead of taking a column of its own,
        // so the picture keeps the full card width.
        FrameworkElement ToastRailShell(StackPanel rail) {
            if(SystemParameters.HighContrast) {
                return new Border {Child=rail,Background=SystemColors.WindowBrush,BorderBrush=SystemColors.WindowTextBrush,
                    BorderThickness=new Thickness(1),Padding=new Thickness(2)};
            }
            return new Border {Child=rail,CornerRadius=new CornerRadius(19),Padding=new Thickness(3),
                Background=new SolidColorBrush(Color.FromArgb(240,0xFB,0xFE,0xFF)),
                BorderBrush=new SolidColorBrush(Color.FromArgb(200,0x9C,0xD6,0xF6)),BorderThickness=new Thickness(1),
                Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=12,ShadowDepth=2,Opacity=0.22,Color=Color.FromRgb(0x0B,0x3F,0x6E)}};
        }

        // Fade and slide the rail in from the edge. Keyboard focus and disabled animations switch it at once,
        // so a focused action is never invisible.
        static void FadeToastRail(FrameworkElement rail,TranslateTransform slide,bool visible,bool instant) {
            FadeToastAction(rail,slide,TranslateTransform.XProperty,10,visible,instant);
        }

        // Hover actions fade in while drifting `offset` pixels along `axis` into place.
        static void FadeToastAction(FrameworkElement element,TranslateTransform slide,DependencyProperty axis,double offset,bool visible,bool instant) {
            element.IsHitTestVisible=visible;
            if(instant || !Motion.Enabled) {
                element.BeginAnimation(UIElement.OpacityProperty,null);
                slide.BeginAnimation(axis,null);
                element.Opacity=visible ? 1 : 0;
                slide.SetValue(axis,visible ? 0.0 : offset);
                return;
            }
            var span=TimeSpan.FromMilliseconds(visible ? 160 : 200);
            var ease=new CubicEase {EasingMode=EasingMode.EaseOut};
            element.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(visible ? 1 : 0,span) {EasingFunction=ease});
            slide.BeginAnimation(axis,new DoubleAnimation(visible ? 0 : offset,span) {EasingFunction=ease});
        }

        Button ToastAttachmentAction(Window window,JournalEntry msg,JournalItem[] items,string label,string glyph,string id,
            Action<string,JournalItem> action) {
            Button button=null;
            button=ToastRailButton(label,glyph,id,delegate {
                if(items.Length==1) {action(msg.Id,items[0]);return;}
                var menu=new ContextMenu {PlacementTarget=button,Placement=System.Windows.Controls.Primitives.PlacementMode.Left};
                for(int i=0;i<items.Length;i++) {
                    var item=items[i];
                    var choice=new MenuItem {Header=new TextBlock {Text=(i+1)+". "+item.Name}};
                    AutomationProperties.SetName(choice,item.Name);
                    choice.Click+=delegate {
                        try {action(msg.Id,item);}
                        catch(Exception ex) {MessageBox.Show(window,ex.Message,"Офісний чат");}
                    };
                    menu.Items.Add(choice);
                }
                EventHandler closeMenu=delegate {menu.IsOpen=false;};
                window.Closed+=closeMenu;
                menu.Closed+=delegate {
                    window.Closed-=closeMenu;
                    if(attachmentMenuOwner==window) attachmentMenuOwner=null;
                };
                attachmentMenuOwner=window;
                menu.IsOpen=true;
            });
            return button;
        }

        const string BoardNoticeMark="\u2063⟦b⟧\u2063";
        const string BoardNoticeTitle="Зверніть увагу на табло";

        void ShowBoardNoticeContents(Window window) {
            var layout=new DockPanel {Margin=new Thickness(12,8,8,8)};
            var close=ToastRailButton("Закрити",MaterialIcons.Close,"ToastClose",window.Close);
            close.VerticalAlignment=VerticalAlignment.Top;
            DockPanel.SetDock(close,Dock.Right);
            layout.Children.Add(close);
            var title=JournalId(JournalLabel(BoardNoticeTitle,Ink),"BoardNoticeTitle");
            title.FontWeight=FontWeights.SemiBold;
            title.VerticalAlignment=VerticalAlignment.Center;
            layout.Children.Add(title);
            window.Content=ToastFrame(layout,window);
            PresentToast(window);
        }

        // Leave the normal reading interval after a slow decode, without keeping
        // a closed window alive or extending it on every GIF frame.
        void ToastMediaReady(Window window) {
            if(window.IsVisible && toastDeadlines.ContainsKey(window))
                toastDeadlines[window]=DateTime.UtcNow.AddSeconds(8);
        }

        void ShowInboxToast(JournalEntry msg) {
            if(msg.Urgent) { ShowUrgentBanner(msg); return; }
            var window=MakeWindow(msg.Sender,320,100);
            window.WindowStyle=WindowStyle.None; window.ResizeMode=ResizeMode.NoResize;
            window.Topmost=true; window.ShowInTaskbar=false; window.ShowActivated=false;
            window.SizeToContent=SizeToContent.Height;window.FontFamily=ReadingFace;
            window.AllowsTransparency=true;window.Background=Brushes.Transparent;
            window.WindowStartupLocation=WindowStartupLocation.Manual;
            JournalId(window,"IncomingToast");
            if(msg.BoardNotice && !msg.HasFile && msg.Items.Length==0) {
                window.Title=BoardNoticeTitle;
                ShowBoardNoticeContents(window);
                return;
            }
            var content=new StackPanel();
            var layout=new Grid {Margin=new Thickness(12,10,12,12)};
            layout.Children.Add(new ScrollViewer {Content=content,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Focusable=false});
            var rail=new StackPanel();
            var slide=new TranslateTransform(10,0);
            var railShell=JournalId(ToastRailShell(rail),"ToastActions");
            railShell.HorizontalAlignment=HorizontalAlignment.Right;
            railShell.VerticalAlignment=VerticalAlignment.Top;
            railShell.Margin=new Thickness(0,-3,-5,0);
            railShell.RenderTransform=slide;
            railShell.Opacity=0;
            railShell.IsHitTestVisible=false;
            layout.Children.Add(railShell);
            // A picture runs under the floating rail. Text and file rows keep a gutter for it,
            // so the actions never cover words when they appear.
            bool picture=msg.Items.Any(HistoryImage);
            if(!picture) content.Margin=new Thickness(0,0,38,0);
            window.Content=ToastFrame(layout,window);
            // The reply key floats at the bottom-right like the rail: over the picture's corner,
            // or in a strip below text and files. It appears only with the rest of the actions.
            Button reply=null;
            var replyLift=new TranslateTransform(0,6);
            bool railShown=false;
            Action showActions=delegate {
                bool visible=window.IsMouseOver || window.IsKeyboardFocusWithin;
                if(visible==railShown) return;
                railShown=visible;
                bool instant=window.IsKeyboardFocusWithin && !window.IsMouseOver;
                FadeToastRail(railShell,slide,visible,instant);
                if(reply!=null && reply.Visibility==Visibility.Visible)
                    FadeToastAction(reply,replyLift,TranslateTransform.YProperty,6,visible,instant);
            };
            window.MouseEnter+=delegate {showActions();};
            window.MouseLeave+=delegate {showActions();};
            window.IsKeyboardFocusWithinChanged+=delegate {showActions();};
            var body=JournalId(JournalBody(msg.Text),"ToastText");
            body.MaxHeight=Math.Min(150,SystemParameters.WorkArea.Height/3);
            body.VerticalScrollBarVisibility=ScrollBarVisibility.Auto;
            body.Margin=new Thickness(0,4,0,7);
            AutomationProperties.SetName(body,"Текст повідомлення");
            var header=new DockPanel();
            rail.Children.Add(ToastRailButton("Закрити",MaterialIcons.Close,"ToastClose",window.Close));
            var targets=msg.Items.Where(item=>item.Actionable).ToArray();
            if(targets.Length>0) {
                rail.Children.Add(ToastAttachmentAction(window,msg,targets,"Показати в папці",MaterialIcons.FolderOpen,"RevealAttachment",RevealAttachment));
                rail.Children.Add(ToastAttachmentAction(window,msg,targets,"Копіювати вкладення",MaterialIcons.Copy,"CopyAttachment",CopyAttachment));
            } else if(msg.Text.Length>0) {
                // Reuse the shared copy button for its rich-text handling and its ✓ feedback, in rail form.
                var copy=JournalId(JournalCopy(body,17),"ToastCopy");
                copy.Width=copy.Height=copy.MinHeight=32;
                copy.Margin=new Thickness(0,1,0,1);
                copy.Padding=new Thickness(0);
                if(!SystemParameters.HighContrast) {
                    copy.Template=ToastRailTemplate.Value;
                    copy.Background=ToastRailWash;
                    copy.Foreground=ToastRailInk;
                }
                rail.Children.Add(copy);
            }
            Action openConversation=delegate {
                OpenConversation(msg.ConversationKey);
                window.Close();
            };
            WireToastNavigation((FrameworkElement)window.Content,body,openConversation);
            // The header reads as part of the card: the sender's avatar and name, with no hover chrome.
            // It stays a button for the keyboard, which gets the same focus ring as the picture.
            var sender=JournalId(ActionButton(msg.Sender,openConversation),"ToastSender");
            JournalActionFace(sender);sender.Foreground=Ink;
            if(!SystemParameters.HighContrast) sender.Template=ToastImageTemplate.Value;
            var who=new DockPanel {LastChildFill=true};
            var avatar=ToastAvatar(msg);
            avatar.Margin=new Thickness(0,0,8,0);
            who.Children.Add(avatar);
            who.Children.Add(new TextBlock{Text=msg.Sender,TextTrimming=TextTrimming.CharacterEllipsis,FontWeight=FontWeights.SemiBold,
                VerticalAlignment=VerticalAlignment.Center});
            sender.Content=who;
            sender.ToolTip="Відкрити розмову";
            sender.HorizontalContentAlignment=HorizontalAlignment.Stretch;
            sender.BorderThickness=new Thickness(0);sender.Padding=new Thickness(0);
            // Over a picture the header keeps clear of the hover rail, so the time is never covered.
            header.Margin=new Thickness(0,0,picture ? 38 : 0,2);
            if(msg.Time!=default(DateTimeOffset)) {
                var stamp=JournalId(JournalLabel(msg.Time.LocalDateTime.ToString("HH:mm",CultureInfo.InvariantCulture),Muted),"ToastTime");
                stamp.FontSize=12; stamp.VerticalAlignment=VerticalAlignment.Center; stamp.Margin=new Thickness(8,0,0,0);
                DockPanel.SetDock(stamp,Dock.Right); header.Children.Add(stamp);
            }
            header.Children.Add(sender); content.Children.Add(header);
            // A reply shows what it answers; a forward names its author, as in the chat.
            string context=msg.QuoteLine.Length>0 ? "↩ "+msg.QuoteLine : msg.ForwardFrom.Length>0 ? ForwardIntro+msg.ForwardFrom : "";
            if(context.Length>0) {
                var line=JournalId(JournalLabel(context,Muted),"ToastContext");
                line.FontSize=12.5; line.TextTrimming=TextTrimming.CharacterEllipsis; line.Margin=new Thickness(0,4,0,0);
                content.Children.Add(line);
            }
            if(msg.Text.Length>0) {
                content.Children.Add(body);
                var link=BuildLinkCard(msg.Text,delegate {ToastMediaReady(window);});
                if(link!=null) content.Children.Add(JournalId(link,"ToastLinkPreview"));
                var more=ActionButton("Відкрити розмову",openConversation);
                JournalActionFace(more);
                more.Visibility=Visibility.Collapsed; more.HorizontalAlignment=HorizontalAlignment.Left;
                content.Children.Add(more);
                body.AddHandler(ScrollViewer.ScrollChangedEvent,new ScrollChangedEventHandler(delegate(object s,ScrollChangedEventArgs e) {
                    more.Visibility=e.ExtentHeight>e.ViewportHeight+1 ? Visibility.Visible : Visibility.Collapsed;
                }));
            }
            if(msg.HasFile || msg.Items.Length>0) {
                // The receiving animation belongs to the in-progress toast. A
                // completed picture should be the first thing visible in its place.
                if(!picture) {
                    var receipt=new TransferIndicator(34) {HorizontalAlignment=HorizontalAlignment.Left};
                    long receiptBytes=msg.Items.Where(item=>item.Size.HasValue).Sum(item=>item.Size.Value);
                    string receiptName=msg.Items.Length==0 ? "Вкладення" : msg.Items.Length==1 ? msg.Items[0].Name : "Вкладення ("+msg.Items.Length+")";
                    receipt.Update(receiptBytes,receiptBytes,true,false,receiptName);
                    content.Children.Add(receipt);
                }
                if(msg.Items.Length>0)
                    content.Children.Add(JournalFiles(msg,true,delegate(JournalItem item) { ToastMediaReady(window); }));
            }
            if(msg.CanReply) {
                var editor=new DockPanel{Visibility=Visibility.Collapsed,Margin=new Thickness(0,12,0,2),MinHeight=40};
                var field=JournalId(new TextBox{MinHeight=30,VerticalContentAlignment=VerticalAlignment.Center,
                    BorderThickness=new Thickness(0),Background=Brushes.Transparent,Foreground=Ink,Padding=new Thickness(0)},"ReplyText");
                AutomationProperties.SetName(field,"Текст відповіді");
                var error=JournalFeedback();
                bool sending=false;
                Action submit=delegate {
                    if(sending || String.IsNullOrWhiteSpace(field.Text)) return;
                    sending=true;
                    try {if(msg.Id!="sample") Call("Reply",msg.Id,field.Text);window.Close();}
                    catch(Exception ex) {error.Text=ex.Message;field.Focus();}
                    finally {sending=false;}
                };
                var send=JournalId(ActionButton("Надіслати",submit),"SendReply");
                JournalActionFace(send);send.Width=36;send.Margin=new Thickness(4,0,0,0);
                if(!SystemParameters.HighContrast) {send.Background=JournalCobalt; send.Foreground=OnAccent;}
                send.Content=JournalGlyph(send,MaterialIcons.Send);
                send.ToolTip="Надіслати";
                send.IsEnabled=false; send.Visibility=Visibility.Collapsed; DockPanel.SetDock(send,Dock.Right);
                send.Height=32; send.Width=32;
                var input=new Grid();
                var hint=JournalLabel("Повідомлення…",Muted);
                hint.IsHitTestVisible=false;hint.VerticalAlignment=VerticalAlignment.Center;
                input.Children.Add(hint);input.Children.Add(field);
                editor.Children.Add(send);
                var fieldFrame=new Border {Child=input,Background=new SolidColorBrush(Color.FromArgb(235,255,255,255)),BorderBrush=new SolidColorBrush(Color.FromRgb(0x8C,0xCB,0xEE)),
                    BorderThickness=new Thickness(1.5),CornerRadius=new CornerRadius(18),Padding=new Thickness(12,1,7,1)};
                field.IsKeyboardFocusedChanged+=delegate {
                    fieldFrame.BorderBrush=field.IsKeyboardFocused ? (Brush)new SolidColorBrush(Color.FromRgb(0x2E,0x9B,0xE0)) : new SolidColorBrush(Color.FromRgb(0x8C,0xCB,0xEE));
                };
                editor.Children.Add(fieldFrame);
                field.TextChanged+=delegate {
                    bool has=!String.IsNullOrWhiteSpace(field.Text);
                    if (has && send.Visibility!=Visibility.Visible) {send.Visibility=Visibility.Visible; Motion.Appear(send,0.6,0,0,new Point(0.5,0.5),Motion.Bubble,true,true);}
                    else if (!has && send.Visibility==Visibility.Visible) send.Visibility=Visibility.Collapsed;
                    send.IsEnabled=has;error.Text="";
                    hint.Visibility=field.Text.Length==0 ? Visibility.Visible : Visibility.Collapsed;
                };
                field.KeyDown+=delegate(object s,KeyEventArgs e) {
                    if(e.Key==Key.Enter) {e.Handled=true;submit();}
                };
                reply=JournalId(ActionButton("Відповісти",delegate {
                    composingToasts.Add(window);reply.Visibility=Visibility.Collapsed;editor.Visibility=Visibility.Visible;
                    if(!picture) content.Margin=new Thickness(0,0,38,0);
                    window.Activate();field.Focus();Keyboard.Focus(field);
                }),"ToastReply");
                JournalActionFace(reply);reply.Padding=new Thickness(14,4,14,4);
                if(!SystemParameters.HighContrast) {
                    reply.Background=new SolidColorBrush(Color.FromArgb(240,0xFB,0xFE,0xFF));
                    reply.BorderBrush=new SolidColorBrush(Color.FromArgb(200,0x9C,0xD6,0xF6));
                    reply.BorderThickness=new Thickness(1);
                    reply.Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=12,ShadowDepth=2,Opacity=0.22,Color=Color.FromRgb(0x0B,0x3F,0x6E)};
                }
                reply.HorizontalAlignment=HorizontalAlignment.Right;
                reply.VerticalAlignment=VerticalAlignment.Bottom;
                // The key floats over the bottom-right corner while the pointer is on the card: over the picture,
                // or reaching into the card's bottom padding below text and files. No strip is reserved for it.
                reply.Margin=picture ? new Thickness(0,0,8,8) : new Thickness(0,0,-4,-8);
                if(!picture) {
                    // A short card is no taller than the rail itself: the key then steps left of the rail.
                    var replyKey=reply;
                    layout.SizeChanged+=delegate {
                        bool crowded=layout.ActualHeight<railShell.ActualHeight+replyKey.ActualHeight+2;
                        replyKey.Margin=crowded ? new Thickness(0,0,44,-8) : new Thickness(0,0,-4,-8);
                    };
                }
                reply.RenderTransform=replyLift;
                reply.Opacity=0;
                reply.IsHitTestVisible=false;
                layout.Children.Add(reply);
                content.Children.Add(editor);content.Children.Add(error);
            }
            PresentToast(window);
            // Bound the initial wait even when the site or local file is unavailable.
            if(picture || PreviewUri(msg.Text)!=null) toastDeadlines[window]=DateTime.UtcNow.AddSeconds(15);
        }

        void ShowTransferToast(IncomingTransfer transfer) {
            var window=MakeWindow("Отримання вкладень",320,100);
            window.WindowStyle=WindowStyle.None; window.ResizeMode=ResizeMode.NoResize;
            window.Topmost=true; window.ShowInTaskbar=false; window.ShowActivated=false;
            window.SizeToContent=SizeToContent.Height;window.FontFamily=ReadingFace;
            window.WindowStartupLocation=WindowStartupLocation.Manual;
            window.AllowsTransparency=true;window.Background=Brushes.Transparent;
            var content=new DockPanel {Margin=new Thickness(14,10,14,12)};
            var close=ActionButton("Закрити",delegate {dismissedTransfers.Add(transfer.Id);window.Close();});
            JournalActionFace(close); close.Content=JournalGlyph(close,MaterialIcons.Close); close.Width=32; close.VerticalAlignment=VerticalAlignment.Top; close.ToolTip="Закрити";
            DockPanel.SetDock(close,Dock.Right); content.Children.Add(close);
            var labels=new StackPanel();
            var sender=JournalLabel(transfer.Sender,Ink); sender.FontWeight=FontWeights.SemiBold;
            labels.Children.Add(sender);
            toastProgress=JournalId(JournalLabel(transfer.Description,Muted),"ToastTransferProgress");
            var progress=new StackPanel(); progress.Children.Add(toastProgress);
            toastTransferIndicator=new TransferIndicator(44);
            toastTransferIndicator.Margin=new Thickness(0,0,8,0);
            toastTransferIndicator.Update(transfer.Completed,transfer.Total,transfer.Confirmed,false,transfer.Filename);
            labels.Children.Add(toastTransferIndicator);
            toastTransferBar=new ProgressBar {Minimum=0,Maximum=100,Value=transfer.Percentage,IsIndeterminate=transfer.Indeterminate,
                // Preserve the RangeValue provider for UI automation without showing a
                // second, competing progress visual beside the transfer indicator.
                Height=1,Opacity=0,Margin=new Thickness(0),BorderThickness=new Thickness(0),
                Foreground=JournalCobalt,Background=JournalTrack};
            AutomationProperties.SetName(toastTransferBar,"Отримано");
            progress.Children.Add(toastTransferBar);
            labels.Children.Add(progress);
            content.Children.Add(labels);
            window.Content=ToastFrame(content,window);
            JournalId(window,"IncomingTransferToast");
            progressToastId=transfer.Id;
            window.Closed+=delegate {
                toastProgress=null; toastTransferBar=null; toastTransferIndicator=null; progressToastId=null;
            };
            PresentToast(window);
        }

        void PresentToast(Window window) {
            ToastPoint cursor;GetCursorPos(out cursor);
            IntPtr monitor=MonitorFromPoint(cursor,2);
            // The whole stack follows the newest card to the pointer's monitor.
            toastMonitor=monitor;
            window.SourceInitialized+=delegate {
                var source=(HwndSource)PresentationSource.FromVisual(window);
                source.AddHook(delegate(IntPtr hwnd,int message,IntPtr w,IntPtr l,ref bool handled) {
                    if(message==0x0021 && !composingToasts.Contains(window)) {handled=true;return new IntPtr(3);} // MA_NOACTIVATE
                    return IntPtr.Zero;
                });
                AnchorStack(window);
                var info=new ToastMonitor {Size=Marshal.SizeOf(typeof(ToastMonitor))};
                if(GetToastMonitor(monitor,ref info)) {
                    var toDip=source.CompositionTarget.TransformFromDevice;
                    window.MaxWidth=Math.Max(1,(info.Work.Right-info.Work.Left-12)*toDip.M11);
                    window.MaxHeight=Math.Max(1,(info.Work.Bottom-info.Work.Top-12)*toDip.M22);
                }
            };
            // SizeToContent can finish resizing the HWND after WPF raises SizeChanged.
            window.SizeChanged+=delegate {
                window.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Loaded,new Action(delegate {
                    if(window.IsVisible) AnchorStack(window);
                }));
            };
            window.Closed+=delegate {
                if(inboxToast==window) inboxToast=null;
                stackedToasts.Remove(window);
                composingToasts.Remove(window);
                toastDeadlines.Remove(window); toastTops.Remove(window); toastTargets.Remove(window); toastLefts.Remove(window);
                AnchorStack(null);
            };
            window.PreviewKeyDown+=delegate(object s,KeyEventArgs e) {
                if(e.Key!=Key.Escape) return;
                if(progressToastId!=null) dismissedTransfers.Add(progressToastId);
                window.Close();
            };
            bool dismissing=false, allowClose=false;
            window.Closing+=delegate(object sender,System.ComponentModel.CancelEventArgs e) {
                var content=window.Content as FrameworkElement;
                if(allowClose || replacingToast || stopping || !Motion.Enabled || content==null || !window.IsVisible) return;
                e.Cancel=true;
                if(dismissing) return;
                dismissing=true;
                content.IsEnabled=false;
                var span=TimeSpan.FromMilliseconds(280);
                var transforms=content.RenderTransform as TransformGroup;
                if(transforms==null) {
                    transforms=new TransformGroup();
                    transforms.Children.Add(new ScaleTransform(1,1));
                    transforms.Children.Add(new TranslateTransform());
                    content.RenderTransformOrigin=new Point(1,1);
                    content.RenderTransform=transforms;
                }
                var scale=(ScaleTransform)transforms.Children[0];
                var shift=(TranslateTransform)transforms.Children[1];
                var ease=new CubicEase {EasingMode=EasingMode.EaseOut};
                // Leaves like a bubble: lifts, swells slightly and dissolves.
                var rise=new SineEase {EasingMode=EasingMode.EaseIn};
                scale.BeginAnimation(ScaleTransform.ScaleXProperty,new DoubleAnimation(scale.ScaleX,1.03,span) {EasingFunction=ease});
                scale.BeginAnimation(ScaleTransform.ScaleYProperty,new DoubleAnimation(scale.ScaleY,1.04,span) {EasingFunction=ease});
                shift.BeginAnimation(TranslateTransform.YProperty,new DoubleAnimation(shift.Y,-8,span) {EasingFunction=rise});
                var fade=new DoubleAnimation(content.Opacity,0,span) {EasingFunction=rise};
                fade.Completed+=delegate {if(window.IsVisible) {allowClose=true;window.Close();}};
                content.BeginAnimation(UIElement.OpacityProperty,fade);
            };
            toastDeadlines[window]=DateTime.UtcNow.AddSeconds(8);
            var surface=window.Content as FrameworkElement;
            if(surface!=null && Motion.Enabled) {
                surface.Opacity=0;
                EventHandler reveal=null;
                reveal=delegate {
                    window.ContentRendered-=reveal;
                    if(dismissing) return;
                    surface.Opacity=1;
                    Motion.Appear(surface,.94,0,10,new Point(1,1),Motion.Standard,false,true);
                };
                window.ContentRendered+=reveal;
            }
            // The card on screen moves up one place; past the limit the oldest one leaves.
            if(inboxToast!=null && inboxToast!=window) {stackedToasts.Add(inboxToast); inboxToast=null;}
            while(stackedToasts.Count>ToastStackLimit-1) RetireToast(stackedToasts[0]);
            inboxToast=window;window.Show();
            AnchorStack(window);
        }
    }
}
