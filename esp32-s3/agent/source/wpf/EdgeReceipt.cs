using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Threading;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Forms=System.Windows.Forms;
using PixelRect=System.Drawing.Rectangle;
using PixelPoint=System.Drawing.Point;

namespace OfficeChat {
    partial class ChatApp {
        readonly List<EdgeReceipt> receipts=new List<EdgeReceipt>();

        void CloseReceipts() {
            foreach(var receipt in receipts.ToArray()) receipt.Dismiss();
        }

        static PixelPoint ReceiptDirection(OfficePlace local,OfficePlace sender) {
            int facing=local.FacingDown ? -1 : 1;
            return new PixelPoint(facing*Math.Sign(sender.Column-local.Column),
                facing*Math.Sign(sender.Centre-local.Centre));
        }

        // Keep normal captions, inline chat photos, anonymous and urgent messages
        // in their existing views. Older senders do not tag file-only transfers.
        bool TryShowReceipt(JournalEntry msg) {
            if(!edgeEnabled || stopping || !msg.HasFile || msg.Anonymous || msg.Urgent || msg.BoardNotice ||
               !String.IsNullOrWhiteSpace(msg.RawText) || msg.Items.Length==0 || msg.Items.Any(i=>!i.Actionable) ||
               (!msg.AirDrop && msg.Items.Any(HistoryImage)) || !IsPeerId(msg.SenderId)) return false;
            EdgeReceipt receipt=null;
            try {
                if(edgeRoster==null || edgeRoster.Until<=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds())
                    CacheEdgeRoster(Call("edge-roster"));
                if(edgeRoster==null || edgeRoster.Self==null || edgeRoster.Until<=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()) return false;
                var matches=edgeRoster.Trusted.Where(p=>p.Seat.Id==msg.SenderId && p.Seat.Pin==msg.SenderPin).ToArray();
                if(matches.Length!=1) return false;
                var sender=matches[0].Place;
                var dir=ReceiptDirection(edgeRoster.Self,sender);
                if(receipts.Any(r=>r.Message.Id==msg.Id)) return true;
                // Never replace the file under a hand. Concurrent deliveries at
                // the same edge still get their draggable notification in chat.
                if(receipts.Count>=3 || receipts.Any(r=>r.Direction==dir)) return false;
                var screens=Forms.Screen.AllScreens;
                int index=AirDropZone.ArrivalScreen(screens.Select(s=>s.Bounds).ToArray(),Forms.Cursor.Position,dir.X,dir.Y);
                if(index<0) return false;
                var area=screens[index].WorkingArea;
                double scale=EdgeScale(screens[index].Bounds.Location);
                if(area.Width<260*scale || area.Height<260*scale) return false;
                receipt=new EdgeReceipt(this,msg,dir,sender.Name);
                if(!receipt.Show(area,scale)) {receipt.Dismiss();return false;}
                receipts.Add(receipt);
                return true;
            } catch(Exception ex) {
                if(receipt!=null) receipt.Dismiss();
                Trace.TraceWarning("AirDrop receipt: {0}",ex.Message);
                return false;
            }
        }

        sealed partial class EdgeReceipt {
            public readonly JournalEntry Message;
            public readonly PixelPoint Direction;
            readonly ChatApp app;
            readonly Window window;
            readonly Grid content;
            readonly Border token;
            readonly TextBlock label;
            readonly EdgeWave wave;
            readonly DispatcherTimer timeout=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(500)};
            readonly Stopwatch idle=new Stopwatch();
            Point? press;
            readonly ReceiptClicks clicks;
            bool closing,preparing,dragging,opening;
            CancellationTokenSource preparation;
            const int Width=124,Height=112;
            static readonly Brush frost=FrozenBrush(Color.FromRgb(197,248,255));
            static readonly Brush navy=FrozenBrush(Color.FromRgb(5,49,89));

            public EdgeReceipt(ChatApp owner,JournalEntry msg,PixelPoint direction,string name) {
                app=owner;Message=msg;Direction=direction;
                bool hc=SystemParameters.HighContrast;
                var ink=hc ? SystemColors.WindowTextBrush : Brushes.White;
                window=new Window {
                    Title="AirDrop · "+name,Left=-32000,Top=-32000,Width=Width,Height=Height,
                    WindowStyle=WindowStyle.None,ResizeMode=ResizeMode.NoResize,ShowInTaskbar=false,
                    WindowStartupLocation=WindowStartupLocation.Manual,Topmost=true,ShowActivated=false,
                    Background=Brushes.Transparent,AllowsTransparency=true,UseLayoutRounding=true,FontFamily=BodyFont
                };
                JournalId(window,"AirDropReceipt");
                window.Content=content=new Grid();
                var body=new StackPanel {HorizontalAlignment=HorizontalAlignment.Stretch,VerticalAlignment=VerticalAlignment.Center};
                body.Children.Add(badge=FileBadge(msg.Items,hc));
                body.Children.Add(new TextBlock {Text=name,TextAlignment=TextAlignment.Center,Foreground=ink,
                    FontSize=16,FontWeight=FontWeights.SemiBold,Margin=new Thickness(0,3,0,0)});
                string title=msg.Items.Length==1 ? msg.Items[0].Name : "Вкладення · "+msg.Items.Length;
                body.Children.Add(label=new TextBlock {Text=title,TextTrimming=TextTrimming.CharacterEllipsis,
                    FontSize=12,TextAlignment=TextAlignment.Center,Foreground=hc ? ink : frost,Margin=new Thickness(3,0,3,0)});
                token=JournalId(new Border {Background=hc ? SystemColors.WindowBrush : new SolidColorBrush(Color.FromArgb(1,0,0,0)),
                    Child=body,Cursor=Cursors.Hand,Focusable=true,CornerRadius=new CornerRadius(10)},"AirDropReceivedFiles");
                token.ToolTip=String.Join(Environment.NewLine,msg.Items.Take(5).Select(i=>i.Name))+
                    (msg.Items.Length>5 ? Environment.NewLine+"+"+(msg.Items.Length-5) : "")+
                    Environment.NewLine+(msg.Items.Length>1 || msg.Items[0].Directory ? "Клік — відкрити папку" : "Клік — відкрити файл")+
                    Environment.NewLine+"Подвійний клік — відкрити чат"+Environment.NewLine+"Перетягніть для копіювання";
                AutomationProperties.SetName(token,name+" · "+title+" · "+token.ToolTip);
                clicks=new ReceiptClicks(OpenAttachment,Open);
                content.Children.Add(token);
                var close=owner.ComposerGlyph("Закрити",MaterialIcons.Close,Dismiss);
                close.Width=close.Height=close.MinWidth=close.MinHeight=24;
                close.Padding=new Thickness(0);
                close.Foreground=ink;
                ((FrameworkElement)close.Content).Width=((FrameworkElement)close.Content).Height=12;
                close.Background=hc ? SystemColors.WindowBrush : navy;
                close.VerticalAlignment=VerticalAlignment.Top;
                close.HorizontalAlignment=direction.X>0 ? HorizontalAlignment.Left : HorizontalAlignment.Right;
                content.Children.Add(close);
                token.MouseLeftButtonDown+=Pressed;
                token.MouseMove+=Moved;
                token.GiveFeedback+=delegate {FollowPointer();};
                token.MouseLeftButtonUp+=Released;
                token.LostMouseCapture+=delegate {
                    if(press.HasValue) clicks.Cancel();
                    press=null;
                    if(preparing && !dragging && preparation!=null) {preparation.Cancel();EndPickup();}
                };
                token.KeyDown+=delegate(object s,KeyEventArgs e) {
                    if(e.Key==Key.Enter || e.Key==Key.Space) {
                        e.Handled=true;
                        if(e.IsRepeat || press.HasValue) return;
                        clicks.Cancel();
                        if(e.Key==Key.Enter) OpenAttachment(); else Open();
                    }
                };
                window.PreviewKeyDown+=delegate(object s,KeyEventArgs e) {if(e.Key==Key.Escape && !dragging) {e.Handled=true;Dismiss();}};
                window.Closed+=delegate {Stop();};
                timeout.Tick+=delegate {
                    if(opening || clicks.Pending || preparing || dragging || window.IsMouseOver || window.IsMouseCaptureWithin || window.IsKeyboardFocusWithin)
                        idle.Restart();
                    else if(idle.Elapsed.TotalSeconds>=12) Dismiss();
                };
                wave=new EdgeWave();
            }

            public bool Show(PixelRect screen,double scale) {
                int dx=Direction.X,dy=Direction.Y;
                int w=(int)Math.Round(Width*scale),h=(int)Math.Round(Height*scale);
                int inset=(int)Math.Round((dx*dy!=0 ? 12 : 5)*scale);
                int x=dx==0 ? screen.Left+(screen.Width-w)/2 : dx<0 ? screen.Left+inset : screen.Right-w-inset;
                int y=dy==0 ? screen.Top+(screen.Height-h)/2 : dy<0 ? screen.Top+inset : screen.Bottom-h-inset;
                var handle=new WindowInteropHelper(window).EnsureHandle();
                TaskShell.SetWindowLong(handle,-20,TaskShell.GetWindowLong(handle,-20)|0x08000080);
                window.Show();
                if(!TaskShell.SetWindowPos(handle,new IntPtr(-1),x,y,w,h,0x0010)) return false;
                if(!wave.Show(handle,screen,new PixelRect(x,y,w,h),dx,dy,scale,Message.Sender,true)) return false;
                EdgeMotion.Move(content,dx*48,dy*48,true,true,235);
                idle.Start();timeout.Start();
                LoadIcon();
                return true;
            }

            // Delay the single action until Windows has ruled out a double-click.
            // A second press can still turn into a drag, so commit only on release.
            sealed class ReceiptClicks {
                readonly DispatcherTimer timer=new DispatcherTimer(DispatcherPriority.Background);
                readonly Action chat;
                bool second;
                public ReceiptClicks(Action file,Action conversation) {
                    chat=conversation;
                    timer.Tick+=delegate {Cancel();file();};
                }
                public bool Pending {get {return timer.IsEnabled;}}
                public void Cancel() {timer.Stop();second=false;}
                public void Down(int count) {
                    second=count==2 && Pending;
                    timer.Stop();
                }
                public void Up() {
                    if(second) {Cancel();chat();return;}
                    timer.Interval=TimeSpan.FromMilliseconds(Forms.SystemInformation.DoubleClickTime);
                    timer.Start();
                }
            }

            void Open() {
                if(closing || preparing || dragging || opening) return;
                app.Guard(delegate {app.OpenConversation(Message.SenderId);Dismiss();});
            }

            static string OpenTarget(string[] paths) {
                if(paths.Length==1) return paths[0];
                string parent=Path.GetDirectoryName(paths[0]);
                if(String.IsNullOrEmpty(parent) || paths.Any(path=>!String.Equals(parent,Path.GetDirectoryName(path),StringComparison.OrdinalIgnoreCase)))
                    throw new IOException("Вкладення збережено в різних папках.");
                return parent;
            }

            // Do not silently run a received program, script or shell link.
            static bool ConfirmType(string path) {
                const string ordinary="|.txt|.log|.md|.csv|.rtf|.pdf|.doc|.docx|.xls|.xlsx|.ppt|.pptx|.odt|.ods|.odp|.zip|.7z|.rar|.png|.jpg|.jpeg|.gif|.webp|.bmp|.tif|.tiff|.heic|.svg|.ico|.mp3|.mp4|.wav|.ogg|.flac|.avi|.mov|.mkv|.webm|.dwg|.dxf|.psd|.ai|.stl|.step|.sldprt|.sldasm|";
                return !ordinary.Contains("|"+Path.GetExtension(path).ToLowerInvariant()+"|");
            }

            async void OpenAttachment() {
                if(closing || preparing || dragging || opening) return;
                opening=true;
                string title=label.Text;
                label.Text="Відкриваю…";
                token.Cursor=Cursors.AppStarting;
                try {
                    preparation=new CancellationTokenSource();
                    var cancel=preparation.Token;
                    string path=await Task.Run(()=>OpenTarget(ResolvePaths(cancel,Message.Items.Length>1)),cancel);
                    cancel.ThrowIfCancellationRequested();
                    if(closing) return;
                    if(Message.Items.Length==1 && !Message.Items[0].Directory && ConfirmType(path) &&
                        MessageBox.Show(window,"Відкрити «"+Path.GetFileName(path)+"»? Цей тип файла може запускати програми.",
                            "AirDrop",MessageBoxButton.YesNo,MessageBoxImage.Warning,MessageBoxResult.No)!=MessageBoxResult.Yes) {
                        label.Text=title;
                        return;
                    }
                    cancel.ThrowIfCancellationRequested();
                    using(Process.Start(new ProcessStartInfo(path) {UseShellExecute=true,Verb="open"})) {}
                    Dismiss();
                } catch(OperationCanceledException) {
                    label.Text=title;
                } catch(Exception ex) {
                    label.Text="Не вдалося відкрити";
                    token.ToolTip=ex.GetBaseException().Message;
                } finally {
                    if(preparation!=null) {preparation.Dispose();preparation=null;}
                    token.Cursor=Cursors.Hand;
                    opening=false;
                    idle.Restart();
                }
            }

            void Pressed(object sender,MouseButtonEventArgs e) {
                e.Handled=true;
                if(closing || opening || preparing || app.journalDragging || !token.CaptureMouse()) return;
                clicks.Down(e.ClickCount);
                press=e.GetPosition(window);
                app.waitForEdgeRelease=true;
            }
            void Released(object sender,MouseButtonEventArgs e) {
                e.Handled=true;
                bool click=press.HasValue && new Rect(token.RenderSize).Contains(e.GetPosition(token));
                press=null;
                if(click) clicks.Up(); else clicks.Cancel();
                token.ReleaseMouseCapture();
            }

            // Resolve the actual saved paths (including collision suffixes) through
            // the chat's verified attachment resolver, never the sender's filenames.
            string[] ResolveFiles(CancellationToken cancel) {
                return ResolvePaths(cancel,false);
            }

            string[] ResolvePaths(CancellationToken cancel,bool folderOnly) {
                cancel.ThrowIfCancellationRequested();
                if(Message.Items.Length==1 && Message.Items[0].Legacy)
                    return new[]{app.JournalFilePath(Message.Id,Message.Items[0])};
                var rows=DetailRows(app.Call("ReceiptFiles",Message.Id,Message.SenderId,Message.SenderPin),"files").ToArray();
                if(rows.Length!=Message.Items.Length) throw new IOException("Склад вкладень змінився.");
                var paths=new string[rows.Length];
                var buffer=new byte[128*1024];
                // Do the expensive read outside the shared PowerShell lock. Abort
                // on mouse-up even if a multi-gigabyte file is still being checked.
                for(int i=0;i<rows.Length;i++) {
                    cancel.ThrowIfCancellationRequested();
                    var row=rows[i];
                    var item=Message.Items[i];
                    if(item.Name!=Detail(row,"name") || item.Directory!=(Detail(row,"kind")=="directory"))
                        throw new IOException("Склад вкладень змінився.");
                    paths[i]=Detail(row,"path");
                    if(item.Directory || folderOnly) continue;
                    using(var stream=new FileStream(paths[i],FileMode.Open,FileAccess.Read,FileShare.Read,buffer.Length,FileOptions.SequentialScan))
                    using(var hash=SHA256.Create()) {
                        int n;
                        while((n=stream.Read(buffer,0,buffer.Length))>0) {
                            cancel.ThrowIfCancellationRequested();
                            hash.TransformBlock(buffer,0,n,buffer,0);
                        }
                        hash.TransformFinalBlock(buffer,0,0);
                        if(!String.Equals(BitConverter.ToString(hash.Hash).Replace("-",""),Detail(row,"sha256"),StringComparison.OrdinalIgnoreCase))
                            throw new IOException("Файл змінився після отримання.");
                    }
                }
                return paths;
            }

            static DataObject DragData(string[] paths) {
                return new DataObject(DataFormats.FileDrop,paths);
            }

            async void Moved(object sender,MouseEventArgs e) {
                if(preparing && !dragging) {FollowPointer();return;}
                if(!press.HasValue || e.LeftButton!=MouseButtonState.Pressed || closing) return;
                Vector delta=e.GetPosition(window)-press.Value;
                if(Math.Abs(delta.X)<SystemParameters.MinimumHorizontalDragDistance &&
                   Math.Abs(delta.Y)<SystemParameters.MinimumVerticalDragDistance) return;
                press=null;
                clicks.Cancel();
                preparing=true;
                BeginPickup();
                string title=label.Text;
                label.Text="Підготовка…";
                token.Cursor=Cursors.AppStarting;
                try {
                    preparation=new CancellationTokenSource();
                    var cancel=preparation.Token;
                    string[] paths=await Task.Run(()=>ResolveFiles(cancel),cancel);
                    cancel.ThrowIfCancellationRequested();
                    label.Text=title;
                    if(closing || !token.IsMouseCaptured || Mouse.LeftButton!=MouseButtonState.Pressed || app.journalDragging) return;
                    var data=DragData(paths);
                    dragging=app.journalDragging=true;
                    try {
                        token.ReleaseMouseCapture();
                        if(DragDrop.DoDragDrop(token,data,DragDropEffects.Copy)==DragDropEffects.Copy) Dismiss();
                    } finally {
                        dragging=app.journalDragging=false;
                    }
                } catch(OperationCanceledException) {
                    label.Text=title;
                } catch(Exception ex) {
                    label.Text="Файл недоступний";
                    token.ToolTip=ex.GetBaseException().Message;
                } finally {
                    if(preparation!=null) {preparation.Dispose();preparation=null;}
                    EndPickup();
                    token.ReleaseMouseCapture();
                    token.Cursor=Cursors.Hand;
                    preparing=false;
                    idle.Restart();
                }
            }

            void Stop() {
                if(closing) return;
                closing=true;
                if(preparation!=null) preparation.Cancel();
                token.ReleaseMouseCapture();
                clicks.Cancel();
                timeout.Stop();
                EndPickup();
                app.receipts.Remove(this);
                wave.Dismiss(true,app.stopping);
            }
            public void Dismiss() {
                if(closing) return;
                Stop();
                if(app.stopping) {window.Close();return;}
                content.IsHitTestVisible=false;
                var handle=new WindowInteropHelper(window).Handle;
                if(handle!=IntPtr.Zero) TaskShell.SetWindowLong(handle,-20,TaskShell.GetWindowLong(handle,-20)|0x20);
                EdgeMotion.Move(content,Direction.X*48,Direction.Y*48,false,false,175,window.Close);
            }
        }
    }
}
