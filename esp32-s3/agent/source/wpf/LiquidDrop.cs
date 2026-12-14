using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;

namespace OfficeChat {
    partial class ChatApp {
        // File drop, after the "Upload Button V2" reference. One liquid outline is traced every frame from a signed
        // distance field: the message pill, a capsule reaching from the pill to wherever the dragged file is (the neck),
        // and a bulge that carries the swallowed file. They are blended with a smooth minimum and the zero contour is
        // walked with marching squares, so the outline really follows the file. It is drawn on a layer over the whole
        // window, so nothing clips the neck. Release: the neck pulls the file into the left bulge, the bulge pushes it
        // to the right with a percentage, green floods in, a check appears and the pill shrinks to "Прикріплено".
        System.Windows.Controls.Canvas liquidLayer;
        System.Windows.Shapes.Path liquidBody, liquidDash, liquidGloss;
        GradientStop liquidBase, liquidGreen, liquidGreenEdge;
        System.Windows.Controls.Canvas liquidDoc;
        TextBlock liquidLabel, liquidPct, liquidDone, liquidTag;
        System.Windows.Shapes.Path liquidIcon, liquidTick; Grid liquidCheck;
        Point liquidPointer; bool liquidOn, liquidNear, liquidFollow, liquidBusy;
        int liquidRun;
        const double LiquidMaxWidth=300, LiquidMaxHeight=48, LiquidDockScale=0.55;

        // Spring state (S), targets (T) and velocities (V): pill width share, neck, bulge, bulge x, green sweep, file x/y.
        sealed class Springs { public double W=1,Neck,Bulge,Bx=4,Sweep,Fx=20,Fy=-40; }
        Springs ls=new Springs(), lt=new Springs(), lv=new Springs {W=0,Bx=0,Fx=0,Fy=0};

        static readonly Geometry CloudUp=Geometry.Parse("M4 14.9 A7 7 0 1 1 15.7 8 H17.5 A4.5 4.5 0 0 1 20 16.2 M12 12 V21 M16 16 L12 12 L8 16");
        static readonly Geometry CheckMark=Geometry.Parse("M20 6 L9 17 L4 12");

        void InitLiquid() {
            var root=composerWindow.Content as Grid;
            if (root==null || liquidLayer!=null) return;
            liquidLayer=new System.Windows.Controls.Canvas {IsHitTestVisible=false,Visibility=Visibility.Collapsed};
            Grid.SetRowSpan(liquidLayer,2); Panel.SetZIndex(liquidLayer,1000);
            root.Children.Add(liquidLayer);
            var fill=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(1,0)};
            liquidBase=new GradientStop(Color.FromRgb(0xE6,0xF1,0xF8),1); liquidGreenEdge=new GradientStop(Color.FromRgb(0x5C,0xB8,0xF2),1); liquidGreen=new GradientStop(Color.FromRgb(0x1C,0x6F,0xC4),1);
            fill.GradientStops.Add(liquidBase); fill.GradientStops.Add(liquidGreenEdge); fill.GradientStops.Add(liquidGreen);
            liquidBody=new System.Windows.Shapes.Path {Fill=fill,Stroke=Brushes.White,StrokeThickness=4,StrokeLineJoin=PenLineJoin.Round,
                Effect=new DropShadowEffect {BlurRadius=10,ShadowDepth=2,Opacity=0.18,Direction=270,Color=Color.FromRgb(0x1E,0x4E,0x7A)}};
            liquidDash=new System.Windows.Shapes.Path {Stroke=new SolidColorBrush(Color.FromRgb(0x3A,0x9A,0xE0)),StrokeThickness=1.6,
                StrokeDashArray=new DoubleCollection(new double[] {3.2,2.6}),StrokeLineJoin=PenLineJoin.Round,Opacity=0};
            // Aero gloss: the same outline again, washed with a white band that fades out towards the middle.
            var sheen=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(0,1)};
            sheen.GradientStops.Add(new GradientStop(Color.FromArgb(200,255,255,255),0)); sheen.GradientStops.Add(new GradientStop(Color.FromArgb(70,255,255,255),0.42));
            sheen.GradientStops.Add(new GradientStop(Color.FromArgb(0,255,255,255),0.5)); sheen.GradientStops.Add(new GradientStop(Color.FromArgb(40,255,255,255),1));
            liquidGloss=new System.Windows.Shapes.Path {Fill=sheen,IsHitTestVisible=false};
            liquidLayer.Children.Add(liquidBody); liquidLayer.Children.Add(liquidGloss); liquidLayer.Children.Add(liquidDash);

            liquidIcon=new System.Windows.Shapes.Path {Data=CloudUp,Stroke=new SolidColorBrush(Color.FromRgb(0x2E,0x5E,0x86)),StrokeThickness=2,
                StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,StrokeLineJoin=PenLineJoin.Round,Stretch=Stretch.Uniform,Width=20,Height=20};
            liquidLabel=new TextBlock {FontSize=15.5,FontWeight=FontWeights.SemiBold,Foreground=new SolidColorBrush(Color.FromRgb(0x14,0x3C,0x5E)),TextTrimming=TextTrimming.CharacterEllipsis};
            liquidDone=new TextBlock {Text="Прикріплено",FontSize=15.5,FontWeight=FontWeights.SemiBold,Foreground=Brushes.White,Opacity=0};
            liquidPct=new TextBlock {FontSize=13,FontWeight=FontWeights.SemiBold,Foreground=new SolidColorBrush(Color.FromRgb(0x5A,0x7A,0x96)),Opacity=0};
            // Done badge: a white glass bead with a blue check that draws itself.
            liquidCheck=new Grid {Width=32,Height=32,Opacity=0,RenderTransformOrigin=new Point(0.5,0.5),RenderTransform=new ScaleTransform(1,1)};
            liquidCheck.Children.Add(new System.Windows.Shapes.Ellipse {Fill=new RadialGradientBrush(Colors.White,Color.FromRgb(0xE4,0xF2,0xFC)) {GradientOrigin=new Point(0.35,0.25)},
                Stroke=new SolidColorBrush(Color.FromArgb(230,255,255,255)),StrokeThickness=1,Effect=new DropShadowEffect {BlurRadius=10,ShadowDepth=2,Opacity=0.35,Direction=270,Color=Color.FromRgb(0x0A,0x3A,0x70)}});
            liquidCheck.Children.Add(new Border {Height=13,Margin=new Thickness(5,2,5,0),VerticalAlignment=VerticalAlignment.Top,CornerRadius=new CornerRadius(8,8,4,4),
                Background=new LinearGradientBrush(Color.FromArgb(200,255,255,255),Color.FromArgb(0,255,255,255),90)});
            liquidTick=new System.Windows.Shapes.Path {Data=Geometry.Parse("M9.5,16.5 L14,21 L23,11.5"),Stroke=new SolidColorBrush(Color.FromRgb(0x1C,0x6F,0xC4)),StrokeThickness=3.2,
                StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,StrokeLineJoin=PenLineJoin.Round,StrokeDashArray=new DoubleCollection(new double[]{8,8}),StrokeDashOffset=8};
            liquidCheck.Children.Add(liquidTick);
            liquidLayer.Children.Add(liquidCheck);
            liquidLayer.Children.Add(liquidIcon); liquidLayer.Children.Add(liquidLabel); liquidLayer.Children.Add(liquidDone); liquidLayer.Children.Add(liquidPct);

            // The dragged file: a sheet with a folded corner, text lines and a coloured type tag.
            liquidDoc=new System.Windows.Controls.Canvas {Width=42,Height=54,Opacity=0,RenderTransformOrigin=new Point(0.5,1),RenderTransform=new ScaleTransform(0.7,0.7)};
            var sheet=new System.Windows.Shapes.Path {Data=Geometry.Parse("M5,0 H30 L42,11 V49 A5,5 0 0 1 37,54 H5 A5,5 0 0 1 0,49 V5 A5,5 0 0 1 5,0 Z"),Fill=Brushes.White,
                Effect=new DropShadowEffect {BlurRadius=14,ShadowDepth=5,Opacity=0.2,Direction=270}};
            liquidDoc.Children.Add(sheet);
            liquidDoc.Children.Add(new System.Windows.Shapes.Path {Data=Geometry.Parse("M30,0 V8 A3,3 0 0 0 33,11 H42 Z"),Fill=new SolidColorBrush(Color.FromRgb(0xDD,0xE6,0xEE))});
            double[][] lines={new[]{9.0,6,19},new[]{14.0,6,24},new[]{19.0,6,15}};
            foreach (var l in lines) {
                var bar=new Border {Width=l[2],Height=2.6,CornerRadius=new CornerRadius(1.3),Background=new SolidColorBrush(Color.FromRgb(0xD3,0xDD,0xE6))};
                System.Windows.Controls.Canvas.SetLeft(bar,l[1]); System.Windows.Controls.Canvas.SetTop(bar,l[0]); liquidDoc.Children.Add(bar);
            }
            liquidTag=new TextBlock {FontSize=7.5,FontWeight=FontWeights.Bold,Foreground=Brushes.White,Padding=new Thickness(4,1,4,1)};
            var tag=new Border {Child=liquidTag,CornerRadius=new CornerRadius(3),Background=new SolidColorBrush(Color.FromRgb(0x2A,0x7F,0xD4))};
            System.Windows.Controls.Canvas.SetLeft(tag,5); System.Windows.Controls.Canvas.SetBottom(tag,7); System.Windows.Controls.Canvas.SetTop(tag,38);
            liquidDoc.Children.Add(tag);
            liquidLayer.Children.Add(liquidDoc);
            CompositionTarget.Rendering+=LiquidTick;
        }

        Rect LiquidPill() {
            var p=composerFieldFrame.TranslatePoint(new Point(0,0),liquidLayer);
            double w=Math.Min(LiquidMaxWidth,composerFieldFrame.ActualWidth);
            double h=Math.Min(LiquidMaxHeight,composerFieldFrame.ActualHeight);
            return new Rect(p.X+(composerFieldFrame.ActualWidth-w)/2,p.Y+composerFieldFrame.ActualHeight-h,w,h);
        }

        // Called on every drag-over with the pointer in layer coordinates.
        void LiquidAim(Point at,string name,bool near) {
            if (liquidLayer==null || liquidBusy || !Motion.Enabled) return;
            var pill=LiquidPill();
            lt.Fx=Math.Max(0,Math.Min(pill.Width,at.X-pill.X));
            lt.Fy=Math.Max(-40,at.Y-pill.Y);
            liquidPointer=at;
            liquidDoc.BeginAnimation(System.Windows.Controls.Canvas.LeftProperty,null); liquidDoc.BeginAnimation(System.Windows.Controls.Canvas.TopProperty,null);
            if (!liquidOn) {
                liquidOn=true; liquidLayer.Visibility=Visibility.Visible;
                ls.Fx=lt.Fx; ls.Fy=lt.Fy; ls.Neck=0; ls.Bulge=0; ls.Sweep=0; ls.W=1;
                lt.W=1; lt.Bulge=0; lt.Sweep=0; lt.Bx=4;
                liquidFollow=true; liquidLabel.Opacity=1; liquidIcon.Data=CloudUp; liquidIcon.Opacity=1; liquidDone.Opacity=0; liquidPct.Opacity=0;
                string ext=Path.GetExtension(name ?? "").TrimStart('.').ToUpperInvariant();
                liquidTag.Text=ext.Length==0 ? "ФАЙЛ" : ext.Length>4 ? ext.Substring(0,4) : ext;
                Fade(liquidDoc,1,160); Fade(liquidLayer,1,160);
                var scale=(ScaleTransform)liquidDoc.RenderTransform; scale.BeginAnimation(ScaleTransform.ScaleXProperty,null); scale.BeginAnimation(ScaleTransform.ScaleYProperty,null); scale.ScaleX=scale.ScaleY=0.7;
            }
            if (near!=liquidNear || liquidLabel.Text.Length==0) {
                liquidNear=near;
                liquidLabel.Text=near ? "Відпустіть, щоб прикріпити" : "Перетягніть файл сюди";
                Fade(liquidDash,near ? 1 : 0,200);
                liquidBase.BeginAnimation(GradientStop.ColorProperty,new ColorAnimation(near ? Color.FromRgb(0xD5,0xEB,0xFB) : Color.FromRgb(0xE6,0xF1,0xF8),TimeSpan.FromMilliseconds(220)));
            }
            lt.Neck=near && lt.Fy<-6 ? 1 : 0;
        }

        void LiquidHide() {
            if (liquidLayer==null || !liquidOn || liquidBusy) return;
            liquidOn=false; liquidNear=false; liquidLabel.Text="";
            lt.Neck=0; liquidFollow=false; Fade(liquidDoc,0,150);
            var fade=new DoubleAnimation(0,TimeSpan.FromMilliseconds(200));
            int run=liquidRun;
            fade.Completed+=delegate { if (!liquidOn && run==liquidRun) liquidLayer.Visibility=Visibility.Collapsed; };
            liquidLayer.BeginAnimation(UIElement.OpacityProperty,fade);
        }

        static void Fade(UIElement e,double to,int ms) { e.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(to,TimeSpan.FromMilliseconds(Motion.Enabled ? ms : 0))); }

        static System.Threading.Tasks.Task Wait(int ms) { return System.Threading.Tasks.Task.Delay(ms); }

        // Release over the window: swallow, push through with a percentage, green, check, "Прикріплено". Returns its length.
        async void LiquidDropped(string name) {
            if (liquidLayer==null || !liquidOn) return;
            int run=++liquidRun; liquidBusy=true;
            composerDropHold=DateTime.Now.AddMilliseconds(6200);
            var pill=LiquidPill();
            double span=Math.Max(0,pill.Width-pill.Height*1.3);
            Fade(liquidDash,0,150); Fade(liquidIcon,0,120); Fade(liquidLabel,0,140);
            liquidFollow=false; lt.Bx=0; ls.Bx=Math.Max(0,Math.Min(span,ls.Fx-pill.Height*0.6)); lt.Bulge=1; lt.Neck=0;
            MoveDoc(ls.Bx+pill.Height*0.62-21,LiquidDockY(pill.Height),0.9,LiquidDockScale,Motion.Emphasis);
            liquidLabel.Text=name;
            await Wait(300); if (run!=liquidRun) return;
            Fade(liquidLabel,1,220);
            await Wait(120); if (run!=liquidRun) return;
            liquidBase.BeginAnimation(GradientStop.ColorProperty,new ColorAnimation(Color.FromRgb(0xE6,0xF1,0xF8),TimeSpan.FromMilliseconds(220)));
            await Wait(160); if (run!=liquidRun) return;
            await Wait(200); if (run!=liquidRun) return;
            Fade(liquidPct,1,200);
            Fade(liquidLabel,0,Motion.Quick);
            var rnd=new Random();
            for (double p=0;p<100;) {
                p=Math.Min(100,p+2.6+rnd.NextDouble()*3.2);
                double bx=span*p/100; lt.Bx=bx;
                liquidPct.Text=Math.Round(p).ToString(CultureInfo.InvariantCulture)+"%";
                liquidPct.Foreground=new SolidColorBrush(p<40 ? Color.FromRgb(0x5A,0x7A,0x96) : p<100 ? Color.FromRgb(0x2A,0x7F,0xD4) : Color.FromRgb(0x1C,0x6F,0xC4));
                await Wait(28); if (run!=liquidRun) return;
            }
            await Wait(120); if (run!=liquidRun) return;
            lt.Bulge=0; Fade(liquidDoc,0,200); lt.Sweep=0.25;
            await Wait(300); if (run!=liquidRun) return;
            lt.Sweep=1; Fade(liquidLabel,0,200); Fade(liquidPct,0,250);
            await Wait(420); if (run!=liquidRun) return;
            // Check badge pops in and the tick draws itself.
            var pop=(ScaleTransform)liquidCheck.RenderTransform;
            var grow=new DoubleAnimation(0.3,1,TimeSpan.FromMilliseconds(460)) {EasingFunction=new ElasticEase {Oscillations=1,Springiness=5,EasingMode=EasingMode.EaseOut}};
            pop.BeginAnimation(ScaleTransform.ScaleXProperty,grow); pop.BeginAnimation(ScaleTransform.ScaleYProperty,grow);
            Fade(liquidCheck,1,160);
            liquidTick.BeginAnimation(System.Windows.Shapes.Shape.StrokeDashOffsetProperty,new DoubleAnimation(8,0,TimeSpan.FromMilliseconds(360)) {BeginTime=TimeSpan.FromMilliseconds(180),EasingFunction=new CubicEase {EasingMode=EasingMode.EaseOut}});
            await Wait(620); if (run!=liquidRun) return;
            lt.W=Math.Min(1,200/pill.Width); Fade(liquidDone,1,300); LiquidBubbles(pill);
            await Wait(1300); if (run!=liquidRun) return;
            // Fade the confirmation at its current size so it does not spread back over the editor.
            Fade(liquidDone,0,180); Fade(liquidCheck,0,200);
            await Wait(260); if (run!=liquidRun) return;
            liquidBusy=false; liquidOn=false; composerDropHold=DateTime.Now;
            ShowAttachDock(false);
            var fade=new DoubleAnimation(0,TimeSpan.FromMilliseconds(320)) {EasingFunction=new CubicEase {EasingMode=EasingMode.EaseInOut}};
            fade.Completed+=delegate { if (run!=liquidRun) return; liquidLayer.Visibility=Visibility.Collapsed; LiquidReset(); };
            liquidLayer.BeginAnimation(UIElement.OpacityProperty,fade);
        }

        // Ctrl+Shift+D: the file flies around the pill like the reference demo, then drops (nothing is attached).
        async void LiquidDemo() {
            if (liquidLayer==null || liquidBusy || !Motion.Enabled) return;
            ShowAttachDock(true);
            var pill=LiquidPill();
            double[][] path={new[]{-60.0,-110},new[]{40.0,-80},new[]{160.0,-60},new[]{320.0,-55},new[]{520.0,-45},new[]{300.0,-40},new[]{120.0,-38},new[]{60.0,-30}};
            foreach (var p in path) { LiquidAim(new Point(pill.X+p[0],pill.Y+p[1]),"Звіт.pdf",p[1]>-100); await Wait(320); }
            await Wait(300);
            LiquidDropped("Звіт.pdf");
            await Wait(6300);
            RestoreAttachmentCapsule();
        }

        void LiquidReset() {
            liquidDoc.BeginAnimation(System.Windows.Controls.Canvas.LeftProperty,null); liquidDoc.BeginAnimation(System.Windows.Controls.Canvas.TopProperty,null); liquidDoc.BeginAnimation(UIElement.OpacityProperty,null); liquidDoc.Opacity=0;
            liquidIcon.Opacity=1; liquidCheck.Opacity=0; liquidTick.StrokeDashOffset=8;
            liquidLabel.Foreground=new SolidColorBrush(Color.FromRgb(0x14,0x3C,0x5E)); liquidLabel.Text="";
            ls.Sweep=lt.Sweep=0; ls.Bulge=lt.Bulge=0; ls.W=lt.W=1; ls.Neck=lt.Neck=0;
        }

        void MoveDoc(double x,double y,double opacity,double scale,int ms) {
            var pill=LiquidPill();
            var ease=new BackEase {Amplitude=0.3,EasingMode=EasingMode.EaseOut};
            var t=TimeSpan.FromMilliseconds(ms);
            liquidDoc.BeginAnimation(System.Windows.Controls.Canvas.LeftProperty,new DoubleAnimation(pill.X+x,t) {EasingFunction=ease});
            liquidDoc.BeginAnimation(System.Windows.Controls.Canvas.TopProperty,new DoubleAnimation(pill.Y+y,t) {EasingFunction=ease});
            Fade(liquidDoc,opacity,ms);
            var s=(ScaleTransform)liquidDoc.RenderTransform;
            s.BeginAnimation(ScaleTransform.ScaleXProperty,new DoubleAnimation(scale,t) {EasingFunction=ease});
            s.BeginAnimation(ScaleTransform.ScaleYProperty,new DoubleAnimation(scale,t) {EasingFunction=ease});
        }

        void LiquidBubbles(Rect pill) {
            for (int i=0;i<3;i++) {
                var b=new System.Windows.Shapes.Ellipse {Width=7,Height=7,Stroke=new SolidColorBrush(Color.FromRgb(0x7C,0xC4,0xF4)),StrokeThickness=1.5,Opacity=0};
                double x=pill.X+pill.Width*ls.W/2+60+i*7, y=pill.Y-4-i*7;
                System.Windows.Controls.Canvas.SetLeft(b,x); System.Windows.Controls.Canvas.SetTop(b,y);
                liquidLayer.Children.Add(b);
                var start=TimeSpan.FromMilliseconds(250+i*140);
                var up=new TranslateTransform(); b.RenderTransform=up;
                b.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,0,TimeSpan.FromMilliseconds(900)) {BeginTime=start});
                up.BeginAnimation(TranslateTransform.YProperty,new DoubleAnimation(0,-28,TimeSpan.FromMilliseconds(900)) {BeginTime=start,EasingFunction=new CubicEase {EasingMode=EasingMode.EaseOut}});
                up.BeginAnimation(TranslateTransform.XProperty,new DoubleAnimation(0,4+i*3,TimeSpan.FromMilliseconds(900)) {BeginTime=start});
                var gone=b;
                var timer=new System.Windows.Threading.DispatcherTimer {Interval=TimeSpan.FromMilliseconds(1400+i*140)};
                timer.Tick+=delegate { timer.Stop(); liquidLayer.Children.Remove(gone); };
                timer.Start();
            }
        }

        DateTime liquidLast=DateTime.Now;
        void LiquidTick(object sender,EventArgs e) {
            if (liquidLayer==null || liquidLayer.Visibility!=Visibility.Visible) { liquidLast=DateTime.Now; return; }
            double dt=Math.Min(0.032,(DateTime.Now-liquidLast).TotalSeconds); liquidLast=DateTime.Now;
            Spring(ref ls.W,lt.W,ref lv.W,170,15,dt);
            Spring(ref ls.Neck,lt.Neck,ref lv.Neck,170,15,dt);
            Spring(ref ls.Bulge,lt.Bulge,ref lv.Bulge,170,15,dt);
            Spring(ref ls.Bx,lt.Bx,ref lv.Bx,260,30,dt);
            Spring(ref ls.Sweep,lt.Sweep,ref lv.Sweep,170,15,dt);
            Spring(ref ls.Fx,lt.Fx,ref lv.Fx,600,45,dt);
            Spring(ref ls.Fy,lt.Fy,ref lv.Fy,600,45,dt);
            var pill=LiquidPill();
            if (pill.Width<60) return;
            LiquidTrace(pill);
            double h=pill.Height, w=pill.Width*ls.W, left=pill.X+(pill.Width-w)/2;
            // Content positions: icon segment on the left, label after it; centred when the pill has shrunk.
            bool shrunk=ls.W<0.98;
            System.Windows.Controls.Canvas.SetLeft(liquidIcon,shrunk ? left+22 : pill.X+(54-liquidIcon.Width)/2+6);
            System.Windows.Controls.Canvas.SetTop(liquidIcon,pill.Y+(h-liquidIcon.Height)/2);
            System.Windows.Controls.Canvas.SetLeft(liquidCheck,shrunk ? left+14 : pill.X+(pill.Width-32)/2); System.Windows.Controls.Canvas.SetTop(liquidCheck,pill.Y+(h-32)/2);
            System.Windows.Controls.Canvas.SetLeft(liquidDone,left+56); System.Windows.Controls.Canvas.SetTop(liquidDone,pill.Y+(h-21)/2);
            liquidLabel.MaxWidth=Math.Max(40,pill.Width-110);
            System.Windows.Controls.Canvas.SetLeft(liquidLabel,pill.X+74); System.Windows.Controls.Canvas.SetTop(liquidLabel,pill.Y+(h-21)/2);
            System.Windows.Controls.Canvas.SetLeft(liquidPct,pill.X+ls.Bx+h*0.55); System.Windows.Controls.Canvas.SetTop(liquidPct,pill.Y-17);
            if (liquidFollow) { System.Windows.Controls.Canvas.SetLeft(liquidDoc,liquidPointer.X-21); System.Windows.Controls.Canvas.SetTop(liquidDoc,liquidPointer.Y-50); }
            else if (liquidBusy && lt.Bulge>0.5 && ls.Bulge>0.6) {
                liquidDoc.BeginAnimation(System.Windows.Controls.Canvas.LeftProperty,null); liquidDoc.BeginAnimation(System.Windows.Controls.Canvas.TopProperty,null);
                System.Windows.Controls.Canvas.SetLeft(liquidDoc,pill.X+ls.Bx+h*0.62-21); System.Windows.Controls.Canvas.SetTop(liquidDoc,pill.Y+LiquidDockY(h));
            }
            double off=1-ls.Sweep;
            liquidBase.Offset=off; liquidGreenEdge.Offset=Math.Min(1,off+(ls.Sweep>0.01 && ls.Sweep<0.99 ? 0.07 : 0)); liquidGreen.Offset=liquidGreenEdge.Offset;
        }

        static void Spring(ref double s,double t,ref double v,double stiff,double damp,double dt) {
            double a=stiff*(t-s)-damp*v; v+=a*dt; s+=v*dt;
        }

        static double LiquidDockY(double height) { return height/2-54+27*LiquidDockScale; }

        static double SdBox(double px,double py,double cx,double cy,double hx,double hy,double r) {
            double dx=Math.Abs(px-cx)-hx+r, dy=Math.Abs(py-cy)-hy+r;
            return Math.Sqrt(Math.Max(dx,0)*Math.Max(dx,0)+Math.Max(dy,0)*Math.Max(dy,0))+Math.Min(Math.Max(dx,dy),0)-r;
        }
        static double SdSeg(double px,double py,double ax,double ay,double bx,double by,double r) {
            double vx=bx-ax, vy=by-ay, l=vx*vx+vy*vy; if (l<1e-6) l=1;
            double k=Math.Max(0,Math.Min(1,((px-ax)*vx+(py-ay)*vy)/l));
            double dx=px-ax-vx*k, dy=py-ay-vy*k; return Math.Sqrt(dx*dx+dy*dy)-r;
        }
        static double Smin(double a,double b,double k) { double h=Math.Max(k-Math.Abs(a-b),0)/k; return Math.Min(a,b)-h*h*k/4; }

        double LiquidField(double x,double y,double pw,double ph) {
            double w=pw*Math.Min(1,ls.W), cx=pw/2, cy=ph/2, r=ph/2-4;
            double d=SdBox(x,y,cx,cy,w/2-4,ph/2-4,r);
            if (ls.Bulge>0.01) d=Smin(d,SdBox(x,y,ls.Bx+ph*0.62,cy,ph*0.52,ph/2-4+ph*0.15*ls.Bulge,ph*0.36),ph*0.24);
            if (ls.Neck>0.01) {
                double ax=Math.Max(ph*0.55,Math.Min(pw-ph*0.55,ls.Fx)), ay=cy;
                double fy=Math.Min(ls.Fy,-6), bx=ax+(ls.Fx-ax)*ls.Neck, by=ay+(fy-ay)*ls.Neck;
                d=Smin(d,SdSeg(x,y,ax,ay,bx,by,ph*0.3),ph*0.5);
            }
            return d;
        }

        // Marching squares over the pill and the space above it, chained into the longest closed loop.
        void LiquidTrace(Rect pill) {
            double pw=pill.Width, ph=pill.Height, step=3;
            double x0=-40, x1=pw+40, y0=Math.Min(-12,Math.Min(ls.Fy,0)*Math.Max(ls.Neck,0)-ph*0.5), y1=ph+16;
            int nx=(int)Math.Ceiling((x1-x0)/step), ny=(int)Math.Ceiling((y1-y0)/step);
            var g=new double[(nx+1)*(ny+1)];
            for (int j=0;j<=ny;j++) for (int i=0;i<=nx;i++) g[j*(nx+1)+i]=LiquidField(x0+i*step,y0+j*step,pw,ph);
            var links=new Dictionary<long,List<long>>(); var points=new Dictionary<long,Point>();
            Func<int,int,int,long> edgeKey=delegate(int i,int j,int side) { return ((long)j*(nx+2)+i)*2+side; }; // side 0: horizontal edge at (i,j) going right; 1: vertical going down
            Action<long,long> link=delegate(long a,long b) {
                List<long> la; if (!links.TryGetValue(a,out la)) links[a]=la=new List<long>(2); la.Add(b);
                List<long> lb; if (!links.TryGetValue(b,out lb)) links[b]=lb=new List<long>(2); lb.Add(a);
            };
            for (int j=0;j<ny;j++) for (int i=0;i<nx;i++) {
                double a=g[j*(nx+1)+i], b=g[j*(nx+1)+i+1], c=g[(j+1)*(nx+1)+i+1], d=g[(j+1)*(nx+1)+i];
                int idx=(a<0?1:0)|(b<0?2:0)|(c<0?4:0)|(d<0?8:0);
                if (idx==0 || idx==15) continue;
                double X=x0+i*step, Y=y0+j*step;
                long[] e={edgeKey(i,j,0),edgeKey(i+1,j,1),edgeKey(i,j+1,0),edgeKey(i,j,1)};
                if (!points.ContainsKey(e[0])) points[e[0]]=new Point(X+step*a/(a-b),Y);
                if (!points.ContainsKey(e[1])) points[e[1]]=new Point(X+step,Y+step*b/(b-c));
                if (!points.ContainsKey(e[2])) points[e[2]]=new Point(X+step*d/(d-c),Y+step);
                if (!points.ContainsKey(e[3])) points[e[3]]=new Point(X,Y+step*a/(a-d));
                switch (idx) {
                    case 1: case 14: link(e[3],e[0]); break;
                    case 2: case 13: link(e[0],e[1]); break;
                    case 3: case 12: link(e[3],e[1]); break;
                    case 4: case 11: link(e[1],e[2]); break;
                    case 6: case 9: link(e[0],e[2]); break;
                    case 7: case 8: link(e[3],e[2]); break;
                    case 5: link(e[3],e[0]); link(e[1],e[2]); break;
                    case 10: link(e[0],e[1]); link(e[2],e[3]); break;
                }
            }
            var used=new HashSet<long>(); List<Point> best=null;
            foreach (var start in links.Keys) {
                if (used.Contains(start)) continue;
                var loop=new List<Point>(); long k=start, prev=-1;
                while (true) {
                    used.Add(k); loop.Add(points[k]);
                    long next=-1;
                    foreach (var n in links[k]) if (n!=prev && !used.Contains(n)) { next=n; break; }
                    if (next<0) break;
                    prev=k; k=next;
                }
                if (best==null || loop.Count>best.Count) best=loop;
            }
            if (best==null || best.Count<3) return;
            var geo=new StreamGeometry();
            using (var c=geo.Open()) {
                c.BeginFigure(new Point(best[0].X+pill.X,best[0].Y+pill.Y),true,true);
                var rest=new List<Point>(best.Count);
                for (int i=1;i<best.Count;i++) rest.Add(new Point(best[i].X+pill.X,best[i].Y+pill.Y));
                c.PolyLineTo(rest,true,true);
            }
            geo.Freeze();
            liquidBody.Data=geo; liquidDash.Data=geo; liquidGloss.Data=geo;
        }
    }
}
