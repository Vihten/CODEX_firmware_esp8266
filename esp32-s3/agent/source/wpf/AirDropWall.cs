using System;
using System.Diagnostics;
using System.Windows;
using System.Windows.Media;
using PixelPoint=System.Drawing.Point;

namespace OfficeChat {
    partial class ChatApp {
        sealed partial class EdgeWave {
            bool wall,vertical;
            double wallStart,wallLength,wallScale,focusAlong,targetAlong;
            long previousFrame;
            readonly TranslateTransform focus=new TranslateTransform();

            // OLE can deliver dozens of moves per frame, or none at all between
            // display ticks. Follow the latest sample without restarting a clock.
            protected override double MinimumFrame {get {return wall && focusAlong!=targetAlong ? 0 : base.MinimumFrame;}}
            void InitWall(bool side,int start,int length,double scale,double center) {
                vertical=side;
                wallStart=start;
                wallLength=length/scale;
                wallScale=scale;
                previousFrame=Stopwatch.GetTimestamp();
                SetFocus(targetAlong=center);
            }

            public void Follow(PixelPoint at) {
                if(!wall) return;
                double along=((vertical ? at.Y : at.X)-wallStart)/wallScale;
                double pad=Math.Min(wallLength/2,(vertical ? name.Height : name.Width)/2+10);
                targetAlong=Math.Max(pad,Math.Min(wallLength-pad,along));
                if(!Motion.Enabled && focusAlong!=targetAlong) {
                    SetFocus(targetAlong);
                    InvalidateVisual();
                }
            }
            void SetFocus(double along) {
                focus.Y=focusAlong=along;
                // Keep glyphs on physical pixels even at fractional scale.
                if(vertical) textOrigin.Y=Math.Round((along-name.Height/2)*wallScale)/wallScale;
                else textOrigin.X=Math.Round((along-name.Width/2)*wallScale)/wallScale;
            }
            protected override void Frame() {
                if(!wall) return;
                long now=Stopwatch.GetTimestamp();
                double dt=(now-previousFrame)/(double)Stopwatch.Frequency;
                previousFrame=now;
                if(focusAlong==targetAlong) return;
                double gap=(focusAlong-targetAlong)*Math.Exp(-dt/.033);
                SetFocus(!Motion.Enabled || Math.Abs(gap)<.04 ? targetAlong : targetAlong+gap);
            }

            // Only the feathered wash spans the display. The moving geometry is
            // bounded independently of the monitor's resolution and orientation.
            static readonly Brush wash=Freeze(new LinearGradientBrush {
                StartPoint=new Point(0,0),EndPoint=new Point(1,0),
                GradientStops={
                    new GradientStop(Rgba(0xb8a0f6ff),0),
                    new GradientStop(Rgba(0x7339d6ff),.055),
                    new GradientStop(Rgba(0x4930bbff),.23),
                    new GradientStop(Rgba(0x1940baff),.55),
                    new GradientStop(Rgba(0x0048caff),1)}});
            static readonly Brush lip=Freeze(new SolidColorBrush(Rgba(0xdac7fcff)));
            static readonly Brush veil=Along(0x124ee5ff,0x3231ceff,0x602090da);

            static void DrawWash(DrawingContext dc,double length) {
                dc.DrawRectangle(wash,null,new Rect(0,0,72,length));
                dc.DrawRectangle(lip,null,new Rect(0,0,1.4,length));
            }
            void DrawWall(DrawingContext dc,double t) {
                DrawWash(dc,wallLength);
                dc.PushTransform(focus);
                dc.DrawEllipse(azure,null,new Point(0,0),crest+69,182);
                dc.DrawEllipse(mist,null,new Point(7,0),crest+26,126);
                dc.DrawEllipse(shine,null,new Point(4,0),16,245);
                // Soft, nested currents fold around the name. One shared profile
                // per strand, independent from pointer speed and refresh rate.
                for(int j=3;j>=-3;j--) {
                    var profile=new StreamGeometry();
                    using(var path=profile.Open()) {
                        bool fill=j==0 || j==-2;
                        path.BeginFigure(new Point(-2,-Length/2),fill,fill);
                        for(int y=-Length/2;y<=Length/2;y+=8) {
                            double bell=Math.Exp(-y*y/(6400.0+520*j));
                            double wobble=Math.Sin(.029*y+t+.63*j)+.58*Math.Cos(.047*y-2*t-.37*j);
                            double x=12+2.7*j+(crest-12+1.8*j)*bell+(4.2-2*bell)*wobble;
                            path.LineTo(new Point(x,y),true,true);
                        }
                        if(fill) path.LineTo(new Point(-2,Length/2),false,false);
                    }
                    profile.Freeze();
                    dc.DrawGeometry(j==0 || j==-2 ? veil : null,j==0 ? ridge : j==2 || j==-2 ? fine : thread,profile);
                }
                dc.DrawEllipse(shade,null,new Point(18,0),crest+14,58);
                for(int sign=-1;sign<=1;sign+=2) {
                    var gate=new Point(6,sign*(33+5*Math.Sin(t+sign)));
                    dc.DrawEllipse(mist,null,gate,30,59);
                    dc.DrawEllipse(hot,null,gate,9,26);
                }
                for(int i=0;i<54;i++) {
                    Spark s=sparks[i];
                    double u=(s.Offset+(s.Speed+2)*phase)%1;
                    double alpha=Math.Min(1,Math.Min(u*4,(1-u)*10))*s.Alpha;
                    int a=(int)(15*alpha+.5);
                    if(a==0) continue;
                    double reach=Math.Min(Depth-6,crest*.65+s.Distance);
                    double spread=s.Sign*(31+s.Height*104);
                    double curve=9*Math.Sin(t+s.Bend)+s.Curve;
                    var head=TowardEdge(reach,spread,curve,u);
                    var prev=head;
                    for(int j=0;j<3;j++) {
                        var next=TowardEdge(reach,spread,curve,Math.Max(0,u-s.Tail*(j+1)/4));
                        dc.DrawLine(tails[a,j],prev,next);
                        prev=next;
                    }
                    if(s.Radius>.92 && a>4) dc.DrawEllipse(shine,null,head,4,4);
                    dc.DrawEllipse(heads[a],null,head,s.Radius,s.Radius);
                    if(i%17==0 && a>7) Glint(dc,head,2.5,heads[a]);
                }
                dc.Pop();
            }

            static Point TowardEdge(double reach,double spread,double curve,double u) {
                // Accelerate into the edge and funnel tracks above and below the label.
                double f=1-u*u;
                return new Point(reach*f,spread*f+Math.Sign(spread)*26*(1-f)+curve*4*u*(1-u));
            }
        }
    }
}
