using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Microsoft.Win32;

namespace OfficeChat {
    partial class ChatApp {
        // The preview owns its own sources and a snapshot of the chosen binding.
        // Neither the ordinary draft nor the current set of checked desks is a recipient.
        sealed class DeskTransfer {
            public ComposerSeat To;
            public ComposerSource[] Files;
            public bool Sending;
        }
        DeskTransfer deskDrop;
        Button deskPick, deskConfirm, deskCancel;
        TextBlock deskTitle, deskSubtitle;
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
            composerWindow.PreviewKeyDown+=delegate(object sender,KeyEventArgs e) {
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
            var actions=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Right,
                Margin=new Thickness(0,5,0,0)};
            DockPanel.SetDock(actions,Dock.Bottom);
            panel.Children.Add(actions);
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

        bool CanDropOn(MapDesk desk) {
            var seat=desk.Binding;
            return desk.Avatar!=null && desk.Button.IsVisible && composerLoaded && RosterActivityFresh &&
                seat!=null && seat.Eligible && IsPeerId(seat.Id) && seat.Status=="У мережі";
        }

        bool MatchesDrop(MapDesk desk) {
            var to=deskDrop.To;
            return to!=null && CanDropOn(desk) && desk.Name==to.Name &&
                desk.Binding.Id==to.Id && desk.Binding.Pin==to.Pin;
        }

        void UpdateDeskHeader() {
            if(deskActions==null) return;
            var drop=deskDrop;
            deskActions.Visibility=drop==null ? Visibility.Collapsed : Visibility.Visible;
            if(drop==null && deskItems.Children.Count>0) deskItems.Children.Clear();
            deskPick.Visibility=drop==null ? Visibility.Visible : Visibility.Collapsed;
            deskPick.IsEnabled=composerLoaded && !deskPublishing;
            if(drop==null) {
                bool notice=deskNotice!=null && DateTime.UtcNow<deskNoticeUntil;
                deskTitle.FontSize=notice ? 15 : 16;
                deskTitle.Text=notice ? deskNotice : "Оберіть отримувачів";
                deskSubtitle.Text=notice ? "Деталі в розмові" : "Файли можна перетягнути на стіл";
                deskSubtitle.ToolTip=null;
                return;
            }
            deskTitle.FontSize=17;
            bool ready=mapDesks.Any(MatchesDrop);
            deskTitle.Text=drop.Sending ? "Додаємо до черги…" : drop.To==null ? "AirDrop · Оберіть стіл" :
                ready ? "AirDrop → "+drop.To.Name : "Стіл недоступний. Оберіть інший";
            var files=drop.Files;
            deskSubtitle.Text=files==null ? "Перевіряємо вкладення…" :
                "Вкладень: "+files.Length+" · "+(ready ? "Пряма передача через мережу" : "Виберіть колегу в мережі");
            deskCancel.IsEnabled=!drop.Sending;
            deskConfirm.IsEnabled=ready && files!=null && !drop.Sending && !deskPublishing;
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
            if(!new Rect(officeMap.RenderSize).Contains(at) && deskDrop==null) return false;
            var desk=DeskAt(at);
            bool allowed=deskDrop==null && !deskPublishing && desk!=null && CanDropOn(desk);
            e.Handled=true;
            e.Effects=allowed ? e.AllowedEffects & DragDropEffects.Copy : DragDropEffects.None;
            if(composerAttachShown) RestoreAttachmentCapsule();
            if(drop) {
                ReleaseCatch();
                if(e.Effects==DragDropEffects.Copy)
                    PrepareDeskDrop(desk.Binding,e.Data.GetData(DataFormats.FileDrop) as string[]);
            }
            return true;
        }

        async void PrepareDeskDrop(ComposerSeat target,string[] paths) {
            if(!showingMap || composerExit || deskDrop!=null || deskPublishing || paths==null || paths.Length==0) return;
            if(paths.Length>512) {composerStatus.Text="Оберіть до 512 вкладень за раз.";return;}
            if(composeAnonymous) {composerStatus.Text="AirDrop показує ваше ім’я. Спершу вимкніть анонімний режим.";return;}
            var drop=new DeskTransfer {To=target};
            deskDrop=drop;
            UpdateComposerControls();
            try {
                var preview=await Task.Run(delegate {
                    var items=paths.Distinct(StringComparer.OrdinalIgnoreCase).Select(InspectComposerSource).ToArray();
                    var sizes=items.Select(f=>f.Kind=="folder" ? "Папка" : FormatByteSize(new FileInfo(f.Path).Length,"0.##")).ToArray();
                    return new {items,sizes};
                });
                if(deskDrop!=drop || composerExit) return;
                drop.Files=preview.items;
                ShowDeskFiles(drop.Files,preview.sizes);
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
            deskDrop=null;
            UpdateComposerControls();
            deskPick.Focus();
        }

        async void SendDeskDrop() {
            var drop=deskDrop;
            if(drop==null || drop.Files==null || drop.Sending || deskPublishing || composerExit || !mapDesks.Any(MatchesDrop)) return;
            drop.Sending=deskPublishing=true;
            UpdateComposerControls();
            try {
                var to=drop.To;
                var json=new JavaScriptSerializer().Serialize(new {
                    text="",conversation_id=to.Id,
                    recipients=new[]{new {id=to.Id,fingerprint=to.Pin,seat=to.Name}},
                    attachments=drop.Files.Select(f=>new {f.Path,f.Name,f.Kind}).ToArray()
                });
                var result=await ComposerWork(delegate {return Call("desk-drop",json);});
                deskDelivery=Detail(result,"id");
                deskRecipient=to.Name;
                deskNotice=deskRecipient+" · у черзі";
                deskNoticeUntil=DateTime.UtcNow.AddSeconds(10);
            } catch(Exception ex) {
                if(!composerExit) composerStatus.Text=ex.GetBaseException().Message;
            } finally {
                deskPublishing=false;
                if(deskDrop==drop) deskDrop=null;
                if(!composerExit) UpdateComposerControls();
            }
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
            var target=DetailRows(data,"targets").FirstOrDefault();
            if(target==null) return;
            deskNotice=deskRecipient+" · "+ComposerReceiptText(target);
            deskNoticeUntil=DateTime.UtcNow.AddSeconds(7);
            if(Detail(target,"state")!="pending") deskDelivery=null;
            UpdateDeskHeader();
        }
    }
}
