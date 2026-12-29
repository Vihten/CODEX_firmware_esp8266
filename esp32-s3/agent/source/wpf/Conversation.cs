using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Threading;
using System.Windows.Input;

namespace OfficeChat {
    partial class ChatApp {
        sealed class ThreadMessage {
            public JournalEntry Entry;
            public string Thread, Signature, ContentSignature;
            public bool Outgoing, CanRecover;
            public Dictionary<string,object> Progress;
            public Dictionary<string,object>[] Targets;

            public ThreadMessage(Dictionary<string,object> row) {
                Entry=new JournalEntry(row);
                Thread=Detail(row,"conversation_id");
                Outgoing=ComposerFlag(row,"outgoing");
                if(Entry.Anonymous && !Outgoing) Thread=AnonThread; // never filed under the real sender's conversation
                CanRecover=ComposerFlag(row,"can_recover");
                Targets=DetailRows(row,"targets").ToArray();
                var serializer=new JavaScriptSerializer {MaxJsonLength=Int32.MaxValue};
                ContentSignature=serializer.Serialize(new object[] {Thread,Outgoing,Entry.Text,Entry.Anonymous,Entry.QuoteId,Entry.QuoteLine,Entry.ForwardFrom,Entry.File,Entry.MissingText,Entry.Items.Select(
                    item=>new object[] {item.Name,item.Key,item.Directory,item.Legacy,item.Size}).ToArray()});
                Signature=serializer.Serialize(new object[] {Entry.Unread,Entry.Stamp,Entry.Sender,Entry.States,CanRecover,Targets});
            }
        }

        const int ThreadPageSize=40;
        DockPanel threadPane;
        ScrollViewer threadScroll;
        Border threadFrame;
        StackPanel threadFeed;
        TextBlock threadHint, threadError;
        FrameworkElement threadSkeleton, threadEmpty;
        Grid threadLayers;
        List<ThreadMessage> threadMessages=new List<ThreadMessage>();
        readonly Dictionary<string,int> threadUnread=new Dictionary<string,int>(StringComparer.OrdinalIgnoreCase);
        readonly Dictionary<string,ThreadCard> threadCards=new Dictionary<string,ThreadCard>();
        Dictionary<string,ThreadMessage> threadProgress=new Dictionary<string,ThreadMessage>();
        DateTime threadToday;
        readonly Dictionary<DateTime,TextBlock> threadDays=new Dictionary<DateTime,TextBlock>();
        string threadPeer, threadRevision, threadProgressRevision, historyToken;
        bool threadPainting;
        int threadStart;
        List<ThreadMessage> threadHistory=new List<ThreadMessage>();
        readonly List<string> threadUnreadReactions=new List<string>();
        bool threadLoading, threadMarking, threadReadScheduled;
        bool threadIntroDone;
        SmoothScroller threadGlide;
        readonly Brush threadOutgoingMeta=Tone("#F1FAFF",SystemColors.HighlightTextBrush);

        static readonly Brush threadLabelBacking=Tone("#E8F8FAFF",SystemColors.WindowBrush);

        // Keep this local to the conversation feed. The named PART_Track and the
        // standard repeat-button commands preserve keyboard, wheel, paging, home/end,
        // and thumb-drag behavior while giving the busy feed a quieter glass rail.
        static readonly Lazy<Style> threadScrollBarStyle=new Lazy<Style>(() =>
            (Style)XamlReader.Parse(@"
            <Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'
                   xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml'
                   TargetType='{x:Type ScrollBar}'>
              <Setter Property='Width' Value='12'/>
              <Setter Property='Opacity' Value='.72'/>
              <Setter Property='Template'>
                <Setter.Value>
                  <ControlTemplate TargetType='{x:Type ScrollBar}'>
                    <Grid Width='12'>
                      <Border x:Name='Rail' Margin='3,2' CornerRadius='6'
                              Background='#180A3550' IsHitTestVisible='False'/>
                      <Track x:Name='PART_Track' Margin='2' IsDirectionReversed='True' Orientation='{TemplateBinding Orientation}'
                             Minimum='{TemplateBinding Minimum}' Maximum='{TemplateBinding Maximum}'
                             Value='{TemplateBinding Value}' ViewportSize='{TemplateBinding ViewportSize}'>
                        <Track.DecreaseRepeatButton>
                          <RepeatButton Command='{x:Static ScrollBar.LineUpCommand}'
                              CommandTarget='{Binding RelativeSource={RelativeSource TemplatedParent}}'
                              Background='Transparent' BorderThickness='0'/>
                        </Track.DecreaseRepeatButton>
                        <Track.Thumb>
                          <Thumb x:Name='Thumb' MinHeight='28' Background='#B8FFFFFF'
                                 BorderBrush='#78FFFFFF' BorderThickness='1'>
                            <Thumb.Template>
                              <ControlTemplate TargetType='{x:Type Thumb}'>
                                <Grid>
                                  <Border x:Name='Surface' Margin='1' CornerRadius='5'
                                          Background='{TemplateBinding Background}'
                                          BorderBrush='{TemplateBinding BorderBrush}'
                                          BorderThickness='{TemplateBinding BorderThickness}'/>
                                  <Border Margin='3,2,3,0' Height='1' CornerRadius='1'
                                          Background='#58FFFFFF' IsHitTestVisible='False'/>
                                </Grid>
                              </ControlTemplate>
                            </Thumb.Template>
                          </Thumb>
                        </Track.Thumb>
                        <Track.IncreaseRepeatButton>
                          <RepeatButton Command='{x:Static ScrollBar.LineDownCommand}'
                              CommandTarget='{Binding RelativeSource={RelativeSource TemplatedParent}}'
                              Background='Transparent' BorderThickness='0'/>
                        </Track.IncreaseRepeatButton>
                      </Track>
                    </Grid>
                    <ControlTemplate.Triggers>
                      <Trigger Property='IsMouseOver' SourceName='Thumb' Value='True'>
                        <Setter TargetName='Thumb' Property='Background' Value='#D8FFFFFF'/>
                      </Trigger>
                      <Trigger Property='IsDragging' SourceName='Thumb' Value='True'>
                        <Setter TargetName='Thumb' Property='Background' Value='#F0FFFFFF'/>
                      </Trigger>
                    </ControlTemplate.Triggers>
                  </ControlTemplate>
                </Setter.Value>
              </Setter>
            </Style>"));

        static void BackThreadLabel(TextBlock label,HorizontalAlignment alignment) {
            label.Background=threadLabelBacking;
            label.Padding=new Thickness(8,2,8,2);
            label.HorizontalAlignment=alignment;
        }

        Brush ThreadInk(bool outgoing) { return outgoing ? OnAccent : Ink; }
        Brush ThreadMeta(bool outgoing) { return outgoing ? threadOutgoingMeta : Muted; }

        public int ConversationUnreadCount(string peerId) {
            int count;
            return peerId!=null && threadUnread.TryGetValue(peerId,out count) ? count : 0;
        }

        public FrameworkElement BuildConversationPane() {
            threadPane=JournalId(new DockPanel {LastChildFill=true,Background=SystemParameters.HighContrast ? SystemColors.WindowBrush : AeroTheme.Glass},"ConversationPane");
            threadPeer=null; threadRevision=threadProgressRevision=null;
            threadCards.Clear();
            threadDays.Clear();
            threadError=JournalFeedback(); BackThreadLabel(threadError,HorizontalAlignment.Left);
            threadError.Margin=new Thickness(16,3,16,7);
            DockPanel.SetDock(threadError,Dock.Bottom); threadPane.Children.Add(threadError);
            threadHint=JournalLabel("",Ink); BackThreadLabel(threadHint,HorizontalAlignment.Left); threadHint.Margin=new Thickness(16,10,16,10);
            DockPanel.SetDock(threadHint,Dock.Top); threadPane.Children.Add(threadHint);
            BuildPins();
            threadFeed=new StackPanel {Margin=new Thickness(18,10,18,12)};
            threadScroll=JournalId(new ScrollViewer {Content=threadFeed,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled},"ConversationScroll");
            AeroTheme.ApplyScrollbars(threadScroll);
            threadSkeleton=ThreadSkeleton();
            var feedLayers=new Grid(); threadLayers=feedLayers; feedLayers.Children.Add(threadScroll); feedLayers.Children.Add(threadSkeleton); threadEmpty=ThreadEmptyState(); feedLayers.Children.Add(threadEmpty);
            threadFrame=new Border {Child=feedLayers,Background=Brushes.Transparent,
                BorderBrush=opticalEdge,BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(14),
                Margin=new Thickness(6,0,6,4),Padding=new Thickness(2)};
            threadPane.Children.Add(threadFrame);
            threadGlide=new SmoothScroller(threadScroll);
            threadIntroDone=false;
            var feedScroll=threadScroll;
            var glide=threadGlide;
            threadScroll.PreviewMouseWheel+=delegate(object sender,MouseWheelEventArgs e) {
                // Attachment lists inside a bubble keep their own wheel scrolling.
                for (var node=e.OriginalSource as DependencyObject;node!=null && node!=feedScroll;
                    node=node is System.Windows.Media.Visual ? System.Windows.Media.VisualTreeHelper.GetParent(node) : LogicalTreeHelper.GetParent(node))
                    if (node is JournalItemsList) return;
                double step=SystemParameters.WheelScrollLines<0 ? feedScroll.ViewportHeight : Math.Max(1,SystemParameters.WheelScrollLines)*20;
                glide.By(-e.Delta*step/120);
                e.Handled=true;
            };
            threadScroll.ScrollChanged+=delegate(object sender,ScrollChangedEventArgs e) {
                if(e.OriginalSource==threadScroll) GreyFeedScrolled(e.VerticalChange);
                if(e.OriginalSource!=threadScroll || threadPainting) return;
                if(e.VerticalChange<0 && threadStart>0 && threadScroll.VerticalOffset<=1)
                    PaintThread(false,-1);
                else if(e.VerticalChange>0 && threadStart+ThreadPageSize<threadHistory.Count &&
                    threadScroll.ScrollableHeight-threadScroll.VerticalOffset<=1)
                    PaintThread(false,1);
                ScheduleThreadReads();
            };
            var pane=threadPane;
            Window host=null;
            EventHandler activated=delegate {if(pane==threadPane) ScheduleThreadReads();};
            pane.Loaded+=delegate {
                host=Window.GetWindow(pane);
                if(host!=null) host.Activated+=activated;
                RefreshConversation();
                ScheduleThreadReads();
            };
            pane.Unloaded+=delegate {
                if(host!=null) host.Activated-=activated;
                host=null;
            };
            pane.IsVisibleChanged+=delegate {if(pane==threadPane && pane.IsVisible) ScheduleThreadReads();};
            return threadPane;
        }

        static string ThreadDayLabel(DateTime day,DateTime today) {
            if(day==today) return "Сьогодні";
            if((today-day).Days==1) return "Вчора";
            return day.ToString("dd.MM.yyyy",CultureInfo.InvariantCulture);
        }

        void RefreshThreadDays(DateTime today) {
            if(today==threadToday) return;
            threadToday=today;
            foreach(var pair in threadDays) pair.Value.Text=ThreadDayLabel(pair.Key,today);
        }

        public async void RefreshConversation() {
            if(threadPane==null || journalDragging || composerExit) return;
            RefreshThreadDays(DateTime.Today);
            var pane=threadPane;
            string peer=ConversationId ?? "";
            if(peer!=threadPeer) {
                threadPeer=peer; threadError.Text="";
                if(typingStatus!=null) RefreshTypingStatus();
                PaintThread(true);
            }
            if(threadLoading) return;
            threadLoading=true;
            try {
                string revision=JournalRevision();
                string progressPath=Path.Combine(Root,"incoming-progress.json");
                string progressVersion=File.GetLastWriteTimeUtc(progressPath).Ticks.ToString(CultureInfo.InvariantCulture);
                if(revision!=threadRevision) {
                    // A missed reply or another journal reader invalidates the token.
                    // The bridge then supplies a complete snapshot instead of a delta.
                    var token=historyToken;
                    var previous=threadMessages;
                    var snapshot=await ComposerWork(delegate {
                        var data=String.IsNullOrEmpty(token) ? Call("ConversationSnapshot") : Call("ConversationChanges",token);
                        var updates=DetailRows(data,"messages").Select(row=>new ThreadMessage(row)).ToList();
                        if(ComposerFlag(data,"delta")) {
                            var changed=new HashSet<string>(updates.Select(m=>m.Entry.Id),StringComparer.Ordinal);
                            foreach(var row in DetailRows(data,"removed")) changed.Add(Detail(row,"id"));
                            updates.AddRange(previous.Where(m=>!changed.Contains(m.Entry.Id)));
                        }
                        return new {
                            Token=Detail(data,"revision"),
                            Messages=updates
                                .OrderBy(m=>m.Entry.Time).ThenBy(m=>m.Entry.Id,StringComparer.Ordinal).ToList(),
                            Conversations=DetailRows(data,"conversations").ToList()
                        };
                    });
                    if(pane!=threadPane || composerExit) return;
                    historyToken=snapshot.Token;
                    threadMessages=snapshot.Messages;
                    threadUnread.Clear();
                    foreach(var message in threadMessages.Where(m=>m.Entry.Unread && !m.Outgoing))
                        threadUnread[message.Thread]=ConversationUnreadCount(message.Thread)+1;
                    threadRevision=revision;
                    PaintThread(false);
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
                    threadProgressRevision=progressVersion;
                    if(SetThreadProgress(rows)) PaintThread(false);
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

        bool SetThreadProgress(List<Dictionary<string,object>> rows) {
            var next=new Dictionary<string,ThreadMessage>();
            foreach(var row in rows) {
                Guid uuid;
                string id=Detail(row,"id"), sender=Detail(row,"sender_id");
                if(!Guid.TryParseExact(id,"D",out uuid) || sender.Length==0) continue;
                string key="incoming-"+sender+"-"+id;
                ThreadMessage previous;
                var time=threadProgress.TryGetValue(key,out previous) ? previous.Entry.Time : DateTimeOffset.Now;
                var data=new Dictionary<string,object>(row);
                data["id"]=key;
                data["received"]=time.ToString("o",CultureInfo.InvariantCulture);
                if(Detail(data,"conversation_id").Length==0) data["conversation_id"]=sender;
                var message=new ThreadMessage(data) {Progress=row};
                message.Signature=new JavaScriptSerializer().Serialize(row);
                next[key]=message;
            }
            bool changed=next.Values.Any(m=>m.Thread==threadPeer &&
                (!threadProgress.ContainsKey(m.Entry.Id) || threadProgress[m.Entry.Id].Signature!=m.Signature)) ||
                threadProgress.Values.Any(m=>m.Thread==threadPeer && (!next.ContainsKey(m.Entry.Id) || next[m.Entry.Id].Thread!=threadPeer));
            threadProgress=next;
            return changed;
        }

        List<ThreadMessage> SelectedThread() {
            var raw=SelectedThreadRaw();
            // Folded tapbacks have no card. Index unread ones once, outside the scroll path.
            threadUnreadReactions.Clear();
            string target,emoji; bool remove;
            foreach(var m in raw)
                if(m.Entry.Unread && !m.Outgoing && ParseReaction(m.Entry.RawText,out target,out emoji,out remove))
                    threadUnreadReactions.Add(m.Entry.Id);
            return FoldReactions(raw);
        }

        List<ThreadMessage> SelectedThreadRaw() {
            var messages=threadMessages.Where(m=>threadPeer!="" && String.Equals(m.Thread,threadPeer,StringComparison.OrdinalIgnoreCase)).ToList();
            var received=new HashSet<string>(messages.Where(m=>!m.Outgoing).Select(m=>m.Entry.Id));
            return messages.Concat(threadProgress.Values.Where(m=>m.Thread==threadPeer && !received.Contains(Detail(m.Progress,"id"))))
                .OrderBy(m=>m.Entry.Time).ThenBy(m=>m.Entry.Id,StringComparer.Ordinal).ToList();
        }

        void PaintThread(bool switched,int direction=0,int jumpIndex=-1) {
            if(threadPainting) return;
            threadPainting=true;
            try { LayoutThread(switched,direction,jumpIndex); }
            finally { threadPainting=false; }
        }

        void LayoutThread(bool switched,int direction,int jumpIndex) {
            // Moving the window reuses the folded snapshot. Only data changes reselect history.
            bool jumping=jumpIndex>=0;
            bool paging=direction!=0 || jumping;
            var previous=threadHistory;
            var messages=paging ? previous : SelectedThread();
            if(switched) { threadIntroDone=false; GreyEnterThread(); }
            bool bottom=!paging && (switched || (threadStart+ThreadPageSize>=previous.Count &&
                threadScroll.ScrollableHeight-threadScroll.VerticalOffset<2));
            bool animate=threadIntroDone && bottom && Motion.Enabled;
            var fresh=new List<ThreadCard>();
            int last=Math.Max(0,messages.Count-ThreadPageSize);
            int start=jumping ? jumpIndex-ThreadPageSize/2 : bottom ? last : threadStart+direction*(ThreadPageSize/2);
            string anchorId=null;
            double anchorY=0;
            if(!bottom && !jumping) {
                // Use layout coordinates so entrance transforms cannot distort the correction.
                // Keep the same relative slot on refresh even if rows before it disappeared.
                int slot=0;
                foreach(var candidate in threadFeed.Children.OfType<ThreadCard>()) {
                    double top=VisualTreeHelper.GetOffset(candidate).Y;
                    string id=((ThreadMessage)candidate.Tag).Entry.Id;
                    if(top+candidate.ActualHeight+threadFeed.Margin.Top>threadScroll.VerticalOffset) {
                        int index=paging ? threadStart+slot : messages.FindIndex(m=>m.Entry.Id==id);
                        if(index>=0) {
                            anchorId=id;
                            anchorY=top-threadScroll.VerticalOffset;
                            if(!paging) start=index-slot;
                            break;
                        }
                    }
                    slot++;
                }
            }
            threadHistory=messages;
            UpdatePins(messages);
            threadStart=Math.Max(0,Math.Min(last,start));
            var visible=messages.GetRange(threadStart,Math.Min(ThreadPageSize,messages.Count-threadStart));
            var keep=new HashSet<string>(visible.Select(m=>m.Entry.Id));
            foreach(string id in threadCards.Keys.Where(id=>!keep.Contains(id)).ToArray()) {
                threadFeed.Children.Remove(threadCards[id]); threadCards.Remove(id);
            }
            var days=new HashSet<DateTime>();
            int position=0;
            foreach(var m in visible) {
                DateTime day=m.Entry.Time.LocalDateTime.Date;
                if(m.Entry.Time!=default(DateTimeOffset) && days.Add(day)) {
                    TextBlock separator;
                    if(!threadDays.TryGetValue(day,out separator)) {
                        separator=JournalId(JournalLabel(ThreadDayLabel(day,threadToday),Ink),"ConversationDay");
                        separator.FontSize=12; separator.FontWeight=FontWeights.SemiBold;
                        // Day marker as a small floating glass pill, not a flat label.
                        new Border {Child=separator,HorizontalAlignment=HorizontalAlignment.Center,Margin=new Thickness(0,10,0,6),
                            Padding=new Thickness(12,3,12,4),CornerRadius=new CornerRadius(12),BorderThickness=new Thickness(1),
                            Background=SystemParameters.HighContrast ? SystemColors.WindowBrush : (Brush)new LinearGradientBrush(Color.FromArgb(225,255,255,255),Color.FromArgb(170,200,232,252),90),
                            BorderBrush=SystemParameters.HighContrast ? SystemColors.WindowTextBrush : (Brush)new SolidColorBrush(Color.FromArgb(235,255,255,255))};
                        threadDays.Add(day,separator);
                    }
                    PlaceThreadElement((UIElement)separator.Parent,position++);
                }
                ThreadCard card;
                if(!threadCards.TryGetValue(m.Entry.Id,out card) || ((ThreadMessage)card.Tag).ContentSignature!=m.ContentSignature) {
                    bool rebuilt=card!=null;
                    if(rebuilt) threadFeed.Children.Remove(card);
                    card=ThreadBubble(m); threadCards[m.Entry.Id]=card;
                    if(animate && !rebuilt && !previous.Exists(old=>old.Entry.Id==m.Entry.Id)) fresh.Add(card);
                }
                else if(((ThreadMessage)card.Tag).Signature!=m.Signature) UpdateThreadBubble(card,m);
                else card.Tag=m;
                ApplyReactionBadge(card,m);
                PlaceThreadElement(card,position++);
            }
            foreach(var obsolete in threadDays.Keys.Where(day=>!days.Contains(day)).ToArray()) {
                threadFeed.Children.Remove((UIElement)threadDays[obsolete].Parent); threadDays.Remove(obsolete);
            }
            bool hasPeer=!String.IsNullOrEmpty(threadPeer);
            threadFrame.Visibility=hasPeer ? Visibility.Visible : Visibility.Collapsed;
            threadHint.Text=threadPeer=="" ? "Оберіть розмову" : threadRevision==null ? "Завантаження…" : "Ще немає повідомлень";
            bool loading=hasPeer && threadPeer!="" && threadRevision==null && messages.Count==0;
            bool empty=hasPeer && threadPeer!="" && !loading && messages.Count==0;
            threadHint.Visibility=hasPeer && messages.Count==0 && !loading && !empty ? Visibility.Visible : Visibility.Collapsed;
            if (empty && threadEmpty.Visibility!=Visibility.Visible) { threadEmpty.Visibility=Visibility.Visible; Motion.Appear(threadEmpty,0.9,0,12,new Point(0.5,0.6),320,true,true); }
            else if (!empty) threadEmpty.Visibility=Visibility.Collapsed;
            ShowThreadSkeleton(loading);
            ThreadCard anchor;
            if(bottom) threadScroll.ScrollToEnd();
            else if(anchorId!=null && threadCards.TryGetValue(anchorId,out anchor)) {
                threadScroll.UpdateLayout();
                double offset=VisualTreeHelper.GetOffset(anchor).Y-anchorY;
                if(Math.Abs(offset-threadScroll.VerticalOffset)>0.01)
                    threadScroll.ScrollToVerticalOffset(offset);
            }
            if(!threadIntroDone) {
                // A conversation coming into view fades in as one surface. Only later arrivals get their own entrance.
                if(visible.Count>0) {
                    var cards=threadFeed.Children.OfType<FrameworkElement>().ToList();
                    Motion.Cascade(cards,element=>{ var c=element as ThreadCard; return c!=null && ((ThreadMessage)c.Tag).Outgoing; });
                }
                threadIntroDone=visible.Count>0 || threadRevision!=null;
            } else if(fresh.Count>0) {
                foreach(var card in fresh) Motion.Pop(card,((ThreadMessage)card.Tag).Outgoing);
                foreach(var card in fresh) PlayTextEffect(threadLayers,((ThreadMessage)card.Tag).Entry.Text);
                foreach(var card in fresh) GreyNoticeMessage(card,((ThreadMessage)card.Tag).Outgoing);
                if(bottom) {
                    threadScroll.UpdateLayout();
                    Motion.Settle(threadFeed,Math.Min(120,fresh.Sum(card=>card.ActualHeight+card.Margin.Top+card.Margin.Bottom)));
                }
            }
            ScheduleThreadReads();
        }

        // Loading placeholders: soft glass bubbles in a chat-like rhythm, breathing until the conversation arrives.
        FrameworkElement ThreadSkeleton() {
            var stack=new StackPanel {VerticalAlignment=VerticalAlignment.Bottom,Margin=new Thickness(18,10,18,14),IsHitTestVisible=false,Visibility=Visibility.Collapsed,Opacity=0};
            var shapes=new[] { new[]{0,210,44}, new[]{1,150,40}, new[]{0,280,62}, new[]{1,240,44}, new[]{0,120,40}, new[]{1,190,44} };
            int i=0;
            foreach (var s in shapes) {
                bool mine=s[0]==1;
                var bubble=new Border {Width=s[1],Height=s[2],Margin=new Thickness(0,0,0,10),CornerRadius=new CornerRadius(16,16,mine ? 5 : 16,mine ? 16 : 5),
                    HorizontalAlignment=mine ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                    Background=SystemParameters.HighContrast ? SystemColors.ControlBrush : (Brush)new LinearGradientBrush(Color.FromArgb(mine ? (byte)150 : (byte)170,mine ? (byte)120 : (byte)255,mine ? (byte)180 : (byte)255,255),Color.FromArgb(mine ? (byte)110 : (byte)120,mine ? (byte)70 : (byte)215,mine ? (byte)140 : (byte)236,mine ? (byte)220 : (byte)252),90),
                    BorderBrush=new SolidColorBrush(Color.FromArgb(200,255,255,255)),BorderThickness=new Thickness(1)};
                var line=new Border {Height=8,Width=s[1]*0.62,CornerRadius=new CornerRadius(4),Margin=new Thickness(14,0,14,0),HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Center,
                    Background=new SolidColorBrush(Color.FromArgb(mine ? (byte)110 : (byte)90,mine ? (byte)255 : (byte)120,mine ? (byte)255 : (byte)170,mine ? (byte)255 : (byte)215))};
                bubble.Child=line;
                var pulse=new System.Windows.Media.Animation.DoubleAnimation(0.45,1,TimeSpan.FromMilliseconds(900)) {AutoReverse=true,RepeatBehavior=System.Windows.Media.Animation.RepeatBehavior.Forever,
                    BeginTime=TimeSpan.FromMilliseconds(i*120),EasingFunction=new System.Windows.Media.Animation.SineEase {EasingMode=System.Windows.Media.Animation.EasingMode.EaseInOut}};
                bubble.Opacity=0.45; bubble.Tag=pulse;
                stack.Children.Add(bubble); i++;
            }
            return stack;
        }

        // Empty conversation: a centred glass card with a colour emoji, instead of a bare label in the corner.
        FrameworkElement ThreadEmptyState() {
            var card=new Border {HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center,Padding=new Thickness(28,20,28,22),
                CornerRadius=new CornerRadius(22),BorderThickness=new Thickness(1.2),IsHitTestVisible=false,Visibility=Visibility.Collapsed,
                Background=SystemParameters.HighContrast ? SystemColors.WindowBrush : (Brush)new LinearGradientBrush(Color.FromArgb(215,255,255,255),Color.FromArgb(150,214,238,255),90),
                BorderBrush=SystemParameters.HighContrast ? SystemColors.WindowTextBrush : (Brush)new SolidColorBrush(Color.FromArgb(240,255,255,255)),
                Effect=new System.Windows.Media.Effects.DropShadowEffect {Color=Color.FromRgb(30,90,150),Opacity=0.18,BlurRadius=24,ShadowDepth=4,Direction=270}};
            var stack=new StackPanel {HorizontalAlignment=HorizontalAlignment.Center};
            var art=CachedEmojiArt("💬");
            if (art!=null) { var icon=new Image {Source=art,Width=48,Height=48,Margin=new Thickness(0,0,0,10),HorizontalAlignment=HorizontalAlignment.Center}; RenderOptions.SetBitmapScalingMode(icon,BitmapScalingMode.HighQuality); stack.Children.Add(icon); }
            stack.Children.Add(new TextBlock {Text="Ще немає повідомлень",FontSize=17,FontWeight=FontWeights.SemiBold,Foreground=Ink,HorizontalAlignment=HorizontalAlignment.Center});
            stack.Children.Add(new TextBlock {Text="Напишіть перше — воно з'явиться тут",FontSize=13,Margin=new Thickness(0,4,0,0),Foreground=Muted,HorizontalAlignment=HorizontalAlignment.Center});
            card.Child=stack;
            return card;
        }

        void ShowThreadSkeleton(bool on) {
            var skeleton=threadSkeleton; if (skeleton==null) return;
            bool shown=skeleton.Visibility==Visibility.Visible;
            if (on==shown) return;
            var panel=(StackPanel)skeleton;
            if (on) {
                skeleton.Visibility=Visibility.Visible;
                foreach (Border b in panel.Children) b.BeginAnimation(UIElement.OpacityProperty,Motion.Enabled ? (System.Windows.Media.Animation.AnimationTimeline)b.Tag : null);
                skeleton.BeginAnimation(UIElement.OpacityProperty,new System.Windows.Media.Animation.DoubleAnimation(1,TimeSpan.FromMilliseconds(Motion.Enabled ? 180 : 0)));
            } else {
                var fade=new System.Windows.Media.Animation.DoubleAnimation(0,TimeSpan.FromMilliseconds(Motion.Enabled ? 160 : 0));
                fade.Completed+=delegate { if (skeleton.Opacity<0.01) { skeleton.Visibility=Visibility.Collapsed; foreach (Border b in panel.Children) b.BeginAnimation(UIElement.OpacityProperty,null); } };
                skeleton.BeginAnimation(UIElement.OpacityProperty,fade);
            }
        }

        void PlaceThreadElement(UIElement element,int position) {
            if(threadFeed.Children.Count>position && threadFeed.Children[position]==element) return;
            threadFeed.Children.Remove(element); threadFeed.Children.Insert(position,element);
        }

        sealed class ThreadCard : Border {
            public TextBlock Sender, Stamp;
            public StackPanel Receipts;
            public Grid ReactionHost;
            readonly Dictionary<string,TransferIndicator> indicators=new Dictionary<string,TransferIndicator>();

            // A finished transfer keeps its capsule only if it was watched live; history shows just the file.
            public bool HasIndicator(string peer) { return indicators.ContainsKey(peer); }
            public TransferIndicator TakeIndicator(string peer,double size) {
                TransferIndicator indicator;
                if(!indicators.TryGetValue(peer,out indicator)) {
                    indicator=new TransferIndicator(size);
                    indicators.Add(peer,indicator);
                }
                var previous=indicator.Parent as Panel;
                if(previous!=null) previous.Children.Remove(indicator);
                return indicator;
            }
        }

        void UpdateThreadBubble(ThreadCard card,ThreadMessage message) {
            var entry=message.Entry;
            card.Tag=message;
            bool group=message.Thread=="all";
            card.Sender.Text=group ? (message.Outgoing ? "Ви" : entry.Sender) : "";
            card.Sender.Visibility=group ? Visibility.Visible : Visibility.Collapsed;
            card.BorderBrush=entry.Unread ? Accent : JournalEdge;
            card.Stamp.Text=entry.Time==default(DateTimeOffset) ? "" : entry.Time.LocalDateTime.ToString("HH:mm",CultureInfo.InvariantCulture);
            card.Stamp.ToolTip=null; AutomationProperties.SetHelpText(card.Stamp,"");
            card.Receipts.Children.Clear();
            var meta=ThreadMeta(message.Outgoing);
            if(message.Progress!=null) {
                var transfer=new IncomingTransfer(message.Progress);
                var description=transfer.Description;
                var progress=new StackPanel();
                var indicator=card.TakeIndicator("",42);
                indicator.Margin=new Thickness(0,0,8,0);
                indicator.Update(transfer.Completed,transfer.Total,transfer.Confirmed,false,transfer.Filename);
                progress.Children.Add(indicator);
                progress.Children.Add(JournalLabel(description,Ink));
                AddThreadBar(progress,message.Progress,description,false);
                card.Receipts.Children.Add(progress);
            }
            bool showRecipient=group || message.Targets.Length>1 || entry.States.Length>1;
            bool mediaOnly=entry.Items.Length>0 ? entry.Items.All(HistoryImage) : IsPreviewImage(entry.File);
            string transferName=mediaOnly ? "Зображення" : entry.Items.Length==1 ? entry.Items[0].Name :
                entry.Items.Length>1 ? "Вкладення ("+entry.Items.Length+")" : entry.File;
            foreach(var target in message.Targets)
                AddThreadReceipt(card,entry.Id,target,showRecipient,message.Outgoing,entry.Items.Length>0 || entry.File.Length>0,transferName,mediaOnly);
            if(message.Targets.Length==0 && entry.States.Length>0) {
                var statuses=entry.States.Select(state=>{
                    int separator=state.IndexOf(" — ",StringComparison.Ordinal);
                    string prefix=showRecipient && separator>=0 ? state.Substring(0,separator+3) : "";
                    string label=separator<0 ? state : state.Substring(separator+3);
                    if(label=="доставлено") label="✓✓ "+label;
                    else if(label=="очікує") label="✓ "+label;
                    return prefix+label;
                }).ToArray();
                if(!showRecipient && statuses.Length==1 && (statuses[0]=="✓✓ доставлено" || statuses[0]=="✓ очікує"))
                    card.Stamp.Text=card.Stamp.Text+"  "+statuses[0].Split(' ')[0];
                else card.Receipts.Children.Add(JournalId(JournalLabel(String.Join(Environment.NewLine,statuses),meta),"TargetStatus"));
            }
            if(message.Outgoing && !mediaOnly && entry.Items.All(item=>!item.Size.HasValue)) {
                var completed=message.Targets.FirstOrDefault(target=>Detail(target,"state")=="delivered" && Detail(target,"file_total").Length>0);
                long total;
                if(Int64.TryParse(Detail(completed,"file_total"),out total) && total>=0)
                    card.Receipts.Children.Add(JournalId(JournalLabel(FormatByteSize(total,"0.##"),meta),"AttachmentSize"));
            }
            if(message.CanRecover && message.Outgoing && entry.Id.StartsWith("sent-",StringComparison.Ordinal)) {
                var recover=JournalId(ActionButton("Повторити надсилання",delegate {RecoverConversationDraft(entry.Id.Substring(5));}),"RecoverDraft");
                recover.HorizontalAlignment=HorizontalAlignment.Left;
                card.Receipts.Children.Add(recover);
            }
        }

        ThreadCard ThreadBubble(ThreadMessage message) {
            var entry=message.Entry;
            var stack=new StackPanel();
            var layers=new Grid(); layers.Children.Add(stack);
            var card=JournalId(new ThreadCard {Child=layers,MaxWidth=580,
                HorizontalAlignment=message.Outgoing ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                Margin=message.Outgoing ? new Thickness(34,5,0,5) : new Thickness(0,5,34,5),
                CornerRadius=message.Outgoing ? new CornerRadius(17,17,6,17) : new CornerRadius(6,17,17,17),
                Padding=new Thickness(15,9,15,11),
                Background=message.Outgoing ? JournalCobalt : JournalOpal,
                BorderThickness=new Thickness(1)},entry.Id);
            var stamp=card.Stamp=JournalId(JournalLabel("",ThreadMeta(message.Outgoing)),"MessageTime"); stamp.FontSize=12; stamp.Margin=new Thickness(0,3,0,0);
            stamp.HorizontalAlignment=HorizontalAlignment.Right;
            var sender=card.Sender=JournalId(JournalLabel("",ThreadInk(message.Outgoing)),"MessageSender");
            sender.FontWeight=FontWeights.SemiBold; stack.Children.Add(sender);
            AddMessageContext(stack,message);
            if(entry.Text.Length>0 || entry.MissingText) {
                var body=JournalId(JournalBody(entry.MissingText ? "Текст не збережено" : entry.Text.TrimEnd()),"MessageBody");
                body.Foreground=ThreadInk(message.Outgoing);
                body.Margin=new Thickness(0,4,0,2); stack.Children.Add(body);
                var link=LinkCard(entry.Text);
                if(link!=null) stack.Children.Add(link);
            }
            if(entry.Items.Length>0) {
                stack.Children.Add(JournalFiles(entry,false));
            }
            else if(message.Outgoing && entry.File.Length>0) stack.Children.Add(JournalLabel(entry.File,ThreadInk(true)));
            card.Receipts=new StackPanel(); stack.Children.Add(card.Receipts);
            if (entry.Anonymous) {
                const string label="Надіслано анонімно";
                var footer=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Right};
                var badge=JournalId(new Border {Child=IncognitoIcon(ThreadMeta(message.Outgoing),15),
                    Background=Brushes.Transparent,Margin=new Thickness(0,3,5,0),ToolTip=label},"AnonymousMessageIcon");
                AutomationProperties.SetName(badge,label);
                footer.Children.Add(badge);
                footer.Children.Add(stamp);
                stack.Children.Add(footer);
            } else stack.Children.Add(stamp);
            // Tapback badge rides on the bubble's top corner, half outside it, like iMessage.
            card.ReactionHost=new Grid {VerticalAlignment=VerticalAlignment.Top,
                HorizontalAlignment=message.Outgoing ? HorizontalAlignment.Left : HorizontalAlignment.Right,
                Margin=message.Outgoing ? new Thickness(-30,-30,0,0) : new Thickness(0,-30,-30,0)};
            layers.Children.Add(card.ReactionHost);
            WireTapbacks(card);
            UpdateThreadBubble(card,message);
            return card;
        }

        static ProgressBar ThreadBar(Dictionary<string,object> row) {
            long done,total;
            Int64.TryParse(Detail(row,"file_bytes"),out done);
            Int64.TryParse(Detail(row,"file_total"),out total);
            // Keep the RangeValue automation surface, but let the compact indicator and
            // status text carry the visual progress instead of stacking a second bar.
            return JournalId(new ProgressBar {Minimum=0,Maximum=Math.Max(1,total),Value=Math.Max(0,Math.Min(total,done)),
                IsIndeterminate=total<=0,Height=1,Opacity=0,Margin=new Thickness(0,0,0,0)},"TransferProgress");
        }

        void AddThreadBar(StackPanel stack,Dictionary<string,object> row,string description,bool outgoing) {
            var bar=ThreadBar(row); bar.Foreground=SystemParameters.HighContrast ? SystemColors.HighlightBrush : outgoing ? JournalTransferTint : JournalCobalt;
            bar.Background=SystemParameters.HighContrast ? SystemColors.ControlBrush : outgoing ? Accent : JournalTrack;
            bar.BorderThickness=new Thickness(0);
            AutomationProperties.SetName(bar,description); stack.Children.Add(bar);
        }

        void AddThreadReceipt(ThreadCard card,string id,Dictionary<string,object> target,bool showRecipient,bool outgoing,bool hasFile,string fileName,bool mediaOnly) {
            var stack=card.Receipts;
            string peer=Detail(target,"id"), name=ComposerTargetName(target);
            string state=Detail(target,"state");
            bool read=state=="delivered" && ComposerFlag(target,"read");
            string label=read ? "✓✓ прочитано" : ComposerReceiptText(target);
            var status=JournalId(JournalLabel((showRecipient ? name+" · " : "")+label,ThreadMeta(outgoing)),"TargetStatus");
            status.FontSize=12; status.Margin=new Thickness(0,4,0,0);
            // A one-to-one message carries its state as quiet ticks beside the time, like any messenger;
            // words appear only for states that need attention (failed, cancelled, sending phases).
            string phaseNow=Detail(target,"file_phase");
            bool quiet=!showRecipient && (state=="delivered" || (state=="pending" && !hasFile && (phaseNow.Length==0 || phaseNow=="waiting")));
            if(quiet) {
                card.Stamp.Text+="  "+(read ? label : state=="delivered" ? "✓✓" : "✓");
                card.Stamp.ToolTip=label; AutomationProperties.SetHelpText(card.Stamp,label);
            }
            else stack.Children.Add(status);
            bool active=state=="pending" && Detail(target,"file_phase")!="cancelled" && Detail(target,"file_phase")!="canceled";
            bool hasTransfer=Detail(target,"file_total").Length>0 || Detail(target,"file_phase").Length>0;
            bool delivered=state=="delivered" && (hasTransfer || hasFile);
            if((active && hasTransfer) || (delivered && !mediaOnly && card.HasIndicator(peer))) {
                long done,total; Int64.TryParse(Detail(target,"file_bytes"),out done); Int64.TryParse(Detail(target,"file_total"),out total);
                var indicator=card.TakeIndicator(peer,34); indicator.Margin=new Thickness(0,4,0,0);
                indicator.Update(done,total,delivered,outgoing,fileName); stack.Children.Add(indicator);
                if(active) AddThreadBar(stack,target,status.Text,outgoing);
            }
            if(!id.StartsWith("sent-",StringComparison.Ordinal) || peer.Length==0) return;
            if(active && ComposerFlag(target,"can_cancel")) {
                var actions=new WrapPanel {Margin=new Thickness(0,4,0,0)};
                if(phaseNow!="saving" && phaseNow!="receipt") {
                    bool paused=phaseNow=="paused";
                    AddThreadAction(actions,paused ? "Продовжити" : "Пауза",paused ? "airdrop-resume" : "airdrop-pause",
                        id.Substring(5),peer,name,(paused ? "ResumeTransfer" : "PauseTransfer")+peer,outgoing);
                }
                AddThreadAction(actions,"Скасувати","composer-cancel",id.Substring(5),peer,name,"CancelTransfer"+peer,outgoing);
                stack.Children.Add(actions);
            }
            if(ComposerFlag(target,"can_retry"))
                AddThreadAction(stack,"Повторити","composer-retry",id.Substring(5),peer,name,"Retry"+peer,outgoing);
        }

        void AddThreadAction(Panel stack,string caption,string action,string uuid,string peer,string name,string automationId,bool outgoing) {
            Button button=null;
            button=JournalId(ActionButton(caption,async delegate {
                button.IsEnabled=false;
                try {
                    await ComposerWork(delegate {return Call(action,uuid,peer);});
                    threadRevision=null; RefreshConversation();
                } catch(Exception ex) {threadError.Text=ex.GetBaseException().Message;}
                finally {button.IsEnabled=true;}
            }),automationId);
            JournalActionFace(button);
            if(outgoing && !SystemParameters.HighContrast) button.Background=JournalOpal;
            AutomationProperties.SetName(button,caption+" · "+name);
            if(stack is WrapPanel) {
                button.Margin=new Thickness(0,0,5,2);
                button.Padding=new Thickness(12,3,12,3);
            }
            button.HorizontalAlignment=HorizontalAlignment.Left; stack.Children.Add(button);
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
            if(threadMarking || composerExit || showingMap || threadPeer!=ConversationId || !pane.IsVisible || window==null || !window.IsActive ||
                window.WindowState==WindowState.Minimized || threadScroll.ViewportHeight<=0) return;
            var ids=new List<string>();
            foreach(var card in threadCards.Values) {
                var m=(ThreadMessage)card.Tag;
                if(m.Thread!=threadPeer || !m.Entry.Unread || m.Outgoing || !card.IsVisible || card.Opacity<=0 ||
                    card.ActualHeight<=0 || card.ActualWidth<=0) continue;
                var bounds=card.TransformToAncestor(threadScroll).TransformBounds(new Rect(card.RenderSize));
                bounds.Intersect(new Rect(0,0,threadScroll.ViewportWidth,threadScroll.ViewportHeight));
                if(!bounds.IsEmpty && bounds.Width>0 && bounds.Height>0) ids.Add(m.Entry.Id);
            }
            ids.AddRange(threadUnreadReactions);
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
