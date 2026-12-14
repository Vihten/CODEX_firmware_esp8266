using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Media;

namespace OfficeChat {
    static class GreyArt {
        public static T Frozen<T>(T value) where T : Freezable {
            value.Freeze();
            return value;
        }
        public static Brush Ink(string color) {
            return Frozen(new SolidColorBrush((Color)ColorConverter.ConvertFromString(color)));
        }
        public static Brush Wash(string top,string bottom,double angle) {
            return Frozen(new LinearGradientBrush((Color)ColorConverter.ConvertFromString(top),
                (Color)ColorConverter.ConvertFromString(bottom),angle));
        }
        public static Pen Line(Brush brush,double width) {
            return Frozen(new Pen(brush,width) {LineJoin=PenLineJoin.Round,StartLineCap=PenLineCap.Round,EndLineCap=PenLineCap.Round});
        }
        public static void Path(DrawingContext dc,Brush fill,Pen pen,string data) {
            dc.DrawGeometry(fill,pen,Frozen(Geometry.Parse(data)));
        }
        public static DrawingGroup Art(Action<DrawingContext> paint) {
            var drawing=new DrawingGroup();
            using (var dc=drawing.Open()) paint(dc);
            return Frozen(drawing);
        }
    }

    // Grey: a plump blue British Shorthair with copper eyes, drawn in the chat's soft glassy style.
    public sealed class GreyCompanionSprite : FrameworkElement {
        static readonly Brush Slate=GreyArt.Ink("#2A2E38"), Pearl=GreyArt.Ink("#DDF2F5FA");
        static readonly Brush Coat=GreyArt.Wash("#8D929E","#565B67",84);
        static readonly Brush Deep=GreyArt.Wash("#6B707C","#444954",84);
        static readonly Brush Belly=GreyArt.Wash("#9EA3AF","#787D89",90);
        static readonly Brush TailFur=GreyArt.Wash("#868B97","#565B67",70);
        static readonly Brush Shine=GreyArt.Wash("#8CFFFFFF","#06FFFFFF",90);
        static readonly Brush EarPink=GreyArt.Ink("#84798A"), Nose=GreyArt.Ink("#4E4656");
        static readonly Brush Amber=GreyArt.Wash("#FFD277","#D98420",80);
        static readonly Brush Mouth=GreyArt.Ink("#3A3340"), Tongue=GreyArt.Ink("#E58E9B");
        static readonly Brush Blush=GreyArt.Ink("#E8789A"), Glow=GreyArt.Ink("#FFF6F8"), Crumb=GreyArt.Ink("#D9A55C");
        static readonly Brush Face=FaceBrush();
        static Brush FaceBrush() {
            var face=new RadialGradientBrush {Center=new Point(.5,.42),GradientOrigin=new Point(.46,.3),RadiusX=.62,RadiusY=.68};
            face.GradientStops.Add(new GradientStop(Color.FromRgb(152,157,169),0));
            face.GradientStops.Add(new GradientStop(Color.FromRgb(121,126,138),.6));
            face.GradientStops.Add(new GradientStop(Color.FromRgb(90,95,106),1));
            return GreyArt.Frozen(face);
        }
        static readonly Pen Edge=GreyArt.Line(Slate,.9), Fold=GreyArt.Line(GreyArt.Ink("#8A2A2E38"),.7), Brow=GreyArt.Line(Slate,1.15);
        static readonly Pen Toe=GreyArt.Line(Pearl,.6), Whisker=GreyArt.Line(Pearl,.55);
        static readonly Pen TailEdge=GreyArt.Line(Slate,7.4), TailFill=GreyArt.Line(TailFur,5.7), TailShine=GreyArt.Line(GreyArt.Ink("#30FFFFFF"),1.2);
        static readonly Pen Snore=GreyArt.Line(GreyArt.Ink("#4F7FB4"),.55);
        static readonly Pen HeartEdge=GreyArt.Frozen(new Pen(Glow,.35));
        static readonly Geometry Zed=GreyArt.Frozen(Geometry.Parse("M-1 -1 H1 L-1 1 H1"));
        static readonly Geometry Heart=GreyArt.Frozen(Geometry.Parse("M0 1.7 C-1.7 .3 -3 -.8 -2.2 -2.2 C-1.5 -3.2 -.4 -2.9 0 -1.9 C.4 -2.9 1.5 -3.2 2.2 -2.2 C3 -.8 1.7 .3 0 1.7 Z"));

        // Three real silhouettes: standing, sitting upright and lying as a round loaf.
        static readonly Drawing StandBody=GreyArt.Art(dc=>{
            GreyArt.Path(dc,Coat,Edge,"M11.4 30 C9.8 21 17 16.4 27 16.4 C33 16.4 38 16.6 42 17.2 C49.8 18.2 54.2 23.6 53.6 31 C53.2 38.6 47.6 42.4 40 42.4 L24 42.4 C16.2 42.4 12.2 37.6 11.4 30 Z");
            GreyArt.Path(dc,Belly,null,"M21 41.2 Q32 43.2 44 41 Q50.6 38.6 52 32.6 Q47.6 39 37 39.6 Q28 40.2 21 41.2 Z");
            GreyArt.Path(dc,null,Fold,"M27.6 24.6 Q31 34 24.6 41.4");
            GreyArt.Path(dc,Shine,null,"M15.4 23.4 Q20 18.4 29 18.2 Q37 18.2 44.6 18.8 Q38 21 29 21 Q20.6 21.2 15.4 23.4 Z");
        });
        static readonly Drawing SitBody=GreyArt.Art(dc=>{
            GreyArt.Path(dc,Coat,Edge,"M13.4 44.4 C8.2 38 10.4 27.4 20 23.8 C25 21.8 30 21.2 34 19.4 C38 17.2 46.2 16.4 50.6 20.4 C55 24.8 54.2 33 52.6 39 L51.8 43.8 Q51.4 45.2 49 45.2 L17 45.2 Q14.4 45.2 13.4 44.4 Z");
            GreyArt.Path(dc,Belly,null,"M40.6 23 Q51.8 24.4 51.4 34 L50.6 44.2 Q44.6 44.8 42.6 40 Q39.4 31 40.6 23 Z");
            GreyArt.Path(dc,null,Fold,"M38.4 43.6 C41.2 36 36.6 28.2 27.6 28 C20.6 28.2 16.2 33.4 17 39.8");
            GreyArt.Path(dc,Coat,Edge,"M31 45.1 Q30.6 41.4 35.6 41.3 Q41.4 41.2 41.6 44.2 Q41.6 45.2 40.2 45.2 L32.4 45.2 Q31.1 45.2 31 45.1 Z");
            GreyArt.Path(dc,null,Toe,"M39.2 44.9 L39.4 43.5 M37.2 45 L37.3 43.7");
            GreyArt.Path(dc,Shine,null,"M13.6 32 Q16 26.4 24 24.6 Q30 23.4 34 20.8 Q32 25.4 25 26.8 Q18 28.4 13.6 32 Z");
        });
        static readonly Drawing LoafBody=GreyArt.Art(dc=>{
            GreyArt.Path(dc,Coat,Edge,"M12 45.2 C6.8 45.2 6.2 36 10 30.2 C14.8 22.8 24.6 19.2 35.6 19.4 C46.6 19.6 54.8 25.6 55.8 35 C56.4 42 53.2 45.2 48 45.2 Z");
            GreyArt.Path(dc,Belly,null,"M20 44.6 Q33 46 47 44.6 Q52.6 43.6 53.6 39.4 Q50 42.4 40 42.8 Q29 43.2 20 44.6 Z");
            GreyArt.Path(dc,null,Fold,"M26.6 25.6 Q32.6 36 25.4 44.4");
            GreyArt.Path(dc,Shine,null,"M12.6 29.6 Q18.6 22 30 21 Q40 20.6 47.6 23.8 Q39 23 30 23.6 Q19.6 24.8 12.6 29.6 Z");
        });
        static readonly Drawing Paws=GreyArt.Art(dc=>{
            GreyArt.Path(dc,Deep,Edge,"M41 45.2 Q40.6 42.2 44.4 42.2 Q48.4 42.2 48.6 44.3 Q48.6 45.2 47.2 45.2 Z");
            GreyArt.Path(dc,Coat,Edge,"M46.4 45.3 Q46 42.4 50 42.4 Q54.2 42.4 54.4 44.4 Q54.4 45.3 52.8 45.3 Z");
            GreyArt.Path(dc,null,Toe,"M52.4 45 L52.6 43.6 M50.6 45.1 L50.7 43.8");
        });
        // The head is drawn around its own centre: wide cheeks, small wide-set ears, big copper eyes.
        static readonly Drawing Head=GreyArt.Art(dc=>{
            GreyArt.Path(dc,Face,Edge,"M-11.6 -4.6 C-12.6 -8 -12.2 -11.4 -11 -12.6 Q-10 -13.3 -8.9 -12.4 L-5 -9.7 Q0 -11.1 5 -9.7 L8.9 -12.4 Q10 -13.3 11 -12.6 C12.2 -11.4 12.6 -8 11.6 -4.6 C13.6 -2.4 14.4 1 13.6 4.2 C12.6 8 7 10.2 0 10.2 C-7 10.2 -12.6 8 -13.6 4.2 C-14.4 1 -13.6 -2.4 -11.6 -4.6 Z");
            GreyArt.Path(dc,EarPink,null,"M-10.6 -10.9 L-7.3 -8.7 L-10.9 -6.4 Z M10.6 -10.9 L7.3 -8.7 L10.9 -6.4 Z");
            GreyArt.Path(dc,Shine,null,"M-6.4 -8 Q0 -9.8 6.4 -8 Q0 -6.6 -6.4 -8 Z");
            dc.DrawEllipse(Belly,null,new Point(-2.7,5.3),3.5,2.7);
            dc.DrawEllipse(Belly,null,new Point(2.7,5.3),3.5,2.7);
            GreyArt.Path(dc,Nose,null,"M-1.6 2.5 Q0 1.9 1.6 2.5 L0 4.2 Z");
            GreyArt.Path(dc,null,Fold,"M0 4.2 V5.1 Q-1.6 6.8 -3.3 5.5 M0 5.1 Q1.6 6.8 3.3 5.5");
            GreyArt.Path(dc,null,Whisker,"M-5.6 4.6 L-12.8 3.5 M-5.6 5.9 L-12.2 7.2 M5.6 4.6 L12.8 3.5 M5.6 5.9 L12.2 7.2");
        });
        static readonly Drawing OpenMouth=GreyArt.Art(dc=>{
            dc.DrawEllipse(Mouth,null,new Point(0,6.9),1.9,2.2);
            dc.DrawEllipse(Tongue,null,new Point(0,7.7),1.2,1.1);
        });
        static Drawing EyesArt(double pupil) {
            return GreyArt.Art(dc=>{
                dc.DrawEllipse(Amber,Edge,new Point(-5.7,-.7),3.4,3.5);
                dc.DrawEllipse(Amber,Edge,new Point(5.7,-.7),3.4,3.5);
                dc.DrawEllipse(Slate,null,new Point(-5.5,-.6),pupil,pupil*1.3);
                dc.DrawEllipse(Slate,null,new Point(5.5,-.6),pupil,pupil*1.3);
                dc.DrawEllipse(Brushes.White,null,new Point(-6.5,-1.9),.95,.95);
                dc.DrawEllipse(Brushes.White,null,new Point(4.5,-1.9),.95,.95);
            });
        }
        static readonly Drawing Eyes=EyesArt(1.75), WideEyes=EyesArt(2.35);
        // His trademark unimpressed brow: heavy lids sloping towards the nose.
        static readonly Drawing Grump=GreyArt.Art(dc=>{
            GreyArt.Path(dc,Face,null,"M-9.8 -4.9 L-1.6 -4.9 L-1.9 -2 Q-5.6 -3.9 -9.5 -3.1 Z M9.8 -4.9 L1.6 -4.9 L1.9 -2 Q5.6 -3.9 9.5 -3.1 Z");
            GreyArt.Path(dc,null,Brow,"M-9.4 -3.2 Q-5.6 -4 -2 -2.1 M9.4 -3.2 Q5.6 -4 2 -2.1");
        });
        static readonly Drawing Lids=GreyArt.Art(dc=>GreyArt.Path(dc,null,Brow,"M-8.8 -.5 Q-5.7 1.7 -2.6 -.5 M8.8 -.5 Q5.7 1.7 2.6 -.5"));
        // Contented ^ ^ eyes for grooming and being petted.
        static readonly Drawing Smile=GreyArt.Art(dc=>GreyArt.Path(dc,null,Brow,"M-8.8 .5 Q-5.7 -3.1 -2.6 .5 M8.8 .5 Q5.7 -3.1 2.6 .5"));
        const double LegLength=6;
        static Drawing Foreleg(Brush fur) {
            return GreyArt.Art(dc=>{
                GreyArt.Path(dc,fur,Edge,"M-3.4 -.6 Q0 -3.8 3.4 -.6 L3.2 3.3 Q6.2 3.6 6 5.2 Q5.6 6.2 .5 6 Q-3.4 6 -3.4 4.2 Z");
                GreyArt.Path(dc,null,Toe,"M3 5.7 L3.2 4.7 M4.7 5.6 L4.9 4.8");
            });
        }
        static Drawing Hindleg(Brush fur) {
            return GreyArt.Art(dc=>{
                GreyArt.Path(dc,fur,Edge,"M-5.2 -1 Q0 -6 5 -1 Q4.8 1.6 3.4 2.8 L3.2 3.3 Q6.2 3.6 6 5.2 Q5.6 6.2 .4 6 Q-3.4 6 -3.3 4.2 L-3.3 3 Q-5.4 1.4 -5.2 -1 Z");
                GreyArt.Path(dc,null,Toe,"M3 5.7 L3.2 4.7 M4.7 5.6 L4.9 4.8");
            });
        }
        static readonly Drawing NearFore=Foreleg(Coat), FarFore=Foreleg(Deep), NearHind=Hindleg(Coat), FarHind=Hindleg(Deep);
        // A forepaw hooked over an edge, seen from the front.
        static readonly Drawing Mitt=GreyArt.Art(dc=>{
            GreyArt.Path(dc,Coat,Edge,"M-4.1 1.2 C-4.6 -2.6 -2.6 -4.2 0 -4.2 C2.6 -4.2 4.6 -2.6 4.1 1.2 Q3.4 2.6 0 2.6 Q-3.4 2.6 -4.1 1.2 Z");
            GreyArt.Path(dc,null,Toe,"M-1.5 2.1 L-1.4 .5 M1.5 2.1 L1.4 .5");
        });
        static readonly Pen ArmEdge=GreyArt.Line(Slate,7.6), ArmFill=GreyArt.Line(Coat,5.9);
        // The desk portrait: the very same cat, lying as a loaf. Its moving parts hang on the
        // caller's transforms, which animate on their own clocks.
        public static readonly Rect PortraitArea=new Rect(4,4,60,53);
        public static DrawingGroup Portrait(Transform breath,Transform tail,Transform nod,Transform squint,Transform blink,Transform jaw) {
            var picture=new DrawingGroup();
            var curl=GreyArt.Frozen(Geometry.Parse("M11.6 40 C7 41.8 7.8 44.4 15 44.4 C24 44.4 31 44.6 36.6 42.6"));
            using (var dc=picture.Open()) {
                dc.DrawRectangle(Brushes.Transparent,null,PortraitArea);
                dc.DrawEllipse(GreyArt.Ink("#363E3E3E"),null,new Point(33,45.4),26,2.2);
                dc.PushTransform(breath);
                dc.DrawDrawing(LoafBody);
                dc.PushTransform(tail);
                dc.DrawGeometry(null,TailEdge,curl);
                dc.DrawGeometry(null,TailFill,curl);
                dc.DrawGeometry(null,TailShine,curl);
                dc.Pop();
                dc.DrawDrawing(Paws);
                dc.PushTransform(GreyArt.Frozen(new TranslateTransform(49.8,27.2)));
                dc.PushTransform(nod);
                dc.DrawDrawing(Head);
                dc.PushTransform(jaw);
                dc.DrawDrawing(OpenMouth);
                dc.Pop();
                dc.PushTransform(squint);
                dc.PushTransform(blink);
                dc.DrawDrawing(Eyes);
                dc.Pop();
                dc.Pop();
                dc.DrawDrawing(Grump);
                dc.Pop();
                dc.Pop();
                dc.Pop();
            }
            return picture;
        }
        static readonly Drawing Fly=GreyArt.Art(dc=>{
            var halo=new RadialGradientBrush();
            halo.GradientStops.Add(new GradientStop(Color.FromArgb(185,255,221,91),0));
            halo.GradientStops.Add(new GradientStop(Color.FromArgb(0,255,221,91),1));
            dc.DrawEllipse(GreyArt.Frozen(halo),null,new Point(),4.2,4.2);
            dc.DrawEllipse(Pearl,null,new Point(-1,-1.45),1.35,.75);
            dc.DrawEllipse(Pearl,null,new Point(1,-1.45),1.35,.75);
            dc.DrawEllipse(Amber,Edge,new Point(),1.35,1.05);
        });
        public const double Floor=45;
        // Where a hand holds him by the scruff, in the art's own coordinates (facing right).
        public static readonly Point Scruff=new Point(44,19.6);
        enum Shape { Stand, Sit, Loaf }
        // Leg order: far hind, far fore, near hind, near fore.
        static readonly Point[] StandJoints={new Point(23.4,39),new Point(41.6,39),new Point(19.4,39.2),new Point(45.6,39.2)};
        static readonly Point[] SitJoints={new Point(0,0),new Point(44.6,39),new Point(0,0),new Point(48.4,39.2)};

        readonly MatrixTransform facing=new MatrixTransform(), posture=new MatrixTransform(), head=new MatrixTransform();
        readonly ScaleTransform blink=new ScaleTransform(1,1,0,-.6);
        readonly MatrixTransform[] legs={new MatrixTransform(),new MatrixTransform(),new MatrixTransform(),new MatrixTransform()};
        readonly bool[] showLeg=new bool[4];
        readonly TranslateTransform insect=new TranslateTransform();
        Geometry tailCurve;
        Shape shape;
        bool tailInFront;
        string current;
        double lastPhase, lastLook, lastHearts, lastClock, hearts, clock;
        bool right, asleep, hunting, content, meow, wide, eating;
        Point crown, lips;
        bool hauling; // climbing out from behind an edge: the art's floor line hides what is below
        Point mittNear, mittFar, shoulderNear, shoulderFar;
        static readonly Geometry AboveRim=GreyArt.Frozen(new RectangleGeometry(new Rect(-60,-90,190,90+Floor+.4)));
        static readonly Geometry OverRim=GreyArt.Frozen(new RectangleGeometry(new Rect(-60,-90,190,90+Floor+2.8)));
        // Smooth 0..1 between two moments.
        static double Ease(double at,double from,double to) {
            double k=Unit((at-from)/(to-from));
            return k*k*(3-2*k);
        }

        public GreyCompanionSprite() {
            IsHitTestVisible=false;
            Pose("rest",0,true);
        }
        protected override Size MeasureOverride(Size available) { return new Size(68,54); }

        public string Action { get { return current; } }
        Vector trail;
        bool trailed;
        // How far the tip of the tail lags behind, in the art's own coordinates (facing right).
        public Vector Trail {
            get { return trail; }
            set { if ((trail-value).Length<.02) return; trail=value; trailed=true; }
        }

        void PlaceLeg(int index,Point joint,double angle,double stretch) {
            var m=Matrix.Identity;
            m.Scale(1,stretch);
            m.Rotate(angle);
            m.Translate(joint.X,joint.Y);
            legs[index].Matrix=m;
        }
        static double Unit(double value) { return Double.IsNaN(value) ? 0 : Math.Max(0,Math.Min(1,value)); }
        // Length that lets a leg hanging straight down from a moved joint still reach the floor.
        static double Reach(Matrix body,Point joint) {
            double y=body.Transform(joint).Y;
            return Math.Max(.7,Math.Min(2.2,(Floor-y)/LegLength));
        }
        // The tail is a living curve: root, two bends and a curled tip.
        // Momentum drags it along, the tip most of all.
        Geometry TailCurve(params double[] p) {
            for (int i=2;i<p.Length;i+=2) {
                double loose=i/12.0;
                loose*=loose;
                p[i]+=trail.X*loose;
                p[i+1]=p[i+1]>Floor-2 ? p[i+1] : Math.Min(Floor-1,p[i+1]+trail.Y*loose);
            }
            var curve=new StreamGeometry();
            using (var g=curve.Open()) {
                g.BeginFigure(new Point(p[0],p[1]),false,false);
                g.BezierTo(new Point(p[2],p[3]),new Point(p[4],p[5]),new Point(p[6],p[7]),true,true);
                g.BezierTo(new Point(p[8],p[9]),new Point(p[10],p[11]),new Point(p[12],p[13]),true,true);
            }
            curve.Freeze();
            return curve;
        }

        public void Pose(string action,double phase,bool faceRight) { Pose(action,phase,faceRight,0,0,0); }

        // look: -1 up to 1 down. hearts: 0..1 strength of the purr hearts. clock: seconds for
        // secondary motion that must not restart with every activity (blinks, tail sway, Zzz).
        public void Pose(string action,double phase,bool faceRight,double look,double heartsLevel,double seconds) {
            phase=Unit(phase);
            look=Double.IsNaN(look) ? 0 : Math.Max(-1,Math.Min(1,look));
            heartsLevel=Unit(heartsLevel);
            if (Double.IsNaN(seconds) || Double.IsInfinity(seconds)) seconds=0;
            if (!SystemParameters.ClientAreaAnimation) { phase=.5; seconds=0; }
            if (!trailed && current==action && lastPhase==phase && right==faceRight && lastLook==look && lastHearts==heartsLevel && lastClock==seconds) return;
            current=action; lastPhase=phase; right=faceRight; lastLook=look; lastHearts=heartsLevel; lastClock=seconds;
            trailed=false;
            hearts=heartsLevel; clock=seconds;
            double t=phase*2*Math.PI, stride=Math.Sin(t), lift=(1-Math.Cos(t))*.5, bell=Math.Sin(Math.PI*phase);
            double sway=Math.Sin(seconds*1.9), flick=Math.Sin(seconds*3.1), breath=Math.Sin(seconds*2.3);
            hunting=action=="catch"; asleep=action=="sleep"; eating=action=="eat";
            content=action=="groom" || action=="roll" || heartsLevel>.25 && !asleep;
            wide=action=="held" || action=="wiggle" || action=="beg" || action=="perk" || action=="catch" || action=="jump" || action=="fall";
            // A short meow when he perks up, a yawn at the top of a stretch, and munching.
            meow=action=="perk" && phase>.15 && phase<.55 || action=="stretch" && bell>.7 || eating && Math.Sin(t*3)>0 ||
                action=="held" && seconds%2.4<.5;
            facing.Matrix=new Matrix(faceRight ? 1 : -1,0,0,1,faceRight ? 0 : 68,0);
            var body=Matrix.Identity;
            double[] angle={0,0,0,0}, stretch={1,1,1,1};
            double headX=51.6, headY=18.4, headTurn=6*look, reach=0;
            tailInFront=false;
            hauling=false;
            for (int i=0;i<4;i++) showLeg[i]=true;
            switch (action) {
                case "walk":
                case "run": {
                    bool run=action=="run";
                    double gait=stride*(run ? 1.3 : 1);
                    shape=Shape.Stand;
                    // A plump waddle: the whole barrel rocks over short legs.
                    body.RotateAt((run ? -2.5 : 1.7)*Math.Sin(run ? 2*t : t),33,40);
                    body.Translate(0,-(run ? 2 : .9)*stride*stride);
                    angle[0]=-26*gait; angle[1]=28*gait; angle[2]=28*gait; angle[3]=-30*gait;
                    headY+=.6*Math.Sin(2*t);
                    tailCurve=run ? TailCurve(13,26.6, 8.6,27, 4,25.6, .6,23+sway, -2.4,21.6, -3.2,18.6, -1.2,17+flick*.6)
                                  : TailCurve(13,26.6, 7.6,28, 3.8,22.6, 5,16.6+sway, 5.8,12.2, 8.4,9.8, 10.8,11.2+flick*.5);
                    break;
                }
                case "clamber": {
                    // Out from behind an edge: paws over the rim, a look around, two heaves, up.
                    shape=Shape.Stand;
                    double peek=Ease(phase,.1,.27), one=Ease(phase,.45,.58), slip=Ease(phase,.58,.65), two=Ease(phase,.66,.84), stand=Ease(phase,.84,1);
                    double tilt=-60+14*one+38*two+8*stand;
                    double sink=41-18*peek-13*one+3.4*slip-13.4*two;
                    body.RotateAt(tilt,44,34);
                    body.Translate(-tilt*.2,sink);
                    headTurn=-tilt*.92+8*Math.Sin((phase-.27)*36)*Ease(phase,.27,.31)*(1-Ease(phase,.41,.46))-9*one*(1-two);
                    wide=phase<.46;
                    angle[0]=34*(1-stand); angle[2]=48*(1-stand);
                    hauling=phase<.93;
                    showLeg[1]=showLeg[3]=!hauling;
                    double near=Ease(phase,0,.07), far=Ease(phase,.05,.12), close=Ease(phase,.5,.86);
                    mittNear=new Point(60.5-13.4*close,Floor+8-8*near);
                    mittFar=new Point(31.5+11*close,Floor+8-8*far);
                    shoulderNear=body.Transform(new Point(45,35)); shoulderFar=body.Transform(new Point(41,35));
                    tailCurve=TailCurve(13,26.6, 8,25, 5.4,19, 6.4,14+sway, 6.8,10, 9,8, 11,9.6+flick);
                    break;
                }
                case "grip":
                case "climb":
                case "pullup": {
                    // Nose to the bubble's side wall, claws in, tail hanging below.
                    shape=Shape.Stand;
                    if (action!="climb") stride=0;
                    body.RotateAt(-72+3*stride,33,32);
                    body.Translate(2,1-stride*stride);
                    angle[0]=-28*stride-10; angle[1]=30*stride-55; angle[2]=28*stride-10; angle[3]=-30*stride-55;
                    headTurn=60;
                    if (action=="grip") {
                        var hanging=Matrix.Identity;
                        hanging.RotateAt(-80,Scruff.X,Scruff.Y);
                        body.OffsetX=hanging.OffsetX+(body.OffsetX-hanging.OffsetX)*phase;
                        body.OffsetY=hanging.OffsetY+(body.OffsetY-hanging.OffsetY)*phase;
                        body.M11=body.M22=Math.Cos((-80+8*phase)*Math.PI/180);
                        body.M12=Math.Sin((-80+8*phase)*Math.PI/180);
                        body.M21=-body.M12;
                        double drop=1-phase;
                        angle[0]+=84*drop; angle[1]+=113*drop; angle[2]+=92*drop; angle[3]+=121*drop;
                        headTurn+=20*drop;
                    } else if (action=="pullup") {
                        // Roll the body over the rim as the hind paws push from the wall.
                        body=Matrix.Identity;
                        body.RotateAt(-72*(1-phase),33,32);
                        body.Translate(2*(1-phase),1-phase);
                        for (int i=0;i<4;i++) angle[i]*=1-phase;
                        headTurn*=1-phase;
                    }
                    tailCurve=TailCurve(13,27.6, 9,30, 5,32.6, 1.6,32.6+2*sway, -1,32.6, -2.8,30.6, -3.2,28.6+flick);
                    break;
                }
                case "sit":
                case "perk":
                case "groom":
                case "swat":
                case "beg": {
                    shape=Shape.Sit;
                    showLeg[0]=showLeg[2]=false;
                    bool beg=action=="beg";
                    body.ScaleAt(1,1+.012*breath+(action=="perk" ? .03*bell : beg ? .04 : 0),30,Floor);
                    stretch[1]=Reach(body,SitJoints[1]); stretch[3]=Reach(body,SitJoints[3]);
                    angle[1]=-2; angle[3]=-1;
                    headX=45.6; headY=12.4;
                    headTurn=action=="perk" ? -10*bell : 9*look;
                    tailInFront=true;
                    double tip=42.6+1.6*sway;
                    if (action=="groom") {
                        double lick=Math.Sin(t*3);
                        angle[3]=171+7*lick;
                        stretch[3]=1.9;
                        headTurn=15+4*lick;
                        headX=46.4; headY=15.6;
                    } else if (action=="swat") {
                        double strike=Math.Pow(bell,.7);
                        angle[3]=-1-106*strike;
                        stretch[3]=stretch[3]+.25*strike;
                        headTurn=-6*strike;
                        tip=40-3*strike;
                    } else if (beg) {
                        // Up on his haunches, both paws paddling at the treat overhead.
                        angle[1]=-150+12*stride; angle[3]=-138-14*stride;
                        stretch[1]=stretch[3]=1.5;
                        headTurn=-13+4*look;
                        headY=11.6;
                        tip=41+2.4*flick;
                    }
                    tailCurve=TailCurve(15.4,41, 9.4,42.8, 10.6,44.4, 19,44.2, 26,44, 33,44.6, 37.6,tip);
                    break;
                }
                case "stretch": {
                    // Play bow: chest down, rump up, front legs reaching forward.
                    shape=Shape.Stand;
                    body.RotateAt(13*bell,47,45);
                    angle[1]=angle[3]=-13*bell-58*bell;
                    stretch[1]=stretch[3]=1+.3*bell;
                    angle[0]=angle[2]=-13*bell;
                    stretch[0]=Reach(body,StandJoints[0]); stretch[2]=Reach(body,StandJoints[2]);
                    headTurn=10*bell;
                    headY+=3*bell;
                    tailCurve=TailCurve(13,26.6, 8,26, 5.4,20-6*bell, 6.4,14-6*bell, 7,10-6*bell, 9.4,8-6*bell, 11.4,9.4-6*bell+flick*.5);
                    break;
                }
                case "wiggle": {
                    // The hunting crouch: chest low, rump high and wiggling before a pounce.
                    shape=Shape.Stand;
                    body.RotateAt(9+2.6*Math.Sin(t*4),47,45);
                    angle[1]=angle[3]=-9-46;
                    stretch[1]=stretch[3]=1.2;
                    angle[0]=angle[2]=-9;
                    stretch[0]=Reach(body,StandJoints[0]); stretch[2]=Reach(body,StandJoints[2]);
                    headY+=2.4;
                    headTurn=5;
                    double lash=4*Math.Sin(seconds*9);
                    tailCurve=TailCurve(13,26.6, 8,26, 4.6,21, 5.6,15, 6.2,11, 8.6,8.6+lash*.3, 11+lash*.4,9+lash);
                    break;
                }
                case "eat": {
                    shape=Shape.Stand;
                    body.RotateAt(6,20,42);
                    stretch[1]=Reach(body,StandJoints[1]); stretch[3]=Reach(body,StandJoints[3]);
                    headX=53; headY=30+1.2*Math.Abs(Math.Sin(t*3));
                    headTurn=16;
                    tailCurve=TailCurve(13,26.6, 7.6,28, 3.8,22.6, 5,16.6+2*sway, 5.8,12.2, 8.4,9.8, 10.8,11.2+flick);
                    break;
                }
                case "roll": {
                    // On his back, paws in the air, wriggling.
                    shape=Shape.Stand;
                    body.RotateAt(180+7*stride,33,30.6);
                    for (int i=0;i<4;i++) { angle[i]=(i%2==0 ? -14 : 14)+20*Math.Sin(t+i*1.4); stretch[i]=.95; }
                    headX=50; headY=30.4;
                    // The head turns over with the body: crown towards the floor, chin up.
                    headTurn=62-7*stride;
                    tailCurve=TailCurve(13,22, 8,23, 3,21.6, -2,22, -6,22.4, -9,24, -10.6,25.6+flick);
                    break;
                }
                case "held": {
                    // Dangling from a hand by the scruff: long, limp and mildly offended.
                    shape=Shape.Stand;
                    double swing=(phase-.5)*96;
                    body.RotateAt(-80+swing,Scruff.X,Scruff.Y);
                    angle[0]=74-swing*.7+4*sway; angle[2]=82-swing*.7-4*sway;
                    angle[1]=58-swing*.7-5*sway; angle[3]=66-swing*.7+5*sway;
                    stretch[0]=stretch[1]=stretch[2]=stretch[3]=1.18;
                    headTurn=80-swing*.5;
                    tailCurve=TailCurve(13,26.6, 8,28.6, 3,29.6, -1,28+2*sway, -4,27, -5.6,24.6, -4.4,22.6);
                    break;
                }
                case "jump": {
                    shape=Shape.Stand;
                    if (phase<.18) {
                        double crouch=phase/.18;
                        body.ScaleAt(1+.05*crouch,1-.13*crouch,33,Floor);
                        angle[0]=angle[2]=-25*crouch; angle[1]=angle[3]=-18*crouch;
                    } else if (phase<.82) {
                        double air=(phase-.18)/.64;
                        body.RotateAt(-15+30*air,34,29);
                        angle[0]=angle[2]=52; angle[1]=angle[3]=-62+30*air;
                        stretch[0]=stretch[1]=stretch[2]=stretch[3]=1.15;
                    } else {
                        double land=1-(phase-.82)/.18;
                        body.ScaleAt(1+.07*land,1-.14*land,33,Floor);
                        angle[0]=angle[2]=-20*land; angle[1]=angle[3]=-14*land;
                    }
                    tailCurve=TailCurve(13,26.6, 8.6,27, 4,26, .6,24+2*bell, -2,23, -3.4,21, -2.4,19+flick*.5);
                    break;
                }
                case "fall": {
                    shape=Shape.Stand;
                    body.RotateAt(3*Math.Sin(t*2),34,29);
                    angle[0]=22; angle[1]=-20; angle[2]=28; angle[3]=-26;
                    stretch[0]=stretch[1]=stretch[2]=stretch[3]=1.15;
                    headTurn=-8;
                    tailCurve=TailCurve(13,26.6, 8,25, 5.4,19, 6.4,14+stride, 6.8,10, 9,8, 11,9.6);
                    break;
                }
                case "catch": {
                    shape=Shape.Stand;
                    reach=lift*lift;
                    body.RotateAt(-6*reach,30,42);
                    angle[3]=-112*reach;
                    stretch[3]=1+.25*reach;
                    stretch[1]=Reach(body,StandJoints[1]);
                    headTurn=-9*reach;
                    tailCurve=TailCurve(13,26.6, 7.6,28, 3.8,23.6, 4.6,18+2*stride, 5.2,13, 7.6,10.4, 10,11.6+flick);
                    break;
                }
                default: {
                    // rest, loaf and sleep: a round breathing loaf with paws tucked in front.
                    shape=Shape.Loaf;
                    for (int i=0;i<4;i++) showLeg[i]=false;
                    double inhale=asleep ? .028*(1+breath) : .016*(1+breath);
                    body.ScaleAt(1,(asleep ? .92 : 1)+inhale,33,Floor);
                    headX=asleep ? 48.6 : 49.8; headY=asleep ? 33 : 27.2;
                    headTurn=asleep ? 12 : 7*look;
                    tailInFront=true;
                    tailCurve=TailCurve(11.6,40, 7,41.8, 7.8,44.4, 15,44.4, 24,44.4, 31,44.6, 36.6,asleep ? 43.4+.3*sway : 42.6+1.4*sway);
                    break;
                }
            }
            posture.Matrix=body;
            var neck=Matrix.Identity;
            neck.Rotate(headTurn);
            neck.Translate(headX,headY);
            head.Matrix=neck;
            var joints=shape==Shape.Sit ? SitJoints : StandJoints;
            for (int i=0;i<4;i++) PlaceLeg(i,joints[i],angle[i],stretch[i]);
            // Blinks follow the clock so long activities still blink every few seconds.
            double wink=(seconds%4.7)/.18;
            blink.ScaleY=wink<1 ? 1-.86*Math.Sin(Math.PI*wink) : 1;
            insect.X=60-5*reach+1.7*stride;
            insect.Y=10+8*reach+1.7*Math.Sin(2*t);
            var whole=neck*body*facing.Matrix;
            crown=whole.Transform(new Point(0,-13));
            lips=whole.Transform(new Point(0,7));
            InvalidateVisual();
        }
        // Mouth position in the sprite's own coordinates for the current pose.
        public Point Lips { get { return lips; } }

        void DrawLeg(DrawingContext dc,int index,Drawing leg) {
            if (!showLeg[index]) return;
            dc.PushTransform(legs[index]);
            dc.DrawDrawing(leg);
            dc.Pop();
        }
        void DrawTail(DrawingContext dc) {
            dc.DrawGeometry(null,TailEdge,tailCurve);
            dc.DrawGeometry(null,TailFill,tailCurve);
            dc.DrawGeometry(null,TailShine,tailCurve);
        }
        static void DrawArm(DrawingContext dc,Point from,Point to) {
            dc.DrawLine(ArmEdge,from,to);
            dc.DrawLine(ArmFill,from,to);
        }
        static void DrawMitt(DrawingContext dc,Point at) {
            dc.PushTransform(new TranslateTransform(at.X,at.Y));
            dc.DrawDrawing(Mitt);
            dc.Pop();
        }
        protected override void OnRender(DrawingContext dc) {
            dc.PushTransform(facing);
            if (hauling) {
                dc.PushClip(AboveRim);
                DrawArm(dc,shoulderFar,mittFar);
            }
            dc.PushTransform(posture);
            DrawLeg(dc,0,FarHind);
            DrawLeg(dc,1,FarFore);
            if (!tailInFront) DrawTail(dc);
            dc.DrawDrawing(shape==Shape.Sit ? SitBody : shape==Shape.Loaf ? LoafBody : StandBody);
            if (tailInFront) DrawTail(dc);
            if (shape==Shape.Loaf) dc.DrawDrawing(Paws);
            DrawLeg(dc,2,NearHind);
            dc.PushTransform(head);
            dc.DrawDrawing(Head);
            if (meow) dc.DrawDrawing(OpenMouth);
            if (asleep) dc.DrawDrawing(Lids);
            else if (content) dc.DrawDrawing(Smile);
            else {
                dc.PushTransform(blink);
                dc.DrawDrawing(wide ? WideEyes : Eyes);
                dc.Pop();
                if (!wide) dc.DrawDrawing(Grump);
            }
            dc.Pop();
            DrawLeg(dc,3,NearFore);
            dc.Pop();
            if (hauling) {
                // The near arm reaches across the chest once the head is clear of the rim.
                if (shoulderNear.Y<Floor) DrawArm(dc,shoulderNear,mittNear);
                dc.Pop();
                dc.PushClip(OverRim);
                DrawMitt(dc,mittFar);
                DrawMitt(dc,mittNear);
                dc.Pop();
            }
            if (hunting) {
                dc.PushTransform(insect);
                dc.DrawDrawing(Fly);
                dc.Pop();
            }
            dc.Pop();
            // Floating marks are drawn unmirrored so the letters keep their shape.
            double drift=right ? 1 : -1;
            if (eating) {
                for (int i=0;i<3;i++) {
                    double k=(clock*1.6+i/3.0)%1;
                    dc.PushOpacity(1-k);
                    dc.DrawEllipse(Crumb,null,new Point(lips.X+drift*(2+5*k)*(i==1 ? -.6 : 1),lips.Y+1+5*k*k),.7,.7);
                    dc.Pop();
                }
            }
            if (asleep) {
                for (int i=0;i<3;i++) {
                    double k=(clock*.36+i/3.0)%1, size=1.5+2.3*k;
                    dc.PushOpacity(Math.Sin(Math.PI*k));
                    dc.PushTransform(new MatrixTransform(size,0,0,size,crown.X+drift*(2+10*k),crown.Y-2-15*k));
                    dc.DrawGeometry(null,Snore,Zed);
                    dc.Pop();
                    dc.Pop();
                }
            }
            if (hearts>0 && !asleep) {
                for (int i=0;i<2;i++) {
                    double k=(clock*.5+i*.5)%1, size=.85+.55*k;
                    dc.PushOpacity(hearts*Math.Sin(Math.PI*k));
                    dc.PushTransform(new MatrixTransform(size,0,0,size,crown.X+drift*(i==0 ? -3+2*k : 4+3*k),crown.Y-1-13*k));
                    dc.DrawGeometry(Blush,HeartEdge,Heart);
                    dc.Pop();
                    dc.Pop();
                }
            }
        }
    }

    // Grey's treat pouch and the treats pulled out of it, drawn in the companion layer's coordinates.
    public sealed class GreyTreatLayer : FrameworkElement {
        public sealed class Treat {
            public Point At;
            public int Kind;
            public double Turn, Fade=1;
        }
        static readonly Pen PouchEdge=GreyArt.Line(GreyArt.Ink("#2F6C9C"),.9), Gloss=GreyArt.Line(GreyArt.Ink("#B0FFFFFF"),1.4);
        static readonly Drawing Pouch=GreyArt.Art(dc=>{
            dc.DrawEllipse(GreyArt.Ink("#302F6C9C"),null,new Point(0,-.6),11.5,1.7);
            GreyArt.Path(dc,GreyArt.Wash("#F6FBFF","#A4D0EF",80),PouchEdge,"M-9.5 -1 Q-11 -1 -11 -3 L-10 -21 Q-9.6 -23.4 -8 -24.6 L8 -24.6 Q9.6 -23.4 10 -21 L11 -3 Q11 -1 9.5 -1 Z");
            // A fish tail peeks out of the torn top.
            GreyArt.Path(dc,GreyArt.Ink("#F6A04D"),GreyArt.Line(GreyArt.Ink("#9A5A1E"),.6),"M1 -25 L-1.6 -31 Q2 -29.6 5.6 -31.4 L4.4 -25 Z");
            GreyArt.Path(dc,GreyArt.Wash("#9CCBEA","#6FAEDB",90),PouchEdge,"M-8.4 -24.2 L-8.8 -27.8 L-6 -26.4 L-3.4 -28.4 L-.6 -26.6 L2.2 -28.4 L5 -26.4 L8.2 -28 L8.4 -24.2 Z");
            var paw=GreyArt.Ink("#C83E86BD");
            dc.DrawEllipse(paw,null,new Point(0,-9.4),3.3,2.7);
            dc.DrawEllipse(paw,null,new Point(-3.6,-13.6),1.35,1.6);
            dc.DrawEllipse(paw,null,new Point(0,-15),1.35,1.6);
            dc.DrawEllipse(paw,null,new Point(3.6,-13.6),1.35,1.6);
            GreyArt.Path(dc,null,Gloss,"M-7.8 -20.4 Q-7.4 -12 -8.4 -5.4");
        });
        static readonly Drawing[] Snacks={
            GreyArt.Art(dc=>{ // fish
                var edge=GreyArt.Line(GreyArt.Ink("#9A5A1E"),.6);
                GreyArt.Path(dc,GreyArt.Wash("#FFC27A","#F08A3C",90),edge,"M-5.4 0 Q-1.6 -4 2.4 -1 L5.6 -3.4 L4.8 0 L5.6 3.4 L2.4 1 Q-1.6 4 -5.4 0 Z");
                dc.DrawEllipse(GreyArt.Ink("#5A3310"),null,new Point(-3,-.6),.55,.55);
            }),
            GreyArt.Art(dc=>{ // bone biscuit
                GreyArt.Path(dc,GreyArt.Wash("#F6DDB0","#DDB277",90),GreyArt.Line(GreyArt.Ink("#8C6A3A"),.6),
                    "M-4 -1.6 Q-5.6 -3.4 -3.6 -3.6 Q-2.4 -3.6 -2.4 -1.8 L2.4 -1.8 Q2.4 -3.6 3.6 -3.6 Q5.6 -3.4 4 -1.6 Q5 0 4 1.6 Q5.6 3.4 3.6 3.6 Q2.4 3.6 2.4 1.8 L-2.4 1.8 Q-2.4 3.6 -3.6 3.6 Q-5.6 3.4 -4 1.6 Q-5 0 -4 -1.6 Z");
            }),
            GreyArt.Art(dc=>{ // cheese
                GreyArt.Path(dc,GreyArt.Wash("#FFE27A","#F5BE3C",90),GreyArt.Line(GreyArt.Ink("#A8801E"),.6),"M-5 3.4 L4.6 -3.6 Q5.6 -3.6 5.6 -2.4 L5.6 3.4 Z");
                var hole=GreyArt.Ink("#D99A24");
                dc.DrawEllipse(hole,null,new Point(2.8,.8),1.1,1.1);
                dc.DrawEllipse(hole,null,new Point(-.4,2),.7,.7);
            }),
            GreyArt.Art(dc=>{ // shrimp
                GreyArt.Path(dc,GreyArt.Wash("#FFB3A6","#EE7F74",90),GreyArt.Line(GreyArt.Ink("#9C3E3A"),.6),
                    "M-4.4 2.4 C-5.2 -3 1 -5.6 4.8 -1.8 Q2.8 -2 1.8 -.6 C.4 1 -.2 3 -2 3.8 Q-4 3.8 -4.4 2.4 Z");
                GreyArt.Path(dc,null,GreyArt.Line(GreyArt.Ink("#9C3E3A"),.45),"M-2.6 -2.4 L-1.4 .2 M-.2 -3.4 L.6 -.8");
            })
        };
        public const int Kinds=4;
        public static readonly Size PouchSize=new Size(24,32);

        public readonly List<Treat> Treats=new List<Treat>();
        public bool PouchShown;
        public Point PouchAt;      // bottom centre
        public double PouchLift;   // 0..1 while the pointer is over it

        public GreyTreatLayer() {
            IsHitTestVisible=false;
            Focusable=false;
        }
        public void Refresh() { InvalidateVisual(); }

        protected override void OnRender(DrawingContext dc) {
            if (PouchShown) {
                double grow=1+.1*PouchLift;
                var m=Matrix.Identity;
                m.Rotate(-5*PouchLift);
                m.Scale(grow,grow);
                m.Translate(PouchAt.X,PouchAt.Y);
                dc.PushTransform(new MatrixTransform(m));
                dc.DrawDrawing(Pouch);
                dc.Pop();
            }
            foreach (var treat in Treats) {
                if (treat.Fade<=0) continue;
                var m=Matrix.Identity;
                m.Rotate(treat.Turn);
                m.Scale(1.2,1.2);
                m.Translate(treat.At.X,treat.At.Y);
                dc.PushOpacity(Math.Min(1,treat.Fade));
                dc.PushTransform(new MatrixTransform(m));
                dc.DrawDrawing(Snacks[((treat.Kind%Kinds)+Kinds)%Kinds]);
                dc.Pop();
                dc.Pop();
            }
        }
    }
}
