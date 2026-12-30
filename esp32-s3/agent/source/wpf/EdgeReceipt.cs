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

        sealed class EdgeReceipt {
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
            bool closing,preparing,dragging;
            CancellationTokenSource preparation;
            const int Width=124,Height=112;
            static readonly Brush frost=FrozenBrush(Color.FromRgb(197,248,255));
            static readonly Brush navy=FrozenBrush(Color.FromRgb(5,49,89));
            static readonly Brush cobalt=FrozenBrush(Color.FromRgb(8,86,162));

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
                body.Children.Add(FileBadge(msg.Items,hc));
                body.Children.Add(new TextBlock {Text=name,TextAlignment=TextAlignment.Center,Foreground=ink,
                    FontSize=16,FontWeight=FontWeights.SemiBold,Margin=new Thickness(0,3,0,0)});
                string title=msg.Items.Length==1 ? msg.Items[0].Name : "Вкладення · "+msg.Items.Length;
                body.Children.Add(label=new TextBlock {Text=title,TextTrimming=TextTrimming.CharacterEllipsis,
                    FontSize=12,TextAlignment=TextAlignment.Center,Foreground=hc ? ink : frost,Margin=new Thickness(3,0,3,0)});
                token=JournalId(new Border {Background=hc ? SystemColors.WindowBrush : new SolidColorBrush(Color.FromArgb(1,0,0,0)),
                    Child=body,Cursor=Cursors.Hand,Focusable=true,CornerRadius=new CornerRadius(10)},"AirDropReceivedFiles");
                token.ToolTip=String.Join(Environment.NewLine,msg.Items.Take(5).Select(i=>i.Name))+
                    (msg.Items.Length>5 ? Environment.NewLine+"+"+(msg.Items.Length-5) : "")+
                    Environment.NewLine+"Перетягніть для копіювання · Натисніть, щоб відкрити чат";
                AutomationProperties.SetName(token,name+" · "+title+" · Перетягнути або відкрити чат");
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
                token.MouseLeftButtonUp+=Released;
                token.LostMouseCapture+=delegate {press=null;if(preparation!=null) preparation.Cancel();};
                token.KeyDown+=delegate(object s,KeyEventArgs e) {
                    if(e.Key==Key.Enter || e.Key==Key.Space) {e.Handled=true;Open();}
                };
                window.PreviewKeyDown+=delegate(object s,KeyEventArgs e) {if(e.Key==Key.Escape && !dragging) {e.Handled=true;Dismiss();}};
                window.Closed+=delegate {Stop();};
                timeout.Tick+=delegate {
                    if(preparing || dragging || window.IsMouseOver || window.IsMouseCaptureWithin || window.IsKeyboardFocusWithin)
                        idle.Restart();
                    else if(idle.Elapsed.TotalSeconds>=12) Dismiss();
                };
                wave=new EdgeWave();
            }

            static FrameworkElement FileBadge(JournalItem[] items,bool hc) {
                var item=items[0];
                var face=new Grid {Height=55,Width=64,IsHitTestVisible=false};
                var paper=hc ? SystemColors.WindowBrush : Brushes.White;
                var edge=hc ? SystemColors.WindowTextBrush : frost;
                if(items.Length>1) face.Children.Add(new Border {Width=34,Height=43,Background=hc ? paper : frost,
                    BorderBrush=edge,BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(5),
                    RenderTransformOrigin=new Point(.5,.5),RenderTransform=new RotateTransform(-13),Margin=new Thickness(0,0,11,4)});
                if(item.Directory) {
                    var folder=ComposerIcon(MaterialIcons.Folder,41);
                    folder.Fill=paper;folder.Stroke=edge;
                    face.Children.Add(folder);
                } else {
                    var doc=new Canvas {Width=38,Height=48};
                    doc.Children.Add(new System.Windows.Shapes.Path {
                        Data=Geometry.Parse("M5,0 H25 L38,13 V43 Q38,48 33,48 H5 Q0,48 0,43 V5 Q0,0 5,0 Z"),
                        Fill=paper,Stroke=edge,StrokeThickness=1});
                    doc.Children.Add(new System.Windows.Shapes.Path {Data=Geometry.Parse("M25,0 V10 Q25,13 28,13 H38 Z"),Fill=edge});
                    doc.Children.Add(new System.Windows.Shapes.Path {Data=Geometry.Parse("M7,12 H18 M7,19 H29"),
                        Stroke=hc ? edge : cobalt,StrokeThickness=2,Opacity=hc ? 1 : .45});
                    string ext=Path.GetExtension(item.Name).TrimStart('.').ToUpperInvariant();
                    if(ext.Length==0 || ext.Length>5) ext="ФАЙЛ";
                    var badge=new Border {Width=36,Height=16,CornerRadius=new CornerRadius(4),
                        Background=hc ? SystemColors.HighlightBrush : cobalt,Child=new TextBlock {
                            Text=ext,FontSize=ext.Length>4 ? 9 : 10,FontWeight=FontWeights.Bold,
                            TextAlignment=TextAlignment.Center,VerticalAlignment=VerticalAlignment.Center,
                            Foreground=hc ? SystemColors.HighlightTextBrush : Brushes.White}};
                    System.Windows.Controls.Canvas.SetTop(badge,27);System.Windows.Controls.Canvas.SetLeft(badge,-3);
                    doc.Children.Add(badge);
                    face.Children.Add(doc);
                }
                if(items.Length>1) face.Children.Add(new Border {Background=edge,CornerRadius=new CornerRadius(10),
                    BorderThickness=new Thickness(1),BorderBrush=paper,MinWidth=21,Height=21,Padding=new Thickness(3,0,3,0),
                    VerticalAlignment=VerticalAlignment.Top,HorizontalAlignment=HorizontalAlignment.Right,
                    Child=new TextBlock {Text=items.Length.ToString(),TextAlignment=TextAlignment.Center,
                        FontWeight=FontWeights.Bold,FontSize=11,VerticalAlignment=VerticalAlignment.Center,Foreground=hc ? paper : navy}});
                return face;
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
                return true;
            }

            void Open() {
                if(closing || preparing || dragging) return;
                app.Guard(delegate {app.OpenConversation(Message.ConversationKey);Dismiss();});
            }
            void Pressed(object sender,MouseButtonEventArgs e) {
                e.Handled=true;
                if(closing || preparing || app.journalDragging || !token.CaptureMouse()) return;
                press=e.GetPosition(window);
                app.waitForEdgeRelease=true;
            }
            void Released(object sender,MouseButtonEventArgs e) {
                e.Handled=true;
                bool click=press.HasValue && new Rect(token.RenderSize).Contains(e.GetPosition(token));
                press=null;token.ReleaseMouseCapture();
                if(click) Open();
            }

            // Resolve the actual saved paths (including collision suffixes) through
            // the chat's verified attachment resolver, never the sender's filenames.
            string[] ResolveFiles(CancellationToken cancel) {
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
                    if(item.Directory) continue;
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
                if(!press.HasValue || e.LeftButton!=MouseButtonState.Pressed || closing || preparing) return;
                Vector delta=e.GetPosition(window)-press.Value;
                if(Math.Abs(delta.X)<SystemParameters.MinimumHorizontalDragDistance &&
                   Math.Abs(delta.Y)<SystemParameters.MinimumVerticalDragDistance) return;
                press=null;
                preparing=true;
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
                    token.ReleaseMouseCapture();
                    dragging=app.journalDragging=true;
                    try {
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
                timeout.Stop();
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
