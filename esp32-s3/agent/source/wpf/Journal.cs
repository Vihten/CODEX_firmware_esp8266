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
        TextBlock journalError;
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

        sealed class JournalEntry {
            public string Id, Sender, Text, File, Stamp;
            public string[] Peers, Names, States;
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

        TextBox JournalBody(string text) {
            return new TextBox {Text=text,IsReadOnly=true,AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,
                Background=Brushes.Transparent,Foreground=Ink,BorderThickness=new Thickness(0),Padding=new Thickness(0),
                IsReadOnlyCaretVisible=false,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
        }

        Button JournalClipboardButton(string label,Action copy) {
            Button button = null;
            var reset = new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(1200)};
            reset.Tick += delegate { reset.Stop();button.Content=label; };
            button = ActionButton(label,delegate {
                copy();
                button.Content="Скопійовано";
                reset.Stop();reset.Start();
            });
            button.Unloaded+=delegate {reset.Stop();button.Content=label;};
            return button;
        }

        Button JournalCopy(TextBox body) {
            var button = JournalClipboardButton("Копіювати",delegate {
                Clipboard.SetText(body.SelectionLength == 0 ? body.Text : body.SelectedText);
            });
            button.ToolTip = "Копіювати виділений текст або все повідомлення";
            return button;
        }

        string JournalFilePath(string id) {
            string path = Detail(Call("FilePath",id),"path");
            if (String.IsNullOrEmpty(path) || !File.Exists(path)) throw new IOException("Файл недоступний.");
            return path;
        }

        FrameworkElement JournalFile(JournalEntry msg) {
            var row = new DockPanel { Margin=new Thickness(0,4,0,0) };
            var copy = JournalClipboardButton("Копіювати файл",delegate {
                var files = new StringCollection {JournalFilePath(msg.Id)};
                Clipboard.SetFileDropList(files);
            });
            DockPanel.SetDock(copy,Dock.Right); row.Children.Add(copy);
            bool dragged = false;
            var open = ActionButton(msg.File,delegate {
                if (!dragged) Process.Start(new ProcessStartInfo(JournalFilePath(msg.Id)) {UseShellExecute=true,Verb="open"});
                dragged = false;
            });
            open.HorizontalContentAlignment = HorizontalAlignment.Left;
            var caption = new TextBlock { Text=msg.File,TextTrimming=TextTrimming.CharacterEllipsis };
            open.Content = caption;
            Action availability = delegate {
                try {
                    JournalFilePath(msg.Id);
                    open.IsEnabled=copy.IsEnabled=true; caption.Text=msg.File;
                    row.ToolTip=open.ToolTip="Відкрити або перетягнути файл";
                } catch(Exception ex) {
                    open.IsEnabled=copy.IsEnabled=false; caption.Text="Файл недоступний — "+msg.File;
                    row.ToolTip=ex.Message;
                }
            };
            row.Background=Brushes.Transparent;
            row.MouseEnter+=delegate {if(!journalDragging) availability();};
            open.PreviewKeyDown+=delegate {dragged=false;};
            availability();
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
                    var data = new DataObject(DataFormats.FileDrop,new string[] {JournalFilePath(msg.Id)});
                    open.ReleaseMouseCapture();
                    DragDrop.DoDragDrop(open,data,DragDropEffects.Copy);
                } catch (Exception ex) { open.ToolTip = ex.Message; } finally { journalDragging = false; }
            };
            row.Children.Add(open);
            return row;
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
                Padding=new Thickness(12,8,12,9),Margin=new Thickness(0,0,0,2)},m.Id);
            var header = new DockPanel();
            card.Body = JournalId(JournalBody(""),"MessageBody");
            if (m.Text.Length > 0) {
                var copy = JournalId(JournalCopy(card.Body),"CopyMessage");
                DockPanel.SetDock(copy,Dock.Right); header.Children.Add(copy);
            }
            var meta = new StackPanel();
            card.Sender = JournalLabel("",Ink); card.Sender.FontWeight=FontWeights.SemiBold;
            card.Stamp = JournalLabel("",Muted); card.Stamp.FontSize=12;
            meta.Children.Add(card.Sender); meta.Children.Add(card.Stamp);
            header.Children.Add(meta); stack.Children.Add(header);
            card.Body.Margin = new Thickness(0,6,0,0);
            card.Body.PreviewMouseWheel += delegate(object s,MouseWheelEventArgs e) {
                if (journalScroll == null) return;
                var lines = SystemParameters.WheelScrollLines;
                double step = lines < 0 ? journalScroll.ViewportHeight : lines*18;
                journalScroll.ScrollToVerticalOffset(journalScroll.VerticalOffset - e.Delta*step/120);
                e.Handled=true;
            };
            stack.Children.Add(card.Body);
            if (m.HasFile) stack.Children.Add(JournalFile(m));
            card.States = JournalId(JournalLabel("",Muted),"TargetStatus");
            card.States.FontSize=12; stack.Children.Add(card.States);
            card.Row.PreviewMouseLeftButtonDown += delegate { SelectJournalCard(card); };
            card.Row.PreviewKeyDown += delegate(object s,KeyEventArgs e) { if(e.Key==Key.Enter) SelectJournalCard(card); };
            return card;
        }

        void PaintJournalCard(JournalCard card, JournalEntry m) {
            card.Message=m; card.Row.BorderBrush=m.Id==journalSelected ? Accent : Surface;
            card.Sender.Text=(m.Unread ? "● " : "")+m.Sender;
            card.Stamp.Text=m.Stamp+(m.File.Length>0 && !m.HasFile ? "   ·   "+m.File : "");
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
                else if(card.Message.HasFile!=msg.HasFile || card.Message.File!=msg.File ||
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
                var window=MakeWindow("Журнал повідомлень",880,540);
                journalWindow=window;
                window.MinWidth=Math.Min(window.Width,520);
                window.MinHeight=Math.Min(window.Height,320);
                var grid=new Grid{Margin=new Thickness(14,8,14,12)};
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
                nav.Children.Add(journalOlder); nav.Children.Add(journalNewer); nav.Children.Add(journalUnread);
                journalPeers=JournalId(new ListBox{Background=Surface,Foreground=Ink,BorderThickness=new Thickness(0),
                    Margin=new Thickness(0,0,6,0)},"HistoryPeers");
                var itemStyle=new Style(typeof(ListBoxItem));
                itemStyle.Setters.Add(new Setter(Control.PaddingProperty,new Thickness(8,7,8,7)));
                journalPeers.ItemContainerStyle=itemStyle;
                journalPeers.SelectionChanged+=delegate {
                    var peer=journalPeers.SelectedItem as JournalPeer;
                    if(!journalChanging && peer!=null) { journalPeer=peer.Id; RenderConversation(true); }
                };
                Grid.SetRow(journalPeers,1);grid.Children.Add(journalPeers);
                journalFeed=JournalId(new StackPanel(),"HistoryFeed");
                journalScroll=new ScrollViewer{Content=journalFeed,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                    HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,CanContentScroll=false};
                Grid.SetRow(journalScroll,1);Grid.SetColumn(journalScroll,1);grid.Children.Add(journalScroll);
                journalError=JournalLabel("",Muted);
                Grid.SetRow(journalError,2);Grid.SetColumnSpan(journalError,2);grid.Children.Add(journalError);
                window.Content=grid;
                window.Closed+=delegate {
                    journalWindow=null; journalRevision=null; journalSelected=null;
                    journalFeed=null; journalScroll=null; journalPeers=null;
                    journalOlder=journalNewer=journalUnread=null; journalError=null;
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

        public void PollInbox() {
            if(inboxPolling) return;
            inboxPolling=true;
            try {
                // A transient failure after Show must retry acknowledgement, not display the same toast twice.
                if(shownPending!=null) { Call("InboxShown",shownPending); shownPending=null; }
                if(journalWindow!=null && journalWindow.WindowState!=WindowState.Minimized && !journalDragging)
                    RefreshJournal(false);
                if(inboxToast!=null) {
                    if(toastComposing || inboxToast.IsMouseOver || inboxToast.IsMouseCaptureWithin || journalDragging)
                        toastExpires=DateTime.UtcNow.AddSeconds(8);
                    if(DateTime.UtcNow<toastExpires) return;
                    inboxToast.Close();
                }
                string revision=Directory.GetLastWriteTimeUtc(Path.Combine(Root,"inbox")).Ticks.ToString(CultureInfo.InvariantCulture);
                if(revision==emptyInboxRevision) return;
                object raw;
                var next=Call("InboxNext");
                var row=next.TryGetValue("message",out raw) ? raw as Dictionary<string,object> : null;
                if(row==null) {emptyInboxRevision=revision;return;}
                var msg=new JournalEntry(row);
                if(String.IsNullOrEmpty(msg.Id)) return;
                ShowInboxToast(msg);
                shownPending=msg.Id;
                Call("InboxShown",msg.Id);
                shownPending=null;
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
            var window=MakeWindow(msg.Sender,336,140);
            window.WindowStyle=WindowStyle.None; window.ResizeMode=ResizeMode.NoResize;
            window.Topmost=true; window.ShowInTaskbar=false; window.ShowActivated=false;
            window.SizeToContent=SizeToContent.Height; window.Background=Surface;
            window.WindowStartupLocation=WindowStartupLocation.Manual;
            JournalId(window,"IncomingToast");
            var content=new StackPanel{Margin=new Thickness(12,8,12,10)};
            window.Content=new Border{Child=content,BorderBrush=Accent,BorderThickness=new Thickness(1)};
            var body=JournalId(JournalBody(msg.Text),"ToastText");
            body.MaxHeight=Math.Min(150,SystemParameters.WorkArea.Height/3);
            body.VerticalScrollBarVisibility=ScrollBarVisibility.Auto;
            body.Margin=new Thickness(2,5,2,4);
            AutomationProperties.SetName(body,"Текст повідомлення");
            var header=new DockPanel();
            var close=ActionButton("×",window.Close);
            AutomationProperties.SetName(close,"Закрити");close.ToolTip="Закрити";
            DockPanel.SetDock(close,Dock.Right);header.Children.Add(close);
            if(msg.Text.Length>0) {
                var copy=JournalId(JournalCopy(body),"ToastCopy");
                DockPanel.SetDock(copy,Dock.Right);header.Children.Add(copy);
            }
            Action openJournal=delegate {
                ShowJournal(msg.Id);
                if(journalSelected==msg.Id) window.Close();
            };
            var sender=JournalId(ActionButton(msg.Sender,openJournal),"ToastSender");
            sender.Content=new TextBlock{Text=msg.Sender,TextTrimming=TextTrimming.CharacterEllipsis,FontWeight=FontWeights.SemiBold};
            sender.ToolTip="Відкрити в журналі";
            sender.HorizontalContentAlignment=HorizontalAlignment.Left;
            sender.BorderThickness=new Thickness(0);sender.Padding=new Thickness(0);
            header.Children.Add(sender); content.Children.Add(header);
            if(msg.Text.Length>0) {
                content.Children.Add(body);
                var more=ActionButton("Відкрити в журналі",openJournal);
                more.Visibility=Visibility.Collapsed; more.HorizontalAlignment=HorizontalAlignment.Left;
                content.Children.Add(more);
                body.AddHandler(ScrollViewer.ScrollChangedEvent,new ScrollChangedEventHandler(delegate(object s,ScrollChangedEventArgs e) {
                    more.Visibility=e.ExtentHeight>e.ViewportHeight+1 ? Visibility.Visible : Visibility.Collapsed;
                }));
            }
            if(msg.HasFile) content.Children.Add(JournalFile(msg));
            if(msg.CanReply) {
                Button reply=null;
                var editor=new DockPanel{Visibility=Visibility.Collapsed,Margin=new Thickness(0,4,0,0)};
                var field=JournalId(new TextBox{MinHeight=30,VerticalContentAlignment=VerticalAlignment.Center,
                    Background=Surface,Foreground=Ink,Padding=new Thickness(5,2,5,2)},"ReplyText");
                AutomationProperties.SetName(field,"Текст відповіді");
                var error=JournalLabel("",Muted);
                bool sending=false;
                Action submit=delegate {
                    if(sending || String.IsNullOrWhiteSpace(field.Text)) return;
                    sending=true;
                    try {Call("Reply",msg.Id,field.Text);window.Close();}
                    catch(Exception ex) {error.Text=ex.Message;field.Focus();}
                    finally {sending=false;}
                };
                var send=JournalId(ActionButton("Надіслати",submit),"SendReply");
                send.IsEnabled=false; DockPanel.SetDock(send,Dock.Right);
                editor.Children.Add(send); editor.Children.Add(field);
                field.TextChanged+=delegate {send.IsEnabled=!String.IsNullOrWhiteSpace(field.Text);error.Text="";};
                field.KeyDown+=delegate(object s,KeyEventArgs e) {
                    if(e.Key==Key.Enter) {e.Handled=true;submit();}
                };
                reply=JournalId(ActionButton("Відповісти",delegate {
                    toastComposing=true;reply.Visibility=Visibility.Collapsed;editor.Visibility=Visibility.Visible;
                    window.Activate();field.Focus();Keyboard.Focus(field);
                }),"ToastReply");
                reply.HorizontalAlignment=HorizontalAlignment.Right;content.Children.Add(reply);
                content.Children.Add(editor);content.Children.Add(error);
            }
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
            window.PreviewKeyDown+=delegate(object s,KeyEventArgs e) {if(e.Key==Key.Escape) window.Close();};
            toastComposing=false;toastExpires=DateTime.UtcNow.AddSeconds(8);
            window.Show();inboxToast=window;
            AnchorToast(window,monitor);
        }
    }
}
