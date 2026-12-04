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
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        Window inboxToast;
        TextBlock toastProgress;
        long progressRevision=Int64.MinValue;
        string progressToastId;
        ProgressBar toastTransferBar;
        List<IncomingTransfer> transfers=new List<IncomingTransfer>();
        readonly HashSet<string> dismissedTransfers=new HashSet<string>();
        string shownPending;
        bool inboxPolling, toastComposing, journalDragging;
        DateTime toastExpires;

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
            public string Id, Sender, Text, File, Stamp, ConversationKey;
            public string[] States;
            public JournalItem[] Items;
            public bool Unread, HasFile, CanReply, MissingText;
            public DateTimeOffset Time;

            public JournalEntry(Dictionary<string,object> row) {
                ConversationKey = Detail(row,"conversation_id");
                Id = Detail(row,"id"); Sender = Detail(row,"sender_name");
                Text = Detail(row,"text").Replace("\r\n","\n").Replace('\r','\n').Replace("\n",Environment.NewLine);
                object fileName;
                File = row.TryGetValue("attachment_name",out fileName) ? (fileName as string ?? "") : "";
                States = JournalStrings(row,"status");
                Unread = Yes(row,"unread"); HasFile = Yes(row,"has_file");
                Items = DetailRows(row,"items").Select(item=>new JournalItem {
                    Name=Detail(item,"name"), Key=Detail(item,"key"), Size=ReadSize(item,"size"), Directory=Detail(item,"kind")=="directory"
                }).Where(item=>item.Name.Length>0).ToArray();
                if(Items.Length==0 && File.Length>0 && (HasFile || Yes(row,"outgoing")))
                    Items=new[] {new JournalItem {Name=File,Legacy=HasFile && !Yes(row,"outgoing"),Size=ReadSize(row,"attachment_size")}};
                CanReply = Yes(row,"can_reply"); MissingText = Yes(row,"missingText");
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

        static readonly FontFamily ReadingFace=new FontFamily("Segoe UI Variable Text, Segoe UI");
        static readonly Brush JournalOpal=JournalWash("#FFFFFE","#EEF3FA",SystemColors.WindowBrush);
        static readonly Brush JournalCobalt=JournalWash("#264EA3","#20356F",SystemColors.HighlightBrush);
        static readonly Brush JournalEdge=JournalWash("#88C8CA","#B9A9D7",SystemColors.WindowTextBrush);
        static readonly Brush JournalFileTint=Tone("#E4EFF7",SystemColors.WindowBrush);
        static readonly Brush JournalTransferTint=Tone("#E3F1ED",SystemColors.WindowBrush);
        static readonly Brush JournalTrack=Tone("#BBCFCC",SystemColors.ControlBrush);

        static Brush JournalWash(string start,string end,Brush accessible) {
            if(SystemParameters.HighContrast) return accessible;
            var wash=new LinearGradientBrush((Color)ColorConverter.ConvertFromString(start),
                (Color)ColorConverter.ConvertFromString(end),35);
            wash.Freeze();
            return wash;
        }

        TextBox JournalBody(string text) {
            return new TextBox {Text=text,FontFamily=ReadingFace,FontSize=15,IsReadOnly=true,AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,
                Background=Brushes.Transparent,Foreground=Ink,BorderThickness=new Thickness(0),Padding=new Thickness(0),
                IsReadOnlyCaretVisible=false,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
        }



        Border ToastFrame(Panel content) {
            return new Border {Child=content,Background=JournalOpal,
                CornerRadius=new CornerRadius(18),BorderBrush=JournalEdge,BorderThickness=new Thickness(1)};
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

        Button JournalCopy(TextBox body,double glyphSize=16) {
            var button = JournalClipboardButton("Копіювати",delegate {
                Clipboard.SetText(body.SelectionLength == 0 ? body.Text : body.SelectedText);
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
            protected override void OnRender(DrawingContext drawing) {
                drawing.DrawRoundedRectangle(JournalFileTint,null,new Rect(RenderSize),9,9);
            }
        }

        FrameworkElement JournalFile(string id,JournalItem item) {
            var caption=JournalItemName(item);
            if(!item.Actionable) {
                caption.ToolTip=item.Name;
                caption.SetValue(TextBlock.ForegroundProperty,Ink);
                caption.SetValue(Panel.BackgroundProperty,JournalFileTint);
                return caption;
            }
            var row = new JournalFileRow {Margin=new Thickness(0,3,0,1)};
            Func<string> path=delegate { return JournalFilePath(id,item); };
            var copy = JournalClipboardButton(item.Directory ? "Копіювати папку" : "Копіювати файл",delegate {
                Clipboard.SetFileDropList(new StringCollection {path()});
            });
            var reveal=ActionButton("Показати в папці",delegate {
                Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                    "explorer.exe"),"/select,\""+path()+"\"") {UseShellExecute=false});
            });
            JournalActionFace(reveal);
            reveal.Width=reveal.Height=32;
            reveal.ToolTip="Показати в папці";
            reveal.Content=JournalGlyph(reveal,MaterialIcons.FolderOpen);
            JournalId(reveal,"RevealAttachment");
            DockPanel.SetDock(copy,Dock.Right); row.Children.Add(copy);
            DockPanel.SetDock(reveal,Dock.Right); row.Children.Add(reveal);
            bool dragged = false;
            var open = ActionButton(item.Name,delegate {
                if (!dragged) Process.Start(new ProcessStartInfo(path()) {UseShellExecute=true,Verb="open"});
                dragged = false;
            });
            JournalActionFace(open);
            open.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            open.Padding=new Thickness(8,0,2,0);
            open.Content=caption;
            JournalId(open,"OpenAttachment");
            if(item.Size.HasValue) AutomationProperties.SetHelpText(open,FormatByteSize(item.Size.Value,"0.##"));
            Action availability = delegate {
                try {
                    path();
                    open.IsEnabled=copy.IsEnabled=reveal.IsEnabled=true;
                    row.ToolTip=open.ToolTip=item.Name+" · Відкрити або перетягнути";
                } catch(Exception ex) {
                    open.IsEnabled=copy.IsEnabled=reveal.IsEnabled=false;
                    row.ToolTip=item.Name+" · "+ex.Message;
                }
            };
            row.MouseEnter+=delegate {if(!journalDragging) availability();};
            open.PreviewKeyDown+=delegate {dragged=false;};
            if(item.Legacy) availability();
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
            return row;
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

        FrameworkElement JournalFiles(JournalEntry msg,bool toast) {
            if(msg.Items.Length==1) return JournalFile(msg.Id,msg.Items[0]);
            var list=new JournalItemsList {ItemsSource=msg.Items,MaxHeight=toast ? Math.Min(240,SystemParameters.WorkArea.Height/3) : 210,
                Background=Brushes.Transparent,Foreground=Ink,BorderThickness=new Thickness(0),MakeRow=item=>JournalFile(msg.Id,item)};
            VirtualizingPanel.SetScrollUnit(list,ScrollUnit.Pixel);
            ScrollViewer.SetHorizontalScrollBarVisibility(list,ScrollBarVisibility.Disabled);
            AutomationProperties.SetName(list,"Вкладення");
            return list;
        }

        string JournalRevision() {
            // Worker publishes via atomic replacement. A roster heartbeat alone does not invalidate history.
            return String.Join("/",new[] {"inbox","seen","read","unread","failed","outbox","deliveries","recovered","trusted"}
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
            public string Id, Sender, Peer, Description;
            public double Percentage;
            public bool Indeterminate;

            public IncomingTransfer(Dictionary<string,object> row) {
                Id=Detail(row,"id"); Peer=Detail(row,"sender_id"); Sender=Detail(row,"sender_name");
                if(String.IsNullOrWhiteSpace(Sender)) Sender=Peer;
                long completed,total;
                double speed;
                long.TryParse(Detail(row,"file_bytes"),out completed);
                long.TryParse(Detail(row,"file_total"),out total);
                object rate;
                double.TryParse(row.TryGetValue("bytes_per_second",out rate) ? Convert.ToString(rate,CultureInfo.InvariantCulture) : "",
                    NumberStyles.Float,CultureInfo.InvariantCulture,out speed);
                string phase;
                Indeterminate=total<=0;
                Percentage=total>0 ? Math.Min(100,Math.Max(0,completed*100.0/total)) : 0;
                switch(Detail(row,"phase")) {
                    case "waiting": phase="Очікування"; break;
                    case "verifying": phase="Перевірка"; break;
                    case "saving": phase="Збереження"; break;
                    case "receipt": phase="Підтвердження"; break;
                    default: phase="Отримання"; break;
                }
                Description=phase+" · "+FormatTransferProgress(completed,total,speed);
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
                if(inboxToast!=null && toastProgress==null) {
                    if(toastComposing || inboxToast.IsKeyboardFocusWithin || inboxToast.IsMouseOver || inboxToast.IsMouseCaptureWithin || journalDragging)
                        toastExpires=DateTime.UtcNow.AddSeconds(8);
                    if(DateTime.UtcNow<toastExpires) return;
                    inboxToast.Close();
                }
                string revision=Directory.GetLastWriteTimeUtc(Path.Combine(Root,"inbox")).Ticks.ToString(CultureInfo.InvariantCulture);
                if(revision!=emptyInboxRevision) {
                    object raw;
                    var next=Call("InboxNext");
                    var row=next.TryGetValue("message",out raw) ? raw as Dictionary<string,object> : null;
                    if(row!=null) {
                        var msg=new JournalEntry(row);
                        if(String.IsNullOrEmpty(msg.Id)) return;
                        if(inboxToast!=null) inboxToast.Close();
                        if(transfers.RemoveAll(t=>t.Id==msg.Id)>0) PaintIncomingTransfers();
                        ShowInboxToast(msg);
                        shownPending=msg.Id;
                        Call("InboxShown",msg.Id);
                        shownPending=null;
                        return;
                    }
                    emptyInboxRevision=revision;
                }
                if(inboxToast==null) {
                    var active=transfers.FirstOrDefault(t=>!dismissedTransfers.Contains(t.Id));
                    if(active!=null) ShowTransferToast(active);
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

        static void AnchorToast(Window toast,IntPtr monitor) {
            IntPtr hwnd=new WindowInteropHelper(toast).Handle;
            var info=new ToastMonitor{Size=Marshal.SizeOf(typeof(ToastMonitor))};
            ToastRect rect;
            if(hwnd==IntPtr.Zero || !GetToastMonitor(monitor,ref info) || !GetWindowRect(hwnd,out rect)) return;
            int x=Math.Max(info.Work.Left,info.Work.Right-12-(rect.Right-rect.Left));
            int y=Math.Max(info.Work.Top,info.Work.Bottom-12-(rect.Bottom-rect.Top));
            PositionToast(hwnd,IntPtr.Zero,x,y,0,0,0x0015); // NOSIZE | NOZORDER | NOACTIVATE
        }

        void ShowInboxToast(JournalEntry msg) {
            var window=MakeWindow(msg.Sender,320,100);
            window.WindowStyle=WindowStyle.None; window.ResizeMode=ResizeMode.NoResize;
            window.Topmost=true; window.ShowInTaskbar=false; window.ShowActivated=false;
            window.SizeToContent=SizeToContent.Height;window.FontFamily=ReadingFace;
            window.AllowsTransparency=true;window.Background=Brushes.Transparent;
            window.WindowStartupLocation=WindowStartupLocation.Manual;
            JournalId(window,"IncomingToast");
            var content=new StackPanel{Margin=new Thickness(14,10,14,12)};
            window.Content=ToastFrame(content);
            var body=JournalId(JournalBody(msg.Text),"ToastText");
            body.MaxHeight=Math.Min(150,SystemParameters.WorkArea.Height/3);
            body.VerticalScrollBarVisibility=ScrollBarVisibility.Auto;
            body.Margin=new Thickness(0,4,0,7);
            AutomationProperties.SetName(body,"Текст повідомлення");
            var header=new DockPanel();
            var close=ActionButton("×",window.Close);
            JournalActionFace(close);close.Width=close.Height=32;
            var cross=JournalGlyph(close,MaterialIcons.Close);
            cross.Width=cross.Height=14;close.Content=cross;
            AutomationProperties.SetName(close,"Закрити");close.ToolTip="Закрити";
            DockPanel.SetDock(close,Dock.Right);header.Children.Add(close);
            if(msg.Text.Length>0) {
                var copy=JournalId(JournalCopy(body,13),"ToastCopy");
                copy.Width=copy.Height=32;
                DockPanel.SetDock(copy,Dock.Right);header.Children.Add(copy);
            }
            Action openConversation=delegate {
                OpenConversation(msg.ConversationKey);
                window.Close();
            };
            var sender=JournalId(ActionButton(msg.Sender,openConversation),"ToastSender");
            JournalActionFace(sender);sender.Foreground=Ink;
            sender.Content=new TextBlock{Text=msg.Sender,TextTrimming=TextTrimming.CharacterEllipsis,FontWeight=FontWeights.SemiBold};
            sender.ToolTip="Відкрити розмову";
            sender.HorizontalContentAlignment=HorizontalAlignment.Left;
            sender.BorderThickness=new Thickness(0);sender.Padding=new Thickness(0);
            header.Children.Add(sender); content.Children.Add(header);
            if(msg.Text.Length>0) {
                content.Children.Add(body);
                var more=ActionButton("Відкрити розмову",openConversation);
                JournalActionFace(more);
                more.Visibility=Visibility.Collapsed; more.HorizontalAlignment=HorizontalAlignment.Left;
                content.Children.Add(more);
                body.AddHandler(ScrollViewer.ScrollChangedEvent,new ScrollChangedEventHandler(delegate(object s,ScrollChangedEventArgs e) {
                    more.Visibility=e.ExtentHeight>e.ViewportHeight+1 ? Visibility.Visible : Visibility.Collapsed;
                }));
            }
            if(msg.Items.Length>0) content.Children.Add(JournalFiles(msg,true));
            if(msg.CanReply) {
                Button reply=null;
                var editor=new DockPanel{Visibility=Visibility.Collapsed,Margin=new Thickness(0,12,0,2),MinHeight=40};
                var field=JournalId(new TextBox{MinHeight=30,VerticalContentAlignment=VerticalAlignment.Center,
                    BorderThickness=new Thickness(0),Background=Brushes.Transparent,Foreground=Ink,Padding=new Thickness(0)},"ReplyText");
                AutomationProperties.SetName(field,"Текст відповіді");
                var error=JournalFeedback();
                bool sending=false;
                Action submit=delegate {
                    if(sending || String.IsNullOrWhiteSpace(field.Text)) return;
                    sending=true;
                    try {Call("Reply",msg.Id,field.Text);window.Close();}
                    catch(Exception ex) {error.Text=ex.Message;field.Focus();}
                    finally {sending=false;}
                };
                var send=JournalId(ActionButton("Надіслати",submit),"SendReply");
                JournalActionFace(send);send.Width=36;send.Margin=new Thickness(4,0,0,0);
                if(!SystemParameters.HighContrast) {send.Background=JournalCobalt; send.Foreground=OnAccent;}
                send.Content=JournalGlyph(send,MaterialIcons.Send);
                send.ToolTip="Надіслати";
                send.IsEnabled=false; DockPanel.SetDock(send,Dock.Right);
                var input=new Grid();
                var hint=JournalLabel("Повідомлення…",Muted);
                hint.IsHitTestVisible=false;hint.VerticalAlignment=VerticalAlignment.Center;
                input.Children.Add(hint);input.Children.Add(field);
                editor.Children.Add(send);
                var fieldFrame=new Border {Child=input,Background=JournalOpal,BorderBrush=Outline,
                    BorderThickness=new Thickness(2),CornerRadius=new CornerRadius(9),Padding=new Thickness(9,1,7,1)};
                field.IsKeyboardFocusedChanged+=delegate {
                    fieldFrame.BorderBrush=field.IsKeyboardFocused ? SystemColors.HighlightBrush : Outline;
                };
                editor.Children.Add(fieldFrame);
                field.TextChanged+=delegate {
                    send.IsEnabled=!String.IsNullOrWhiteSpace(field.Text);error.Text="";
                    hint.Visibility=field.Text.Length==0 ? Visibility.Visible : Visibility.Collapsed;
                };
                field.KeyDown+=delegate(object s,KeyEventArgs e) {
                    if(e.Key==Key.Enter) {e.Handled=true;submit();}
                };
                reply=JournalId(ActionButton("Відповісти",delegate {
                    toastComposing=true;reply.Visibility=Visibility.Collapsed;editor.Visibility=Visibility.Visible;
                    window.Activate();field.Focus();Keyboard.Focus(field);
                }),"ToastReply");
                JournalActionFace(reply);reply.Padding=new Thickness(12,4,12,4);
                if(!SystemParameters.HighContrast) reply.Background=JournalFileTint;
                reply.HorizontalAlignment=HorizontalAlignment.Right;content.Children.Add(reply);
                content.Children.Add(editor);content.Children.Add(error);
            }
            PresentToast(window);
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
            toastTransferBar=new ProgressBar {Minimum=0,Maximum=100,Value=transfer.Percentage,IsIndeterminate=transfer.Indeterminate,
                Height=6,Margin=new Thickness(0,6,0,2),BorderThickness=new Thickness(0),
                Foreground=JournalCobalt,Background=JournalTrack};
            AutomationProperties.SetName(toastTransferBar,"Отримано");
            progress.Children.Add(toastTransferBar);
            labels.Children.Add(new Border {Child=progress,Background=JournalTransferTint,CornerRadius=new CornerRadius(9),
                Padding=new Thickness(10,7,10,7),Margin=new Thickness(0,6,0,0)});
            content.Children.Add(labels);
            window.Content=ToastFrame(content);
            JournalId(window,"IncomingTransferToast");
            progressToastId=transfer.Id;
            window.Closed+=delegate {
                toastProgress=null; toastTransferBar=null; progressToastId=null;
            };
            PresentToast(window);
        }

        void PresentToast(Window window) {
            ToastPoint cursor;GetCursorPos(out cursor);
            IntPtr monitor=MonitorFromPoint(cursor,2);
            window.SourceInitialized+=delegate {
                var source=(HwndSource)PresentationSource.FromVisual(window);
                source.AddHook(delegate(IntPtr hwnd,int message,IntPtr w,IntPtr l,ref bool handled) {
                    if(message==0x0021 && !toastComposing) {handled=true;return new IntPtr(3);} // MA_NOACTIVATE
                    return IntPtr.Zero;
                });
                AnchorToast(window,monitor);
            };
            window.SizeChanged+=delegate {AnchorToast(window,monitor);};
            window.Closed+=delegate {inboxToast=null;toastComposing=false;};
            window.PreviewKeyDown+=delegate(object s,KeyEventArgs e) {
                if(e.Key!=Key.Escape) return;
                if(progressToastId!=null) dismissedTransfers.Add(progressToastId);
                window.Close();
            };
            toastComposing=false;toastExpires=DateTime.UtcNow.AddSeconds(8);
            Motion.Appear(window.Content as FrameworkElement,1,0,0,new Point(1,1),Motion.Quick,false,true);
            window.Show();inboxToast=window;
            AnchorToast(window,monitor);
        }
    }
}
