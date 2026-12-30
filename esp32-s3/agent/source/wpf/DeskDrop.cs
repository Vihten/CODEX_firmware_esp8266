using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using System.Windows.Input;
using System.Windows.Media;
using Microsoft.Win32;

namespace OfficeChat {
    partial class ChatApp {
        // The preview owns its own sources and a snapshot of the chosen binding.
        // Neither the ordinary draft nor the current set of checked desks is a recipient.
        sealed class DeskTransfer {
            public readonly List<ComposerSeat> Targets=new List<ComposerSeat>();
            readonly ChatApp owner;
            public ComposerSource[] Files;
            public bool Sending,Quick;
            public string Error;
            public DeskTransfer(ChatApp app) {owner=app;}

            // OfficeMap reports a checked binding or null for an unchecked button.
            // A refresh can invalidate a pin, but must never silently shrink the group.
            public ComposerSeat To {
                get {return Targets.FirstOrDefault();}
                set {
                    Quick=false;
                    Error=null;
                    if(value==null) {
                        var uncheckedDesk=owner.mapDesks.FirstOrDefault(d=>d.Button.IsChecked==false && d.Button.IsEnabled &&
                            owner.CanTargetDesk(d) && Targets.Any(t=>SameDesk(t,d.Binding)));
                        if(uncheckedDesk!=null) Targets.RemoveAll(t=>SameDesk(t,uncheckedDesk.Binding));
                    } else if(!Targets.Any(t=>t.Id==value.Id || t.Name==value.Name)) {
                        Targets.Add(value);
                    }
                }
            }
        }
        DeskTransfer deskDrop;
        Button deskPick, deskConfirm, deskCancel;
        TextBlock deskTitle, deskSubtitle, deskSummary;
        CheckBox deskOffline;
        Button deskClear;
        readonly DispatcherTimer deskGrace=new DispatcherTimer {Interval=TimeSpan.FromSeconds(1)};
        int deskSeconds;
        Border deskCue;
        const int AirDropDelay=5;
        bool FastAirDrop {get{return !File.Exists(Path.Combine(Root,"airdrop-confirm"));}}
        Border deskActions;
        StackPanel deskItems;
        string deskDelivery, deskRecipient, deskNotice;
        DateTime deskNoticeUntil;
        bool deskPublishing;

        void BuildDeskHeader(DockPanel header) {
            deskPick=ActionButton("AirDrop",delegate {
                var picker=new OpenFileDialog {Title="AirDrop · Виберіть файли",Multiselect=true,CheckFileExists=true};
                if (picker.ShowDialog(composerWindow)==true) PrepareDeskDrop(null,picker.FileNames);
            });
            ComposerId(deskPick,"DeskDropPick");
            deskPick.ContentTemplate=ComposerActionFace("M8 20 A10 10 0 1 1 16 20 M9 16 A6 6 0 1 1 15 16 M12 14 L8 21 H16 Z");
            deskPick.ToolTip="Виберіть файли або перетягніть їх на стіл колеги";
            deskPick.Background=AeroTheme.Pearl;
            deskPick.MinHeight=34;
            deskPick.Padding=new Thickness(10,3,10,3);
            DockPanel.SetDock(deskPick,Dock.Right);
            header.Children.Add(deskPick);
            var lines=new StackPanel {VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,6,0)};
            deskTitle=ComposerLabel("",Ink);
            deskTitle.FontWeight=FontWeights.SemiBold;
            deskSubtitle=ComposerLabel("",Muted);
            deskSubtitle.FontSize=13;
            foreach(var text in new[]{deskTitle,deskSubtitle}) {
                text.TextWrapping=TextWrapping.NoWrap;
                text.TextTrimming=TextTrimming.CharacterEllipsis;
                lines.Children.Add(text);
            }
            header.Children.Add(lines);
            officeMap.AddHandler(UIElement.PreviewDragLeaveEvent,new DragEventHandler(delegate {ShowDeskCue(null);}),true);
            deskGrace.Tick+=delegate {
                if(!CanQuickSend()) {StopDeskGrace();UpdateDeskHeader();return;}
                if(--deskSeconds>0) {UpdateDeskHeader();return;}
                PublishDeskDrop(true);
            };
            composerWindow.Deactivated+=delegate {StopDeskGrace();UpdateDeskHeader();};
            composerWindow.PreviewKeyDown+=delegate(object sender,KeyEventArgs e) {
                if(showingMap && e.Key==Key.V && Keyboard.Modifiers==ModifierKeys.Control && ClipboardHasAttachment()) {
                    e.Handled=true;
                    if(!e.IsRepeat && deskDrop==null && !deskPublishing && !composerBusy) {
                        try {PasteDeskAttachment(Clipboard.GetDataObject());}
                        catch(Exception ex) {composerStatus.Text=ex.GetBaseException().Message;}
                    }
                    return;
                }
                if(e.Key==Key.Escape && deskDrop!=null && !deskDrop.Sending) {
                    e.Handled=true;
                    CancelDeskDrop();
                }
            };
        }

        Border BuildDeskActions() {
            var panel=new DockPanel();
            deskActions=new Border {Child=panel,Background=AeroTheme.Ice,CornerRadius=new CornerRadius(16),
                BorderBrush=opticalEdge,BorderThickness=new Thickness(1),Padding=new Thickness(10,8,10,7),
                Margin=new Thickness(2),Visibility=Visibility.Collapsed};
            DockPanel.SetDock(deskActions,Dock.Bottom);
            var actions=new WrapPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Right,
                Margin=new Thickness(0,5,0,0)};
            DockPanel.SetDock(actions,Dock.Bottom);
            panel.Children.Add(actions);
            deskClear=ComposerLink("Скинути вибір",delegate {
                if(deskDrop==null || deskDrop.Sending) return;
                StopDeskGrace();
                deskDrop.Targets.Clear();
                deskDrop.Error=null;
                UpdateComposerControls();
            });
            ComposerId(deskClear,"DeskDropClear");
            actions.Children.Add(deskClear);
            deskCancel=ActionButton("Скасувати",CancelDeskDrop);
            deskConfirm=ActionButton("Надіслати",SendDeskDrop);
            ComposerId(deskCancel,"DeskDropCancel");
            ComposerId(deskConfirm,"DeskDropSend");
            deskCancel.Background=AeroTheme.Pearl;
            deskConfirm.Background=AeroTheme.Lagoon;
            deskConfirm.Foreground=OnAccent;
            foreach(var button in new[]{deskCancel,deskConfirm}) {
                button.Margin=new Thickness(4,0,4,0);
                button.Padding=new Thickness(14,3,14,3);
                button.Template=ComposerTemplate(typeof(Button),20,false,button==deskConfirm);
                actions.Children.Add(button);
            }
            deskSummary=ComposerLabel("",Ink);
            deskSummary.TextWrapping=TextWrapping.Wrap;
            deskSummary.Margin=new Thickness(5,0,5,3);
            ComposerId(deskSummary,"DeskDropSummary");
            DockPanel.SetDock(deskSummary,Dock.Top);
            panel.Children.Add(deskSummary);
            deskOffline=new CheckBox {Foreground=Ink,Margin=new Thickness(5,3,5,2)};
            ComposerId(deskOffline,"DeskDropOffline");
            deskOffline.Click+=delegate {UpdateDeskHeader();};
            DockPanel.SetDock(deskOffline,Dock.Bottom);
            panel.Children.Add(deskOffline);
            deskItems=new StackPanel();
            panel.Children.Add(new ScrollViewer {Content=deskItems,MaxHeight=90,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled});
            return deskActions;
        }

        void ShowDeskFiles(ComposerSource[] files,string[] sizes) {
            for(int i=0;i<files.Length;i++) {
                var file=files[i];
                var row=new DockPanel {MinHeight=30,Margin=new Thickness(5,0,6,0)};
                var icon=ComposerIcon(file.Kind=="folder" ? MaterialIcons.Folder : MaterialIcons.File,17);
                icon.Stroke=Accent;
                icon.Margin=new Thickness(0,0,9,0);
                row.Children.Add(icon);
                var size=ComposerLabel(sizes[i],Muted);
                size.FontSize=13;
                size.Margin=new Thickness(8,0,0,0);
                DockPanel.SetDock(size,Dock.Right);
                row.Children.Add(size);
                var name=ComposerLabel(file.Name,Ink);
                name.TextWrapping=TextWrapping.NoWrap;
                name.TextTrimming=TextTrimming.CharacterEllipsis;
                name.ToolTip=file.Name;
                ToolTipService.SetIsEnabled(name,true);
                row.Children.Add(name);
                deskItems.Children.Add(row);
            }
        }

        static bool SameDesk(ComposerSeat a,ComposerSeat b) {
            return a!=null && b!=null && a.Id==b.Id && a.Pin==b.Pin && a.Name==b.Name;
        }

        string TransferStatusFor(ComposerSeat seat) {
            if(seat==null || edgeRoster==null || edgeRoster.Until<=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()) return "";
            var peer=edgeRoster.Trusted.FirstOrDefault(p=>SameDesk(p.Seat,seat));
            return peer==null ? "" : peer.TransferStatus;
        }

        // OfficeMap calls this hook for the animated catch before a preview, then for
        // checkbox input during a preview. Actual drop routing and the static check
        // use CanTargetDesk directly, including on remote and high-contrast desktops.
        bool CanDropOn(MapDesk desk) {
            return (deskDrop!=null || Motion.Enabled) && CanTargetDesk(desk);
        }

        bool CanTargetDesk(MapDesk desk) {
            var seat=desk.Binding;
            if(desk.Avatar==null || !desk.Button.IsVisible || !composerLoaded || !RosterActivityFresh ||
               seat==null || !seat.Eligible || !IsPeerId(seat.Id) || seat.Id==rosterSelfId) return false;
            string status=TransferStatusFor(seat);
            return status=="ready" || status=="unknown" || status=="offline";
        }

        bool MatchesDrop(MapDesk desk) {
            return CanTargetDesk(desk) && deskDrop.Targets.Any(t=>SameDesk(t,desk.Binding));
        }

        bool ValidDeskTargets(DeskTransfer drop) {
            return drop.Targets.Count>0 && drop.Targets.All(t=>mapDesks.Any(d=>SameDesk(t,d.Binding) && CanTargetDesk(d)));
        }

        bool CanQuickSend() {
            var drop=deskDrop;
            return drop!=null && drop.Quick && drop.Files!=null && drop.Targets.Count==1 &&
                !drop.Sending && !deskPublishing && !composerBusy && !composeAnonymous && !composerExit && !stopping &&
                showingMap && composerWindow.IsActive && composerWindow.IsVisible && composerWindow.WindowState!=WindowState.Minimized &&
                TransferStatusFor(drop.To)=="ready" && ValidDeskTargets(drop) && FastAirDrop;
        }

        void StopDeskGrace() {
            deskGrace.Stop();
            if(deskDrop!=null) deskDrop.Quick=false;
            deskSeconds=0;
        }

        ComposerSeat[] OfflineDesks(DeskTransfer drop) {
            return drop.Targets.Where(t=>TransferStatusFor(t)=="offline").ToArray();
        }

        bool SameOfflineDesks(ComposerSeat[] offline) {
            var shown=deskOffline.Tag as ComposerSeat[];
            return shown!=null && shown.Length==offline.Length && !offline.Where((t,i)=>!SameDesk(t,shown[i])).Any();
        }

        void UpdateDeskHeader() {
            if(deskActions==null || deskTitle==null) return;
            var drop=deskDrop;
            if(deskGrace.IsEnabled && !CanQuickSend()) StopDeskGrace();
            deskActions.Visibility=drop==null ? Visibility.Collapsed : Visibility.Visible;
            if(drop==null && deskItems.Children.Count>0) deskItems.Children.Clear();
            deskPick.Visibility=drop==null ? Visibility.Visible : Visibility.Collapsed;
            deskPick.IsEnabled=composerLoaded && !deskPublishing;
            if(drop==null) {
                deskOffline.IsChecked=false;
                bool notice=deskNotice!=null && DateTime.UtcNow<deskNoticeUntil;
                deskTitle.FontSize=notice ? 15 : 16;
                deskTitle.Text=notice ? deskNotice : "Оберіть отримувачів";
                deskSubtitle.Text=notice ? "Деталі в чаті" : "Перетягніть файли на стіл або вставте через Ctrl+V";
                deskSubtitle.ToolTip=deskSubtitle.Text;
                return;
            }
            string names=String.Join(", ",drop.Targets.Select(t=>t.Name));
            var offline=OfflineDesks(drop);
            if(!SameOfflineDesks(offline)) {
                deskOffline.IsChecked=false;
                deskOffline.Tag=offline;
                string labels=String.Join(", ",offline.Select(t=>t.Name));
                deskOffline.Content=new TextBlock {Text="Додати до черги для тих, хто поза мережею ("+labels+")",TextWrapping=TextWrapping.Wrap};
            }
            deskOffline.Visibility=offline.Length==0 ? Visibility.Collapsed : Visibility.Visible;
            deskOffline.IsEnabled=!drop.Sending;
            bool ready=ValidDeskTargets(drop);
            bool quick=deskGrace.IsEnabled;
            deskTitle.FontSize=17;
            deskTitle.Text=drop.Sending ? "Додаємо до черги…" : names.Length==0 ? "AirDrop · Оберіть столи" : "AirDrop → "+names;
            deskSubtitle.Text=drop.Files==null ? "Перевіряємо вкладення…" :
                "Вкладень: "+drop.Files.Length+" · Можна вибрати кілька столів";
            deskSubtitle.ToolTip=deskSubtitle.Text;
            deskSummary.Text=quick ? "Автоматичне надсилання через "+deskSeconds+" с → "+names+" · Esc для скасування" :
                !String.IsNullOrEmpty(drop.Error) ? drop.Error+" · "+names :
                names.Length==0 ? "Оберіть один або кілька столів" :
                !ready ? "Перевірте вибрані столи або скиньте вибір · "+names : "Отримувачі: "+names;
            deskClear.Visibility=names.Length==0 || quick ? Visibility.Collapsed : Visibility.Visible;
            deskClear.IsEnabled=deskCancel.IsEnabled=!drop.Sending;
            deskConfirm.Content=quick ? "Надіслати зараз" : offline.Length>0 ? "До черги" : "Надіслати";
            AutomationProperties.SetName(deskConfirm,(string)deskConfirm.Content);
            deskConfirm.IsEnabled=ready && drop.Files!=null && !drop.Sending && !deskPublishing && !composeAnonymous &&
                (offline.Length==0 || deskOffline.IsChecked==true);
        }

        // One non-interactive check follows the exact target. It never affects hit testing.
        void ShowDeskCue(AvatarView avatar) {
            if(deskCue!=null) {
                var old=deskCue.Parent as Grid;
                if(avatar!=null && old==avatar.Root) return;
                if(old!=null) old.Children.Remove(deskCue);
            }
            if(avatar==null) return;
            if(deskCue==null) {
                var check=ComposerIcon(MaterialIcons.Check,13);
                check.Stroke=OnAccent;
                deskCue=new Border {Width=20,Height=20,CornerRadius=new CornerRadius(10),Background=AeroTheme.Lagoon,
                    HorizontalAlignment=HorizontalAlignment.Right,VerticalAlignment=VerticalAlignment.Top,
                    Child=check,IsHitTestVisible=false};
            }
            avatar.Root.Children.Add(deskCue);
            Motion.Appear(deskCue,1,0,2,new Point(0.5,0.5),Motion.Quick,false,true);
        }

        // Resolve at the actual drop position, never from a previous hover or a stale glow.
        MapDesk DeskAt(Point point) {
            foreach(var desk in mapDesks) {
                if(!desk.Button.IsVisible) continue;
                Point local=officeMap.TranslatePoint(point,desk.Button);
                if(new Rect(desk.Button.RenderSize).Contains(local)) return desk;
            }
            return null;
        }

        bool RouteDeskDrop(DragEventArgs e,bool drop) {
            if(!showingMap || !officeMap.IsVisible) return false;
            Point at=e.GetPosition(officeMap);
            if(!new Rect(officeMap.RenderSize).Contains(at) && deskDrop==null) {ShowDeskCue(null);return false;}
            var desk=DeskAt(at);
            bool allowed=deskDrop==null && !deskPublishing && !composeAnonymous && desk!=null && CanTargetDesk(desk);
            e.Handled=true;
            e.Effects=allowed ? e.AllowedEffects & DragDropEffects.Copy : DragDropEffects.None;
            ShowDeskCue(!drop && e.Effects==DragDropEffects.Copy ? desk.Avatar : null);
            if(composerAttachShown) RestoreAttachmentCapsule();
            if(drop) {
                ReleaseCatch();
                if(e.Effects==DragDropEffects.Copy) {
                    var target=desk.Binding;
                    e.Effects=DragDropEffects.None;
                    try {
                        var paths=e.Data.GetData(DataFormats.FileDrop) as string[];
                        if(paths==null || paths.Length==0 || paths.Any(String.IsNullOrWhiteSpace) ||
                           deskDrop!=null || deskPublishing || !showingMap || !SameDesk(target,desk.Binding) ||
                           !CanTargetDesk(desk) || DeskAt(e.GetPosition(officeMap))!=desk) return true;
                        PrepareDeskDrop(target,paths);
                        if(deskDrop!=null) e.Effects=DragDropEffects.Copy;
                    } catch(Exception ex) {composerStatus.Text=ex.GetBaseException().Message;}
                }
            }
            return true;
        }

        void PasteDeskAttachment(IDataObject data) {
            if(data==null || !showingMap || composerExit || deskDrop!=null || deskPublishing) return;
            var paths=data.GetData(DataFormats.FileDrop) as string[];
            if(paths!=null && paths.Length>0) {PrepareDeskDrop(null,paths);return;}
            var source=ClipboardBitmap(data);
            if(source==null) throw new IOException("Не вдалося прочитати зображення з буфера.");
            var bitmap=new WriteableBitmap(source);
            bitmap.Freeze();
            BeginDeskDrop(null,null,bitmap);
        }

        void PrepareDeskDrop(ComposerSeat target,string[] paths) {
            BeginDeskDrop(target,paths,null);
        }

        async void BeginDeskDrop(ComposerSeat target,string[] paths,BitmapSource bitmap) {
            if(!showingMap || composerExit || stopping || edgePrompt!=null || deskDrop!=null || deskPublishing ||
                (bitmap==null && (paths==null || paths.Length==0))) return;
            if(paths!=null && paths.Length>512) {composerStatus.Text="Оберіть до 512 вкладень за раз.";return;}
            if(composeAnonymous) {composerStatus.Text="AirDrop показує ваше ім’я. Спершу вимкніть анонімний режим.";return;}
            var drop=new DeskTransfer(this);
            if(target!=null) {
                drop.To=target;
                drop.Quick=TransferStatusFor(target)=="ready" && FastAirDrop;
            }
            deskOffline.IsChecked=false;
            ShowDeskCue(null);
            deskDrop=drop;
            UpdateComposerControls();
            try {
                var preview=await Task.Run(delegate {
                    var incoming=bitmap==null ? paths : new[]{SaveClipboardBitmap(Path.Combine(Root,"clipboard-images"),bitmap)};
                    var items=incoming.Distinct(StringComparer.OrdinalIgnoreCase).Select(InspectComposerSource).ToArray();
                    var sizes=items.Select(f=>f.Kind=="folder" ? "Папка" : FormatByteSize(new FileInfo(f.Path).Length,"0.##")).ToArray();
                    return new {items,sizes};
                });
                if(deskDrop!=drop || composerExit) return;
                drop.Files=preview.items;
                ShowDeskFiles(drop.Files,preview.sizes);
                if(CanQuickSend()) {
                    deskSeconds=AirDropDelay;
                    deskGrace.Start();
                    deskCancel.Focus();
                } else drop.Quick=false;
                UpdateDeskHeader();
                if(deskConfirm.IsEnabled) deskConfirm.BringIntoView();
            } catch(Exception ex) {
                if(deskDrop!=drop || composerExit) return;
                CancelDeskDrop();
                composerStatus.Text=ex.GetBaseException().Message;
            }
        }

        void CancelDeskDrop() {
            if(deskDrop==null || deskDrop.Sending) return;
            StopDeskGrace();
            deskDrop=null;
            UpdateComposerControls();
            deskPick.Focus();
        }

        bool CanFollowDeskSend() {
            return !composerExit && !stopping && showingMap && composerLoaded && !composerBusy &&
                composerWindow.IsVisible && composerWindow.WindowState!=WindowState.Minimized &&
                requestedConversation==null && !HasComposerDraft() && !mapSubset &&
                String.IsNullOrEmpty(composerContextMark) && !composeAnonymous && !composeUrgent;
        }

        // Both the edge prompt and office map use the same pinned chat envelope.
        async Task QueueDeskDrop(DeskTransfer drop,ComposerSeat[] offline,bool automatic) {
            var json=new JavaScriptSerializer().Serialize(new {
                text="",automatic=automatic,conversation_id=drop.To.Id,queue_offline=offline.Length>0,
                offline_ids=offline.Select(t=>t.Id).ToArray(),
                recipients=drop.Targets.Select(to=>new {id=to.Id,fingerprint=to.Pin,seat=to.Name}).ToArray(),
                attachments=drop.Files.Select(f=>new {f.Path,f.Name,f.Kind}).ToArray()
            });
            var result=await ComposerWork(delegate {return Call("desk-drop",json);});
            string id=Detail(result,"id");
            if(String.IsNullOrEmpty(id)) throw new IOException("Перевірте надсилання в чаті.");
            deskDelivery=id;
            deskRecipient=drop.Targets.Count==1 ? drop.To.Name : "Отримувачів: "+drop.Targets.Count;
            deskNotice=deskRecipient+" · у черзі";
            deskNoticeUntil=DateTime.UtcNow.AddSeconds(10);
        }

        void SendDeskDrop() { PublishDeskDrop(false); }
        async void PublishDeskDrop(bool automatic) {
            var drop=deskDrop;
            if(drop==null || drop.Files==null || drop.Sending || deskPublishing || composerExit || stopping ||
               !showingMap || composeAnonymous || !ValidDeskTargets(drop)) return;
            var offline=OfflineDesks(drop);
            if(!SameOfflineDesks(offline) || (offline.Length>0 && deskOffline.IsChecked!=true)) {
                UpdateDeskHeader();
                return;
            }
            StopDeskGrace();
            drop.Sending=deskPublishing=true;
            drop.Error=null;
            UpdateComposerControls();
            string previous=ConversationId;
            int version=composerVersion,epoch=composerEpoch;
            bool follow=CanFollowDeskSend();
            string chat=null;
            try {
                await QueueDeskDrop(drop,offline,automatic);
                if(deskDrop==drop) {
                    deskDrop=null;
                    // Get-WpfConversationId files multi-peer messages under "all".
                    // This changes only the view. The published envelope keeps its pinned subset.
                    chat=drop.Targets.Count==1 ? drop.To.Id : "all";
                }
            } catch(Exception ex) {
                drop.Error=ex.GetBaseException().Message;
                if(!composerExit && deskDrop!=drop) composerStatus.Text=drop.Error;
            } finally {
                drop.Sending=deskPublishing=false;
                if(!composerExit) UpdateComposerControls();
            }
            // Follow the existing chat only while the original, empty map is still current.
            if(chat!=null && follow && deskDrop==null && version==composerVersion && epoch==composerEpoch &&
               previous==ConversationId && CanFollowDeskSend()) Guard(delegate {
                threadRevision=null;
                SetOfficeView(false);
                NavigateConversation(chat,false);
            });
        }

        async Task PollDeskDelivery() {
            string id=deskDelivery;
            System.Collections.Generic.Dictionary<string,object> data;
            try { data=await ComposerWork(delegate {return Call("composer-delivery",id);}); }
            catch(Exception) {
                if(id==deskDelivery) {
                    deskDelivery=null;
                    deskNotice=deskRecipient+" · перевірте доставку в чаті";
                    deskNoticeUntil=DateTime.UtcNow.AddSeconds(7);
                }
                return;
            }
            if(id!=deskDelivery || composerExit) return;
            var targets=DetailRows(data,"targets").ToArray();
            if(targets.Length==0) return;
            int delivered=targets.Count(t=>Detail(t,"state")=="delivered");
            bool pending=targets.Any(t=>Detail(t,"state")=="pending");
            deskNotice=targets.Length==1 ? deskRecipient+" · "+ComposerReceiptText(targets[0]) :
                "Доставлено "+delivered+" з "+targets.Length+(pending || delivered==targets.Length ? "" : " · перевірте чат");
            deskNoticeUntil=DateTime.UtcNow.AddSeconds(7);
            if(!pending) deskDelivery=null;
            UpdateDeskHeader();
        }
    }
}
