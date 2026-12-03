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
        const int JournalPageSize = 24;
        Window journalWindow, inboxToast;
        ListBox journalPeers;
        ScrollViewer journalScroll;
        StackPanel journalFeed;
        Button journalOlder, journalNewer, journalUnread;
        TextBlock journalError, journalProgress, toastProgress;
        long progressRevision=Int64.MinValue;
        string progressToastId;
        List<IncomingTransfer> transfers=new List<IncomingTransfer>();
        readonly HashSet<string> dismissedTransfers=new HashSet<string>();
        string journalPeer = "", journalSelected, journalRevision, shownPending;
        int journalStart;
        bool journalChanging, inboxPolling, toastComposing, journalDragging;
        DateTime toastExpires;
        List<JournalEntry> journalEntries = new List<JournalEntry>();
        List<JournalEntry> conversation = new List<JournalEntry>();

        static string[] JournalStrings(Dictionary<string,object> map, string key) {
            object value;
            if (!map.TryGetValue(key,out value) || value == null) return new string[0];
            if (value is string) return new[] {(string)value};
            var items = value as IEnumerable;
            return items == null ? new string[0] : items.Cast<object>().Select(Convert.ToString).ToArray();
        }

        sealed class JournalItem {
            public string Name, Key;
            public bool Directory, Legacy;
            public bool Actionable { get { return Legacy || !String.IsNullOrEmpty(Key); } }
            public bool Matches(JournalItem other) {
                return Name==other.Name && Key==other.Key && Directory==other.Directory && Legacy==other.Legacy;
            }
        }

        sealed class JournalEntry {
            public string Id, Sender, Text, File, Stamp;
            public string[] Peers, Names, States;
            public JournalItem[] Items;
            public bool Unread, HasFile, CanReply, MissingText;
            public DateTimeOffset Time;

            public JournalEntry(Dictionary<string,object> row) {
                Id = Detail(row,"id"); Sender = Detail(row,"sender_name");
                Text = Detail(row,"text").Replace("\r\n","\n").Replace('\r','\n').Replace("\n",Environment.NewLine);
                object fileName;
                File = row.TryGetValue("attachment_name",out fileName) ? (fileName as string ?? "") : "";
                Peers = JournalStrings(row,"peers"); Names = JournalStrings(row,"targetNames");
                States = JournalStrings(row,"status");
                Unread = Yes(row,"unread"); HasFile = Yes(row,"has_file");
                Items = DetailRows(row,"items").Select(item=>new JournalItem {
                    Name=Detail(item,"name"), Key=Detail(item,"key"), Directory=Detail(item,"kind")=="directory"
                }).Where(item=>item.Name.Length>0).ToArray();
                if(Items.Length==0 && HasFile && File.Length>0)
                    Items=new[] {new JournalItem {Name=File,Legacy=true}};
                CanReply = Yes(row,"can_reply"); MissingText = Yes(row,"missingText");
                Stamp = Detail(row,"received");
                if (DateTimeOffset.TryParse(Stamp,CultureInfo.InvariantCulture,DateTimeStyles.AssumeLocal,out Time))
                    Stamp = Time.LocalDateTime.ToString("dd.MM.yyyy HH:mm");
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

        TextBox JournalBody(string text) {
            return new TextBox {Text=text,IsReadOnly=true,AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,
                Background=Brushes.Transparent,Foreground=Ink,BorderThickness=new Thickness(0),Padding=new Thickness(0),
                IsReadOnlyCaretVisible=false,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
        }

        readonly Brush journalSoft=Tone("#CDE8E1",SystemColors.HighlightBrush);
        readonly Brush journalLine=Tone("#879491",SystemColors.WindowTextBrush);
        readonly FontFamily journalFont=new FontFamily("Roboto, Segoe UI");

        // Local templates keep native Button input, focus and automation semantics.
        static ControlTemplate JournalButtonFace() {
            var frame=new FrameworkElementFactory(typeof(Border));
            frame.SetValue(Border.BackgroundProperty,new TemplateBindingExtension(Control.BackgroundProperty));
            frame.SetValue(Border.BorderBrushProperty,new TemplateBindingExtension(Control.BorderBrushProperty));
            frame.SetValue(Border.BorderThicknessProperty,new TemplateBindingExtension(Control.BorderThicknessProperty));
            frame.SetValue(Border.PaddingProperty,new TemplateBindingExtension(Control.PaddingProperty));
            var content=new FrameworkElementFactory(typeof(ContentPresenter));
            content.SetValue(FrameworkElement.HorizontalAlignmentProperty,new TemplateBindingExtension(Control.HorizontalContentAlignmentProperty));
            content.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Center);
            frame.AppendChild(content);
            return new ControlTemplate(typeof(Button)){VisualTree=frame};
        }

        void JournalActionFace(Button button,bool outline=false) {
            button.Template=JournalButtonFace();
            button.BorderThickness=new Thickness(outline ? 1 : 0);
            button.BorderBrush=journalLine;
            button.Margin=new Thickness(outline ? 3 : 0);
            button.MinHeight=outline ? 32 : 22;
            button.Padding=outline ? new Thickness(10,3,10,3) : new Thickness(2,0,2,0);
            var style=new Style(typeof(Button));
            style.Setters.Add(new Setter(Control.BackgroundProperty,outline ? Surface : Brushes.Transparent));
            style.Setters.Add(new Setter(Control.ForegroundProperty,outline ? Ink : Accent));
            var hover=new Trigger{Property=UIElement.IsMouseOverProperty,Value=true};
            hover.Setters.Add(new Setter(Control.BackgroundProperty,journalSoft));
            if(SystemParameters.HighContrast) hover.Setters.Add(new Setter(Control.ForegroundProperty,SystemColors.HighlightTextBrush));
            style.Triggers.Add(hover);
            var disabled=new Trigger{Property=UIElement.IsEnabledProperty,Value=false};
            disabled.Setters.Add(new Setter(Control.ForegroundProperty,SystemColors.GrayTextBrush));
            style.Triggers.Add(disabled);
            button.ClearValue(Control.BackgroundProperty);button.ClearValue(Control.ForegroundProperty);
            button.Style=style;
        }

        static System.Windows.Shapes.Path JournalGlyph(Button button,string geometry,bool filled=false) {
            var path=new System.Windows.Shapes.Path {Data=Geometry.Parse(geometry),Width=16,Height=16,
                Stretch=Stretch.Uniform,StrokeThickness=1.1,IsHitTestVisible=false};
            path.SetBinding(filled ? System.Windows.Shapes.Shape.FillProperty : System.Windows.Shapes.Shape.StrokeProperty,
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
            normal=JournalGlyph(button,"M 4,13 L 2,13 2,2 12,2 12,4 M 6,6 L 16,6 16,17 6,17 Z");
            done=JournalGlyph(button,"M 2,9 L 7,14 17,3");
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

        // Keep the extension visible even when the filename stem is ellipsized.
        FrameworkElement JournalItemName(JournalItem item) {
            var name=new DockPanel {LastChildFill=true};
            string extension=item.Directory ? "" : Path.GetExtension(item.Name);
            if(extension.Length>0) {
                var suffix=new TextBlock {Text=extension};
                DockPanel.SetDock(suffix,Dock.Right); name.Children.Add(suffix);
            }
            name.Children.Add(new TextBlock {Text=(item.Directory ? "Папка · " : "")+
                item.Name.Substring(0,item.Name.Length-extension.Length), TextTrimming=TextTrimming.CharacterEllipsis});
            name.HorizontalAlignment=HorizontalAlignment.Left;
            return name;
        }

        FrameworkElement JournalFile(string id,JournalItem item) {
            var caption=JournalItemName(item);
            if(!item.Actionable) {caption.ToolTip=item.Name; return caption;}
            var row = new DockPanel { Margin=new Thickness(0,4,0,0), Background=journalSoft };
            Func<string> path=delegate { return JournalFilePath(id,item); };
            var copy = JournalClipboardButton(item.Directory ? "Копіювати папку" : "Копіювати файл",delegate {
                Clipboard.SetFileDropList(new StringCollection {path()});
            });
            var reveal=ActionButton("Показати в папці",delegate {
                Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                    "explorer.exe"),"/select,\""+path()+"\"") {UseShellExecute=false});
            });
            JournalActionFace(reveal); reveal.Width=32; reveal.ToolTip="Показати в папці";
            reveal.Content=JournalGlyph(reveal,"M 1,5 L 7,5 9,7 17,7 17,16 1,16 Z");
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
            if(SystemParameters.HighContrast) open.Foreground=copy.Foreground=reveal.Foreground=SystemColors.HighlightTextBrush;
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
                    var data = new DataObject(DataFormats.FileDrop,new string[] {path()});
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
            var list=new JournalItemsList {ItemsSource=msg.Items,MaxHeight=toast ? 112 : 210,
                Background=Surface,Foreground=Ink,BorderThickness=new Thickness(0),MakeRow=item=>JournalFile(msg.Id,item)};
            ScrollViewer.SetHorizontalScrollBarVisibility(list,ScrollBarVisibility.Disabled);
            AutomationProperties.SetName(list,"Вкладення");
            return list;
        }

        sealed class JournalCard {
            public JournalEntry Message;
            public Border Row;
            public TextBox Body;
            public TextBlock Sender, Stamp, States;
        }

        JournalCard MakeJournalCard(JournalEntry m) {
            var card = new JournalCard {Message=m};
            var stack = new StackPanel();
            card.Row = JournalId(new Border {Tag=card,Child=stack,Background=Surface,BorderThickness=new Thickness(3,0,0,0),
                Padding=new Thickness(17,10,12,21),Margin=new Thickness(0,0,0,2)},m.Id);
            var header = new DockPanel();
            card.Body = JournalId(JournalBody(""),"MessageBody");
            if (m.Text.Length > 0) {
                var copy = JournalId(JournalCopy(card.Body),"CopyMessage");
                DockPanel.SetDock(copy,Dock.Right); header.Children.Add(copy);
            }
            var meta = new StackPanel();
            card.Sender = JournalLabel("",Ink); card.Sender.FontWeight=FontWeights.SemiBold;
            card.Stamp = JournalLabel("",Muted); card.Stamp.FontSize=13;
            card.Stamp.Margin=new Thickness(0,6,0,0);
            meta.Children.Add(card.Sender); meta.Children.Add(card.Stamp);
            header.Children.Add(meta); stack.Children.Add(header);
            card.Body.Margin = new Thickness(0,13,0,5);
            card.Body.PreviewMouseWheel += delegate(object s,MouseWheelEventArgs e) {
                if (journalScroll == null) return;
                var lines = SystemParameters.WheelScrollLines;
                double step = lines < 0 ? journalScroll.ViewportHeight : lines*18;
                journalScroll.ScrollToVerticalOffset(journalScroll.VerticalOffset - e.Delta*step/120);
                e.Handled=true;
            };
            stack.Children.Add(card.Body);
            if (m.Items.Length>0) stack.Children.Add(JournalFiles(m,false));
            card.States = JournalId(JournalLabel("",Muted),"TargetStatus");
            card.States.FontSize=13;card.States.Margin=new Thickness(0,10,0,0); stack.Children.Add(card.States);
            card.Row.PreviewMouseLeftButtonDown += delegate { SelectJournalCard(card); };
            card.Row.PreviewKeyDown += delegate(object s,KeyEventArgs e) { if(e.Key==Key.Enter) SelectJournalCard(card); };
            return card;
        }

        void PaintJournalCard(JournalCard card, JournalEntry m) {
            card.Message=m; card.Row.BorderBrush=m.Id==journalSelected ? Accent : Surface;
            card.Sender.Text=(m.Unread ? "● " : "")+m.Sender;
            card.Stamp.Text=m.Stamp+(m.File.Length>0 && m.Items.Length==0 ? "   ·   "+m.File : "");
            string body=m.MissingText ? "Текст не збережено" : m.Text;
            if (card.Body.Text!=body) card.Body.Text=body;
            card.Body.Visibility=body.Length>0 ? Visibility.Visible : Visibility.Collapsed;
            card.States.Text=String.Join(Environment.NewLine,m.States);
            card.States.Visibility=m.States.Length>0 ? Visibility.Visible : Visibility.Collapsed;
        }

        void SelectJournalCard(JournalCard card) {
            if (journalChanging || !card.Row.IsVisible || journalScroll==null) return;
            double y=card.Row.TranslatePoint(new Point(),journalScroll).Y;
            if (y >= journalScroll.ViewportHeight || y+card.Row.ActualHeight<=0) return;
            var msg=card.Message;
            if (msg.Unread) {
                try { Call("MarkRead",msg.Id); msg.Unread=false; journalError.Text=""; }
                catch(Exception ex) { journalError.Text=ex.Message; return; }
            }
            journalSelected=msg.Id;
            foreach(Border row in journalFeed.Children.OfType<Border>()) {
                var visible=(JournalCard)row.Tag;
                PaintJournalCard(visible,visible.Message);
            }
            JournalNavigation();
        }

        string JournalRevision() {
            // Worker publishes via atomic replacement. A roster heartbeat alone does not invalidate history.
            return String.Join("/",new[] {"inbox","seen","read","unread","failed","outbox","deliveries","recovered","trusted"}
                .Select(dir=>Directory.GetLastWriteTimeUtc(Path.Combine(Root,dir)).Ticks.ToString(CultureInfo.InvariantCulture)));
        }

        void JournalNavigation() {
            journalOlder.IsEnabled=journalStart>0;
            journalNewer.IsEnabled=journalStart+JournalPageSize<conversation.Count;
            int count=conversation.Count(m=>m.Unread);
            journalUnread.IsEnabled=count>0;
            journalUnread.Content=count>0 ? "Непрочитані ("+count+")" : "Непрочитані";
        }

        sealed class JournalPeer {
            public string Id, Label;
            public override string ToString() { return Label; }
        }

        void JournalPeerList() {
            var names=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
            foreach(var msg in journalEntries) {
                for(int i=0;i<msg.Peers.Length;i++) {
                    string id=msg.Peers[i], name=i<msg.Names.Length ? msg.Names[i] : id;
                    if (id.Length>0 && (!names.ContainsKey(id) || (name.Length>0 && name!=id))) names[id]=name.Length>0 ? name : id;
                }
            }
            var peers=new List<JournalPeer>{new JournalPeer{Id="",Label="Усі повідомлення"}};
            var duplicates=new HashSet<string>(names.Values.GroupBy(n=>n).Where(g=>g.Count()>1).Select(g=>g.Key));
            peers.AddRange(names.OrderBy(p=>p.Value).ThenBy(p=>p.Key).Select(p=>new JournalPeer {
                Id=p.Key,Label=duplicates.Contains(p.Value) ? p.Value+" ("+p.Key+")" : p.Value }));
            var previous=journalPeers.Items.Cast<JournalPeer>().ToArray();
            if(previous.Length!=peers.Count || !previous.Zip(peers,(a,b)=>a.Id==b.Id && a.Label==b.Label).All(equal=>equal))
                journalPeers.ItemsSource=peers;
            var selected=journalPeers.Items.Cast<JournalPeer>().FirstOrDefault(p=>p.Id==journalPeer);
            journalPeers.SelectedItem=selected ?? journalPeers.Items[0];
            journalPeer=((JournalPeer)journalPeers.SelectedItem).Id;
        }

        void RefreshJournal(bool navigate,string id=null) {
            string revision=JournalRevision();
            if (!navigate && revision==journalRevision) return;
            journalEntries=DetailRows(Call("Journal"),"messages").Select(r=>new JournalEntry(r))
                .OrderBy(m=>m.Time).ThenBy(m=>m.Id,StringComparer.Ordinal).ToList();
            journalChanging=true;
            try { JournalPeerList(); } finally {journalChanging=false;}
            journalError.Text="";
            RenderConversation(navigate,id);
            journalRevision=revision;
        }

        void RenderConversation(bool navigate,string id=null) {
            PaintIncomingTransfers();
            bool atTail=journalStart+JournalPageSize>=conversation.Count &&
                journalScroll.ScrollableHeight-journalScroll.VerticalOffset<=2;
            string first=conversation.Skip(journalStart).Select(m=>m.Id).FirstOrDefault();
            conversation=journalEntries.Where(m=>journalPeer.Length==0 || m.Peers.Contains(journalPeer,StringComparer.OrdinalIgnoreCase)).ToList();
            if(navigate) { JournalTarget(id); return; }
            int start=atTail ? Math.Max(0,conversation.Count-JournalPageSize) : conversation.FindIndex(m=>m.Id==first);
            JournalPage(Math.Max(0,start),null,atTail,!atTail);
        }

        void JournalTarget(string id) {
            int index=conversation.FindIndex(m=>id!=null ? m.Id==id : m.Unread);
            if(index>=0) { JournalPage(index/JournalPageSize*JournalPageSize,conversation[index].Id,false,false); return; }
            JournalPage(Math.Max(0,conversation.Count-JournalPageSize),null,true,false);
        }

        void JournalPage(int start,string target,bool bottom,bool keepAnchor) {
            var old=journalFeed.Children.OfType<Border>().Select(b=>(JournalCard)b.Tag).ToDictionary(c=>c.Message.Id);
            var anchor=keepAnchor ? journalFeed.Children.OfType<Border>().FirstOrDefault(b=>
                b.TranslatePoint(new Point(),journalScroll).Y+b.ActualHeight>0) : null;
            double offset=anchor==null ? 0 : anchor.TranslatePoint(new Point(),journalScroll).Y;
            journalStart=Math.Max(0,Math.Min(start,Math.Max(0,conversation.Count-1)));
            var page=conversation.Skip(journalStart).Take(JournalPageSize).ToArray();
            var keep=new HashSet<string>(page.Select(m=>m.Id));
            foreach(UIElement element in journalFeed.Children.Cast<UIElement>().ToArray()) {
                var row=element as Border;
                if (row==null || !keep.Contains(((JournalCard)row.Tag).Message.Id)) journalFeed.Children.Remove(element);
            }
            JournalCard selected=null;
            for(int i=0;i<page.Length;i++) {
                var msg=page[i]; JournalCard card;
                if(!old.TryGetValue(msg.Id,out card)) card=MakeJournalCard(msg);
                else if(card.Message.Items.Length!=msg.Items.Length ||
                    !card.Message.Items.Zip(msg.Items,(a,b)=>a.Matches(b)).All(equal=>equal) ||
                    (card.Message.Text.Length==0)!=(msg.Text.Length==0)) {
                    journalFeed.Children.Remove(card.Row); card=MakeJournalCard(msg);
                }
                PaintJournalCard(card,msg);
                if(journalFeed.Children.IndexOf(card.Row)!=i) {
                    journalFeed.Children.Remove(card.Row); journalFeed.Children.Insert(i,card.Row);
                }
                if(msg.Id==target) selected=card;
            }
            if(page.Length==0) journalFeed.Children.Add(JournalLabel("Повідомлень ще немає.",Muted));
            journalScroll.UpdateLayout();
            if(selected!=null) journalScroll.ScrollToVerticalOffset(selected.Row.TranslatePoint(new Point(),journalFeed).Y);
            else if(bottom) journalScroll.ScrollToBottom();
            else if(anchor!=null && journalFeed.Children.Contains(anchor))
                journalScroll.ScrollToVerticalOffset(anchor.TranslatePoint(new Point(),journalFeed).Y-offset);
            else journalScroll.ScrollToTop();
            journalScroll.UpdateLayout();
            if(selected!=null) SelectJournalCard(selected);
            JournalNavigation();
        }

        void ShowJournal() { ShowJournal(null); }

        public void ShowJournal(string id=null) {
            if(journalWindow==null) {
                var window=MakeWindow("Журнал повідомлень",896,579);
                window.FontFamily=journalFont;
                journalWindow=window;
                window.MinWidth=Math.Min(window.Width,520);
                window.MinHeight=Math.Min(window.Height,320);
                var grid=new Grid{Margin=new Thickness(17,8,17,15)};
                grid.RowDefinitions.Add(new RowDefinition{Height=GridLength.Auto});
                grid.RowDefinitions.Add(new RowDefinition{Height=new GridLength(1,GridUnitType.Star)});
                grid.RowDefinitions.Add(new RowDefinition{Height=GridLength.Auto});
                grid.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(1,GridUnitType.Star)});
                grid.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(3,GridUnitType.Star)});
                var heading=JournalLabel("Співрозмовники",Ink);
                heading.FontWeight=FontWeights.SemiBold; heading.VerticalAlignment=VerticalAlignment.Center;
                grid.Children.Add(heading);
                var nav=new WrapPanel{Margin=new Thickness(4,0,0,4)};
                Grid.SetColumn(nav,1); grid.Children.Add(nav);
                journalOlder=JournalId(ActionButton("Раніше",delegate {JournalPage(journalStart-JournalPageSize,null,false,false);}),"HistoryOlder");
                journalNewer=JournalId(ActionButton("Пізніше",delegate {JournalPage(journalStart+JournalPageSize,null,false,false);}),"HistoryNewer");
                journalUnread=JournalId(ActionButton("Непрочитані",delegate {RefreshJournal(true);}),"HistoryUnread");
                foreach(var action in new[]{journalOlder,journalNewer,journalUnread}) JournalActionFace(action,true);
                nav.Children.Add(journalOlder); nav.Children.Add(journalNewer); nav.Children.Add(journalUnread);
                journalPeers=JournalId(new ListBox{Background=Surface,Foreground=Ink,BorderThickness=new Thickness(0),
                    Margin=new Thickness(0,0,6,0)},"HistoryPeers");
                var itemStyle=new Style(typeof(ListBoxItem));
                var peerFrame=new FrameworkElementFactory(typeof(Border));
                peerFrame.SetValue(Border.BackgroundProperty,new TemplateBindingExtension(Control.BackgroundProperty));
                peerFrame.SetValue(Border.PaddingProperty,new Thickness(10,0,4,0));
                var peerContent=new FrameworkElementFactory(typeof(ContentPresenter));
                peerContent.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Center);
                peerFrame.AppendChild(peerContent);
                itemStyle.Setters.Add(new Setter(Control.TemplateProperty,new ControlTemplate(typeof(ListBoxItem)){VisualTree=peerFrame}));
                itemStyle.Setters.Add(new Setter(FrameworkElement.HeightProperty,34.0));
                var selection=new Trigger{Property=ListBoxItem.IsSelectedProperty,Value=true};
                selection.Setters.Add(new Setter(Control.BackgroundProperty,journalSoft));
                selection.Setters.Add(new Setter(Control.ForegroundProperty,SystemParameters.HighContrast ? SystemColors.HighlightTextBrush : Ink));
                itemStyle.Triggers.Add(selection);
                journalPeers.ItemContainerStyle=itemStyle;
                journalPeers.SelectionChanged+=delegate {
                    var peer=journalPeers.SelectedItem as JournalPeer;
                    if(!journalChanging && peer!=null) { journalPeer=peer.Id; RenderConversation(true); }
                };
                Grid.SetRow(journalPeers,1);grid.Children.Add(journalPeers);
                journalFeed=JournalId(new StackPanel{Margin=new Thickness(0,0,10,0)},"HistoryFeed");
                journalScroll=new ScrollViewer{Content=journalFeed,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                    HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,CanContentScroll=false};
                Grid.SetRow(journalScroll,1);Grid.SetColumn(journalScroll,1);grid.Children.Add(journalScroll);
                journalError=JournalFeedback();
                journalProgress=JournalId(JournalFeedback(),"IncomingProgress");
                var footer=new StackPanel();
                footer.Children.Add(new ScrollViewer {Content=journalProgress,MaxHeight=85,VerticalScrollBarVisibility=ScrollBarVisibility.Auto});
                footer.Children.Add(journalError);
                Grid.SetRow(footer,2);Grid.SetColumnSpan(footer,2);grid.Children.Add(footer);
                window.Content=new Border{Background=Canvas,Child=grid};
                window.Closed+=delegate {
                    journalWindow=null; journalRevision=null; journalSelected=null;
                    journalFeed=null; journalScroll=null; journalPeers=null;
                    journalOlder=journalNewer=journalUnread=null; journalError=journalProgress=null;
                    conversation.Clear(); journalEntries.Clear();
                };
                window.Show();
            } else BringForward(journalWindow);
            journalPeer="";
            try {RefreshJournal(true,id);} catch(Exception ex) {journalError.Text=ex.Message;}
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
            if(journalProgress!=null) journalProgress.Text=String.Join(Environment.NewLine,transfers
                .Where(t=>journalPeer.Length==0 || t.Peer==journalPeer)
                .Select(t=>(t.Sender.Length==0 ? "" : t.Sender+" · ")+t.Description));
            if(toastProgress==null) return;
            var active=transfers.FirstOrDefault(t=>t.Id==progressToastId);
            if(active==null) inboxToast.Close();
            else toastProgress.Text=active.Description;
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
                if(journalWindow!=null && journalWindow.WindowState!=WindowState.Minimized && !journalDragging)
                    RefreshJournal(false);
                try { RefreshIncomingTransfers(); }
                catch(Exception ex) { Trace.TraceWarning("Office Chat transfer progress: {0}",ex.Message); }
                if(inboxToast!=null && toastProgress==null) {
                    if(toastComposing || inboxToast.IsMouseOver || inboxToast.IsMouseCaptureWithin || journalDragging)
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
                if(journalWindow!=null) journalError.Text=ex.Message;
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
            window.SizeToContent=SizeToContent.Height;window.FontFamily=journalFont;
            window.AllowsTransparency=true;window.Background=Brushes.Transparent;
            window.WindowStartupLocation=WindowStartupLocation.Manual;
            JournalId(window,"IncomingToast");
            var content=new StackPanel{Margin=new Thickness(11,5,11,4)};
            window.Content=new Border{Child=content,Background=Surface,BorderBrush=journalLine,
                CornerRadius=new CornerRadius(7),BorderThickness=new Thickness(1)};
            var body=JournalId(JournalBody(msg.Text),"ToastText");
            body.MaxHeight=Math.Min(150,SystemParameters.WorkArea.Height/3);
            body.VerticalScrollBarVisibility=ScrollBarVisibility.Auto;
            body.Margin=new Thickness(1,1,1,3);
            AutomationProperties.SetName(body,"Текст повідомлення");
            var header=new DockPanel();
            var close=ActionButton("×",window.Close);
            JournalActionFace(close);close.Width=close.Height=22;close.Foreground=Ink;
            var cross=JournalGlyph(close,"M 2,2 L 12,12 M 12,2 L 2,12");
            cross.Width=cross.Height=9;close.Content=cross;
            AutomationProperties.SetName(close,"Закрити");close.ToolTip="Закрити";
            DockPanel.SetDock(close,Dock.Right);header.Children.Add(close);
            if(msg.Text.Length>0) {
                var copy=JournalId(JournalCopy(body,13),"ToastCopy");
                copy.Width=copy.Height=22;
                DockPanel.SetDock(copy,Dock.Right);header.Children.Add(copy);
            }
            Action openJournal=delegate {
                ShowJournal(msg.Id);
                if(journalSelected==msg.Id) window.Close();
            };
            var sender=JournalId(ActionButton(msg.Sender,openJournal),"ToastSender");
            JournalActionFace(sender);sender.Foreground=Ink;
            sender.Content=new TextBlock{Text=msg.Sender,TextTrimming=TextTrimming.CharacterEllipsis,FontWeight=FontWeights.SemiBold};
            sender.ToolTip="Відкрити в журналі";
            sender.HorizontalContentAlignment=HorizontalAlignment.Left;
            sender.BorderThickness=new Thickness(0);sender.Padding=new Thickness(0);
            header.Children.Add(sender); content.Children.Add(header);
            if(msg.Text.Length>0) {
                content.Children.Add(body);
                var more=ActionButton("Відкрити в журналі",openJournal);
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
                JournalActionFace(send);send.Width=32;send.Content=JournalGlyph(send,"M 1,2 L 19,10 1,18 4,11 13,10 4,9 Z",true);
                send.ToolTip="Надіслати";
                send.IsEnabled=false; DockPanel.SetDock(send,Dock.Right);
                var input=new Grid();
                var hint=JournalLabel("Повідомлення…",Muted);
                hint.IsHitTestVisible=false;hint.VerticalAlignment=VerticalAlignment.Center;
                input.Children.Add(hint);input.Children.Add(field);
                editor.Children.Add(send); editor.Children.Add(input);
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
                JournalActionFace(reply);reply.Content="ВІДПОВІСТИ";
                reply.HorizontalAlignment=HorizontalAlignment.Right;content.Children.Add(reply);
                content.Children.Add(editor);content.Children.Add(error);
            }
            PresentToast(window);
        }

        void ShowTransferToast(IncomingTransfer transfer) {
            var window=MakeWindow("Отримання вкладень",320,100);
            window.WindowStyle=WindowStyle.None; window.ResizeMode=ResizeMode.NoResize;
            window.Topmost=true; window.ShowInTaskbar=false; window.ShowActivated=false;
            window.SizeToContent=SizeToContent.Height;window.FontFamily=journalFont;
            window.WindowStartupLocation=WindowStartupLocation.Manual;
            var content=new DockPanel {Margin=new Thickness(10,6,10,6)};
            var close=ActionButton("Закрити",delegate {dismissedTransfers.Add(transfer.Id);window.Close();});
            JournalActionFace(close); close.Content="×"; close.Width=24; close.ToolTip="Закрити";
            DockPanel.SetDock(close,Dock.Right); content.Children.Add(close);
            var labels=new StackPanel();
            var sender=JournalLabel(transfer.Sender,Ink); sender.FontWeight=FontWeights.SemiBold;
            labels.Children.Add(sender);
            toastProgress=JournalId(JournalLabel(transfer.Description,Muted),"ToastTransferProgress");
            labels.Children.Add(toastProgress); content.Children.Add(labels);
            window.Content=new Border {Child=content,Background=Surface,BorderBrush=journalLine,BorderThickness=new Thickness(1)};
            JournalId(window,"IncomingTransferToast");
            progressToastId=transfer.Id;
            window.Closed+=delegate {
                toastProgress=null; progressToastId=null;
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
            window.Show();inboxToast=window;
            AnchorToast(window,monitor);
        }
    }
}
