using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Forms=System.Windows.Forms;

namespace OfficeChat {
    partial class ChatApp {
        EdgePrompt edgePrompt;

        // Kept separate from deskDrop: an edge drop never takes ownership of
        // the currently visible conversation, its draft, or the office map.
        sealed class EdgePrompt {
            readonly ChatApp app;
            readonly EdgePeer peer;
            readonly OfficePlace origin;
            readonly DeskTransfer drop;
            readonly Window window;
            readonly Button send,cancel;
            readonly TextBlock file,notice;
            readonly DispatcherTimer timer=new DispatcherTimer {Interval=TimeSpan.FromSeconds(1)};
            readonly System.Drawing.Rectangle work;
            int seconds;
            bool closed;

            public EdgePrompt(ChatApp owner,EdgePeer target,OfficePlace from) {
                app=owner;
                peer=target;
                origin=from;
                drop=new DeskTransfer(app);
                drop.To=peer.Seat;
                work=Forms.Screen.FromPoint(Forms.Cursor.Position).WorkingArea;
                window=new Window {
                    Title="AirDrop · "+peer.Seat.Name,WindowStartupLocation=WindowStartupLocation.Manual,
                    WindowStyle=WindowStyle.None,ResizeMode=ResizeMode.NoResize,ShowInTaskbar=false,
                    Topmost=true,UseLayoutRounding=true,AllowsTransparency=true,Background=Brushes.Transparent,
                    FontFamily=BodyFont,Foreground=app.Ink,Width=294,SizeToContent=SizeToContent.Height
                };
                ComposerId(window,"AirDropPrompt");
                var panel=new DockPanel {Margin=new Thickness(9,7,6,7)};
                window.Content=new Border {
                    Background=SystemParameters.HighContrast ? SystemColors.WindowBrush : AeroTheme.Pearl,
                    BorderBrush=app.ChromeEdge,BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(16),
                    Child=panel
                };
                var avatar=app.MakeBareFigure(32);
                app.PaintAvatar(avatar,peer.Seat.Name,peer.Color,peer.Style,peer.Palette);
                avatar.Root.Margin=new Thickness(0,0,7,0);
                panel.Children.Add(avatar.Root);
                cancel=app.ComposerGlyph("Скасувати · Esc",MaterialIcons.Close,Cancel);
                send=app.ComposerGlyph("Надіслати",MaterialIcons.Send,delegate {Send(false);});
                ComposerId(send,"AirDropSend");
                ComposerId(cancel,"AirDropCancel");
                send.IsEnabled=false;
                send.Background=AeroTheme.Lagoon;
                send.Foreground=app.OnAccent;
                foreach(var b in new[]{cancel,send}) {
                    b.Width=b.Height=32;
                    DockPanel.SetDock(b,Dock.Right);
                    panel.Children.Add(b);
                }
                var info=new StackPanel {Margin=new Thickness(0,0,5,0),VerticalAlignment=VerticalAlignment.Center};
                var header=new DockPanel();
                notice=new TextBlock {Foreground=app.Accent,FontSize=12,VerticalAlignment=VerticalAlignment.Center};
                DockPanel.SetDock(notice,Dock.Right);
                header.Children.Add(notice);
                header.Children.Add(new TextBlock {Text=peer.Seat.Name,FontWeight=FontWeights.SemiBold,FontSize=14});
                info.Children.Add(header);
                file=new TextBlock {FontSize=12,Foreground=app.Muted,TextTrimming=TextTrimming.CharacterEllipsis,
                    Text="Перевірка…",Margin=new Thickness(0,1,0,0)};
                info.Children.Add(file);
                panel.Children.Add(info);
                window.PreviewKeyDown+=delegate(object sender,KeyEventArgs e) {
                    if(e.Key==Key.Escape) {e.Handled=true;Cancel();}
                };
                window.SizeChanged+=delegate {Position();};
                window.Closed+=delegate {
                    closed=true;
                    Disarm();
                    if(app.edgePrompt==this) app.edgePrompt=null;
                };
                timer.Tick+=delegate {
                    if(!CanSend()) {Unavailable();return;}
                    if(!Ready() || !window.IsVisible || window.WindowState==WindowState.Minimized) {
                        Manual();
                        return;
                    }
                    if(--seconds==0) Send(true);
                    else UpdateNotice();
                };
            }

            void Position() {
                IntPtr hwnd=new WindowInteropHelper(window).Handle;
                ToastRect rect;
                if(hwnd==IntPtr.Zero || !GetWindowRect(hwnd,out rect)) return;
                int left=work.Left+Math.Max(0,(work.Width-(rect.Right-rect.Left))/2);
                PositionToast(hwnd,IntPtr.Zero,left,work.Top+16,0,0,0x0015);
            }
            bool CanSend() {
                return !closed && !drop.Sending && !app.stopping && !app.composerExit &&
                    app.edgePrompt==this && app.edgeEnabled && app.deskDrop==null && !app.deskPublishing &&
                    !app.composeAnonymous && app.CurrentEdgePeer(peer) &&
                    (origin==null || app.edgeRoster.Self==origin);
            }
            bool Ready() {
                return app.FastAirDrop && app.TransferStatusFor(drop.To)=="ready";
            }
            void Disarm() {
                timer.Stop();
                seconds=0;
                drop.Quick=false;
            }
            void Cancel() {
                if(!closed && !drop.Sending) window.Close();
            }
            void UpdateNotice() {
                notice.Text=seconds+" с";
                AutomationProperties.SetName(notice,"Надсилання через "+notice.Text);
            }
            void SetButton(string label) {
                send.ToolTip=label;
                AutomationProperties.SetName(send,label);
            }
            void Manual() {
                Disarm();
                SetButton("Надіслати");
                notice.Text="Надіслати?";
                AutomationProperties.SetName(notice,notice.Text);
            }
            void Unavailable() {
                Error(app.composeAnonymous ? "Вимкніть анонімний режим для AirDrop." :
                    "Отримувач або доступність змінилися. Виберіть стіл повторно.");
            }
            void Error(string message) {
                Disarm();
                send.Visibility=Visibility.Collapsed;
                cancel.ToolTip="Закрити";
                AutomationProperties.SetName(cancel,"Закрити");
                cancel.IsEnabled=true;
                notice.Text="Не надіслано";
                AutomationProperties.SetName(notice,notice.Text);
                file.TextWrapping=TextWrapping.Wrap;
                file.MaxHeight=70;
                file.Text=message;
                file.ToolTip=message;
            }

            public async void Open(string[] paths) {
                try {
                    window.Show();
                    Position();
                    cancel.Focus();
                    if(!CanSend()) {Unavailable();return;}
                    bool fast=Ready();
                    var preview=await Task.Run(delegate {
                        var items=paths.Distinct(StringComparer.OrdinalIgnoreCase).Select(app.InspectComposerSource).ToArray();
                        var labels=items.Select(f=>f.Name+"  ·  "+(f.Kind=="folder" ? "Папка" :
                            FormatByteSize(new FileInfo(f.Path).Length,"0.##"))).ToArray();
                        return new {items,labels};
                    });
                    if(closed) return;
                    if(!CanSend()) {Unavailable();return;}
                    drop.Files=preview.items;
                    file.Text=drop.Files[0].Name+(drop.Files.Length>1 ? "  +"+(drop.Files.Length-1) : "");
                    file.ToolTip=String.Join(Environment.NewLine,preview.labels.Take(12));
                    send.IsEnabled=true;
                    if(fast && Ready()) {
                        drop.Quick=true;
                        seconds=AirDropDelay;
                        SetButton("Надіслати зараз");
                        UpdateNotice();
                        timer.Start();
                    } else Manual();
                } catch(Exception ex) {
                    if(closed) return;
                    if(window.IsVisible) Error(ex.GetBaseException().Message);
                    else {app.edgePrompt=null;WriteFailure(app.Root,ex);}
                }
            }

            async void Send(bool automatic) {
                if(closed || drop.Sending || drop.Files==null) return;
                if(!CanSend()) {Unavailable();return;}
                if(automatic && !Ready()) {Manual();return;}
                Disarm();
                drop.Sending=app.deskPublishing=true;
                send.IsEnabled=cancel.IsEnabled=false;
                notice.Text="У чергу…";
                try {
                    await app.QueueDeskDrop(drop,new ComposerSeat[0],automatic);
                    if(!closed) window.Close();
                } catch(Exception ex) {
                    if(!closed) Error(ex.GetBaseException().Message);
                } finally {
                    drop.Sending=app.deskPublishing=false;
                    if(!app.composerExit && app.composerLoaded) app.UpdateComposerControls();
                }
            }
        }
    }
}