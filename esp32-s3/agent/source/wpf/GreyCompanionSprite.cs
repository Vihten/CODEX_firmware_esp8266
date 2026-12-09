using System;
using System.Windows;
using System.Windows.Media;

namespace OfficeChat {
    public sealed class GreyCompanionSprite : FrameworkElement {
        static T Frozen<T>(T value) where T : Freezable {
            value.Freeze();
            return value;
        }
        static Brush Ink(string color) {
            return Frozen(new SolidColorBrush((Color)ColorConverter.ConvertFromString(color)));
        }
        // Palette and face taken from Grey's portrait on the office map, so the roaming cat is the same cat.
        static readonly Brush Slate=Ink("#363636"), Pearl=Ink("#D4D8D8D8");
        static readonly Brush Coat=Frozen(new LinearGradientBrush(Color.FromRgb(158,158,158),Color.FromRgb(84,84,84),82));
        static readonly Brush TailFur=Frozen(new LinearGradientBrush(Color.FromRgb(150,150,150),Color.FromRgb(86,86,86),70));
        static readonly Brush Belly=Frozen(new LinearGradientBrush(Color.FromRgb(120,120,120),Color.FromRgb(178,178,178),90));
        static readonly Brush Shine=Frozen(new LinearGradientBrush(Color.FromArgb(170,232,232,232),Color.FromArgb(10,232,232,232),90));
        static readonly Brush Ear=Frozen(new LinearGradientBrush(Color.FromRgb(92,92,92),Color.FromRgb(139,139,139),75));
        static readonly Brush Amber=Frozen(new LinearGradientBrush(Color.FromRgb(255,223,140),Color.FromRgb(198,138,47),80));
        static readonly Brush Deep=Frozen(new LinearGradientBrush(Color.FromRgb(116,116,116),Color.FromRgb(66,66,66),82));
        static readonly Brush Mouth=Ink("#373334"), Tongue=Ink("#9E7578"), Pad=Ink("#B98C90");
        static readonly Brush FaceFill=FaceBrush();
        static readonly Brush Blush=Ink("#E8789A"), Glow=Ink("#FFF6F8");
        static Brush FaceBrush() {
            var face=new RadialGradientBrush {Center=new Point(.48,.78),GradientOrigin=new Point(.46,.93),RadiusX=.77,RadiusY=.88};
            face.GradientStops.Add(new GradientStop(Color.FromRgb(184,184,184),0));
            face.GradientStops.Add(new GradientStop(Color.FromRgb(142,142,142),.48));
            face.GradientStops.Add(new GradientStop(Color.FromRgb(92,92,92),1));
            return Frozen(face);
        }
        static Pen Line(Brush brush,double width) {
            return Frozen(new Pen(brush,width) {LineJoin=PenLineJoin.Round,StartLineCap=PenLineCap.Round,EndLineCap=PenLineCap.Round});
        }
        static readonly Pen Edge=Line(Slate,.9), Fold=Line(Ink("#99363636"),.7), FaceEdge=Line(Slate,1.9);
        static readonly Pen Toe=Line(Pearl,.6), FaceWhisker=Line(Pearl,1.5);
        static readonly Pen TailEdge=Line(Slate,5.4), TailFill=Line(TailFur,3.7), TailShine=Line(Ink("#50E8E8E8"),1);
        static readonly Pen Snore=Line(Ink("#4F7FB4"),.55);
        static readonly Pen HeartEdge=Frozen(new Pen(Glow,.35));
        static readonly Geometry Zed=Frozen(Geometry.Parse("M-1 -1 H1 L-1 1 H1"));
        static readonly Geometry Heart=Frozen(Geometry.Parse("M0 1.7 C-1.7 .3 -3 -.8 -2.2 -2.2 C-1.5 -3.2 -.4 -2.9 0 -1.9 C.4 -2.9 1.5 -3.2 2.2 -2.2 C3 -.8 1.7 .3 0 1.7 Z"));
        // The portrait face (77x68 art) is shrunk and centred on the head's origin.
        const double FaceScale=.44;
        static readonly Transform FaceSpace=Frozen(new MatrixTransform(FaceScale,0,0,FaceScale,-36*FaceScale,-40*FaceScale));
        static void Path(DrawingContext dc,Brush fill,Pen pen,string data) {
            dc.DrawGeometry(fill,pen,Frozen(Geometry.Parse(data)));
        }
        static DrawingGroup Art(Action<DrawingContext> paint) {
            var drawing=new DrawingGroup();
            using (var dc=drawing.Open()) paint(dc);
            return Frozen(drawing);
        }
        static DrawingGroup FaceArt(Action<DrawingContext> paint) {
            return Art(dc=>{ dc.PushTransform(FaceSpace); paint(dc); dc.Pop(); });
        }

        // Three real silhouettes instead of one tilted blob: standing, sitting upright and lying as a loaf.
        static readonly Drawing StandBody=Art(dc=>{
            Path(dc,Coat,Edge,"M15 30 C13.5 24 18 21 25 21.5 C31 22 37 21.2 43 21 C49 21 53 25 52.5 31 C52 36 48 38.6 41 38.6 L23 38.6 C17.5 38.6 15.2 35 15 30 Z");
            Path(dc,Belly,null,"M25 37.8 Q34 39.6 44 37.4 Q49.5 35.4 50.6 31 Q47 35.8 38 36.4 Q30 36.9 25 37.8 Z");
            Path(dc,null,Fold,"M27.5 27 Q29.5 34 24.5 38");
            Path(dc,Shine,null,"M18.5 25.4 Q22 22.3 30 22.8 Q38 23.2 45 22.4 Q40 24.8 30 24.9 Q22.5 25 18.5 25.4 Z");
        });
        static readonly Drawing SitBody=Art(dc=>{
            Path(dc,Coat,Edge,"M17.5 44.6 C13 40 14 31 21 28.2 C26 26.2 31 25.4 35 22.4 C38.5 19.6 44.5 17.6 48.6 20.6 C51.8 23.4 51 30 50 36 L49.4 43.8 Q49 45.2 46.6 45.2 L20.4 45.2 Q18.2 45.3 17.5 44.6 Z");
            Path(dc,Belly,null,"M42.4 23.6 Q49.6 25 49 34.6 L48.4 44.2 Q45 44.4 43.8 40 Q41.6 31.6 42.4 23.6 Z");
            Path(dc,null,Fold,"M37.2 43.4 C39.4 37 36 30.4 28.6 30.2 C23 30.4 19.8 34.4 20.4 39.4");
            Path(dc,Coat,Edge,"M30.8 45.1 Q30.4 41.8 34.6 41.7 Q39.4 41.6 39.6 44.2 Q39.6 45.2 38.4 45.2 L32 45.2 Q30.9 45.2 30.8 45.1 Z");
            Path(dc,null,Toe,"M37.4 44.9 L37.6 43.6 M35.6 45 L35.7 43.8");
            Path(dc,Shine,null,"M17.8 33.4 Q19.6 28.6 26 27.4 Q32 26.2 35.6 23.4 Q33.6 27.4 27 28.8 Q21.2 30.2 17.8 33.4 Z");
        });
        static readonly Drawing LoafBody=Art(dc=>{
            Path(dc,Coat,Edge,"M14.6 45.2 C10 45.2 9.4 38.4 12.2 34.2 C16 28 25.6 25.6 35.6 25.8 C45 26 52.2 30.6 53.4 37.6 C54.2 42.6 51.6 45.2 47.4 45.2 Z");
            Path(dc,Belly,null,"M22 44.6 Q34 46 47 44.6 Q51.8 43.6 52.6 39.6 Q49.4 42.4 40 42.8 Q30 43.2 22 44.6 Z");
            Path(dc,null,Fold,"M27 30.4 Q31.4 38 25.6 44.4");
            Path(dc,Shine,null,"M15 33.6 Q20 27.6 30 27 Q40 26.6 47 29.6 Q39 28.8 30 29.4 Q21 30.2 15 33.6 Z");
        });
        static readonly Drawing Paws=Art(dc=>{
            Path(dc,Deep,Edge,"M41.4 45.2 Q41 42.6 44.4 42.6 Q48 42.6 48.2 44.4 Q48.2 45.2 47 45.2 Z");
            Path(dc,Coat,Edge,"M46.2 45.3 Q45.8 42.8 49.4 42.8 Q53.2 42.8 53.4 44.5 Q53.4 45.3 52 45.3 Z");
            Path(dc,null,Toe,"M51.6 45 L51.8 43.8 M50 45.1 L50.1 43.9");
        });
        static readonly Drawing Head=FaceArt(dc=>{
            Path(dc,FaceFill,FaceEdge,"M11 36 L8 18 Q8 15 11 16 L25 22 Q37 18 47 23 L61 17 Q64 16 63 19 L60 34 C64 44 60 55 51 59 Q38 65 23 60 C11 56 7 49 11 36 Z");
            Path(dc,Ear,null,"M11 19 L22 24 L14 30 Z M60 20 L56 30 L50 25 Z");
            Path(dc,Shine,null,"M17 32 Q22 23 34 23 Q47 23 52 31 Q53 34 48 33 Q34 29 21 34 Q16 36 17 32 Z");
            Path(dc,Pad,null,"M30 48 Q34 46 38 48 L34 52 Z");
            Path(dc,null,FaceEdge,"M34 51 V54 Q31 56 28 54 M34 54 Q37 56 40 54");
            Path(dc,null,FaceWhisker,"M25 50 Q16 47 6 47 M25 52 Q15 52 7 55 M43 50 Q52 46 63 46 M43 52 Q55 51 64 54");
        });
        static readonly Drawing OpenMouth=FaceArt(dc=>{
            Path(dc,Mouth,null,"M28 53 Q34 51 40 53 C40 59 38 63 34 63 C30 63 28 59 28 53 Z");
            Path(dc,Tongue,null,"M30 59 Q34 56 38 59 Q37 62 34 62 Q31 62 30 59 Z");
            Path(dc,Pad,null,"M30 48 Q34 46 38 48 L34 52 Z");
        });
        static readonly Drawing Eyes=FaceArt(dc=>{
            Path(dc,Amber,FaceEdge,"M16 37 Q21 36 29 41 Q25 48 19 44 Q16 42 16 37 Z M41 41 Q47 36 54 37 Q53 43 48 45 Q44 46 41 41 Z");
            dc.DrawEllipse(Slate,null,new Point(23,40.6),2.3,3.3);
            dc.DrawEllipse(Slate,null,new Point(47.2,40.6),2.3,3.3);
            dc.DrawEllipse(Brushes.White,null,new Point(22.2,39.3),1.05,1.05);
            dc.DrawEllipse(Brushes.White,null,new Point(46.5,39.3),1.05,1.05);
        });
        static readonly Drawing Lids=FaceArt(dc=>Path(dc,null,FaceEdge,"M16 41 Q22 45.5 29 42 M41 42 Q48 45.5 54 41"));
        // Contented ^ ^ eyes for grooming and being petted.
        static readonly Drawing Smile=FaceArt(dc=>Path(dc,null,FaceEdge,"M16 43 Q22 36.5 29 42.5 M41 42.5 Q48 36.5 54 43"));
        static Drawing Foreleg(Brush fur) {
            return Art(dc=>{
                Path(dc,fur,Edge,"M-2.6 -.6 Q0 -3.2 2.6 -.6 L2.3 9.3 Q5.5 9.6 5.3 11.3 Q4.9 12.5 .5 12.3 Q-2.6 12.3 -2.6 10 Z");
                Path(dc,null,Toe,"M2.6 12 L2.8 10.8 M4.1 11.9 L4.3 11");
            });
        }
        static Drawing Hindleg(Brush fur) {
            return Art(dc=>{
                Path(dc,fur,Edge,"M-4.4 -1.2 Q0 -5.4 4.2 -1.2 Q3.8 3.8 1.8 6.8 L2.3 9.3 Q5.4 9.7 5.2 11.3 Q4.8 12.5 .4 12.3 Q-2.7 12.3 -2.6 10 L-2.5 6.2 Q-4.6 3 -4.4 -1.2 Z");
                Path(dc,null,Toe,"M2.5 12 L2.7 10.8 M4 11.9 L4.2 11");
            });
        }
        static readonly Drawing NearFore=Foreleg(Coat), FarFore=Foreleg(Deep), NearHind=Hindleg(Coat), FarHind=Hindleg(Deep);
        static readonly Drawing Fly=Art(dc=>{
            var halo=new RadialGradientBrush();
            halo.GradientStops.Add(new GradientStop(Color.FromArgb(185,255,221,91),0));
            halo.GradientStops.Add(new GradientStop(Color.FromArgb(0,255,221,91),1));
            dc.DrawEllipse(Frozen(halo),null,new Point(),4.2,4.2);
            dc.DrawEllipse(Pearl,null,new Point(-1,-1.45),1.35,.75);
            dc.DrawEllipse(Pearl,null,new Point(1,-1.45),1.35,.75);
            dc.DrawEllipse(Amber,Edge,new Point(),1.35,1.05);
        });
        public const double Floor=45;
        enum Shape { Stand, Sit, Loaf }
        // Leg order: far hind, far fore, near hind, near fore.
        static readonly Point[] StandJoints={new Point(24,32.6),new Point(42.6,32.4),new Point(20,33),new Point(46,33)};
        static readonly Point[] SitJoints={new Point(0,0),new Point(43.4,29.6),new Point(0,0),new Point(46.4,30.4)};

        readonly MatrixTransform facing=new MatrixTransform(), posture=new MatrixTransform(), head=new MatrixTransform();
        readonly ScaleTransform blink=new ScaleTransform(1,1,-.44,.44);
        readonly MatrixTransform[] legs={new MatrixTransform(),new MatrixTransform(),new MatrixTransform(),new MatrixTransform()};
        readonly bool[] showLeg=new bool[4];
        readonly TranslateTransform insect=new TranslateTransform();
        Geometry tailCurve;
        Shape shape;
        bool tailInFront;
        string current;
        double lastPhase, lastLook, lastHearts, lastClock, hearts, clock;
        bool right, asleep, hunting, content, meow;
        Point crown;

        public GreyCompanionSprite() {
            IsHitTestVisible=false;
            Pose("rest",0,true);
        }
        protected override Size MeasureOverride(Size available) { return new Size(68,54); }

        public string Action { get { return current; } }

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
            return Math.Max(.75,Math.Min(1.95,(Floor-y)/12.3));
        }
        // The tail is a living curve: root, two bends and a curled tip.
        static Geometry TailCurve(params double[] p) {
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
            if (current==action && lastPhase==phase && right==faceRight && lastLook==look && lastHearts==heartsLevel && lastClock==seconds) return;
            current=action; lastPhase=phase; right=faceRight; lastLook=look; lastHearts=heartsLevel; lastClock=seconds;
            hearts=heartsLevel; clock=seconds;
            double t=phase*2*Math.PI, stride=Math.Sin(t), lift=(1-Math.Cos(t))*.5, bell=Math.Sin(Math.PI*phase);
            double sway=Math.Sin(seconds*1.9), flick=Math.Sin(seconds*3.1), breath=Math.Sin(seconds*2.3);
            hunting=action=="catch"; asleep=action=="sleep";
            content=action=="groom" || heartsLevel>.25 && !asleep;
            // A short meow when he perks up, and a yawn at the top of a stretch.
            meow=action=="perk" && phase>.15 && phase<.55 || action=="stretch" && bell>.7;
            facing.Matrix=new Matrix(faceRight ? 1 : -1,0,0,1,faceRight ? 0 : 68,0);
            var body=Matrix.Identity;
            double[] angle={0,0,0,0}, stretch={1,1,1,1};
            double headX=52, headY=19.5, headTurn=6*look, reach=0;
            tailInFront=false;
            for (int i=0;i<4;i++) showLeg[i]=true;
            switch (action) {
                case "walk":
                case "run": {
                    bool run=action=="run";
                    double gait=stride*(run ? 1.35 : 1);
                    shape=Shape.Stand;
                    if (run) body.RotateAt(-2.5*Math.Sin(2*t),34,29);
                    body.Translate(0,-(run ? 2.4 : 1.2)*stride*stride);
                    angle[0]=-29*gait; angle[1]=31*gait; angle[2]=32*gait; angle[3]=-34*gait;
                    headY+=.6*Math.Sin(2*t);
                    tailCurve=run ? TailCurve(15.5,27.5, 10,27, 5,25.5, 1,23.5+sway, -2.4,22, -3.4,19, -1.6,17.4+flick*.6)
                                  : TailCurve(15.5,27.5, 9,28, 4.6,23, 5.6,17+sway, 6.4,12, 8.8,9.4, 11.4,10.6+flick*.5);
                    break;
                }
                case "climb": {
                    // Nose to the bubble's side wall, claws in, tail hanging below.
                    shape=Shape.Stand;
                    body.RotateAt(-72+3*stride,33,32);
                    body.Translate(2,1-stride*stride);
                    angle[0]=-30*stride-10; angle[1]=34*stride-60; angle[2]=30*stride-10; angle[3]=-34*stride-60;
                    stretch[1]=stretch[3]=.95;
                    headTurn=58;
                    tailCurve=TailCurve(15.5,29, 10,30, 6,33, 2,33+2*sway, -1,33, -3,31, -3.6,29+flick);
                    break;
                }
                case "sit":
                case "perk":
                case "groom":
                case "swat": {
                    shape=Shape.Sit;
                    showLeg[0]=showLeg[2]=false;
                    body.ScaleAt(1,1+.012*breath+(action=="perk" ? .03*bell : 0),30,Floor);
                    stretch[1]=Reach(body,SitJoints[1]); stretch[3]=Reach(body,SitJoints[3]);
                    angle[1]=-2; angle[3]=-1;
                    headX=44.6; headY=12.6;
                    headTurn=action=="perk" ? -10*bell : 9*look;
                    tailInFront=true;
                    double tip=42.4+1.6*sway;
                    if (action=="groom") {
                        double lick=Math.Sin(t*3);
                        angle[3]=166+9*lick;
                        stretch[3]=.82;
                        headTurn=17+4*lick;
                        headX=45.6;
                    } else if (action=="swat") {
                        double strike=Math.Pow(bell,.7);
                        angle[3]=-1-108*strike;
                        stretch[3]=stretch[3]-.12*strike;
                        headTurn=-6*strike;
                        tip=40-3*strike;
                    }
                    tailCurve=TailCurve(18.6,41.6, 13.4,43, 14.4,44.6, 21,44.4, 28,44.2, 37,44.8, 41.4,tip);
                    break;
                }
                case "stretch": {
                    // Play bow: chest down, rump up, front legs reaching forward.
                    shape=Shape.Stand;
                    body.RotateAt(13*bell,47,45);
                    angle[1]=angle[3]=-13*bell-58*bell;
                    stretch[1]=stretch[3]=1+.22*bell;
                    angle[0]=angle[2]=-13*bell;
                    stretch[0]=Reach(body,StandJoints[0]); stretch[2]=Reach(body,StandJoints[2]);
                    headTurn=10*bell;
                    headY+=3*bell;
                    tailCurve=TailCurve(15.5,27.5, 10,26, 7,20-6*bell, 8,14-6*bell, 8.6,10-6*bell, 11,8-6*bell, 13,9.4-6*bell+flick*.5);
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
                        stretch[0]=stretch[1]=stretch[2]=stretch[3]=1.12;
                    } else {
                        double land=1-(phase-.82)/.18;
                        body.ScaleAt(1+.06*land,1-.12*land,33,Floor);
                        angle[0]=angle[2]=-20*land; angle[1]=angle[3]=-14*land;
                    }
                    tailCurve=TailCurve(15.5,27.5, 10,27, 5,26, 1,24+2*bell, -2,23, -3.6,21, -2.6,19+flick*.5);
                    break;
                }
                case "fall": {
                    shape=Shape.Stand;
                    body.RotateAt(3*Math.Sin(t*2),34,29);
                    angle[0]=22; angle[1]=-20; angle[2]=28; angle[3]=-26;
                    stretch[0]=stretch[1]=stretch[2]=stretch[3]=1.12;
                    headTurn=-8;
                    tailCurve=TailCurve(15.5,27.5, 10,25, 7,19, 8,14+stride, 8.4,10, 10.6,8, 12.6,9.6);
                    break;
                }
                case "catch": {
                    shape=Shape.Stand;
                    reach=lift*lift;
                    body.RotateAt(-5*reach,34,29);
                    body.Translate(0,-reach);
                    angle[3]=-109*reach;
                    headTurn=-9*reach;
                    tailCurve=TailCurve(15.5,27.5, 9,28, 4.6,24, 5.2,18+2*stride, 5.8,13, 8.2,10.4, 10.6,11.6+flick);
                    break;
                }
                default: {
                    // rest, loaf and sleep: a breathing loaf with paws tucked in front.
                    shape=Shape.Loaf;
                    for (int i=0;i<4;i++) showLeg[i]=false;
                    double inhale=asleep ? .028*(1+breath) : .016*(1+breath);
                    body.ScaleAt(1,(asleep ? .88 : 1)+inhale,33,Floor);
                    headX=asleep ? 48.6 : 50; headY=asleep ? 31.4 : 24.4;
                    headTurn=asleep ? 13 : 7*look;
                    tailInFront=true;
                    tailCurve=TailCurve(13.6,40.4, 9,42, 9.6,44.6, 17,44.6, 26,44.6, 35,44.8, 40.6,asleep ? 43.4+.3*sway : 42.6+1.4*sway);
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
            insect.X=59-5*reach+1.7*stride;
            insect.Y=13+9*reach+1.7*Math.Sin(2*t);
            crown=facing.Matrix.Transform(body.Transform(neck.Transform(new Point(0,-11))));
            InvalidateVisual();
        }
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
        protected override void OnRender(DrawingContext dc) {
            dc.PushTransform(facing);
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
                dc.DrawDrawing(Eyes);
                dc.Pop();
            }
            dc.Pop();
            DrawLeg(dc,3,NearFore);
            dc.Pop();
            if (hunting) {
                dc.PushTransform(insect);
                dc.DrawDrawing(Fly);
                dc.Pop();
            }
            dc.Pop();
            // Floating marks are drawn unmirrored so the letters keep their shape.
            double drift=right ? 1 : -1;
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
        }    }
}
