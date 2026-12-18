using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;

namespace OfficeChat {
    partial class ChatApp {
        Action dismissUpload;

        // A non-measuring overlay in the text area. Never size the editor from
        // the previous draft, which can still contain a large attachment tray.
        void PlayUploadSent(string name) {
            if (dismissUpload!=null) dismissUpload();
            var slot=composerText==null ? null : composerText.Parent as Grid;
            if (slot==null || !Motion.Enabled) return;
            const double h=38;
            double w=Math.Max(156,Math.Min(252,slot.ActualWidth));
            var host=new System.Windows.Controls.Canvas {IsHitTestVisible=false,ClipToBounds=true};
            var clip=new RectangleGeometry(new Rect(0,0,w,h),h/2,h/2);
            var stage=new System.Windows.Controls.Canvas {Width=w,Height=h,Clip=clip};
            var view=new Viewbox {Child=stage,Stretch=Stretch.Uniform,StretchDirection=StretchDirection.DownOnly};
            host.Children.Add(view);
            host.SizeChanged+=delegate {
                view.Width=Math.Min(w,host.ActualWidth);
                view.Height=Math.Min(h,host.ActualHeight);
                System.Windows.Controls.Canvas.SetTop(view,(host.ActualHeight-view.Height)/2);
            };
            TextChangedEventHandler edited=null;
            Action dismiss=delegate {
                composerText.TextChanged-=edited;
                slot.Children.Remove(host);
                composerHint.Opacity=1;
                dismissUpload=null;
            };
            dismissUpload=dismiss;
            edited=delegate { if (composerText.Text.Length>0) dismiss(); };
            composerText.TextChanged+=edited;
            composerHint.Opacity=0;
            slot.Children.Add(host);
            stage.Children.Add(new Border {Width=w,Height=h,CornerRadius=new CornerRadius(h/2),Background=new LinearGradientBrush(Color.FromRgb(246,251,253),Color.FromRgb(226,240,246),90)});
            var fill=new Border {Width=0,Height=h,CornerRadius=new CornerRadius(h/2),
                Background=new LinearGradientBrush(new GradientStopCollection {new GradientStop(Color.FromArgb(255,140,214,255),0),new GradientStop(Color.FromArgb(255,40,140,225),1)},0)};
            stage.Children.Add(fill);
            var gloss=new Border {Width=w,Height=h*0.45,CornerRadius=new CornerRadius(h/2,h/2,h/5,h/5),Opacity=0,
                Background=new LinearGradientBrush(Color.FromArgb(150,255,255,255),Color.FromArgb(0,255,255,255),90)};
            stage.Children.Add(gloss);
            double bead=h-10;
            var ball=new Grid {Width=bead,Height=bead};
            ball.Children.Add(new Border {CornerRadius=new CornerRadius(bead/2),BorderThickness=new Thickness(1.2),BorderBrush=new SolidColorBrush(Color.FromArgb(240,255,255,255)),
                Background=new RadialGradientBrush(Color.FromArgb(255,255,255,255),Color.FromArgb(255,170,220,250)) {GradientOrigin=new Point(0.35,0.25)},
                Effect=new DropShadowEffect {Color=Color.FromRgb(20,80,150),BlurRadius=12,ShadowDepth=2,Opacity=0.35,Direction=270}});
            ball.Children.Add(new System.Windows.Shapes.Path {Data=Geometry.Parse("M3,0 L11,0 L16,5 L16,20 L3,20 Z M11,0 L11,5 L16,5"),Stretch=Stretch.Uniform,Width=bead*0.42,Height=bead*0.5,
                Fill=new SolidColorBrush(Color.FromRgb(46,110,190)),Stroke=Brushes.White,StrokeThickness=1});
            var spin=new RotateTransform(0,bead/2,bead/2); ball.RenderTransform=spin;
            System.Windows.Controls.Canvas.SetTop(ball,5);
            stage.Children.Add(ball);
            var label=new TextBlock {Text=w<210 ? name : "Надсилаємо "+name,FontSize=14,FontWeight=FontWeights.SemiBold,Foreground=new SolidColorBrush(Color.FromRgb(8,51,86)),Opacity=0,
                TextTrimming=TextTrimming.CharacterEllipsis,MaxWidth=w-bead-36};
            System.Windows.Controls.Canvas.SetLeft(label,14); System.Windows.Controls.Canvas.SetTop(label,(h-19)/2);
            stage.Children.Add(label);
            var roll=TimeSpan.FromMilliseconds(900);
            var ease=new CubicEase {EasingMode=EasingMode.EaseInOut};
            var x=new DoubleAnimation(5,w-bead-5,roll) {EasingFunction=ease};
            x.CurrentTimeInvalidated+=delegate { fill.Width=Math.Max(0,System.Windows.Controls.Canvas.GetLeft(ball)+bead+5); };
            ball.BeginAnimation(System.Windows.Controls.Canvas.LeftProperty,x);
            spin.BeginAnimation(RotateTransform.AngleProperty,new DoubleAnimation(0,(w-bead)/(Math.PI*bead)*360,roll) {EasingFunction=ease});
            label.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,TimeSpan.FromMilliseconds(250)) {BeginTime=TimeSpan.FromMilliseconds(600)});
            gloss.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,TimeSpan.FromMilliseconds(400)));
            var done=new DispatcherTimerOnce(roll.Add(TimeSpan.FromMilliseconds(40)),delegate {
                if (dismissUpload!=dismiss) return;
                fill.Width=w;
                fill.Background=new LinearGradientBrush(new GradientStopCollection {new GradientStop(Color.FromArgb(255,150,236,170),0),new GradientStop(Color.FromArgb(255,40,170,90),1)},90);
                ball.Children.Clear();
                ball.Children.Add(new Border {CornerRadius=new CornerRadius(bead/2),Background=Brushes.White,Opacity=0.95});
                ball.Children.Add(new System.Windows.Shapes.Path {Data=Geometry.Parse("M0,5 L4,9 L12,0"),Stretch=Stretch.Uniform,Width=bead*0.45,Height=bead*0.35,
                    Stroke=new SolidColorBrush(Color.FromRgb(40,160,80)),StrokeThickness=3,StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,StrokeLineJoin=PenLineJoin.Round});
                var pop=new ScaleTransform(0.6,0.6,bead/2,bead/2); ball.RenderTransform=pop;
                var grow=new DoubleAnimation(1,TimeSpan.FromMilliseconds(360)) {EasingFunction=new BackEase {Amplitude=0.6,EasingMode=EasingMode.EaseOut}};
                pop.BeginAnimation(ScaleTransform.ScaleXProperty,grow); pop.BeginAnimation(ScaleTransform.ScaleYProperty,grow);
                label.Text="Надіслано";
                var fade=new DoubleAnimation(0,TimeSpan.FromMilliseconds(420)) {BeginTime=TimeSpan.FromMilliseconds(480)};
                fade.Completed+=delegate { if (dismissUpload==dismiss) dismiss(); };
                host.BeginAnimation(UIElement.OpacityProperty,fade);
            });
        }

        sealed class DispatcherTimerOnce {
            public DispatcherTimerOnce(TimeSpan after,Action run) {
                var t=new System.Windows.Threading.DispatcherTimer {Interval=after};
                t.Tick+=delegate { t.Stop(); run(); };
                t.Start();
            }
        }
    }
}
