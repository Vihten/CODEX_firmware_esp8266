using System;
using System.Diagnostics;
using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Interop;
using System.Windows.Media;
using PixelRect=System.Drawing.Rectangle;

namespace OfficeChat {
    partial class ChatApp {
        // A visible drag is the only reason to keep a rendering callback.
        abstract class DropLight : FrameworkElement {
            protected const double Tau=2*Math.PI;
            protected double phase=.108;
            readonly Stopwatch clock=new Stopwatch();
            double lastTick;
            protected DropLight() {
                IsHitTestVisible=false;
                ClipToBounds=true;
                IsVisibleChanged+=delegate {if(!IsVisible) Stop();};
            }
            protected void Start() {
                if(!Motion.Enabled || !IsVisible || clock.IsRunning) return;
                lastTick=0;
                clock.Restart();
                CompositionTarget.Rendering+=Tick;
            }
            protected void Stop() {
                if(!clock.IsRunning) return;
                clock.Stop();
                CompositionTarget.Rendering-=Tick;
            }
            void Tick(object sender,EventArgs args) {
                double now=clock.Elapsed.TotalSeconds;
                if(now-lastTick<.015) return;
                if(!Motion.Enabled) {Stop();return;}
                lastTick=now;
                phase=(.108+now/4)%1;
                InvalidateVisual();
            }
        }

        // Light can extend past the OLE target. This layer is never a target
        // itself, never activates, and sits immediately behind the input HWND.
        sealed class EdgeWave : DropLight {
            const int Depth=240, Length=512;
            readonly Window layer;
            readonly IntPtr hwnd;
            FormattedText name;
            MatrixTransform axis;
            Point textOrigin;
            double crest;
            bool contrast,diagonal;

            public EdgeWave() {
                layer=new Window {
                    Title="AirDrop · Хвиля",Content=this,WindowStyle=WindowStyle.None,
                    ResizeMode=ResizeMode.NoResize,WindowStartupLocation=WindowStartupLocation.Manual,
                    ShowInTaskbar=false,ShowActivated=false,Focusable=false,Topmost=true,
                    AllowsTransparency=true,Background=Brushes.Transparent,IsHitTestVisible=false,
                    Width=1,Height=1,Left=-32000,Top=-32000
                };
                MakePassive(layer);
                hwnd=new WindowInteropHelper(layer).EnsureHandle();
            }

            public bool Show(IntPtr input,PixelRect screen,PixelRect hit,int dx,int dy,double scale,string recipient) {
                if((TaskShell.GetWindowLong(hwnd,-20)&0x080000A0)!=0x080000A0) return false;
                bool side=dx!=0;
                diagonal=side && dy!=0;
                int w=Math.Min(screen.Width,(int)((diagonal ? 280 : side ? Depth : Length)*scale));
                int h=Math.Min(screen.Height,(int)((diagonal ? 280 : side ? Length : Depth)*scale));
                int cx=hit.X+hit.Width/2, cy=hit.Y+hit.Height/2;
                int x=side ? (dx<0 ? screen.Left : screen.Right-w) :
                    Math.Max(screen.Left,Math.Min(screen.Right-w,cx-w/2));
                int y=dy<0 ? screen.Top : dy>0 ? screen.Bottom-h :
                    Math.Max(screen.Top,Math.Min(screen.Bottom-h,cy-h/2));
                contrast=SystemParameters.HighContrast;
                name=new FormattedText(recipient,CultureInfo.CurrentUICulture,FlowDirection.LeftToRight,
                    new Typeface(BodyFont,FontStyles.Normal,FontWeights.SemiBold,FontStretches.Normal),
                    19,contrast ? SystemColors.HighlightTextBrush : Brushes.White,scale);
                AutomationProperties.SetName(this,"AirDrop · "+recipient);
                double center=(side ? cy-y : cx-x)/scale;
                double inset=side ? Math.Min(17,(w/scale-name.Width)/2) : 22;
                crest=side ? inset+name.Width+27 : 62;
                // Rotate the light, never the label. Diagonals share one arc and
                // one particle field across the two exposed sides of the corner.
                Point mid;
                if(diagonal) {
                    double ux=-dx/Math.Sqrt(2),uy=-dy/Math.Sqrt(2);
                    axis=new MatrixTransform(new Matrix(ux,uy,-uy,ux,dx>0 ? w/scale : 0,dy>0 ? h/scale : 0));
                    mid=new Point((cx-x)/scale,(cy-y)/scale);
                    crest=125;
                } else {
                    axis=new MatrixTransform(side ? new Matrix(-dx,0,0,1,dx>0 ? w/scale : 0,center) :
                        new Matrix(0,-dy,1,0,center,dy>0 ? h/scale : 0));
                    mid=axis.Transform(new Point(side ? inset+name.Width/2 : inset+name.Height/2,0));
                }
                textOrigin=new Point(Math.Round(mid.X-name.Width/2),Math.Round(mid.Y-name.Height/2));
                Stop();
                phase=.108;
                InvalidateVisual();
                layer.Show();
                if(!TaskShell.SetWindowPos(hwnd,input,x,y,w,h,0x0010)) {
                    layer.Hide();
                    return false;
                }
                Start();
                return layer.IsVisible;
            }

            public void Dismiss() {
                Stop();
                if(layer.IsVisible) layer.Hide();
            }
            // Brushes, pens and particle seeds are shared across frames. Fade
            // both ends of the ribbon so the layer never has a rectangular seam.
            static T Freeze<T>(T value) where T:Freezable {value.Freeze();return value;}
            static Color Rgba(uint argb) {
                return Color.FromArgb((byte)(argb>>24),(byte)(argb>>16),(byte)(argb>>8),(byte)argb);
            }
            static Brush Halo(uint argb) {
                var brush=new RadialGradientBrush(Rgba(argb),Rgba(argb&0xffffff));
                brush.GradientStops.Add(new GradientStop(Rgba((argb&0xffffff)|(((argb>>24)*27/100)<<24)),.5));
                return Freeze(brush);
            }
            static Brush Along(uint end,uint shoulder,uint middle) {
                var brush=new LinearGradientBrush {MappingMode=BrushMappingMode.Absolute,
                    StartPoint=new Point(0,-Length/2),EndPoint=new Point(0,Length/2)};
                uint[] colors={end&0xffffff,end,shoulder,middle,shoulder,end,end&0xffffff};
                double[] at={0,.20,.4,.5,.6,.8,1};
                for(int i=0;i<colors.Length;i++) brush.GradientStops.Add(new GradientStop(Rgba(colors[i]),at[i]));
                return Freeze(brush);
            }
            static readonly Brush back=Halo(0xfa031734), azure=Halo(0xab006bff), mist=Halo(0xb000ddff),
                hot=Halo(0xe0b0fbff), shade=Halo(0xe300214a), shine=Halo(0x8800eaff),
                body=Along(0x282da6ff,0x4200cfff,0x890053bf),
                rim=Along(0x46c1faff,0xc8adfaff,0xdb00deff);
            static readonly Pen fine=Freeze(new Pen(rim,.73)), ridge=Freeze(new Pen(rim,1.5)),
                thread=Freeze(new Pen(Along(0x2693f4ff,0x5093f4ff,0x4993f4ff),.72));
            static readonly Pen fiber=Freeze(new Pen(new SolidColorBrush(Rgba(0x3522caff)),.66));
            static readonly Brush[] heads=new Brush[16];
            static readonly Pen[,] tails=new Pen[16,3];
            struct Spark {
                public double Sign,Offset,Speed,Height,Spread,Curve,Distance,Rail,Bend,Radius,Tail,Alpha;
            }
            static readonly Spark[] sparks=new Spark[82];
            static EdgeWave() {
                long seed=94485;
                Func<double> random=delegate {seed=seed*16807%2147483647; return seed/2147483647.0;};
                for(int i=0;i<sparks.Length;i++) {
                    sparks[i]=new Spark {
                        Sign=i%2==0 ? -1 : 1,Offset=random(),Speed=1+(i%5==1 ? 2 : 1)*(random()>.25 ? 1 : 0),
                        Height=i/2%3==0 ? .095+random()*.66 : .65+random()*.66,
                        Spread=-8+random()*83,Curve=random()*23-11.5,Distance=38+116*random(),
                        Rail=2.1+random()*1.7,Bend=random()*Tau,Radius=.4+Math.Pow(random(),1.4)*1.04,
                        Tail=.025+random()*.112,Alpha=.53+random()*.47
                    };
                }
                for(int a=0;a<16;a++) {
                    heads[a]=Freeze(new SolidColorBrush(Color.FromArgb((byte)(a*17),200,251,255)));
                    for(int i=0;i<3;i++) tails[a,i]=Freeze(new Pen(new SolidColorBrush(
                        Color.FromArgb((byte)(a*(13-5*i)),(byte)(i==0 ? 120 : 0),(byte)(227-i*34),255)),1.1-i*.19));
                }
            }

            // One continuous ribbon behind the picker. The existing avatar
            // cells still own hit testing. Gaps do not accept drops.
            public sealed class Shelf : DropLight {
                static readonly Brush glass=Freeze(new LinearGradientBrush(Rgba(0xef094c79),Rgba(0xf202203e),90));
                static readonly Brush ice=Halo(0xffbdfaff);
                static readonly Pen seam=Freeze(new Pen(new SolidColorBrush(Rgba(0xe07defff)),1.4));
                static readonly Pen ripple=Freeze(new Pen(new SolidColorBrush(Rgba(0x722acbff)),.85));
                static readonly Pen line=Freeze(new Pen(new SolidColorBrush(Rgba(0x75d6ffff)),.85));
                int index=-1, count;
                public void Select(int slot,int total) {
                    index=slot;
                    count=total;
                    if(index<0) Stop();
                    else Start();
                    InvalidateVisual();
                }

                protected override void OnRender(DrawingContext dc) {
                    double w=ActualWidth,h=ActualHeight;
                    if(w<32 || h<24) return;
                    if(SystemParameters.HighContrast) {
                        dc.DrawRectangle(SystemColors.WindowBrush,null,new Rect(RenderSize));
                        return;
                    }
                    bool active=index>=0 && count>0;
                    double pitch=(w-10)/Math.Max(1,count);
                    double cx=active ? 5+pitch*(index+.5) : w/2;
                    double t=active ? phase*Tau : 0;
                    var band=new Rect(0,-14,w,h+13);
                    dc.DrawRoundedRectangle(glass,line,band,16,16);
                    dc.PushClip(new RectangleGeometry(band,16,16));
                    // Keep names on an unbroken dark field. The light pools
                    // above the text and gathers along the lower rim.
                    for(int i=0;i<count;i++) {
                        var p=new Point(5+pitch*(i+.5),h*.34);
                        if(i==index) {
                            dc.DrawEllipse(azure,null,p,pitch*.92,61);
                            dc.DrawEllipse(mist,null,p,pitch*.63,43);
                        }
                        dc.DrawEllipse(i==index ? ice : hot,null,p,36,33);
                    }
                    dc.DrawEllipse(shine,null,new Point(cx,h),active ? 99 : w*.65,17);
                    for(int j=0;j<5;j++) {
                        var path=new StreamGeometry();
                        using(var ctx=path.Open()) {
                            for(int x=0;x<=w+3;x+=3) {
                                double d=x-cx;
                                double lift=active ? Math.Exp(-d*d/2200) : 0;
                                double y=h-3-j*1.1+1.7*Math.Sin(x*.037+j+t)-
                                    (6+2*Math.Sin(t+j*.64))*lift+1.2*Math.Cos(.061*d-j*.5-t);
                                if(x==0) ctx.BeginFigure(new Point(0,y),false,false);
                                else ctx.LineTo(new Point(x,y),true,true);
                            }
                        }
                        path.Freeze();
                        dc.DrawGeometry(null,j==2 ? seam : ripple,path);
                    }
                    if(active) {
                        for(int i=0;i<36;i++) {
                            Spark s=sparks[i];
                            double u=1-(s.Offset+phase*s.Speed)%1;
                            double x=cx+s.Sign*(9+(s.Distance*.72)*u);
                            double y=h-5-9*(1-u)*(1-u)+Math.Sin(s.Bend+u*6+t)*4;
                            int a=(int)(15*s.Alpha*Math.Sin(u*Math.PI));
                            var p=new Point(x,y);
                            dc.DrawLine(tails[a,0],p,new Point(x+s.Sign*s.Tail*54,y+1));
                            dc.DrawEllipse(heads[a],null,p,s.Radius,s.Radius);
                        }
                        Glint(dc,new Point(cx+17*Math.Sin(t),h-13),4,Brushes.White);
                    }
                    dc.Pop();
                }
            }

            double Profile(double y,double j,double t) {
                if(diagonal) return crest-y*y*.0036+3*j+4*Math.Sin(t+.034*y+.45*j)+2*Math.Cos(t*2-.027*y);
                double hump=Math.Exp(-Math.Pow(Math.Abs(y)/58,1.74));
                return 8+5*j+(crest-8-j*2+3*Math.Cos(t+.6*j))*hump+
                    (1-hump)*(8*Math.Sin(.039*y+t+.88*j)+4*Math.Sin(.061*y-2*t+.6*j)+5*Math.Cos(t-.022*y));
            }
            void Ribbon(DrawingContext dc,double t) {
                dc.DrawEllipse(back,null,new Point(0,0),crest+30,110);
                dc.DrawEllipse(azure,null,new Point(0,0),crest+65,170);
                dc.DrawEllipse(mist,null,new Point(15,0),crest+31,107);
                for(int j=4;j>=-10;j--) {
                    var path=new StreamGeometry();
                    using(var ctx=path.Open()) {
                        bool fill=j>=0;
                        ctx.BeginFigure(new Point(-4,-Length/2),fill,fill);
                        for(int y=-Length/2;y<=Length/2;y+=4) {
                            double x=fill || diagonal ? Profile(y,j,t) : 6-3*j+5*Math.Sin(.029*y-t-.08*(j+1))+
                                (crest-36)*Math.Exp(-y*y/2601.0)+9*Math.Sin(t+.03*y-.25*(j+1));
                            ctx.LineTo(new Point(x,y),true,true);
                        }
                        if(fill) ctx.LineTo(new Point(-4,Length/2),false,false);
                    }
                    path.Freeze();
                    dc.DrawGeometry(j>=0 ? body : null,j<0 ? thread : j==2 ? ridge : fine,path);
                }
                dc.DrawEllipse(shine,null,new Point(6,0),11,Length/2);
                dc.DrawEllipse(shade,null,new Point(15,0),crest*1.25,54);
                for(int sign=-1;sign<=1;sign+=2) {
                    double y=sign*(45+13*Math.Sin(t+sign));
                    var p=new Point(Profile(y,1,t),y);
                    dc.DrawEllipse(mist,null,p,29,36);
                    dc.DrawEllipse(hot,null,p,11,17);
                }
            }
            static Point Arc(Spark s,double start,double hit,double sway,double u) {
                double p=1-Math.Pow(1-u,1.3);
                return new Point(start+Math.Min(Depth-start,s.Distance)*p,
                    hit+s.Sign*(s.Spread*p+s.Curve*Math.Sin(Math.PI*u)+sway*u));
            }

            static void Glint(DrawingContext dc,Point p,double radius,Brush brush) {
                dc.DrawEllipse(hot,null,p,radius*1.25,radius*2);
                dc.DrawEllipse(brush,null,p,radius*.1,radius*1.7);
                dc.DrawEllipse(brush,null,p,radius,.65);
            }

            void Inflow(DrawingContext dc,double t) {
                for(int i=0;i<sparks.Length;i++) {
                    Spark s=sparks[i];
                    double u=1-(s.Offset+s.Speed*phase)%1;
                    double hit=s.Sign*(45+13*Math.Sin(t+s.Sign))*s.Height+3.6*Math.Sin(t+s.Bend);
                    double start=Profile(hit,s.Rail,t), sway=5*Math.Cos(t+s.Bend);
                    var head=Arc(s,start,hit,sway,u);
                    double alpha=(1-u*u*u)*Math.Min(1,u*11)*s.Alpha*Math.Min(1,(116-Math.Abs(head.Y))/44);
                    if(i%7==0) {
                        var path=new StreamGeometry();
                        using(var ctx=path.Open()) {
                            ctx.BeginFigure(new Point(start,hit),false,false);
                            for(int n=1;n<=12;n++) ctx.LineTo(Arc(s,start,hit,sway,n/14.0),true,true);
                        }
                        path.Freeze();
                        dc.DrawGeometry(null,fiber,path);
                    }
                    int a=(int)(alpha*15+.5);
                    if(a<=0) continue;
                    var prev=head;
                    for(int j=0;j<3;j++) {
                        var next=Arc(s,start,hit,sway,Math.Min(1,u+s.Tail*(j+1)/3));
                        dc.DrawLine(tails[a,j],prev,next);
                        prev=next;
                    }
                    if(s.Radius>.84 && a>3) dc.DrawEllipse(shine,null,head,4*s.Radius,4*s.Radius);
                    dc.DrawEllipse(heads[a],null,head,s.Radius,s.Radius);
                    if(i%13==0 && a>6) Glint(dc,head,2.6,heads[a]);
                }
                for(int i=0;i<20;i++) {
                    double f=(phase*(i%3+1)+i*.618)%1, y=(i%2==0 ? -98 : 98)*(1-f);
                    var p=new Point(Profile(y,3,t)+2+5*Math.Sin(2.1*i),y);
                    int a=(int)(15*Math.Sin(Math.PI*f));
                    if(a>4) dc.DrawEllipse(shine,null,p,4,4);
                    dc.DrawEllipse(heads[a],null,p,.85,.85);
                }
                double at=72*Math.Sin(t);
                Glint(dc,new Point(Profile(at,2,t),at),7,Brushes.White);
            }

            protected override void OnRender(DrawingContext dc) {
                if(name==null) return;
                if(contrast) {
                    dc.DrawRoundedRectangle(SystemColors.HighlightBrush,null,
                        new Rect(textOrigin.X-6,textOrigin.Y-4,name.Width+12,name.Height+8),5,5);
                } else {
                    dc.PushTransform(axis);
                    double t=phase*Tau;
                    Ribbon(dc,t);
                    Inflow(dc,t);
                    dc.Pop();
                    dc.DrawEllipse(back,null,new Point(textOrigin.X+name.Width/2,textOrigin.Y+name.Height/2),
                        name.Width*.75+8,name.Height);
                }
                dc.DrawText(name,textOrigin);
            }
        }
    }
}
