using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Forms=System.Windows.Forms;
using PixelPoint=System.Drawing.Point;
using PixelRect=System.Drawing.Rectangle;

namespace OfficeChat {
    partial class ChatApp {
        sealed partial class EdgeReceipt {
            readonly Grid badge;
            readonly Image[] icons=new Image[2];
            Window pickup;
            IntPtr pickupHandle;
            PixelPoint? lastPoint;
            PixelRect monitor;
            double pickupScale;

            [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)]
            struct ShellInfo {
                public IntPtr Icon;
                public int Index;
                public uint Attributes;
                [MarshalAs(UnmanagedType.ByValTStr,SizeConst=260)] public string Display;
                [MarshalAs(UnmanagedType.ByValTStr,SizeConst=80)] public string Type;
            }
            [DllImport("shell32.dll",CharSet=CharSet.Unicode)]
            static extern IntPtr SHGetFileInfo(string path,uint attributes,out ShellInfo info,uint size,uint flags);

            // Ask Explorer for the local association. Never resolve links, open a
            // remote location, or inspect an incoming program to paint a receipt.
            static BitmapSource ShellIcon(JournalItem item) {
                const uint Icon=0x100,UseFileAttributes=0x10,Directory=0x10,Normal=0x80;
                var file=item.Directory ? "folder" : "file"+Path.GetExtension(item.Name);
                ShellInfo info;
                SHGetFileInfo(file,item.Directory ? Directory : Normal,out info,
                    (uint)Marshal.SizeOf(typeof(ShellInfo)),Icon|UseFileAttributes);
                if(info.Icon==IntPtr.Zero) return null;
                try {
                    var result=Imaging.CreateBitmapSourceFromHIcon(info.Icon,Int32Rect.Empty,BitmapSizeOptions.FromEmptyOptions());
                    result.Freeze();
                    return result;
                } finally {DestroyIcon(info.Icon);}
            }

            Grid FileBadge(JournalItem[] items,bool hc) {
                var face=new Grid {Height=55,Width=64,IsHitTestVisible=false};
                bool many=items.Length>1;
                for(int i=many ? 1 : 0;i>=0;i--) {
                    double size=many ? 39 : 44;
                    var tile=new Grid {Width=size,Height=size,Margin=!many ? new Thickness(0) :
                        i==0 ? new Thickness(7,9,0,0) : new Thickness(0,0,20,10)};
                    var fallback=ComposerIcon(items[i].Directory ? MaterialIcons.Folder : MaterialIcons.File,32);
                    fallback.Stroke=hc ? SystemColors.WindowTextBrush : Brushes.White;
                    tile.Children.Add(fallback);
                    var image=icons[i]=new Image {Stretch=Stretch.Uniform,SnapsToDevicePixels=true};
                    RenderOptions.SetBitmapScalingMode(image,BitmapScalingMode.HighQuality);
                    tile.Children.Add(image);
                    face.Children.Add(tile);
                }
                if(many) face.Children.Add(new Border {Background=hc ? SystemColors.HighlightBrush : frost,
                    BorderBrush=hc ? SystemColors.WindowTextBrush : navy,BorderThickness=new Thickness(1),
                    CornerRadius=new CornerRadius(10),MinWidth=21,Height=21,Padding=new Thickness(3,0,3,0),
                    VerticalAlignment=VerticalAlignment.Top,HorizontalAlignment=HorizontalAlignment.Right,
                    Child=new TextBlock {Text=items.Length.ToString(),TextAlignment=TextAlignment.Center,
                        FontWeight=FontWeights.Bold,FontSize=11,VerticalAlignment=VerticalAlignment.Center,
                        Foreground=hc ? SystemColors.HighlightTextBrush : navy}});
                return face;
            }

            async void LoadIcon() {
                for(int i=0;i<icons.Length && icons[i]!=null && !closing;i++) {
                    try {
                        var item=Message.Items[i];
                        var bitmap=await Task.Run(()=>ShellIcon(item));
                        if(closing || bitmap==null) continue;
                        icons[i].Source=bitmap;
                        ((Grid)icons[i].Parent).Children[0].Visibility=Visibility.Hidden;
                    } catch(Exception ex) {Trace.TraceWarning("AirDrop file icon: {0}",ex.Message);}
                }
            }

            // Mirror the icon layers so a late shell result also updates the drag visual. This window never
            // owns input: Explorer must remain the actual OLE drop target.
            void BeginPickup() {
                if(pickup!=null || closing) return;
                try {
                    var thumb=new Grid {Width=64,Height=55};
                    for(int i=0;i<badge.Children.Count;i++) {
                        var child=(FrameworkElement)badge.Children[i];
                        thumb.Children.Add(new Border {Background=new VisualBrush(child),
                            HorizontalAlignment=child.HorizontalAlignment,VerticalAlignment=child.VerticalAlignment,
                            Width=child.ActualWidth,Height=child.ActualHeight,Margin=child.Margin});
                    }
                    pickup=new Window {Content=thumb,Width=64,Height=55,Left=-32000,Top=-32000,
                        WindowStyle=WindowStyle.None,ResizeMode=ResizeMode.NoResize,AllowsTransparency=true,
                        ShowActivated=false,ShowInTaskbar=false,Topmost=true,Focusable=false,IsHitTestVisible=false,
                        Background=Brushes.Transparent};
                    MakePassive(pickup);
                    pickup.Show();
                    pickupHandle=new WindowInteropHelper(pickup).Handle;
                    if((TaskShell.GetWindowLong(pickupHandle,-20)&0x080000A0)!=0x080000A0) {EndPickup();return;}
                    FollowPointer();
                    if(pickup==null) return;
                    EdgeMotion.Move(thumb,Direction.X*9,Direction.Y*9+6,true,true,130);
                    EdgeMotion.Move(badge,-Direction.X*8,-Direction.Y*8,false,false,125);
                } catch(Exception ex) {
                    EndPickup();
                    Trace.TraceWarning("AirDrop pickup: {0}",ex.Message);
                }
            }

            // GiveFeedback drives this during OLE's nested message loop. No timer
            // or position easing: the icon tracks the pointer without trailing it.
            void FollowPointer() {
                if(pickup==null) return;
                var p=Forms.Cursor.Position;
                if(lastPoint==p) return;
                lastPoint=p;
                if(!monitor.Contains(p)) {
                    monitor=Forms.Screen.FromPoint(p).Bounds;
                    pickupScale=EdgeScale(p);
                }
                int w=(int)Math.Round(64*pickupScale),h=(int)Math.Round(55*pickupScale);
                int offset=(int)Math.Round(12*pickupScale);
                // Slide along the edge rather than flipping abruptly across the cursor.
                int x=Math.Min(p.X+offset,monitor.Right-w);
                int y=Math.Min(p.Y+offset,monitor.Bottom-h);
                if(!TaskShell.SetWindowPos(pickupHandle,new IntPtr(-1),x,y,w,h,0x0010)) EndPickup();
            }

            void EndPickup() {
                if(pickup==null) return;
                var old=pickup;
                pickup=null;
                pickupHandle=IntPtr.Zero;
                lastPoint=null;
                monitor=PixelRect.Empty;
                old.Close();
                if(!closing) EdgeMotion.Move(badge,0,0,true,false,155);
            }
        }
    }
}
