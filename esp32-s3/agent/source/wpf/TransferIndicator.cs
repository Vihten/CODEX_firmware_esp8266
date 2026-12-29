using System;
using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace OfficeChat {
    sealed class TransferIndicator : Grid {
        enum Stage { Idle, Drag, Dock, Transfer, Done }
        Stage stage;
        string name="";
        bool known, outgoing=true;
        int percentage;
        readonly double preferred;
        static readonly DependencyProperty Travel=Animated("Travel");
        static readonly DependencyProperty Lift=Animated("Lift");
        static readonly DependencyProperty Pocket=Animated("Pocket");
        static readonly DependencyProperty Finish=Animated("Finish");
        static DependencyProperty Animated(string name) {
            return DependencyProperty.Register(name,typeof(double),typeof(TransferIndicator),
                new FrameworkPropertyMetadata(0d,FrameworkPropertyMetadataOptions.AffectsRender));
        }
        static readonly IEasingFunction Ease=new CubicEase {EasingMode=EasingMode.EaseOut};
        // Frutiger Aero glass, matching the window capsule and the send button.
        static readonly Brush Ink=Brushes.White, Muted=ColorBrush(224,244,255);
        static readonly Brush Ice=Glass(Color.FromArgb(225,98,190,244),Color.FromArgb(215,26,124,212),Color.FromArgb(230,10,74,158));
        static readonly Brush Mint=Glass(Color.FromArgb(150,170,226,252),Color.FromArgb(140,92,178,236),Color.FromArgb(160,48,138,214));
        static readonly Brush Green=Glass(Color.FromArgb(235,110,232,206),Color.FromArgb(230,24,178,150),Color.FromArgb(240,8,120,112));
        static readonly Brush Liquid=Glass(Color.FromArgb(235,200,246,255),Color.FromArgb(220,104,214,250),Color.FromArgb(230,40,160,232));
        static readonly Brush Gloss=Gradient(Color.FromArgb(160,255,255,255),Color.FromArgb(0,255,255,255));
        static readonly Brush Rim=new SolidColorBrush(Color.FromArgb(235,255,255,255));
        static readonly Brush PaperInk=ColorBrush(115,148,165), Chip=ColorBrush(24,110,200);
        static readonly Brush PaperFace=Gradient(Colors.White,Color.FromRgb(229,243,247));
        static readonly Geometry Cloud=Geometry.Parse("M3,15 C0,11 3,7 7,7 C9,1 17,2 19,8 C26,8 26,17 20,17 L6,17 Q4,17 3,15");
        static readonly Geometry Page=Geometry.Parse("M2,0 L18,0 24,6 24,29 Q24,32 21,32 L2,32 Q0,32 0,30 L0,2 Q0,0 2,0 Z");
        static readonly Typeface Face=new Typeface(new FontFamily("Segoe UI"),FontStyles.Normal,FontWeights.SemiBold,FontStretches.Normal);

        public TransferIndicator(double size=42) {
            preferred=Math.Max(205,Math.Min(266,size*5.9));
            Height=82; MaxWidth=preferred; IsHitTestVisible=false;
            Idle();
        }
        protected override Size MeasureOverride(Size available) {
            return new Size(Math.Min(preferred,available.Width),Height);
        }
        static Brush ColorBrush(byte r,byte g,byte b) {
            var brush=new SolidColorBrush(Color.FromRgb(r,g,b)); brush.Freeze();return brush;
        }
        static Brush Glass(Color top,Color mid,Color bottom) {
            var brush=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(0,1)};
            brush.GradientStops.Add(new GradientStop(top,0)); brush.GradientStops.Add(new GradientStop(mid,.5)); brush.GradientStops.Add(new GradientStop(bottom,1));
            brush.Freeze(); return brush;
        }
        static Brush Gradient(Color top,Color bottom) {
            var brush=new LinearGradientBrush(top,bottom,90);brush.Freeze();return brush;
        }
        static double Unit(double v) { return Math.Min(1,Math.Max(0,v)); }
        void Move(DependencyProperty property,double target,int duration) {
            double current=(double)GetValue(property);
            if((double)GetAnimationBaseValue(property)==target && Motion.Enabled && duration>0) return;
            BeginAnimation(property,null);
            SetValue(property,target);
            if(Motion.Enabled && duration>0 && Math.Abs(current-target)>.001)
                BeginAnimation(property,new DoubleAnimation(current,target,TimeSpan.FromMilliseconds(duration)) {
                    EasingFunction=Ease,FillBehavior=FillBehavior.Stop});
        }
        void Announce(string text) {
            AutomationProperties.SetName(this,text); InvalidateVisual();
        }
        // A finished capsule shows its green tick for a moment, then folds away. A new transfer brings it back.
        const int Hold=1100, Fold=280;
        bool dismissed;
        System.Windows.Threading.DispatcherTimer linger;
        void Revive() {
            if(linger!=null) { linger.Stop(); linger=null; }
            if(!dismissed) return;
            dismissed=false;
            BeginAnimation(OpacityProperty,null); BeginAnimation(HeightProperty,null);
            Opacity=1; Height=82; Visibility=Visibility.Visible;
        }
        void Linger(int finishing) {
            if(dismissed || linger!=null) return;
            linger=new System.Windows.Threading.DispatcherTimer {Interval=TimeSpan.FromMilliseconds(finishing+Hold)};
            linger.Tick+=delegate { linger.Stop(); linger=null; if(stage==Stage.Done) Dismiss(); };
            linger.Start();
        }
        void Dismiss() {
            dismissed=true;
            if(!Motion.Enabled) { Visibility=Visibility.Collapsed; return; }
            var span=TimeSpan.FromMilliseconds(Fold);
            var shrink=new DoubleAnimation(ActualHeight>0 ? ActualHeight : 82,0,span) {EasingFunction=Ease};
            shrink.Completed+=delegate { if(dismissed) Visibility=Visibility.Collapsed; };
            BeginAnimation(OpacityProperty,new DoubleAnimation(0,span) {EasingFunction=Ease});
            BeginAnimation(HeightProperty,shrink);
        }

        public void Idle() {
            Revive();
            stage=Stage.Idle; name=""; known=false; outgoing=true;
            Move(Travel,0,0);Move(Lift,0,0);Move(Pocket,0,Motion.Quick);Move(Finish,0,0);
            Announce("Перетягніть файл");
        }
        public void Drag(string filename,double normalizedX) {
            Revive();
            stage=Stage.Drag; name=filename??""; known=false; outgoing=true;
            Move(Finish,0,0);Move(Pocket,1,Motion.Quick);Move(Lift,1,Motion.Quick);
            Move(Travel,Unit(normalizedX),0);
            Announce("Відпустіть файл · "+name);
        }
        public void Dock(string filename) {
            if(stage==Stage.Dock && name==filename) return;
            Revive();
            bool fromDrag=stage==Stage.Drag;
            stage=Stage.Dock; name=filename??""; known=false; outgoing=true;
            Move(Finish,0,0);Move(Pocket,1,Motion.Standard);Move(Travel,0,fromDrag?Motion.Standard:0);
            Move(Lift,0,Motion.Standard);
            Announce("Додано до чернетки · "+name);
        }
        public void Update(long completed,long total,bool confirmed,bool sending,string filename=null) {
            bool firstReceipt=confirmed && stage!=Stage.Transfer && stage!=Stage.Done;
            bool interpolate=stage==Stage.Transfer && known && outgoing==sending;
            outgoing=sending;name=String.IsNullOrWhiteSpace(filename)?"Вкладення":filename;
            known=total>0;double f=known?Unit(completed/(double)total):0;
            percentage=(int)Math.Floor(f*100+1e-9);
            stage=confirmed?Stage.Done:Stage.Transfer;
            if(!confirmed) Move(Travel,f,interpolate?Motion.Standard:0);Move(Lift,0,0);
            Move(Pocket,confirmed?0:1,Motion.Standard);Move(Finish,confirmed?1:0,firstReceipt?0:Motion.Standard);
            if(confirmed) Linger(firstReceipt || !Motion.Enabled ? 0 : Motion.Standard); else Revive();
            Announce(confirmed?(sending?"Доставлено · ":"Отримано · ")+name :
                "Передавання · "+name+" · "+(known?percentage.ToString(CultureInfo.InvariantCulture)+"%":"Розмір невідомий"));
        }
        // Offset the rounded outline along its surface normal. The same curve travels
        // around the end caps, so docking at either end never folds the path back on itself.
        static Geometry Shell(double w,double cy,double radius,double x,double swell,double lift) {
            var shape=new StreamGeometry();
            using(var c=shape.Open()) {
                double left=10+radius,right=w-10-radius;
                bool first=true;
                Action<double,double,double,double> point=delegate(double cx,double y,double nx,double ny) {
                    double dx=(cx-x)/22;
                    double delta=swell*Math.Exp(-dx*dx)*(ny<0?1+.65*lift:1);
                    var v=new Point(cx+nx*delta,y+ny*delta);
                    if(first){c.BeginFigure(v,true,true);first=false;} else c.LineTo(v,true,true);
                };
                for(int i=0;i<=58;i++) point(left+(right-left)*i/58,cy-radius,0,-1);
                for(int i=1;i<=24;i++) {
                    double a=-Math.PI/2+Math.PI*i/24,nx=Math.Cos(a),ny=Math.Sin(a);
                    point(right+radius*nx,cy+radius*ny,nx,ny);
                }
                for(int i=1;i<=58;i++) point(right-(right-left)*i/58,cy+radius,0,1);
                for(int i=1;i<=24;i++) {
                    double a=Math.PI/2+Math.PI*i/24,nx=Math.Cos(a),ny=Math.Sin(a);
                    point(left+radius*nx,cy+radius*ny,nx,ny);
                }
            }
            shape.Freeze();return shape;
        }
        void Label(DrawingContext d,string text,double size,Brush brush,double x,double y,double width) {
            if(width<6 || String.IsNullOrEmpty(text))return;
            var run=new FormattedText(text,CultureInfo.CurrentUICulture,FlowDirection.LeftToRight,Face,size,brush,VisualTreeHelper.GetDpi(this).PixelsPerDip) {
                MaxTextWidth=width,MaxLineCount=1,Trimming=TextTrimming.CharacterEllipsis,TextAlignment=TextAlignment.Center};
            d.DrawText(run,new Point(x-width/2,y-run.Height/2));
        }
        static void CloudGlyph(DrawingContext d,double x,double y,Brush color,bool up,bool done) {
            d.PushTransform(new TranslateTransform(x-10,y-8));
            d.PushTransform(new ScaleTransform(.8,.8));
            var pen=new Pen(color,1.9){StartLineCap=PenLineCap.Round,EndLineCap=PenLineCap.Round,LineJoin=PenLineJoin.Round};
            d.DrawGeometry(null,pen,Cloud);
            if(done){
                d.DrawLine(pen,new Point(8,10),new Point(11,13));d.DrawLine(pen,new Point(11,13),new Point(16,8));
            } else {
                double tip=up?8:15, tail=up?15:8,knee=up?11:12;
                d.DrawLine(pen,new Point(12,tail),new Point(12,tip));
                d.DrawLine(pen,new Point(9,knee),new Point(12,tip));d.DrawLine(pen,new Point(12,tip),new Point(15,knee));
            }
            d.Pop();d.Pop();
        }
        void Sheet(DrawingContext d,double x,double y,string filename,double opacity,double tilt,bool hc) {
            d.PushOpacity(opacity);d.PushTransform(new RotateTransform(tilt,x,y));
            d.PushTransform(new TranslateTransform(x-12,y-16));
            d.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(38,5,52,70)),null,new Rect(1,2,24,31),3,3);
            d.DrawGeometry(hc?SystemColors.WindowBrush:PaperFace,new Pen(hc?SystemColors.WindowTextBrush:Brushes.White,1),Page);
            var fine=new Pen(hc?SystemColors.WindowTextBrush:PaperInk,1);
            d.DrawLine(fine,new Point(18,0),new Point(18,6));d.DrawLine(fine,new Point(18,6),new Point(24,6));
            d.DrawLine(fine,new Point(4,9),new Point(16,9));d.DrawLine(fine,new Point(4,12),new Point(19,12));
            d.DrawLine(fine,new Point(4,15),new Point(13,15));
            var dot=filename.LastIndexOf('.');string ext=dot>0 && dot<filename.Length-1?filename.Substring(dot+1):"";
            if(ext.Length>0 && ext.Length<=6) {
                d.DrawRoundedRectangle(hc?SystemColors.HighlightBrush:Chip,null,new Rect(3,22,18,7),2,2);
                Label(d,ext.ToUpperInvariant(),5.7,hc?SystemColors.HighlightTextBrush:Brushes.White,12,25.2,17);
            }
            d.Pop();d.Pop();d.Pop();
        }
        protected override void OnRender(DrawingContext d) {
            base.OnRender(d);
            double w=ActualWidth;if(w<66)return;
            const double cy=53,r=17;
            double left=33,right=w-33,pos=(double)GetValue(Travel),x=left+(right-left)*pos;
            double lift=(double)GetValue(Lift),pocket=(double)GetValue(Pocket),finish=(double)GetValue(Finish);
            bool hc=SystemParameters.HighContrast,drag=stage==Stage.Drag,done=stage==Stage.Done;
            Brush ink=hc?SystemColors.WindowTextBrush:Ink;
            var contour=Shell(w,cy,r,x,7*pocket,lift);
            d.PushTransform(new TranslateTransform(0,3));
            d.DrawGeometry(new SolidColorBrush(Color.FromArgb(54,3,40,96)),null,contour);d.Pop();
            d.DrawGeometry(hc?SystemColors.WindowBrush:drag?Mint:Ice,new Pen(hc?ink:Rim,1.6),contour);
            if(!hc && stage==Stage.Transfer && known && pos>0) {
                // Bytes already sent fill the glass like a bright liquid up to the travelling sheet.
                d.PushClip(new RectangleGeometry(new Rect(0,0,Math.Max(0,x),RenderSize.Height)));
                d.DrawGeometry(Liquid,null,contour); d.Pop();
            }
            if(!hc) { d.PushClip(new RectangleGeometry(new Rect(0,cy-r-12,w,r+11))); d.PushOpacity(.85); d.DrawGeometry(Gloss,null,Shell(w,cy-4,r-5,x,4*pocket,lift)); d.Pop(); d.Pop(); }
            if(drag) d.DrawGeometry(null,new Pen(hc?ink:Brushes.White,1.3){DashStyle=new DashStyle(new double[]{3,2.5},0)},contour);
            if(finish>0) {
                d.PushOpacity(finish);
                d.DrawGeometry(hc?SystemColors.HighlightBrush:Green,new Pen(hc?ink:Rim,1.6),contour);
                if(!hc) { d.PushClip(new RectangleGeometry(new Rect(0,cy-r-12,w,r+11))); d.DrawGeometry(Gloss,null,Shell(w,cy-4,r-5,x,0,0)); d.Pop(); }
                CloudGlyph(d,w/2,cy,hc?SystemColors.HighlightTextBrush:Brushes.White,true,true);
                d.Pop();
            }
            if(done && finish>=.999)return;
            d.PushOpacity(1-finish);
            if(stage==Stage.Idle || drag) {
                d.DrawLine(new Pen(hc?ink:new SolidColorBrush(Color.FromArgb(140,255,255,255)),1.2),new Point(54,cy-r+5),new Point(54,cy+r-5));
            }
            if(stage!=Stage.Transfer || x-left>30) CloudGlyph(d,left,cy,ink,outgoing,false);
            if(stage!=Stage.Idle) {
                Sheet(d,x,cy-29*lift,name,1,-7*lift,hc);
            }
            string caption=stage==Stage.Idle?"Перетягніть файл":drag?"Відпустіть файл":name;
            // During transfers the attachment row owns the name. Keep the moving icon unobscured.
            if(stage!=Stage.Transfer && !done) Label(d,caption,13,ink,(w+47)/2,cy,Math.Max(1,w-87));
            if(stage==Stage.Transfer && known) {
                { var tag=new Rect(x-21,cy-r-24,42,17); if(!hc) d.DrawRoundedRectangle(Glass(Color.FromArgb(240,255,255,255),Color.FromArgb(230,220,242,255),Color.FromArgb(235,190,226,252)),new Pen(Rim,1),tag,8.5,8.5);
                Label(d,percentage.ToString(CultureInfo.InvariantCulture)+"%",11,hc?ink:ColorBrush(9,74,150),x,cy-r-15.5,40); }
            }
            d.Pop();
        }
    }
}
