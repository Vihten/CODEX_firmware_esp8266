using System.Collections.Generic;
using System.Windows.Threading;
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
        // Wheel scrolling glides to its target instead of jumping a fixed step.
        public static void SmoothScroll(System.Windows.Controls.ScrollViewer scroller) {
            double target=-1;
            EventHandler glide=null;
            glide=delegate {
                double now=scroller.VerticalOffset, next=now+(target-now)*0.2;
                if (Math.Abs(target-next)<0.5) { next=target; System.Windows.Media.CompositionTarget.Rendering-=glide; target=-1; }
                scroller.ScrollToVerticalOffset(next);
            };
            scroller.PreviewMouseWheel+=delegate(object sender,System.Windows.Input.MouseWheelEventArgs e) {
                if (!Enabled) return;
                bool idle=target<0;
                double from=idle ? scroller.VerticalOffset : target;
                target=Math.Max(0,Math.Min(scroller.ScrollableHeight,from-e.Delta*0.55));
                if (idle) System.Windows.Media.CompositionTarget.Rendering+=glide;
                e.Handled=true;
            };
        }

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

        // A conversation loading in: its bubbles rise one after another from the bottom, newest first, each from its own side.
        public static void Cascade(IList<FrameworkElement> items,Func<FrameworkElement,bool> right) {
            int n=Math.Min(items.Count,8);
            for (int i=0;i<items.Count;i++) {
                var element=items[items.Count-1-i];
                // Resting values stay the final ones, so nothing can be left displaced when an animation ends or is replaced.
                element.BeginAnimation(UIElement.OpacityProperty,null); element.Opacity=1;
                if (!Enabled || i>=n) { element.RenderTransform=Transform.Identity; continue; }
                bool side=right(element);
                var size=new ScaleTransform(1,1); var move=new TranslateTransform(0,0);
                var group=new TransformGroup(); group.Children.Add(size); group.Children.Add(move);
                element.RenderTransformOrigin=new Point(side ? 1 : 0,1); element.RenderTransform=group;
                var start=TimeSpan.FromMilliseconds(i*24);
                Func<double,double,int,IEasingFunction,DoubleAnimation> tw=delegate(double from,double to,int ms,IEasingFunction e) {
                    return new DoubleAnimation(from,to,TimeSpan.FromMilliseconds(ms)) {BeginTime=start,EasingFunction=e,FillBehavior=FillBehavior.Stop};
                };
                var fade=tw(0,1,200,glide);
                element.Opacity=0; fade.Completed+=delegate { element.Opacity=1; };
                element.BeginAnimation(UIElement.OpacityProperty,fade);
                size.BeginAnimation(ScaleTransform.ScaleXProperty,tw(0.92,1,320,spring));
                size.BeginAnimation(ScaleTransform.ScaleYProperty,tw(0.9,1,320,spring));
                move.BeginAnimation(TranslateTransform.XProperty,tw(side ? 12 : -12,0,300,glide));
                move.BeginAnimation(TranslateTransform.YProperty,tw(18,0,320,spring));
            }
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

namespace OfficeChat {
    // Close/open animation of the main window. A WPF window drawn by DirectX ignores layered alpha, so the motion is
    // played by a stand-in: a transparent topmost window showing a snapshot of the chat. On close it shrinks, drops a
    // little and fades out; on open it rises and grows into place. The real window is swapped in/out only while the
    // stand-in covers it, and DWM's own transition is switched off around that, so nothing flashes. Works for normal
    // and maximized windows and for the very first open (snapshot rendered off-screen).
    static class WindowFade {
        [System.Runtime.InteropServices.DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h,int attr,ref int value,int size);
        const int Duration=340;
        static System.Windows.Media.Imaging.BitmapSource last; static Rect lastBounds;

        static void Transitions(System.Windows.Window w,bool on) {
            IntPtr h=new System.Windows.Interop.WindowInteropHelper(w).EnsureHandle();
            int off=on ? 0 : 1; DwmSetWindowAttribute(h,3,ref off,4);
        }

        // Where the window really is on screen, in device-independent units (maximized windows included).
        static Rect Bounds(System.Windows.Window w) {
            var source=PresentationSource.FromVisual(w);
            if (source==null) return new Rect(w.Left,w.Top,w.ActualWidth,w.ActualHeight);
            var origin=source.CompositionTarget.TransformFromDevice.Transform(w.PointToScreen(new Point(0,0)));
            return new Rect(origin.X,origin.Y,w.ActualWidth,w.ActualHeight);
        }

        static System.Windows.Media.Imaging.BitmapSource Render(Visual visual,double width,double height,double dpiX,double dpiY) {
            var bitmap=new System.Windows.Media.Imaging.RenderTargetBitmap((int)Math.Ceiling(width*dpiX/96),(int)Math.Ceiling(height*dpiY/96),dpiX,dpiY,PixelFormats.Pbgra32);
            bitmap.Render(visual); bitmap.Freeze(); return bitmap;
        }

        static System.Windows.Media.Imaging.BitmapSource Snapshot(System.Windows.Window w) {
            var source=PresentationSource.FromVisual(w);
            if (source==null || w.ActualWidth<10 || w.ActualHeight<10) return null;
            var m=source.CompositionTarget.TransformToDevice;
            return Render(w,w.ActualWidth,w.ActualHeight,96*m.M11,96*m.M22);
        }

        // First open: lay the content out at the window's size and draw it without showing the window.
        static System.Windows.Media.Imaging.BitmapSource OffscreenSnapshot(System.Windows.Window w,out Rect bounds) {
            bounds=Rect.Empty;
            var content=w.Content as FrameworkElement;
            if (content==null || Double.IsNaN(w.Width) || Double.IsNaN(w.Height)) return null;
            double width=w.Width, height=w.Height;
            content.Measure(new Size(width,height)); content.Arrange(new Rect(0,0,width,height)); content.UpdateLayout();
            double dpi=96*System.Windows.Forms.Screen.PrimaryScreen.Bounds.Width/SystemParameters.PrimaryScreenWidth;
            var host=new System.Windows.Controls.Border {Width=width,Height=height,Background=w.Background,
                Child=new System.Windows.Shapes.Rectangle {Fill=new VisualBrush(content) {Stretch=Stretch.None,AlignmentX=AlignmentX.Left,AlignmentY=AlignmentY.Top}}};
            host.Measure(new Size(width,height)); host.Arrange(new Rect(0,0,width,height)); host.UpdateLayout();
            bounds=new Rect(Double.IsNaN(w.Left) ? (SystemParameters.WorkArea.Width-width)/2 : w.Left,Double.IsNaN(w.Top) ? (SystemParameters.WorkArea.Height-height)/2 : w.Top,width,height);
            return Render(host,width,height,dpi,dpi);
        }

        static void Play(Rect bounds,System.Windows.Media.Imaging.BitmapSource shot,bool closing,Action ready,Action done) {
            var scale=new ScaleTransform(closing ? 1 : 0.82,closing ? 1 : 0.82);
            var lift=new TranslateTransform(0,closing ? 0 : 40);
            var moves=new TransformGroup(); moves.Children.Add(scale); moves.Children.Add(lift);
            var image=new System.Windows.Controls.Image {Clip=new RectangleGeometry(new Rect(0,0,bounds.Width,bounds.Height),14,14),Source=shot,Stretch=Stretch.Fill,RenderTransformOrigin=new Point(0.5,0.6),RenderTransform=moves,Opacity=closing ? 1 : 0};
            var ghost=new System.Windows.Window {WindowStyle=WindowStyle.None,AllowsTransparency=true,Background=Brushes.Transparent,ShowInTaskbar=false,
                ShowActivated=false,ResizeMode=ResizeMode.NoResize,Content=image,Left=bounds.X,Top=bounds.Y,Width=bounds.Width,Height=bounds.Height,Topmost=true};
            bool started=false;
            ghost.ContentRendered+=delegate {
                if (started) return; started=true;
                if (ready!=null) ready();
                var time=TimeSpan.FromMilliseconds(Duration);
                IEasingFunction ease=closing ? (IEasingFunction)new QuadraticEase {EasingMode=EasingMode.EaseOut} : new BackEase {Amplitude=0.25,EasingMode=EasingMode.EaseOut};
                var fade=new DoubleAnimation(closing ? 0 : 1,TimeSpan.FromMilliseconds(closing ? Duration : Duration*0.6)) {EasingFunction=new QuadraticEase {EasingMode=closing ? EasingMode.EaseIn : EasingMode.EaseOut}};
                var size=new DoubleAnimation(closing ? 0.82 : 1,time) {EasingFunction=ease};
                var drop=new DoubleAnimation(closing ? 40 : 0,time) {EasingFunction=ease};
                int frames=0; var clock=System.Diagnostics.Stopwatch.StartNew();
                EventHandler tick=delegate { frames++; };
                CompositionTarget.Rendering+=tick;
                bool finished=false;
                size.Completed+=delegate { if (finished) return; finished=true; CompositionTarget.Rendering-=tick; if (done!=null) done(); ghost.Close(); };
                image.BeginAnimation(UIElement.OpacityProperty,fade);
                scale.BeginAnimation(ScaleTransform.ScaleXProperty,size);
                scale.BeginAnimation(ScaleTransform.ScaleYProperty,size);
                lift.BeginAnimation(TranslateTransform.YProperty,drop);
            };
            ghost.Show();
        }



        public static void Hide(System.Windows.Window w,Action hide) {
            System.Windows.Media.Imaging.BitmapSource shot=null;
            if (Motion.Enabled && w.IsVisible && w.WindowState!=WindowState.Minimized) shot=Snapshot(w);
            if (shot==null) { hide(); return; }
            last=shot; lastBounds=Bounds(w);
            Play(lastBounds,shot,true,delegate { Transitions(w,false); hide(); Transitions(w,true); },null);
        }

        public static void Show(System.Windows.Window w,Action show) {
            if (!Motion.Enabled || w.IsVisible) { show(); return; }
            var shot=last; var bounds=lastBounds; last=null;
            if (shot==null) { FirstOpen(w,show); return; }
            Play(bounds,shot,false,null,delegate { Transitions(w,false); show(); Transitions(w,true); });
        }

        // First open: the window has never been drawn, so draw it once far off-screen, take the picture, put it back.
        static void FirstOpen(System.Windows.Window w,Action show) {
            double left=w.Left, top=w.Top;
            if (w.WindowStartupLocation==WindowStartupLocation.CenterScreen || Double.IsNaN(left) || Double.IsNaN(top)) {
                var work=SystemParameters.WorkArea;
                left=work.Left+(work.Width-w.Width)/2; top=work.Top+(work.Height-w.Height)/2;
                w.WindowStartupLocation=WindowStartupLocation.Manual;
            }
            Transitions(w,false); w.Left=-32000; w.Top=-32000; w.Show();
            w.Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle,new Action(delegate {
                System.Windows.Media.Imaging.BitmapSource shot=null;
                try { shot=Snapshot(w); } catch (Exception) { }
                w.Hide(); w.Left=left; w.Top=top;
                if (shot==null) { show(); Transitions(w,true); return; }
                var area=SystemParameters.WorkArea;
                double x=Double.IsNaN(left) ? area.Left+(area.Width-w.ActualWidth)/2 : left;
                double y=Double.IsNaN(top) ? area.Top+(area.Height-w.ActualHeight)/2 : top;
                var bounds=new Rect(x,y,w.ActualWidth,w.ActualHeight);
                Play(bounds,shot,false,null,delegate { show(); Transitions(w,true); });
            }));
        }

        public static void Minimize(System.Windows.Window w) { SystemCommands.MinimizeWindow(w); }
        public static void Restore(System.Windows.Window w) { }
    }
}
