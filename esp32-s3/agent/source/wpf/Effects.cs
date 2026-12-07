using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace OfficeChat {
    partial class ChatApp {
        // iMessage-style screen effects, chosen by words in the message itself — no extra action from the sender.
        static readonly string[][] EffectWords = {
            new[] {"balloons","з днем народження","з днюхою","з др ","happy birthday","с днем рождения"},
            new[] {"fireworks","з новим роком","новим роком","happy new year","с новым годом"},
            new[] {"confetti","вітаю","поздоровляю","congratulations","congrats","ура!","поздравляю"},
            new[] {"sparkles","дякую","дякуємо","спасибі","thank you","thanks","дяки"},
            new[] {"hearts","кохаю","люблю тебе","love you","❤️❤️"},
        };

        static string EffectFor(string text) {
            string t=" "+(text ?? "").ToLowerInvariant()+" ";
            foreach (var row in EffectWords)
                for (int i=1;i<row.Length;i++) if (t.Contains(row[i])) return row[0];
            return null;
        }

        sealed class Particle { public FrameworkElement View; public TranslateTransform Move; public RotateTransform Turn; public ScaleTransform Size; public double X,Y,VX,VY,Spin,Life,Age,Gravity,Drag,Wobble,Phase; public bool Twinkle; }

        void PlayTextEffect(Grid host,string text) {
            string kind=EffectFor(text);
            if (kind==null || host==null || !Motion.Enabled || host.ActualWidth<50) return;
            var layer=new System.Windows.Controls.Canvas {IsHitTestVisible=false,ClipToBounds=true};
            host.Children.Add(layer);
            double w=host.ActualWidth, h=host.ActualHeight;
            var rnd=new Random();
            var parts=new List<Particle>();
            Color[] palette={Color.FromRgb(255,82,82),Color.FromRgb(255,196,0),Color.FromRgb(64,196,255),Color.FromRgb(105,240,174),Color.FromRgb(224,64,251),Color.FromRgb(255,145,0)};
            Func<FrameworkElement,double,double,Particle> add=delegate(FrameworkElement v,double x,double y) {
                var p=new Particle {View=v,Move=new TranslateTransform(x,y),Turn=new RotateTransform(),Size=new ScaleTransform(),X=x,Y=y,Drag=1};
                var g=new TransformGroup(); g.Children.Add(p.Size); g.Children.Add(p.Turn); g.Children.Add(p.Move); v.RenderTransform=g; v.RenderTransformOrigin=new Point(0.5,0.5);
                layer.Children.Add(v); parts.Add(p); return p;
            };
            if (kind=="confetti") {
                for (int i=0;i<140;i++) {
                    var c=palette[rnd.Next(palette.Length)];
                    var v=new System.Windows.Shapes.Rectangle {Width=6+rnd.NextDouble()*6,Height=10+rnd.NextDouble()*8,Fill=new SolidColorBrush(c),RadiusX=1.5,RadiusY=1.5};
                    var p=add(v,rnd.NextDouble()*w,-20-rnd.NextDouble()*h*0.6);
                    p.VX=(rnd.NextDouble()-0.5)*60; p.VY=120+rnd.NextDouble()*120; p.Spin=(rnd.NextDouble()-0.5)*720; p.Life=3.6; p.Wobble=30; p.Phase=rnd.NextDouble()*6;
                }
            } else if (kind=="balloons") {
                for (int i=0;i<16;i++) {
                    var c=palette[rnd.Next(palette.Length)];
                    var g=new Grid {Width=46,Height=90};
                    var fill=new RadialGradientBrush(Color.FromArgb(255,(byte)Math.Min(255,c.R+90),(byte)Math.Min(255,c.G+90),(byte)Math.Min(255,c.B+90)),c) {GradientOrigin=new Point(0.35,0.3)};
                    g.Children.Add(new System.Windows.Shapes.Ellipse {Width=46,Height=56,Fill=fill,VerticalAlignment=VerticalAlignment.Top});
                    g.Children.Add(new System.Windows.Shapes.Path {Data=Geometry.Parse("M23,56 C18,66 28,74 22,90"),Stroke=new SolidColorBrush(Color.FromArgb(160,90,90,90)),StrokeThickness=1});
                    var p=add(g,rnd.NextDouble()*(w-46),h+20+rnd.NextDouble()*h*0.8);
                    p.VY=-(110+rnd.NextDouble()*70); p.Life=5; p.Wobble=18; p.Phase=rnd.NextDouble()*6; p.Spin=0;
                }
            } else if (kind=="hearts") {
                var art=CachedEmojiArt("❤️");
                for (int i=0;i<34;i++) {
                    FrameworkElement v=art!=null ? (FrameworkElement)new Image {Source=art,Width=28+rnd.Next(26),Height=28+rnd.Next(26)} : new TextBlock {Text="❤",FontSize=30,Foreground=Brushes.Red};
                    var p=add(v,rnd.NextDouble()*w,h+10+rnd.NextDouble()*h*0.7);
                    p.VY=-(90+rnd.NextDouble()*90); p.Life=4.2; p.Wobble=22; p.Phase=rnd.NextDouble()*6; p.Spin=(rnd.NextDouble()-0.5)*40;
                }
            } else if (kind=="sparkles") {
                var art=CachedEmojiArt("✨");
                for (int i=0;i<44;i++) {
                    double s=18+rnd.Next(26);
                    FrameworkElement v=art!=null ? (FrameworkElement)new Image {Source=art,Width=s,Height=s} :
                        new System.Windows.Shapes.Path {Data=Geometry.Parse("M10,0 L12.5,7.5 L20,10 L12.5,12.5 L10,20 L7.5,12.5 L0,10 L7.5,7.5 Z"),Fill=Brushes.Gold,Width=s,Height=s,Stretch=Stretch.Fill};
                    v.Effect=new System.Windows.Media.Effects.DropShadowEffect {Color=Color.FromRgb(255,220,120),BlurRadius=12,ShadowDepth=0,Opacity=0.9};
                    var p=add(v,rnd.NextDouble()*(w-s),rnd.NextDouble()*(h-s));
                    p.VY=-(8+rnd.NextDouble()*18); p.Life=1.1+rnd.NextDouble()*0.9; p.Age=-rnd.NextDouble()*1.6; p.Spin=(rnd.NextDouble()-0.5)*90; p.Twinkle=true; v.Opacity=0;
                }
            } else if (kind=="fireworks") {
                for (int b=0;b<6;b++) {
                    double cx=w*(0.15+rnd.NextDouble()*0.7), cy=h*(0.15+rnd.NextDouble()*0.45), delay=b*0.45;
                    var c=palette[rnd.Next(palette.Length)];
                    for (int i=0;i<46;i++) {
                        double a=i*Math.PI*2/46, speed=150+rnd.NextDouble()*90;
                        var v=new System.Windows.Shapes.Ellipse {Width=5,Height=5,Fill=new SolidColorBrush(c),
                            Effect=new System.Windows.Media.Effects.DropShadowEffect {Color=c,BlurRadius=8,ShadowDepth=0,Opacity=0.9}};
                        var p=add(v,cx,cy); p.VX=Math.Cos(a)*speed; p.VY=Math.Sin(a)*speed; p.Gravity=90; p.Drag=0.985; p.Life=1.7+delay; p.Age=-delay; v.Opacity=0;
                    }
                }
            }
            var clock=System.Diagnostics.Stopwatch.StartNew(); double last=0;
            EventHandler tick=null;
            tick=delegate {
                double now=clock.Elapsed.TotalSeconds, dt=Math.Min(0.05,now-last); last=now;
                bool alive=false;
                foreach (var p in parts) {
                    p.Age+=dt;
                    if (p.Age<0) continue;
                    double left=p.Life-Math.Max(0,p.Age);
                    if (left<=0) { p.View.Opacity=0; continue; }
                    alive=true;
                    p.VY+=p.Gravity*dt; p.VX*=p.Drag; p.VY*=p.Drag;
                    p.X+=p.VX*dt; p.Y+=p.VY*dt;
                    double sway=p.Wobble*Math.Sin(p.Age*2.4+p.Phase);
                    p.Move.X=p.X+sway; p.Move.Y=p.Y; p.Turn.Angle+=p.Spin*dt;
                    p.View.Opacity=Math.Min(1,Math.Min(p.Age*6,left/0.6));
                    if (p.Twinkle) { double k=Math.Sin(Math.PI*Math.Min(1,p.Age/p.Life)); p.View.Opacity=k; p.Size.ScaleX=p.Size.ScaleY=0.4+0.8*k; }
                }
                if (!alive || now>7) { CompositionTarget.Rendering-=tick; host.Children.Remove(layer); }
            };
            CompositionTarget.Rendering+=tick;
        }
    }
}
