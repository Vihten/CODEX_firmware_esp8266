using System;
using System.Collections.Generic;
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Shell;
using System.Windows.Interop;
using System.Runtime.InteropServices;

namespace OfficeChat {
    sealed class AeroCaption : Grid {
        readonly Window owner;
        readonly Brush ink;
        readonly List<FrameworkElement> bubbles=new List<FrameworkElement>();
        readonly Dictionary<FrameworkElement,int> bubbleTurns=new Dictionary<FrameworkElement,int>();
        readonly Dictionary<Button,System.Windows.Shapes.Path> glyphs=new Dictionary<Button,System.Windows.Shapes.Path>();

        static Brush BrushOf(string value,Brush contrast) {
            if(SystemParameters.HighContrast) return contrast;
            var brush=(SolidColorBrush)new BrushConverter().ConvertFromString(value);
            brush.Freeze();
            return brush;
        }
        static Geometry Geo(string value) { return Geometry.Parse(value); }

        public static Brush LoadWallpaper() {
            if(SystemParameters.HighContrast) return AeroTheme.Horizon;
            try {
                var image=new BitmapImage();
                using(var stream=typeof(AeroCaption).Assembly.GetManifestResourceStream("OfficeChat.NeoAero")) {
                    if(stream==null) return AeroTheme.Horizon;
                    image.BeginInit(); image.CacheOption=BitmapCacheOption.OnLoad;
                    image.DecodePixelWidth=1920;
                    image.StreamSource=stream; image.EndInit();
                }
                image.Freeze();
                var brush=new ImageBrush(image) {Stretch=Stretch.UniformToFill,AlignmentX=AlignmentX.Right,AlignmentY=AlignmentY.Center};
                brush.Freeze(); return brush;
            } catch(IOException) { return AeroTheme.Horizon; }
              catch(FileFormatException) { return AeroTheme.Horizon; }
              catch(NotSupportedException) { return AeroTheme.Horizon; }
              catch(InvalidOperationException) { return AeroTheme.Horizon; }
        }

        public AeroCaption(Window window,UIElement content) {
            owner=window; ink=BrushOf("#FFFFFF",SystemColors.WindowTextBrush);
            owner.WindowStyle=WindowStyle.None; owner.ResizeMode=ResizeMode.CanResize; owner.AllowsTransparency=false;
            owner.Background=LoadWallpaper(); RenderOptions.SetBitmapScalingMode(owner,BitmapScalingMode.HighQuality);
            WindowChrome.SetWindowChrome(owner,new WindowChrome {CaptionHeight=52,ResizeBorderThickness=new Thickness(6),GlassFrameThickness=new Thickness(0),CornerRadius=new CornerRadius(14),UseAeroCaptionButtons=false});
            RoundedShape.Attach(owner,14);
            Background=Brushes.Transparent;
            RowDefinitions.Add(new RowDefinition {Height=new GridLength(52)}); RowDefinitions.Add(new RowDefinition {Height=new GridLength(1,GridUnitType.Star)});

            var titleRow=new Grid {Background=Brushes.Transparent}; Grid.SetRow(titleRow,0); Children.Add(titleRow);
            var ambient=new Canvas {IsHitTestVisible=false,ClipToBounds=true}; Grid.SetRowSpan(ambient,2); Children.Add(ambient);
            AttachAirBubbles(ambient);
            var shell=new Border {Height=40,Padding=new Thickness(4,0,4,0),Margin=new Thickness(0,7,10,5),HorizontalAlignment=HorizontalAlignment.Right,VerticalAlignment=VerticalAlignment.Top,CornerRadius=new CornerRadius(20),Background=SystemParameters.HighContrast ? SystemColors.WindowBrush : SkyCapsule(),BorderBrush=SystemParameters.HighContrast ? SystemColors.WindowTextBrush : (Brush)new LinearGradientBrush(Color.FromArgb(235,240,251,255),Color.FromArgb(200,10,72,150),90),BorderThickness=new Thickness(1.2)};
            if(!SystemParameters.HighContrast) shell.Effect=new System.Windows.Media.Effects.DropShadowEffect {Color=Color.FromArgb(255,3,40,96),BlurRadius=16,ShadowDepth=3,Direction=270,Opacity=.42};
            titleRow.Children.Add(shell);
            var capsule=new Grid(); shell.Child=capsule;
            // Glass gloss on the upper half of the capsule.
            capsule.Children.Add(new Border {Height=17,Margin=new Thickness(8,2,8,0),VerticalAlignment=VerticalAlignment.Top,CornerRadius=new CornerRadius(16,16,8,8),Background=SystemParameters.HighContrast ? Brushes.Transparent : (Brush)new LinearGradientBrush(Color.FromArgb(170,255,255,255),Color.FromArgb(18,255,255,255),90),IsHitTestVisible=false});
            var buttons=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0)};
            AddButton(buttons,"Згорнути",Geo("M 3,8 L 13,8"),delegate { WindowFade.Minimize(owner); });
            var maximize=AddButton(buttons,"Розгорнути",Geo("M 3,3 L 13,3 L 13,13 L 3,13 Z"),delegate { ToggleWindow(); });
            owner.StateChanged+=delegate { bool max=owner.WindowState==WindowState.Maximized; var name=max ? "Відновити" : "Розгорнути"; AutomationProperties.SetName(maximize,name); maximize.ToolTip=name; glyphs[maximize].Data=max ? Geo("M 6,2 L 14,2 L 14,10 L 6,10 Z M 2,6 L 10,6 L 10,14 L 2,14 Z") : Geo("M 3,3 L 13,3 L 13,13 L 3,13 Z"); };
            AddButton(buttons,"Закрити",Geo("M 3,3 L 13,13 M 13,3 L 3,13"),delegate { SystemCommands.CloseWindow(owner); });
            capsule.Children.Add(buttons);
            var body=new Border {Child=content,Background=Brushes.Transparent}; Grid.SetRow(body,1); Children.Add(body);
            // Large screens: the whole interface grows smoothly instead of leaving tiny controls in a huge window.
            var zoom=new ScaleTransform(1,1); var element=content as FrameworkElement; if(element!=null) element.LayoutTransform=zoom;
            var capZoom=new ScaleTransform(1,1); shell.LayoutTransform=capZoom;
            SizeChanged+=delegate {
                double k=Math.Max(1,Math.Min(1.5,Math.Min(ActualWidth/1440,ActualHeight/860)));
                k=Math.Round(k*20)/20; if(Math.Abs(k-UiScale)<0.01 && zoom.ScaleX==k) return;
                UiScale=k; RowDefinitions[0].Height=new GridLength(52*Math.Min(k,1.25));
                // The interface eases to its new size instead of snapping when the window is maximized or restored.
                Action<ScaleTransform,double> glide=delegate(ScaleTransform t,double to) {
                    if(!Motion.Enabled) { t.BeginAnimation(ScaleTransform.ScaleXProperty,null); t.BeginAnimation(ScaleTransform.ScaleYProperty,null); t.ScaleX=t.ScaleY=to; return; }
                    var a=new DoubleAnimation(to,TimeSpan.FromMilliseconds(260)) {EasingFunction=new CubicEase {EasingMode=EasingMode.EaseOut}};
                    t.BeginAnimation(ScaleTransform.ScaleXProperty,a); t.BeginAnimation(ScaleTransform.ScaleYProperty,a);
                };
                glide(zoom,k); glide(capZoom,Math.Min(k,1.25));
            };
            owner.SourceInitialized+=delegate { var src=HwndSource.FromHwnd(new WindowInteropHelper(owner).Handle); if(src!=null) src.AddHook(FitMaximized); };
            owner.Unloaded+=delegate { ClearAnimations(); };
        }

        Button AddButton(Panel panel,string name,Geometry geometry,RoutedEventHandler action) {
                        Brush lens=SystemParameters.HighContrast ? Brushes.Transparent : (Brush)new LinearGradientBrush(Color.FromArgb(96,255,255,255),Color.FromArgb(26,150,220,255),90);
            var bubble=AirBubble(24); bubble.Opacity=0; bubbles.Add(bubble);
            var path=new System.Windows.Shapes.Path {Data=geometry,Stroke=ink,StrokeThickness=1.7,StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,StrokeLineJoin=PenLineJoin.Round,Stretch=Stretch.None};
            var canvas=new Canvas {Width=16,Height=16}; canvas.Children.Add(path);
            var view=new Viewbox {Width=16,Height=16,Stretch=Stretch.None,HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center,Child=canvas};
            var face=new Grid {Width=38,Height=30}; var bead=new Border {CornerRadius=new CornerRadius(15),Background=lens,Opacity=.55}; face.Children.Add(bead); face.Children.Add(bubble); face.Children.Add(view);
            var template=new ControlTemplate(typeof(Button));
            var border=new FrameworkElementFactory(typeof(Border)); border.SetValue(Border.CornerRadiusProperty,new CornerRadius(15)); border.SetValue(Border.BorderThicknessProperty,new Thickness(1)); border.SetValue(Border.BackgroundProperty,new TemplateBindingExtension(Control.BackgroundProperty)); border.SetValue(Border.BorderBrushProperty,new TemplateBindingExtension(Control.BorderBrushProperty));
            var presenter=new FrameworkElementFactory(typeof(ContentPresenter)); presenter.SetValue(ContentPresenter.HorizontalAlignmentProperty,new TemplateBindingExtension(Control.HorizontalContentAlignmentProperty)); presenter.SetValue(ContentPresenter.VerticalAlignmentProperty,new TemplateBindingExtension(Control.VerticalContentAlignmentProperty)); presenter.SetValue(ContentPresenter.ContentSourceProperty,"Content"); border.AppendChild(presenter); template.VisualTree=border;
            template.Triggers.Add(new Trigger {Property=Button.IsPressedProperty,Value=true,Setters={new Setter(Control.BackgroundProperty,BrushOf("#5A0A3F86",SystemColors.ControlBrush))}});
            template.Triggers.Add(new Trigger {Property=Button.IsKeyboardFocusedProperty,Value=true,Setters={new Setter(Control.BorderBrushProperty,BrushOf("#FFFFFF",SystemColors.HighlightBrush))}});
            var button=new Button {Content=face,Template=template,Width=40,Height=32,Margin=new Thickness(1,0,1,0),Padding=new Thickness(0),Background=Brushes.Transparent,BorderBrush=SystemParameters.HighContrast ? SystemColors.WindowTextBrush : Brushes.Transparent,BorderThickness=new Thickness(1),VerticalAlignment=VerticalAlignment.Center,HorizontalContentAlignment=HorizontalAlignment.Center,VerticalContentAlignment=VerticalAlignment.Center,Focusable=true,ToolTip=name};
            button.FocusVisualStyle=null; button.Focusable=false; glyphs[button]=path; AutomationProperties.SetName(button,name); AutomationProperties.SetHelpText(button,"Кнопка керування вікном"); WindowChrome.SetIsHitTestVisibleInChrome(button,true);
            button.Click+=action; button.MouseEnter+=delegate { Hover(bubble,true); Glow(bead,1); }; button.MouseLeave+=delegate { Hover(bubble,false); Glow(bead,.55); }; panel.Children.Add(button); return button;
        }
        public static double UiScale=1;

        [StructLayout(LayoutKind.Sequential)] struct NativePoint {public int X,Y;}
        [StructLayout(LayoutKind.Sequential)] struct MinMaxInfo {public NativePoint Reserved,MaxSize,MaxPosition,MinTrack,MaxTrack;}
        [StructLayout(LayoutKind.Sequential)] struct NativeRect {public int Left,Top,Right,Bottom;}
        [StructLayout(LayoutKind.Sequential)] struct MonitorInfo {public int Size; public NativeRect Monitor,Work; public int Flags;}
        [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr hwnd,uint flags);
        [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr monitor,ref MonitorInfo info);
        // A frameless maximized window must stop at the work area, not slide under the taskbar.
        static IntPtr FitMaximized(IntPtr hwnd,int message,IntPtr w,IntPtr l,ref bool handled) {
            if(message!=0x0024) return IntPtr.Zero;
            var monitor=MonitorFromWindow(hwnd,2); var info=new MonitorInfo {Size=Marshal.SizeOf(typeof(MonitorInfo))};
            if(monitor==IntPtr.Zero || !GetMonitorInfo(monitor,ref info)) return IntPtr.Zero;
            var mmi=(MinMaxInfo)Marshal.PtrToStructure(l,typeof(MinMaxInfo));
            mmi.MaxPosition.X=info.Work.Left-info.Monitor.Left; mmi.MaxPosition.Y=info.Work.Top-info.Monitor.Top;
            mmi.MaxSize.X=info.Work.Right-info.Work.Left; mmi.MaxSize.Y=info.Work.Bottom-info.Work.Top;
            mmi.MaxTrack=mmi.MaxSize; Marshal.StructureToPtr(mmi,l,true); handled=true; return IntPtr.Zero;
        }
        void ToggleWindow() { if(owner.WindowState==WindowState.Maximized) SystemCommands.RestoreWindow(owner); else SystemCommands.MaximizeWindow(owner); }
        // Deep sky-blue glass: light enters at the top, the body darkens toward the base.
        static Brush SkyCapsule() {
            var brush=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(0,1)};
            brush.GradientStops.Add(new GradientStop(Color.FromArgb(200,92,190,245),0));
            brush.GradientStops.Add(new GradientStop(Color.FromArgb(190,24,124,214),0.48));
            brush.GradientStops.Add(new GradientStop(Color.FromArgb(215,9,74,160),1));
            brush.Freeze(); return brush;
        }

        // A soap bubble: clear centre, bright rim, a specular glint and a faint cyan caustic.
        static FrameworkElement AirBubble(double size) {
            var body=new Grid {Width=size,Height=size,IsHitTestVisible=false};
            var shell=new RadialGradientBrush {GradientOrigin=new Point(0.5,0.55),Center=new Point(0.5,0.5),RadiusX=0.5,RadiusY=0.5};
            shell.GradientStops.Add(new GradientStop(Color.FromArgb(10,255,255,255),0));
            shell.GradientStops.Add(new GradientStop(Color.FromArgb(28,190,240,255),0.62));
            shell.GradientStops.Add(new GradientStop(Color.FromArgb(150,235,250,255),0.9));
            shell.GradientStops.Add(new GradientStop(Color.FromArgb(40,140,220,255),1));
            shell.Freeze();
            body.Children.Add(new Ellipse {Fill=shell,Stroke=new SolidColorBrush(Color.FromArgb(120,255,255,255)),StrokeThickness=Math.Max(0.6,size/40)});
            var glint=new RadialGradientBrush(Color.FromArgb(235,255,255,255),Color.FromArgb(0,255,255,255)); glint.Freeze();
            body.Children.Add(new Ellipse {Fill=glint,Width=size*0.38,Height=size*0.26,HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Top,Margin=new Thickness(size*0.18,size*0.14,0,0),RenderTransform=new RotateTransform(-28,size*0.19,size*0.13)});
            var caustic=new RadialGradientBrush(Color.FromArgb(110,170,255,230),Color.FromArgb(0,170,255,230)); caustic.Freeze();
            body.Children.Add(new Ellipse {Fill=caustic,Width=size*0.3,Height=size*0.16,HorizontalAlignment=HorizontalAlignment.Right,VerticalAlignment=VerticalAlignment.Bottom,Margin=new Thickness(0,0,size*0.2,size*0.12)});
            return body;
        }

        static void Glow(UIElement bead,double to) {
            if(!Motion.Enabled) { bead.BeginAnimation(UIElement.OpacityProperty,null); bead.Opacity=to; return; }
            bead.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(to,TimeSpan.FromMilliseconds(220)) {EasingFunction=new CubicEase {EasingMode=EasingMode.EaseOut}});
        }
        static DoubleAnimation Loop(double from,double to,double seconds,double beginSeconds) {
            var a=new DoubleAnimation(from,to,TimeSpan.FromSeconds(seconds)) {AutoReverse=true,RepeatBehavior=RepeatBehavior.Forever,BeginTime=TimeSpan.FromSeconds(beginSeconds),EasingFunction=new SineEase {EasingMode=EasingMode.EaseInOut}};
            Timeline.SetDesiredFrameRate(a,30); return a;
        }

        // Window-control bubble: rises into the button, then drifts lazily; leaving lets it dissolve upward.
        void Hover(FrameworkElement bubble,bool on) {
            int turn; bubbleTurns.TryGetValue(bubble,out turn); bubbleTurns[bubble]=++turn;
            if(!Motion.Enabled || SystemParameters.HighContrast) { StopBubble(bubble); bubble.Opacity=on ? .9 : 0; return; }
            var size=bubble.RenderTransform as TransformGroup; ScaleTransform scale; TranslateTransform shift;
            if(size==null) {
                size=new TransformGroup(); scale=new ScaleTransform(1,1); shift=new TranslateTransform();
                size.Children.Add(scale); size.Children.Add(shift); bubble.RenderTransformOrigin=new Point(0.5,0.5); bubble.RenderTransform=size;
            } else { scale=(ScaleTransform)size.Children[0]; shift=(TranslateTransform)size.Children[1]; }
            var ease=new CubicEase {EasingMode=EasingMode.EaseOut};
            if(on) {
                bubble.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(bubble.Opacity,.95,TimeSpan.FromMilliseconds(200)));
                var grow=new DoubleAnimation(0.35,1,TimeSpan.FromMilliseconds(Motion.Bubble)) {EasingFunction=new ElasticEase {EasingMode=EasingMode.EaseOut,Oscillations=1,Springiness=6}};
                scale.BeginAnimation(ScaleTransform.ScaleXProperty,grow); scale.BeginAnimation(ScaleTransform.ScaleYProperty,grow);
                var rise=new DoubleAnimation(9,0,TimeSpan.FromMilliseconds(Motion.Bubble)) {EasingFunction=ease};
                var bob=Loop(0,-2.4,1.5,0); var sway=Loop(-1.8,1.8,2.2,0);
                rise.Completed+=delegate { int now; if(bubbleTurns.TryGetValue(bubble,out now) && now==turn) shift.BeginAnimation(TranslateTransform.YProperty,bob); };
                shift.BeginAnimation(TranslateTransform.YProperty,rise);
                shift.BeginAnimation(TranslateTransform.XProperty,sway);
            } else {
                var fade=new DoubleAnimation(bubble.Opacity,0,TimeSpan.FromMilliseconds(240)) {EasingFunction=ease};
                fade.Completed+=delegate { int now; if(bubbleTurns.TryGetValue(bubble,out now) && now==turn) StopBubble(bubble); };
                bubble.BeginAnimation(UIElement.OpacityProperty,fade);
                shift.BeginAnimation(TranslateTransform.YProperty,new DoubleAnimation(shift.Y,shift.Y-7,TimeSpan.FromMilliseconds(240)) {EasingFunction=ease});
                var swell=new DoubleAnimation(scale.ScaleX,1.18,TimeSpan.FromMilliseconds(240)) {EasingFunction=ease};
                scale.BeginAnimation(ScaleTransform.ScaleXProperty,swell); scale.BeginAnimation(ScaleTransform.ScaleYProperty,swell);
            }
        }
        static void StopBubble(FrameworkElement bubble) {
            bubble.BeginAnimation(UIElement.OpacityProperty,null); bubble.Opacity=0;
            var group=bubble.RenderTransform as TransformGroup;
            if(group!=null) foreach(var child in group.Children) {
                var s=child as ScaleTransform; if(s!=null) { s.BeginAnimation(ScaleTransform.ScaleXProperty,null); s.BeginAnimation(ScaleTransform.ScaleYProperty,null); }
                var t=child as TranslateTransform; if(t!=null) { t.BeginAnimation(TranslateTransform.XProperty,null); t.BeginAnimation(TranslateTransform.YProperty,null); }
            }
        }
        void ClearAnimations() { foreach(var bubble in bubbles) StopBubble(bubble); }

        // Slow air bubbles rising behind the glass panels. Only while the window is active and visible,
        // never with Windows animations off, high contrast or remote sessions.
        void AttachAirBubbles(Canvas layer) {
            if(SystemParameters.HighContrast) return;
            var seeds=new[] {
                new[] {0.07,34,23,0.0}, new[] {0.19,16,17,6.5}, new[] {0.33,52,31,11.0}, new[] {0.46,22,19,3.2},
                new[] {0.58,40,27,15.5}, new[] {0.71,14,15,8.4}, new[] {0.83,60,35,1.6}, new[] {0.94,26,21,12.8}};
            var items=new List<FrameworkElement>();
            foreach(var seed in seeds) {
                var b=AirBubble(seed[1]); b.Opacity=0.55+seed[1]/220; b.Tag=seed;
                var t=new TranslateTransform(); b.RenderTransform=t; layer.Children.Add(b); items.Add(b);
            }
            bool running=false;
            Action stop=delegate {
                running=false;
                foreach(var b in items) { var t=(TranslateTransform)b.RenderTransform; t.BeginAnimation(TranslateTransform.XProperty,null); t.BeginAnimation(TranslateTransform.YProperty,null); b.Visibility=Visibility.Hidden; }
            };
            Action start=delegate {
                double w=layer.ActualWidth, h=layer.ActualHeight;
                if(w<40 || h<40) return;
                running=true;
                foreach(var b in items) {
                    var seed=(double[])b.Tag; double size=seed[1];
                    Canvas.SetLeft(b,seed[0]*w-size/2); Canvas.SetTop(b,0);
                    var t=(TranslateTransform)b.RenderTransform;
                    var rise=new DoubleAnimation(h+size,-size-10,TimeSpan.FromSeconds(seed[2])) {RepeatBehavior=RepeatBehavior.Forever,BeginTime=TimeSpan.FromSeconds(-seed[3])};
                    Timeline.SetDesiredFrameRate(rise,30);
                    t.BeginAnimation(TranslateTransform.YProperty,rise);
                    t.BeginAnimation(TranslateTransform.XProperty,Loop(-size*0.45,size*0.45,2.6+size/18,-seed[3]%3));
                    b.Visibility=Visibility.Visible;
                }
            };
            Action update=delegate {
                bool want=Motion.Enabled && owner.IsVisible && owner.IsActive && owner.WindowState!=WindowState.Minimized;
                if(want && !running) start(); else if(!want && running) stop();
            };
            stop();
            owner.Activated+=delegate { update(); }; owner.Deactivated+=delegate { update(); };
            owner.StateChanged+=delegate { update(); }; owner.IsVisibleChanged+=delegate { update(); };
            layer.SizeChanged+=delegate { if(running) { stop(); } update(); };
            owner.Closed+=delegate { stop(); };
        }
    }
}


namespace OfficeChat {
    // Cuts the real window to the same 14px rounded outline the chrome draws; Windows 11 alone rounds only ~8px.
    static class RoundedShape {
        [System.Runtime.InteropServices.DllImport("gdi32.dll")] static extern IntPtr CreateRoundRectRgn(int l,int t,int r,int b,int w,int h);
        [System.Runtime.InteropServices.DllImport("user32.dll")] static extern int SetWindowRgn(IntPtr h,IntPtr rgn,bool redraw);
        [System.Runtime.InteropServices.DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h,int attr,ref int value,int size);
        [System.Runtime.InteropServices.DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h,int i);
        [System.Runtime.InteropServices.DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h,int i,int v);
        public static void Attach(System.Windows.Window w,double radius) {
            // Caption + min/max box styles let Windows play its own minimize/restore animation; WindowChrome still hides the caption.
            w.SourceInitialized+=delegate {
                IntPtr hw=new System.Windows.Interop.WindowInteropHelper(w).Handle;
                SetWindowLong(hw,-16,GetWindowLong(hw,-16)|0x00C00000|0x00020000|0x00010000);
            };
            EventHandler apply=null;
            apply=delegate {
                var src=System.Windows.PresentationSource.FromVisual(w); if (src==null) return;
                IntPtr h=new System.Windows.Interop.WindowInteropHelper(w).Handle; if (h==IntPtr.Zero) return;
                int none=1; DwmSetWindowAttribute(h,33,ref none,4);
                var m=src.CompositionTarget.TransformToDevice;
                if (w.WindowState==System.Windows.WindowState.Maximized) { SetWindowRgn(h,IntPtr.Zero,true); return; }
                int pw=(int)Math.Round(w.ActualWidth*m.M11), ph=(int)Math.Round(w.ActualHeight*m.M22), d=(int)Math.Round(radius*2*m.M11);
                SetWindowRgn(h,CreateRoundRectRgn(0,0,pw+1,ph+1,d,d),true);
            };
            w.SourceInitialized+=apply;
            w.SizeChanged+=delegate { apply(null,EventArgs.Empty); };
            w.StateChanged+=apply;
        }
    }
}
