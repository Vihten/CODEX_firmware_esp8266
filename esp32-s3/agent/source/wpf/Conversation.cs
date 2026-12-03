using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Threading;
using System.Windows.Input;

namespace OfficeChat {
    partial class ChatApp {
        sealed class ThreadMessage {
            public JournalEntry Entry;
            public string Thread, Signature, ContentSignature;
            public bool Outgoing, CanRecover;
            public Dictionary<string,object>[] Targets;

            public ThreadMessage(Dictionary<string,object> row) {
                Entry=new JournalEntry(row);
                Thread=Detail(row,"conversation_id");
                Outgoing=ComposerFlag(row,"outgoing");
                CanRecover=ComposerFlag(row,"can_recover");
                Targets=DetailRows(row,"targets").ToArray();
                var serializer=new JavaScriptSerializer {MaxJsonLength=Int32.MaxValue};
                ContentSignature=serializer.Serialize(new object[] {Entry.Text,Entry.File,Entry.MissingText,Entry.Items.Select(
                    item=>new object[] {item.Name,item.Key,item.Directory,item.Legacy}).ToArray()});
                Signature=serializer.Serialize(new object[] {Entry.Unread,Entry.Stamp,Entry.Sender,Entry.States,CanRecover,Targets});
            }
        }

        const int ThreadPageSize=40;
        DockPanel threadPane;
        ScrollViewer threadScroll;
        StackPanel threadFeed, threadTransfers;
        TextBlock threadHint, threadError;
        List<ThreadMessage> threadMessages=new List<ThreadMessage>();
        readonly Dictionary<string,int> threadUnread=new Dictionary<string,int>(StringComparer.OrdinalIgnoreCase);
        readonly Dictionary<string,ThreadCard> threadCards=new Dictionary<string,ThreadCard>();
        List<Dictionary<string,object>> threadProgress=new List<Dictionary<string,object>>();
        string threadPeer, threadRevision, threadProgressRevision;
        bool threadPainting, threadHasOlder;
        bool threadLoading, threadMarking, threadReadScheduled;

        public int ConversationUnreadCount(string peerId) {
            int count;
            return peerId!=null && threadUnread.TryGetValue(peerId,out count) ? count : 0;
        }

        public FrameworkElement BuildConversationPane() {
            threadPane=JournalId(new DockPanel {LastChildFill=true,Background=Canvas},"ConversationPane");
            threadPeer=null; threadRevision=threadProgressRevision=null;
            threadCards.Clear();
            var footer=new StackPanel();
            threadTransfers=new StackPanel();
            footer.Children.Add(new ScrollViewer {Content=threadTransfers,MaxHeight=110,VerticalScrollBarVisibility=ScrollBarVisibility.Auto});
            threadError=JournalFeedback(); footer.Children.Add(threadError);
            DockPanel.SetDock(footer,Dock.Bottom); threadPane.Children.Add(footer);
            threadHint=JournalLabel("",Muted); threadHint.Margin=new Thickness(12,10,12,10);
            DockPanel.SetDock(threadHint,Dock.Top); threadPane.Children.Add(threadHint);
            threadFeed=new StackPanel {Margin=new Thickness(8,4,8,4)};
            threadScroll=JournalId(new ScrollViewer {Content=threadFeed,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled},"ConversationScroll");
            threadPane.Children.Add(threadScroll);
            threadScroll.ScrollChanged+=delegate(object sender,ScrollChangedEventArgs e) {
                if(e.OriginalSource!=threadScroll || threadPainting) return;
                if(threadHasOlder && threadScroll.VerticalOffset<=1 && e.VerticalChange<0) PaintThread(false,true);
                ScheduleThreadReads();
            };
            threadPane.Loaded+=delegate { RefreshConversation(); };
            return threadPane;
        }

        public async void RefreshConversation() {
            if(threadPane==null || journalDragging || composerExit) return;
            var pane=threadPane;
            string peer=ConversationId ?? "";
            if(peer!=threadPeer) {
                threadPeer=peer; threadError.Text="";
                PaintThread(true); PaintThreadTransfers();
            }
            if(threadLoading) return;
            threadLoading=true;
            try {
                string revision=JournalRevision();
                string progressPath=Path.Combine(Root,"incoming-progress.json");
                string progressVersion=File.GetLastWriteTimeUtc(progressPath).Ticks.ToString(CultureInfo.InvariantCulture);
                if(revision!=threadRevision) {
                    var snapshot=await ComposerWork(delegate {
                        var data=Call("ConversationSnapshot");
                        return new {
                            Messages=DetailRows(data,"messages").Select(row=>new ThreadMessage(row))
                                .OrderBy(m=>m.Entry.Time).ThenBy(m=>m.Entry.Id,StringComparer.Ordinal).ToList(),
                            Conversations=DetailRows(data,"conversations").ToList()
                        };
                    });
                    if(pane!=threadPane || composerExit) return;
                    threadMessages=snapshot.Messages;
                    threadUnread.Clear();
                    foreach(var message in threadMessages.Where(m=>m.Entry.Unread && !m.Outgoing))
                        threadUnread[message.Thread]=ConversationUnreadCount(message.Thread)+1;
                    threadRevision=revision;
                    PaintThread(false); PaintThreadTransfers();
                    if(composerWindow!=null) {
                        ApplyComposerHistory(snapshot.Conversations);
                        UpdateComposerControls();
                    }
                }
                if(progressVersion!=threadProgressRevision) {
                    var rows=await ComposerWork(delegate {
                        return File.Exists(progressPath) ? DetailRows(Call("IncomingProgress"),"transfers").ToList()
                            : new List<Dictionary<string,object>>();
                    });
                    if(pane!=threadPane || composerExit) return;
                    threadProgress=rows; threadProgressRevision=progressVersion;
                    PaintThreadTransfers();
                }
                threadError.Text="";
                ScheduleThreadReads();
            } catch(Exception ex) {
                if(pane==threadPane) threadError.Text=ex.GetBaseException().Message;
            } finally {
                threadLoading=false;
                if(pane!=threadPane && !composerExit) RefreshConversation();
            }
        }

        List<ThreadMessage> SelectedThread() {
            return threadMessages.Where(m=>threadPeer!="" && String.Equals(m.Thread,threadPeer,StringComparison.OrdinalIgnoreCase)).ToList();
        }

        void PaintThread(bool switched,bool loadOlder=false) {
            if(threadPainting) return;
            threadPainting=true;
            try { LayoutThread(switched,loadOlder); }
            finally { threadPainting=false; }
        }

        void LayoutThread(bool switched,bool loadOlder) {
            var messages=SelectedThread();
            bool bottom=!loadOlder && (switched || threadScroll.ScrollableHeight-threadScroll.VerticalOffset<2);
            ThreadCard first=switched ? null : threadFeed.Children.OfType<ThreadCard>().FirstOrDefault();
            ThreadCard anchor=bottom ? null : threadFeed.Children.OfType<ThreadCard>().FirstOrDefault(card=>
                card.TranslatePoint(new Point(),threadScroll).Y+card.ActualHeight>0);
            double y=anchor==null ? 0 : anchor.TranslatePoint(new Point(),threadScroll).Y;
            int index=first==null ? -1 : messages.FindIndex(m=>m.Entry.Id==((ThreadMessage)first.Tag).Entry.Id);
            int threadStart=index<0 ? Math.Max(0,messages.Count-ThreadPageSize) : Math.Max(0,index-(loadOlder ? ThreadPageSize : 0));
            threadHasOlder=threadStart>0;
            var visible=messages.Skip(threadStart).ToArray();
            var keep=new HashSet<string>(visible.Select(m=>m.Entry.Id));
            foreach(string id in threadCards.Keys.Where(id=>!keep.Contains(id)).ToArray()) {
                threadFeed.Children.Remove(threadCards[id]); threadCards.Remove(id);
            }
            for(int i=0;i<visible.Length;i++) {
                var m=visible[i];
                ThreadCard card;
                if(!threadCards.TryGetValue(m.Entry.Id,out card) || ((ThreadMessage)card.Tag).ContentSignature!=m.ContentSignature) {
                    if(card!=null) threadFeed.Children.Remove(card);
                    card=ThreadBubble(m); threadCards[m.Entry.Id]=card;
                }
                else if(((ThreadMessage)card.Tag).Signature!=m.Signature) UpdateThreadBubble(card,m);
                if(threadFeed.Children.Count<=i || threadFeed.Children[i]!=card) {
                    threadFeed.Children.Remove(card); threadFeed.Children.Insert(i,card);
                }
            }
            threadHint.Text=threadPeer=="" ? "Оберіть розмову" : threadRevision==null ? "Завантаження…" : "Ще немає повідомлень";
            threadHint.Visibility=messages.Count==0 ? Visibility.Visible : Visibility.Collapsed;
            if(bottom) threadScroll.ScrollToEnd();
            else if(anchor!=null && threadFeed.Children.Contains(anchor)) {
                threadScroll.UpdateLayout();
                threadScroll.ScrollToVerticalOffset(threadScroll.VerticalOffset+anchor.TranslatePoint(new Point(),threadScroll).Y-y);
            }
            ScheduleThreadReads();
        }

        sealed class ThreadCard : Border {
            public TextBlock Sender, Stamp;
            public StackPanel Receipts;
        }

        void UpdateThreadBubble(ThreadCard card,ThreadMessage message) {
            var entry=message.Entry;
            card.Tag=message;
            card.Sender.Text=(entry.Unread ? "● " : "")+(message.Outgoing ? "Ви" : entry.Sender);
            card.Stamp.Text=entry.Stamp;
            card.Receipts.Children.Clear();
            foreach(var target in message.Targets) AddThreadReceipt(card.Receipts,entry.Id,target);
            if(message.Targets.Length==0 && entry.States.Length>0)
                card.Receipts.Children.Add(JournalId(JournalLabel(String.Join(Environment.NewLine,entry.States),Muted),"TargetStatus"));
            if(message.CanRecover && message.Outgoing && entry.Id.StartsWith("sent-",StringComparison.Ordinal)) {
                var recover=JournalId(ActionButton("Повторити надсилання",delegate {RecoverConversationDraft(entry.Id.Substring(5));}),"RecoverDraft");
                recover.HorizontalAlignment=HorizontalAlignment.Left;
                card.Receipts.Children.Add(recover);
            }
        }

        ThreadCard ThreadBubble(ThreadMessage message) {
            var entry=message.Entry;
            var stack=new StackPanel();
            var card=JournalId(new ThreadCard {Child=stack,MaxWidth=580,
                HorizontalAlignment=message.Outgoing ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                Margin=message.Outgoing ? new Thickness(22,3,0,3) : new Thickness(0,3,22,3),
                CornerRadius=new CornerRadius(10),Padding=new Thickness(12,8,12,8),
                Background=message.Outgoing ? Tone("#DFEFEB",SystemColors.WindowBrush) : Surface,
                BorderThickness=new Thickness(1),BorderBrush=SystemParameters.HighContrast ? Ink : journalLine},entry.Id);
            var header=new DockPanel();
            var stamp=card.Stamp=JournalLabel("",Muted); stamp.FontSize=12; stamp.Margin=new Thickness(8,0,0,0);
            DockPanel.SetDock(stamp,Dock.Right); header.Children.Add(stamp);
            var sender=card.Sender=JournalLabel("",Ink);
            sender.FontWeight=FontWeights.SemiBold; header.Children.Add(sender); stack.Children.Add(header);
            if(entry.Text.Length>0 || entry.MissingText) {
                var body=JournalId(JournalBody(entry.MissingText ? "Текст не збережено" : entry.Text),"MessageBody");
                body.PreviewMouseWheel+=delegate(object source,MouseWheelEventArgs e) {
                    double step=SystemParameters.WheelScrollLines<0 ? threadScroll.ViewportHeight : SystemParameters.WheelScrollLines*18;
                    threadScroll.ScrollToVerticalOffset(threadScroll.VerticalOffset-e.Delta*step/120);
                    e.Handled=true;
                };
                body.Margin=new Thickness(0,4,0,2); stack.Children.Add(body);
            }
            if(entry.Items.Length>0) stack.Children.Add(JournalFiles(entry,false));
            else if(message.Outgoing && entry.File.Length>0) stack.Children.Add(JournalLabel(entry.File,Ink));
            card.Receipts=new StackPanel(); stack.Children.Add(card.Receipts);
            UpdateThreadBubble(card,message);
            return card;
        }

        static ProgressBar ThreadBar(Dictionary<string,object> row) {
            long done,total;
            Int64.TryParse(Detail(row,"file_bytes"),out done);
            Int64.TryParse(Detail(row,"file_total"),out total);
            return JournalId(new ProgressBar {Minimum=0,Maximum=Math.Max(1,total),Value=Math.Max(0,Math.Min(total,done)),
                IsIndeterminate=total<=0,Height=4,Margin=new Thickness(0,4,0,2)},"TransferProgress");
        }

        void AddThreadReceipt(StackPanel stack,string id,Dictionary<string,object> target) {
            string name=ComposerTargetName(target);
            var status=JournalId(JournalLabel(name+" · "+ComposerReceiptText(target),Muted),"TargetStatus");
            status.FontSize=12; status.Margin=new Thickness(0,4,0,0); stack.Children.Add(status);
            if(Detail(target,"state")=="pending" && (Detail(target,"file_total").Length>0 || Detail(target,"file_phase").Length>0)) {
                var bar=ThreadBar(target); bar.Foreground=Accent; AutomationProperties.SetName(bar,status.Text); stack.Children.Add(bar);
            }
            if(!ComposerFlag(target,"can_retry") || !id.StartsWith("sent-",StringComparison.Ordinal)) return;
            string peer=Detail(target,"id");
            Button retry=null;
            retry=JournalId(ActionButton("Повторити",async delegate {
                retry.IsEnabled=false;
                try { await ComposerWork(delegate {return Call("composer-retry",id.Substring(5),peer);}); threadRevision=null; RefreshConversation(); }
                catch(Exception ex) {threadError.Text=ex.GetBaseException().Message;}
                finally {retry.IsEnabled=true;}
            }),"Retry"+peer);
            AutomationProperties.SetName(retry,"Повторити · "+name); retry.HorizontalAlignment=HorizontalAlignment.Left;
            stack.Children.Add(retry);
        }

        void PaintThreadTransfers() {
            threadTransfers.Children.Clear();

            foreach(var row in threadProgress) {
                var transfer=new IncomingTransfer(row);
                string peer=Detail(row,"conversation_id");
                if(!String.Equals(peer.Length==0 ? transfer.Peer : peer,threadPeer,StringComparison.OrdinalIgnoreCase) ||
                    threadMessages.Any(m=>!m.Outgoing && m.Entry.Id==transfer.Id)) continue;
                var caption=JournalLabel(transfer.Sender+" · "+transfer.Description,Muted);
                threadTransfers.Children.Add(caption);
                var bar=ThreadBar(row); bar.Foreground=Accent;
                AutomationProperties.SetName(bar,caption.Text); threadTransfers.Children.Add(bar);
            }
        }

        void ScheduleThreadReads() {
            if(threadReadScheduled || threadMarking || threadPane==null || ConversationUnreadCount(threadPeer)==0) return;
            threadReadScheduled=true;
            threadPane.Dispatcher.BeginInvoke(DispatcherPriority.ContextIdle,new Action(delegate {
                threadReadScheduled=false; MarkVisibleThreadRead();
            }));
        }

        async void MarkVisibleThreadRead() {
            var pane=threadPane;
            var window=Window.GetWindow(pane);
            if(threadMarking || composerExit || threadPeer!=ConversationId || !pane.IsVisible || window==null || !window.IsActive ||
                window.WindowState==WindowState.Minimized || threadScroll.ViewportHeight<=0) return;
            var ids=new List<string>();
            foreach(var card in threadCards.Values) {
                var m=(ThreadMessage)card.Tag;
                if(!m.Entry.Unread || m.Outgoing || !card.IsVisible) continue;
                double y=card.TranslatePoint(new Point(),threadScroll).Y;
                if(y<threadScroll.ViewportHeight && y+card.ActualHeight>0) ids.Add(m.Entry.Id);
            }
            if(ids.Count==0) return;
            threadMarking=true;
            try {
                await ComposerWork(delegate {foreach(string id in ids) Call("MarkRead",id); return true;});
                threadRevision=null;
                RefreshConversation();
            } catch(Exception ex) {if(pane==threadPane) threadError.Text=ex.GetBaseException().Message;}
            finally {threadMarking=false;}
        }
    }
}
