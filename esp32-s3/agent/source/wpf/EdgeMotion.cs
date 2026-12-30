using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using PixelRect=System.Drawing.Rectangle;

namespace OfficeChat {
    partial class ChatApp {
        static class EdgeMotion {
            public static DoubleAnimation Ease(double from,double to,int ms) {
                return new DoubleAnimation(from,to,TimeSpan.FromMilliseconds(ms)) {
                    EasingFunction=new QuadraticEase {EasingMode=EasingMode.EaseOut},FillBehavior=FillBehavior.Stop};
            }

            // Sample the live transform before replacing its clock. Reversing a
            // partially opened wave therefore never jumps to the end of its path.
            public static void Move(UIElement target,double x,double y,bool enter,bool restart,int ms,Action done=null) {
                var shift=target.RenderTransform as TranslateTransform;
                if(shift==null || shift.IsFrozen) target.RenderTransform=shift=new TranslateTransform();
                double beforeX=restart ? x : shift.X,beforeY=restart ? y : shift.Y;
                double beforeAlpha=restart ? 0 : target.Opacity;
                shift.BeginAnimation(TranslateTransform.XProperty,null);
                shift.BeginAnimation(TranslateTransform.YProperty,null);
                target.BeginAnimation(UIElement.OpacityProperty,null);
                shift.X=enter ? 0 : x;
                shift.Y=enter ? 0 : y;
                target.Opacity=enter ? 1 : 0;
                if(!Motion.Enabled || (!enter && beforeAlpha<.01)) {if(done!=null) done();return;}
                if(beforeX!=shift.X) shift.BeginAnimation(TranslateTransform.XProperty,Ease(beforeX,shift.X,ms));
                if(beforeY!=shift.Y) shift.BeginAnimation(TranslateTransform.YProperty,Ease(beforeY,shift.Y,ms));
                var fade=Ease(beforeAlpha,target.Opacity,ms);
                if(done!=null) fade.Completed+=delegate {done();};
                target.BeginAnimation(UIElement.OpacityProperty,fade);
            }
        }

        // A short-lived, non-interactive snapshot lets the actual OLE surface
        // disappear synchronously as Explorer switches to another drop target.
        sealed class ShelfExit {
            Window overlay;
            public void Clear() {
                var old=overlay;
                overlay=null;
                if(old!=null) old.Close();
            }
            public void Play(Grid root,PixelRect area,double scale) {
                Clear();
                if(!Motion.Enabled || area.Width<1 || area.Height<1) return;
                try {
                    var bitmap=new RenderTargetBitmap(area.Width,area.Height,96*scale,96*scale,PixelFormats.Pbgra32);
                    bitmap.Render(root);bitmap.Freeze();
                    var image=new Image {Source=bitmap,Stretch=Stretch.Fill};
                    var win=overlay=new Window {Content=image,Width=area.Width/scale,Height=area.Height/scale,
                        Left=-32000,Top=-32000,ShowInTaskbar=false,ShowActivated=false,Focusable=false,
                        Topmost=true,WindowStyle=WindowStyle.None,ResizeMode=ResizeMode.NoResize,
                        AllowsTransparency=true,Background=Brushes.Transparent,IsHitTestVisible=false};
                    MakePassive(win);
                    win.Show();
                    var hwnd=new WindowInteropHelper(win).Handle;
                    if((TaskShell.GetWindowLong(hwnd,-20)&0x080000A0)!=0x080000A0 ||
                       !TaskShell.SetWindowPos(hwnd,new IntPtr(-1),area.X,area.Y,area.Width,area.Height,0x0010)) {
                        Clear();return;
                    }
                    EdgeMotion.Move(image,0,win.Height,false,false,205,delegate {if(overlay==win) Clear();});
                } catch(Exception ex) {
                    Clear();
                    System.Diagnostics.Trace.TraceWarning("AirDrop shelf exit: {0}",ex.Message);
                }
            }
        }
    }
}
