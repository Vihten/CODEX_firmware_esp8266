using System;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using PixelRect=System.Drawing.Rectangle;

namespace OfficeChat {
    partial class ChatApp {
        sealed partial class EdgeWave {
            // A passive light field behind the compact contact picker.
            // Outside its tiles the desktop stays the native file drop target.
            public sealed class ShelfBackdrop : FrameworkElement {
                readonly Window layer;
                readonly IntPtr hwnd;
                int generation;
                double center,halfWidth,depth;
                Brush water;
                StreamGeometry surface;
                static readonly TranslateTransform ripple=Freeze(new TranslateTransform(0,4));
                static readonly Pen strand=Freeze(new Pen(new SolidColorBrush(Rgba(0x865eeaff)),.95));
                static readonly Pen fringe=Freeze(new Pen(new SolidColorBrush(Rgba(0x524fcaff)),.73));

                public ShelfBackdrop() {
                    IsHitTestVisible=false;
                    layer=new Window {Title="AirDrop · Світіння",Content=this,WindowStyle=WindowStyle.None,
                        ResizeMode=ResizeMode.NoResize,WindowStartupLocation=WindowStartupLocation.Manual,
                        ShowInTaskbar=false,ShowActivated=false,Focusable=false,Topmost=true,
                        AllowsTransparency=true,Background=Brushes.Transparent,IsHitTestVisible=false,
                        Width=1,Height=1,Left=-32000,Top=-32000};
                    MakePassive(layer);
                    hwnd=new WindowInteropHelper(layer).EnsureHandle();
                }

                public bool Open(IntPtr input,PixelRect screen,PixelRect area,double scale,double baseline) {
                    if((TaskShell.GetWindowLong(hwnd,-20)&0x080000A0)!=0x080000A0) return false;
                    generation++;
                    halfWidth=area.Width/(2*scale);
                    center=(area.Left-screen.Left)/scale+halfWidth;
                    depth=baseline;
                    water=Freeze(new LinearGradientBrush(Rgba(0x8b31cdff),Rgba(0xed032343),90) {
                        MappingMode=BrushMappingMode.Absolute,StartPoint=new Point(),EndPoint=new Point(0,depth),
                        GradientStops={new GradientStop(Rgba(0xe5084e7c),.065),new GradientStop(Rgba(0xf307375b),.22),
                            new GradientStop(Rgba(0xeb0c456b),.58)}});
                    SetContour(null);
                    EdgeMotion.Move(this,0,depth,true,!layer.IsVisible,260);
                    layer.Show();
                    if(TaskShell.SetWindowPos(hwnd,input,screen.Left,area.Top,screen.Width,area.Height,0x0010)) return true;
                    layer.Hide();
                    return false;
                }
                public void Dismiss(bool immediate) {
                    if(!layer.IsVisible) return;
                    int token=++generation;
                    if(immediate) layer.Hide();
                    else EdgeMotion.Move(this,0,depth,false,false,205,delegate {
                        if(token==generation) layer.Hide();
                    });
                }

                // Rebuild only during the brief change of selection. Extend
                // the same curve beyond the end contacts to avoid clipped tips.
                public void SetContour(Func<double,double> profile) {
                    var shape=new StreamGeometry();
                    double wing=halfWidth+210;
                    int steps=(int)Math.Ceiling(wing/2);
                    using(var g=shape.Open()) {
                        g.BeginFigure(new Point(center-wing,-2),true,true);
                        for(int i=-steps;i<=steps;i++) {
                            double x=i*wing/steps;
                            double y=profile==null ? depth : profile(x+halfWidth);
                            double u=Math.Max(0,(Math.Abs(x)-halfWidth+11)/221);
                            double fall=(1-u)*(1-u)*(1+2*u);
                            g.LineTo(new Point(center+x,y*fall),true,true);
                        }
                        g.LineTo(new Point(center+wing,-2),false,false);
                    }
                    surface=Freeze(shape);
                    InvalidateVisual();
                }

                protected override void OnRender(DrawingContext dc) {
                    if(depth<=0 || ActualWidth<=0) return;
                    dc.PushTransform(new MatrixTransform(1,0,0,-1,0,ActualHeight));
                    dc.PushTransform(new MatrixTransform(0,1,1,0,0,0));
                    DrawWash(dc,ActualWidth);
                    dc.Pop();
                    dc.DrawEllipse(azure,null,new Point(center,0),halfWidth+265,depth+60);
                    dc.DrawGeometry(water,strand,surface);
                    dc.PushTransform(ripple);
                    dc.DrawGeometry(null,fringe,surface);
                    dc.PushTransform(ripple);
                    dc.DrawGeometry(null,fringe,surface);
                    dc.Pop();
                    dc.Pop();
                    dc.DrawRectangle(lip,null,new Rect(0,0,ActualWidth,1.4));
                    dc.Pop();
                }
            }
        }
    }
}
