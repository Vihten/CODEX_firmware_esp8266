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
        static Brush Wash(string top,string bottom) {
            return Frozen(new LinearGradientBrush((Color)ColorConverter.ConvertFromString(top),
                (Color)ColorConverter.ConvertFromString(bottom),78));
        }
        static readonly Brush Slate=Ink("#393939"), Pearl=Ink("#AEAEAE");
        static readonly Brush Coat=Wash("#9F9F9F","#606060"), Belly=Wash("#777777","#919191");
        static readonly Brush Shine=Wash("#68C0C0C0","#08B0B0B0"), Ear=Wash("#6B6B6B","#888888");
        static readonly Brush Amber=Wash("#FFE697","#CB8930"), Deep=Ink("#707070");
        static readonly Brush Blush=Ink("#E8789A"), Glow=Ink("#FFF6F8");
        static readonly Pen Edge=Frozen(new Pen(Slate,.95) { LineJoin=PenLineJoin.Round,
            StartLineCap=PenLineCap.Round,EndLineCap=PenLineCap.Round });
        static readonly Pen Whisker=Frozen(new Pen(Pearl,.75) { EndLineCap=PenLineCap.Round });
        static readonly Pen Snore=Frozen(new Pen(Ink("#4F7FB4"),.55) { LineJoin=PenLineJoin.Round,
            StartLineCap=PenLineCap.Round,EndLineCap=PenLineCap.Round });
        static readonly Pen HeartEdge=Frozen(new Pen(Glow,.35));
        static readonly Geometry Zed=Frozen(Geometry.Parse("M-1 -1 H1 L-1 1 H1"));
        static readonly Geometry Heart=Frozen(Geometry.Parse("M0 1.7 C-1.7 .3 -3 -.8 -2.2 -2.2 C-1.5 -3.2 -.4 -2.9 0 -1.9 C.4 -2.9 1.5 -3.2 2.2 -2.2 C3 -.8 1.7 .3 0 1.7 Z"));
        static void Path(DrawingContext dc,Brush fill,Pen pen,string data) {
            dc.DrawGeometry(fill,pen,Frozen(Geometry.Parse(data)));
        }
        static DrawingGroup Art(Action<DrawingContext> paint) {
            var drawing=new DrawingGroup();
            using (var dc=drawing.Open()) paint(dc);
            return Frozen(drawing);
        }

        static readonly Drawing Body=Art(dc=>{
            Path(dc,Coat,Edge,"M16 34 C15 26 20 20 29 20 Q39 19 45 26 Q51 34 44 38 C38 42 21 44 17 38 Z");
            Path(dc,Belly,null,"M24 38 Q36 39 45 30 Q48 38 38 40 Q28 42 24 38 Z");
            Path(dc,Shine,null,"M19 29 Q22 21 32 21 Q35 21 34 23 Q25 24 22 28 Q19 32 19 29 Z");
        });
        static readonly Drawing Tail=Art(dc=>{
            Path(dc,Coat,Edge,"M21 33 C16 42 5 37 5 27 C5 21 9 16 13 17 C17 18 17 24 13 25 Q10 25 11 22 C7 28 12 34 17 30 Q22 27 21 33 Z");
            Path(dc,Shine,null,"M7 26 Q8 18 13 18 Q15 18 15 21 Q12 18 9 24 Q7 29 7 26 Z");
        });
        static readonly Drawing Head=Art(dc=>{
            Path(dc,Coat,Edge,"M34 20 L33 10 Q33 8 35 9 L42 14 Q46 12 50 14 L56 9 Q58 8 57 11 L56 20 C60 26 56 33 49 34 C40 36 31 32 32 25 Q32 22 34 20 Z");
            Path(dc,Ear,null,"M35 11 L40 15 L36 17 Z M55.5 11 L55 17 L52 15 Z");
            Path(dc,Shine,null,"M35 20 Q39 14 46 15 Q51 15 52 18 Q45 17 38 20 Q34 23 35 20 Z");
            Path(dc,Belly,null,"M35 27 Q40 24 46 27 Q52 24 56 26 Q56 32 48 33 Q38 34 35 27 Z");
            Path(dc,Slate,null,"M44 26 Q47 25 49 26 L47 28.4 Z");
            Path(dc,null,Edge,"M47 28 V29 Q45 31 43 29 M47 29 Q49 30.5 51 28.5");
            Path(dc,null,Whisker,"M41 27 L31 25.5 M41 28.5 L31 30 M52 26.8 L60 25 M52 28 L60 29");
        });
        static readonly Drawing Eyes=Art(dc=>{
            Path(dc,Amber,Edge,"M36.5 21 Q40 19.8 44 22 Q43 26 39 25 Q37 24.5 36.5 21 Z M49 22 Q52 19.6 55.5 20.5 Q55 25 51.5 24.7 Q49.5 24.5 49 22 Z");
            dc.DrawEllipse(Slate,null,new Point(41.1,22.7),1,1.9);
            dc.DrawEllipse(Slate,null,new Point(53,22.2),.95,1.8);
            dc.DrawEllipse(Brushes.White,null,new Point(40.6,21.8),.55,.55);
            dc.DrawEllipse(Brushes.White,null,new Point(52.5,21.3),.55,.55);
        });
        static readonly Drawing Lids=Art(dc=>Path(dc,null,Edge,"M37 22 Q40 25 44 22 M49.5 22 Q52 24.5 55.5 21.5"));
        // Contented ^ ^ eyes for grooming and being petted.
        static readonly Drawing Smile=Art(dc=>Path(dc,null,Edge,"M37 23.2 Q40.5 20.4 44 23.2 M49.5 22.6 Q52.5 19.8 55.5 22.4"));
        static Drawing Leg(Brush fur) {
            return Art(dc=>{
                Path(dc,fur,Edge,"M-2.7 0 Q0 -3 2.7 0 L2 8 Q6 8 5.4 10.8 Q5 12.6 .3 12 Q-2.6 12 -2.7 9 Z");
                Path(dc,null,Whisker,"M2.3 11.4 L2.6 10 M4 11.3 L4.2 10.4");
            });
        }
        static readonly Drawing NearLeg=Leg(Coat), FarLeg=Leg(Deep);
        static readonly Drawing Fly=Art(dc=>{
            var halo=new RadialGradientBrush();
            halo.GradientStops.Add(new GradientStop(Color.FromArgb(185,255,221,91),0));
            halo.GradientStops.Add(new GradientStop(Color.FromArgb(0,255,221,91),1));
            dc.DrawEllipse(Frozen(halo),null,new Point(),4.2,4.2);
            dc.DrawEllipse(Pearl,null,new Point(-1,-1.45),1.35,.75);
            dc.DrawEllipse(Pearl,null,new Point(1,-1.45),1.35,.75);
            dc.DrawEllipse(Amber,Edge,new Point(),1.35,1.05);
        });

        // Hip and shoulder joints in the art's own coordinates; paws touch the floor at y=45.
        static readonly Point[] Joints={new Point(24,33),new Point(40,32),new Point(21,34),new Point(41,33)};
        public const double Floor=45;

        readonly MatrixTransform facing=new MatrixTransform(), posture=new MatrixTransform(), head=new MatrixTransform();
        readonly RotateTransform tail=new RotateTransform(0,19,32);
        readonly ScaleTransform blink=new ScaleTransform(1,1,46,22.7);
        readonly MatrixTransform[] legs={new MatrixTransform(),new MatrixTransform(),new MatrixTransform(),new MatrixTransform()};
        readonly TranslateTransform insect=new TranslateTransform();
        string current;
        double lastPhase, lastLook, lastHearts, lastClock, hearts, clock;
        bool right, asleep, hunting, content;
        Point crown;

        public GreyCompanionSprite() {
            IsHitTestVisible=false;
            Pose("rest",0,true);
        }
        protected override Size MeasureOverride(Size available) { return new Size(68,54); }

        public string Action { get { return current; } }

        void PlaceLeg(int index,double angle,double stretch) {
            var m=Matrix.Identity;
            m.Scale(1,stretch);
            m.Rotate(angle);
            m.Translate(Joints[index].X,Joints[index].Y);
            legs[index].Matrix=m;
        }
        static double Unit(double value) { return Double.IsNaN(value) ? 0 : Math.Max(0,Math.Min(1,value)); }
        // Length that lets a leg hanging straight down from a moved joint still reach the floor.
        static double Reach(Matrix body,int index) {
            double y=body.Transform(Joints[index]).Y;
            return Math.Max(.75,Math.Min(1.95,(Floor-y)/12));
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
            double sway=Math.Sin(seconds*1.9);
            hunting=action=="catch"; asleep=action=="sleep";
            content=action=="groom" || heartsLevel>.25 && !asleep;
            facing.Matrix=new Matrix(faceRight ? 1 : -1,0,0,1,faceRight ? 0 : 68,0);
            var body=Matrix.Identity;
            var neck=Matrix.Identity;
            double[] angle={0,0,0,0}, stretch={1,1,1,1};
            double tailAngle=-3+4*sway;
            double reach=0;
            switch (action) {
                case "walk":
                case "run": {
                    bool run=action=="run";
                    double gait=stride*(run ? 1.35 : 1);
                    if (run) body.RotateAt(-2.5*Math.Sin(2*t),34,29);
                    body.Translate(0,-(run ? 2.6 : 1.5)*stride*stride);
                    angle[0]=-29*gait; angle[1]=31*gait; angle[2]=32*gait; angle[3]=-34*gait;
                    tailAngle=(run ? -14 : -3)+8*stride;
                    neck.RotateAt(9*look,43,27);
                    break;
                }
                case "climb": {
                    body.ScaleAt(.89,.89,34,29);
                    body.RotateAt(-58+3*stride,34,29);
                    body.Translate(0,2-stride*stride);
                    angle[0]=-29*stride; angle[1]=31*stride; angle[2]=32*stride; angle[3]=-41-35*stride;
                    tailAngle=8+8*stride;
                    neck.RotateAt(18,43,27);
                    break;
                }
                case "sit":
                case "perk":
                case "groom":
                case "swat": {
                    double lean=action=="swat" ? -9 : -22;
                    body.RotateAt(lean,22,43);
                    angle[0]=-58; angle[2]=-62;
                    angle[1]=angle[3]=-lean;
                    stretch[1]=Reach(body,1); stretch[3]=Reach(body,3);
                    double nod=action=="perk" ? -12 : 10*look;
                    neck.RotateAt(15+nod,43,27);
                    tailAngle=24+5*sway;
                    if (action=="groom") {
                        double lick=Math.Sin(t*3);
                        angle[3]=-78+12*lick;
                        stretch[3]=.95;
                        neck=Matrix.Identity;
                        neck.RotateAt(31+5*lick,43,27);
                    } else if (action=="swat") {
                        double strike=Math.Pow(bell,.7);
                        angle[3]=-lean-104*strike;
                        stretch[3]=stretch[3]+.3*strike;
                        neck.RotateAt(-8*strike,43,27);
                        tailAngle=10+14*strike;
                    }
                    break;
                }
                case "stretch": {
                    body.RotateAt(11*bell,47,45);
                    angle[1]=angle[3]=-11*bell-58*bell;
                    stretch[1]=stretch[3]=1+.22*bell;
                    angle[0]=angle[2]=-11*bell;
                    stretch[0]=stretch[2]=Reach(body,0);
                    stretch[2]=Reach(body,2);
                    neck.RotateAt(13*bell,43,27);
                    tailAngle=-3-28*bell;
                    break;
                }
                case "jump": {
                    if (phase<.18) {
                        double crouch=phase/.18;
                        body.ScaleAt(1+.05*crouch,1-.13*crouch,33,Floor);
                        angle[0]=angle[2]=-25*crouch; angle[1]=angle[3]=-18*crouch;
                        tailAngle=-3-10*crouch;
                    } else if (phase<.82) {
                        double air=(phase-.18)/.64;
                        body.RotateAt(-15+30*air,34,29);
                        angle[0]=angle[2]=52; angle[1]=angle[3]=-62+30*air;
                        stretch[0]=stretch[1]=stretch[2]=stretch[3]=1.12;
                        tailAngle=-22+18*air;
                    } else {
                        double land=1-(phase-.82)/.18;
                        body.ScaleAt(1+.06*land,1-.12*land,33,Floor);
                        angle[0]=angle[2]=-20*land; angle[1]=angle[3]=-14*land;
                        tailAngle=-10*land;
                    }
                    break;
                }
                case "fall": {
                    body.RotateAt(3*Math.Sin(t*2),34,29);
                    angle[0]=22; angle[1]=-20; angle[2]=28; angle[3]=-26;
                    stretch[0]=stretch[1]=stretch[2]=stretch[3]=1.12;
                    tailAngle=-34+6*stride;
                    neck.RotateAt(-8,43,27);
                    break;
                }
                case "catch": {
                    reach=lift*lift;
                    body.RotateAt(-5*reach,34,29);
                    body.Translate(0,-reach);
                    angle[3]=-109*reach;
                    tailAngle=-3+8*stride;
                    neck.RotateAt(-7*reach,43,27);
                    break;
                }
                default: {
                    // rest, loaf and sleep: paws tucked under a breathing body.
                    body.ScaleAt(1,asleep ? .77+.025*lift : .91+.025*lift,33,42);
                    angle[0]=-58; angle[1]=-52; angle[2]=-62; angle[3]=-60;
                    tailAngle=(asleep ? -10 : -3)+(asleep ? 3*stride : 5*sway);
                    neck.RotateAt(asleep ? 10 : 8*look,43,27);
                    neck.Translate(asleep ? -3 : 0,asleep ? 5 : 1.7);
                    break;
                }
            }
            posture.Matrix=body;
            head.Matrix=neck;
            tail.Angle=tailAngle;
            for (int i=0;i<4;i++) PlaceLeg(i,angle[i],stretch[i]);
            // Blinks follow the clock so long activities still blink every few seconds.
            double wink=(seconds%4.7)/.18;
            blink.ScaleY=wink<1 ? 1-.86*Math.Sin(Math.PI*wink) : 1;
            insect.X=58-5*reach+1.7*stride;
            insect.Y=17+10*reach+1.7*Math.Sin(2*t);
            crown=facing.Matrix.Transform(body.Transform(neck.Transform(new Point(47,9))));
            InvalidateVisual();
        }
        void DrawLeg(DrawingContext dc,int index,Drawing leg) {
            dc.PushTransform(legs[index]);
            dc.DrawDrawing(leg);
            dc.Pop();
        }
        protected override void OnRender(DrawingContext dc) {
            dc.PushTransform(facing);
            dc.PushTransform(posture);
            DrawLeg(dc,0,FarLeg);
            DrawLeg(dc,1,FarLeg);
            dc.PushTransform(tail);
            dc.DrawDrawing(Tail);
            dc.Pop();
            dc.DrawDrawing(Body);
            DrawLeg(dc,2,NearLeg);
            dc.PushTransform(head);
            dc.DrawDrawing(Head);
            if (asleep) dc.DrawDrawing(Lids);
            else if (content) dc.DrawDrawing(Smile);
            else {
                dc.PushTransform(blink);
                dc.DrawDrawing(Eyes);
                dc.Pop();
            }
            dc.Pop();
            DrawLeg(dc,3,NearLeg);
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
        }
    }
}
