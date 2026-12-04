using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace OfficeChat {
    // One place for durations and easing. Code-driven clocks stop at the element's own values,
    // so layout, hit testing and automation always see the final state.
    static class Motion {
        public const int Quick=110, Standard=180, Emphasis=220;
        static readonly IEasingFunction glide=Frozen(new CubicEase {EasingMode=EasingMode.EaseOut});
        static readonly IEasingFunction spring=Frozen(new BackEase {EasingMode=EasingMode.EaseOut,Amplitude=0.4});
        // Frutiger Aero bubble: a soft single wobble, like a soap bubble settling on air.
        static readonly IEasingFunction bubble=Frozen(new ElasticEase {EasingMode=EasingMode.EaseOut,Oscillations=1,Springiness=6});
        public const int Bubble=420;

        static T Frozen<T>(T value) where T : Freezable { value.Freeze(); return value; }

        // Windows "Show animations" off, high contrast and remote desktop all get the still interface.
        public static bool Enabled {
            get {
                return SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast &&
                    !SystemParameters.IsRemoteSession;
            }
        }

        static DoubleAnimation Tween(double from,double to,int ms,IEasingFunction ease) {
            return new DoubleAnimation(from,to,TimeSpan.FromMilliseconds(ms)) {EasingFunction=ease,FillBehavior=FillBehavior.Stop};
        }

        // Scale stays at or below 1 apart from the spring's small overshoot, so the element never leaves its slot for long.
        public static void Appear(FrameworkElement element,double scale,double dx,double dy,Point origin,int ms,bool bounce,bool fade) {
            if (element==null || !Enabled) return;
            var size=new ScaleTransform(1,1);
            var move=new TranslateTransform();
            var group=new TransformGroup();
            group.Children.Add(size);
            group.Children.Add(move);
            element.RenderTransformOrigin=origin;
            element.RenderTransform=group;
            // Anything that grows into place does so as an airy bubble: longer, with a soft wobble.
            bool airy=scale<1;
            if (airy) ms=Math.Max(ms,bounce ? Bubble : 320);
            var settle=airy ? bubble : bounce ? spring : glide;
            if (fade) element.BeginAnimation(UIElement.OpacityProperty,Tween(0,1,Math.Min(ms,airy ? 240 : 180),glide));
            if (scale!=1) {
                size.BeginAnimation(ScaleTransform.ScaleXProperty,Tween(scale,1,ms,settle));
                size.BeginAnimation(ScaleTransform.ScaleYProperty,Tween(airy ? scale-(1-scale)*0.35 : scale,1,ms,settle));
            }
            if (dx!=0) move.BeginAnimation(TranslateTransform.XProperty,Tween(dx,0,ms,glide));
            if (dy!=0) move.BeginAnimation(TranslateTransform.YProperty,Tween(dy,0,ms,airy ? spring : glide));
        }

        // A view or panel coming forward: fade and settle from just below its resting position.
        public static void Reveal(FrameworkElement element) {
            Appear(element,0.965,0,10,new Point(0.5,0.6),Standard,false,true);
        }

        // A message bubble floats up from its own corner and wobbles softly into place.
        public static void Pop(FrameworkElement element,bool right) {
            Appear(element,0.84,right ? 10 : -10,16,new Point(right ? 1 : 0,1),Bubble,true,true);
        }

        // A bubble leaving: it lifts, swells a little and dissolves into the air, then runs done.
        public static void Float(FrameworkElement element,Action done) {
            if (element==null) { if (done!=null) done(); return; }
            if (!Enabled) { if (done!=null) done(); return; }
            var size=new ScaleTransform(1,1);
            var move=new TranslateTransform();
            var group=new TransformGroup();
            group.Children.Add(size);
            group.Children.Add(move);
            element.RenderTransformOrigin=new Point(0.5,0.5);
            element.RenderTransform=group;
            element.IsHitTestVisible=false;
            var ease=Frozen(new SineEase {EasingMode=EasingMode.EaseIn});
            var fade=new DoubleAnimation(element.Opacity,0,TimeSpan.FromMilliseconds(260)) {EasingFunction=ease,FillBehavior=FillBehavior.HoldEnd};
            if (done!=null) fade.Completed+=delegate { done(); };
            size.BeginAnimation(ScaleTransform.ScaleXProperty,new DoubleAnimation(1,1.07,TimeSpan.FromMilliseconds(260)) {EasingFunction=glide});
            size.BeginAnimation(ScaleTransform.ScaleYProperty,new DoubleAnimation(1,1.09,TimeSpan.FromMilliseconds(260)) {EasingFunction=glide});
            move.BeginAnimation(TranslateTransform.YProperty,new DoubleAnimation(0,-18,TimeSpan.FromMilliseconds(260)) {EasingFunction=ease});
            element.BeginAnimation(UIElement.OpacityProperty,fade);
        }

        // Existing content making room: starts displaced and settles into its laid-out position.
        public static void Settle(FrameworkElement element,double dy) {
            Appear(element,1,0,Math.Min(8,dy),new Point(0.5,0.5),Standard,false,false);
        }

        static TimeSpan Span(int ms) { return TimeSpan.FromMilliseconds(Enabled ? ms : 0); }

        static BeginStoryboard Board(string target,PropertyPath path,double to,int ms,bool bounce) {
            var animation=new DoubleAnimation {To=to,Duration=Span(ms),EasingFunction=bounce ? spring : glide};
            Storyboard.SetTargetName(animation,target);
            Storyboard.SetTargetProperty(animation,path);
            var board=new Storyboard();
            board.Children.Add(animation);
            return new BeginStoryboard {Storyboard=board};
        }

        // Template state layers cross-fade instead of switching.
        public static void Fade(TriggerBase trigger,string target,double on,int msIn,int msOut) {
            var path=new PropertyPath(UIElement.OpacityProperty);
            trigger.EnterActions.Add(Board(target,path,on,msIn,false));
            trigger.ExitActions.Add(Board(target,path,0,msOut,false));
        }

        // Selection bubble: a toggled control swells (or shrinks when released) and springs back elastically.
        public static void BubbleToggle(System.Windows.Controls.Primitives.ToggleButton button) {
            RoutedEventHandler pop=delegate {
                if (!Enabled || !button.IsLoaded) return;
                var scale=button.RenderTransform as ScaleTransform;
                if (scale==null || scale.IsFrozen) { scale=new ScaleTransform(1,1); button.RenderTransform=scale; button.RenderTransformOrigin=new Point(0.5,0.5); }
                bool on=button.IsChecked==true;
                var ease=new ElasticEase {Oscillations=1,Springiness=5,EasingMode=EasingMode.EaseOut};
                foreach (var axis in new[] {ScaleTransform.ScaleXProperty,ScaleTransform.ScaleYProperty}) {
                    var a=new DoubleAnimation(on ? 1.07 : 0.93,1,TimeSpan.FromMilliseconds(on ? 520 : 420)) {EasingFunction=ease};
                    scale.BeginAnimation(axis,a);
                }
            };
            button.Checked+=pop;
            button.Unchecked+=pop;
        }

        // The pressed control dips and springs back. The target needs a ScaleTransform as its RenderTransform.
        public static void Dip(TriggerBase trigger,string target,double pressed) {
            foreach (var axis in new[] {ScaleTransform.ScaleXProperty,ScaleTransform.ScaleYProperty}) {
                var path=new PropertyPath("(0).(1)",UIElement.RenderTransformProperty,axis);
                trigger.EnterActions.Add(Board(target,path,pressed,70,false));
                trigger.ExitActions.Add(Board(target,path,1,140,false));
            }
        }
    }

    // Wheel scrolling that eases toward its target. Any other change of the offset ends the glide at once,
    // so stick-to-bottom and anchor restoration keep exact offsets.
    sealed class SmoothScroller {
        readonly ScrollViewer view;
        double target, last;
        TimeSpan stamp;
        bool active;

        public SmoothScroller(ScrollViewer view) { this.view=view; }

        public void By(double delta) {
            if (!Motion.Enabled) { view.ScrollToVerticalOffset(view.VerticalOffset+delta); return; }
            if (!active || Math.Abs(view.VerticalOffset-last)>1) target=view.VerticalOffset;
            target=Math.Max(0,Math.Min(view.ScrollableHeight,target+delta));
            if (active) return;
            active=true;
            last=view.VerticalOffset;
            stamp=TimeSpan.Zero;
            CompositionTarget.Rendering+=Step;
        }

        void Stop() {
            if (!active) return;
            active=false;
            CompositionTarget.Rendering-=Step;
        }

        void Step(object sender,EventArgs e) {
            double now=view.VerticalOffset;
            if (!view.IsVisible || Math.Abs(now-last)>1) { Stop(); return; }
            var time=((RenderingEventArgs)e).RenderingTime;
            double elapsed=stamp==TimeSpan.Zero ? 16 : Math.Max(1,Math.Min(64,(time-stamp).TotalMilliseconds));
            stamp=time;
            double next=now+(target-now)*(1-Math.Exp(-elapsed/75));
            if (Math.Abs(target-next)<0.6) next=target;
            view.ScrollToVerticalOffset(next);
            view.UpdateLayout();
            last=view.VerticalOffset;
            if (next==target || Math.Abs(last-next)>1) Stop();
        }
    }
}
