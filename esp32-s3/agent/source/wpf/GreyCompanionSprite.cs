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
        static readonly Pen Edge=Frozen(new Pen(Slate,.95) { LineJoin=PenLineJoin.Round,
            StartLineCap=PenLineCap.Round,EndLineCap=PenLineCap.Round });
        static readonly Pen Whisker=Frozen(new Pen(Pearl,.75) { EndLineCap=PenLineCap.Round });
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

        readonly MatrixTransform facing=new MatrixTransform(), posture=new MatrixTransform(), head=new MatrixTransform();
        readonly RotateTransform tail=new RotateTransform(0,19,32);
        readonly ScaleTransform blink=new ScaleTransform(1,1,46,22.7);
        readonly MatrixTransform[] legs={new MatrixTransform(),new MatrixTransform(),new MatrixTransform(),new MatrixTransform()};
        readonly TranslateTransform insect=new TranslateTransform();
        string current;
        double lastPhase;
        bool right, asleep, hunting;

        public GreyCompanionSprite() {
            IsHitTestVisible=false;
            Pose("rest",0,true);
        }
        protected override Size MeasureOverride(Size available) { return new Size(68,54); }

        void PlaceLeg(int index,double x,double y,double angle) {
            var m=Matrix.Identity;
            m.Rotate(angle);
            m.Translate(x,y);
            legs[index].Matrix=m;
        }
        public void Pose(string action,double phase,bool faceRight) {
            phase=Double.IsNaN(phase) ? 0 : Math.Max(0,Math.Min(1,phase));
            if (!SystemParameters.ClientAreaAnimation) phase=.5;
            if (current==action && lastPhase==phase && right==faceRight) return;
            current=action; lastPhase=phase; right=faceRight;
            bool walk=action=="walk", climb=action=="climb";
            hunting=action=="catch"; asleep=action=="sleep";
            double t=phase*2*Math.PI, stride=Math.Sin(t), lift=(1-Math.Cos(t))*.5;
            double gait=walk || climb ? stride : 0;
            double reach=hunting ? lift*lift : 0;
            bool tucked=!walk && !climb && !hunting;
            facing.Matrix=new Matrix(faceRight ? 1 : -1,0,0,1,faceRight ? 0 : 68,0);
            var m=Matrix.Identity;
            if (tucked) m.ScaleAt(1,asleep ? .77+.025*lift : .91+.025*lift,33,42);
            if (climb) m.ScaleAt(.89,.89,34,29);
            m.RotateAt(climb ? -31+3*stride : -5*reach,34,29);
            m.Translate(0,climb ? 2-gait*gait : walk ? -1.5*gait*gait : -reach);
            posture.Matrix=m;
            tail.Angle=(asleep ? -10 : -3)+(asleep ? 3 : 8)*stride;
            m=Matrix.Identity;
            m.RotateAt(asleep ? 10 : climb ? 7 : -7*reach,43,27);
            m.Translate(asleep ? -3 : 0,asleep ? 5 : tucked ? 1.7 : 0);
            head.Matrix=m;
            blink.ScaleY=1-.86*Math.Pow(lift,32);
            PlaceLeg(0,24,33,tucked ? -58 : -29*gait);
            PlaceLeg(1,40,32,tucked ? -52 : 31*gait);
            PlaceLeg(2,21,34,tucked ? -62 : 32*gait);
            PlaceLeg(3,41,33,tucked ? -60 : climb ? -41-35*gait : -34*gait-109*reach);
            insect.X=58-5*reach+1.7*stride;
            insect.Y=17+10*reach+1.7*Math.Sin(2*t);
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
        }
    }
}
