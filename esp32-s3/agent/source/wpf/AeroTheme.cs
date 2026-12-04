using System.Windows;
using System.Windows.Media;
using System;
using System.Windows.Threading;

namespace OfficeChat {
    static class AeroTheme {
        // Light moves across these materials on a diagonal. The writing surface stays opaque.
        public static readonly Brush Glass = Finish("#BCE8FAFF", "#91B7EDFF", "#A47ACBF7", SystemColors.WindowBrush);
        public static readonly Brush Pearl = Finish("#F7FFFFFF", "#EBE0F5FF", "#DEC3EAFC", SystemColors.WindowBrush);
        public static readonly Brush Lagoon = Finish("#237CAF", "#075887", "#073C67", SystemColors.HighlightBrush);
        public static readonly Brush LagoonGlass = Finish("#D5226A99", "#E207507B", "#ED073555", SystemColors.HighlightBrush);
        public static readonly Brush Ice = Finish("#F1F5FCFF", "#D7B8E7FF", "#E69ADAF5", SystemColors.ControlBrush);
        public static readonly Brush Meadow = Finish("#DDF7E8", "#C9F0E5", "#C5E8F5", SystemColors.ControlBrush);
        public static readonly Brush Horizon = CreateStaticHorizon();
        public static readonly Brush SkyGlass = Finish("#AE68C1F7", "#7F125FA7", "#A018448D", SystemColors.WindowBrush);
        public static readonly Brush Gloss = CreateGloss();

        static Brush CreateGloss() {
            if (SystemParameters.HighContrast) return Brushes.Transparent;
            var gloss=new LinearGradientBrush(ColorOf("#E0FFFFFF"),Colors.Transparent,90);
            gloss.GradientStops.Insert(1,new GradientStop(ColorOf("#82D9FBFF"),0.43));
            gloss.Freeze();
            return gloss;
        }

        static Color ColorOf(string hex) { return (Color)ColorConverter.ConvertFromString(hex); }

        static Brush Finish(string from,string mid,string to,Brush accessible) {
            if(SystemParameters.HighContrast) return accessible;
            var brush=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(1,1)};
            brush.GradientStops.Add(new GradientStop(ColorOf(from),0));
            brush.GradientStops.Add(new GradientStop(ColorOf(mid),0.58));
            brush.GradientStops.Add(new GradientStop(ColorOf(to),1));
            brush.Freeze();
            return brush;
        }

        static DrawingBrush CreateHorizonBrush() {
            var sky=new LinearGradientBrush { StartPoint=new Point(0.65,0), EndPoint=new Point(0.45,1) };
            sky.GradientStops.Add(new GradientStop(ColorOf("#073372"),0));
            sky.GradientStops.Add(new GradientStop(ColorOf("#0B70C5"),0.43));
            sky.GradientStops.Add(new GradientStop(ColorOf("#2AABE6"),0.72));
            sky.GradientStops.Add(new GradientStop(ColorOf("#087A8F"),1));
            var group=new DrawingGroup { ClipGeometry=new RectangleGeometry(new Rect(0,0,1,1)) };
            group.Children.Add(new GeometryDrawing(sky,null,new RectangleGeometry(new Rect(0,0,1,1))));

            var lightGroup=new DrawingGroup();
            var halo=new RadialGradientBrush(ColorOf("#F2D6FAFF"),ColorOf("#00E5FFFF"));
            lightGroup.Children.Add(new GeometryDrawing(halo,null,new EllipseGeometry(new Point(0.76,0.12),0.43,0.41)));
            var gleam=new RadialGradientBrush(ColorOf("#B5C4FFF6"),ColorOf("#0039C4A3"));
            lightGroup.Children.Add(new GeometryDrawing(gleam,null,new EllipseGeometry(new Point(0.26,0.83),0.45,0.31)));
            group.Children.Add(lightGroup);

            var water=Finish("#26B9EFFF","#AFD5FAFF","#C61968BD",Brushes.Transparent);
            group.Children.Add(new GeometryDrawing(water,null,Geometry.Parse(
                "M -0.06,0.83 C 0.22,0.42 0.59,1.04 1.04,0.38 L 1.04,0.56 C 0.72,1.08 0.42,0.68 -0.06,1.02 Z")));
            var crest=Finish("#E6EFFFFF","#6BE6FFFF","#BAF4FFFF",Brushes.Transparent);
            group.Children.Add(new GeometryDrawing(crest,null,Geometry.Parse(
                "M -0.06,0.83 C 0.22,0.42 0.59,1.04 1.04,0.38 C 0.59,1.1 0.23,0.46 -0.06,0.87 Z")));
            var lowerWave=Finish("#0EC9FFFF","#B06BCDFF","#A0022F89",Brushes.Transparent);
            group.Children.Add(new GeometryDrawing(lowerWave,null,Geometry.Parse(
                "M -0.04,1 C 0.41,0.65 0.73,1.11 1.05,0.64 L 1.05,1 Z")));
             var brush=new DrawingBrush(group) {Stretch=Stretch.Fill,Viewport=new Rect(0,0,1,1),ViewportUnits=BrushMappingMode.RelativeToBoundingBox};
            return brush;
        }
        static Brush CreateStaticHorizon() {
            if (SystemParameters.HighContrast) return SystemColors.WindowBrush;
            var brush=CreateHorizonBrush();
            brush.Freeze();
            return brush;
        }


        // One glass scrollbar for every scrolling surface: a faint rail and a glossy thumb that widens
        // and brightens smoothly under the pointer. High contrast keeps the system scrollbar.
        static readonly Lazy<Style> scrollStyle=new Lazy<Style>(delegate {
            return (Style)System.Windows.Markup.XamlReader.Parse(@"<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' TargetType='{x:Type ScrollBar}'>
              <Setter Property='Opacity' Value='.7'/>
              <Setter Property='Template'><Setter.Value>
                  <ControlTemplate TargetType='{x:Type ScrollBar}'>
                    <Grid x:Name='Root' Background='Transparent' Width='12'>
                      <Border Margin='4.5,6' CornerRadius='4' Background='#2A0A3A66' IsHitTestVisible='False'/>
                      <Track x:Name='PART_Track' IsDirectionReversed='True' Orientation='{TemplateBinding Orientation}'
                             Minimum='{TemplateBinding Minimum}' Maximum='{TemplateBinding Maximum}'
                             Value='{TemplateBinding Value}' ViewportSize='{TemplateBinding ViewportSize}'>
                        <Track.DecreaseRepeatButton><RepeatButton Command='{x:Static ScrollBar.PageUpCommand}' Opacity='0' Focusable='False'/></Track.DecreaseRepeatButton>
                        <Track.IncreaseRepeatButton><RepeatButton Command='{x:Static ScrollBar.PageDownCommand}' Opacity='0' Focusable='False'/></Track.IncreaseRepeatButton>
                        <Track.Thumb>
                          <Thumb x:Name='Thumb' MinHeight='32'>
                            <Thumb.Template>
                              <ControlTemplate TargetType='{x:Type Thumb}'>
                                <Border x:Name='Surface' Margin='3,2' CornerRadius='5' BorderBrush='#D8FFFFFF' BorderThickness='1'>
                                  <Border.Background>
                                    <LinearGradientBrush StartPoint='0,0' EndPoint='1,0'>
                                      <GradientStop Color='#F2FFFFFF' Offset='0'/>
                                      <GradientStop Color='#C08AD2F6' Offset='0.5'/>
                                      <GradientStop Color='#D03A92D6' Offset='1'/>
                                    </LinearGradientBrush>
                                  </Border.Background>
                                </Border>
                                <ControlTemplate.Triggers>
                                  <Trigger Property='IsMouseOver' Value='True'>
                                    <Trigger.EnterActions><BeginStoryboard><Storyboard><ThicknessAnimation Storyboard.TargetName='Surface' Storyboard.TargetProperty='Margin' To='1' Duration='0:0:0.18'><ThicknessAnimation.EasingFunction><CubicEase EasingMode='EaseOut'/></ThicknessAnimation.EasingFunction></ThicknessAnimation></Storyboard></BeginStoryboard></Trigger.EnterActions>
                                    <Trigger.ExitActions><BeginStoryboard><Storyboard><ThicknessAnimation Storyboard.TargetName='Surface' Storyboard.TargetProperty='Margin' To='3,2' Duration='0:0:0.26'><ThicknessAnimation.EasingFunction><CubicEase EasingMode='EaseOut'/></ThicknessAnimation.EasingFunction></ThicknessAnimation></Storyboard></BeginStoryboard></Trigger.ExitActions>
                                  </Trigger>
                                </ControlTemplate.Triggers>
                              </ControlTemplate>
                            </Thumb.Template>
                          </Thumb>
                        </Track.Thumb>
                      </Track>
                    </Grid>
                  </ControlTemplate></Setter.Value></Setter>
              <Style.Triggers>
                <Trigger Property='Orientation' Value='Horizontal'>
                  <Setter Property='Template'><Setter.Value>
                  <ControlTemplate TargetType='{x:Type ScrollBar}'>
                    <Grid x:Name='Root' Background='Transparent' Height='12'>
                      <Border Margin='6,4.5' CornerRadius='4' Background='#2A0A3A66' IsHitTestVisible='False'/>
                      <Track x:Name='PART_Track' IsDirectionReversed='False' Orientation='{TemplateBinding Orientation}'
                             Minimum='{TemplateBinding Minimum}' Maximum='{TemplateBinding Maximum}'
                             Value='{TemplateBinding Value}' ViewportSize='{TemplateBinding ViewportSize}'>
                        <Track.DecreaseRepeatButton><RepeatButton Command='{x:Static ScrollBar.PageLeftCommand}' Opacity='0' Focusable='False'/></Track.DecreaseRepeatButton>
                        <Track.IncreaseRepeatButton><RepeatButton Command='{x:Static ScrollBar.PageRightCommand}' Opacity='0' Focusable='False'/></Track.IncreaseRepeatButton>
                        <Track.Thumb>
                          <Thumb x:Name='Thumb' MinWidth='32'>
                            <Thumb.Template>
                              <ControlTemplate TargetType='{x:Type Thumb}'>
                                <Border x:Name='Surface' Margin='2,3' CornerRadius='5' BorderBrush='#D8FFFFFF' BorderThickness='1'>
                                  <Border.Background>
                                    <LinearGradientBrush StartPoint='0,0' EndPoint='0,1'>
                                      <GradientStop Color='#F2FFFFFF' Offset='0'/>
                                      <GradientStop Color='#C08AD2F6' Offset='0.5'/>
                                      <GradientStop Color='#D03A92D6' Offset='1'/>
                                    </LinearGradientBrush>
                                  </Border.Background>
                                </Border>
                                <ControlTemplate.Triggers>
                                  <Trigger Property='IsMouseOver' Value='True'>
                                    <Trigger.EnterActions><BeginStoryboard><Storyboard><ThicknessAnimation Storyboard.TargetName='Surface' Storyboard.TargetProperty='Margin' To='1' Duration='0:0:0.18'><ThicknessAnimation.EasingFunction><CubicEase EasingMode='EaseOut'/></ThicknessAnimation.EasingFunction></ThicknessAnimation></Storyboard></BeginStoryboard></Trigger.EnterActions>
                                    <Trigger.ExitActions><BeginStoryboard><Storyboard><ThicknessAnimation Storyboard.TargetName='Surface' Storyboard.TargetProperty='Margin' To='2,3' Duration='0:0:0.26'><ThicknessAnimation.EasingFunction><CubicEase EasingMode='EaseOut'/></ThicknessAnimation.EasingFunction></ThicknessAnimation></Storyboard></BeginStoryboard></Trigger.ExitActions>
                                  </Trigger>
                                </ControlTemplate.Triggers>
                              </ControlTemplate>
                            </Thumb.Template>
                          </Thumb>
                        </Track.Thumb>
                      </Track>
                    </Grid>
                  </ControlTemplate></Setter.Value></Setter>
                </Trigger>
                <Trigger Property='IsMouseOver' Value='True'>
                  <Trigger.EnterActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetProperty='Opacity' To='1' Duration='0:0:0.18'/></Storyboard></BeginStoryboard></Trigger.EnterActions>
                  <Trigger.ExitActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetProperty='Opacity' To='.7' Duration='0:0:0.3'/></Storyboard></BeginStoryboard></Trigger.ExitActions>
                </Trigger>
              </Style.Triggers>
            </Style>");
        });
        internal static void ApplyScrollbars(FrameworkElement scope) {
            if(scope==null || SystemParameters.HighContrast) return;
            scope.Resources[typeof(System.Windows.Controls.Primitives.ScrollBar)]=scrollStyle.Value;
        }

        internal static void AttachAmbientLight(Window window) {
            if(window==null || SystemParameters.HighContrast || !Motion.Enabled) return;
            var brush=(DrawingBrush)CreateHorizonBrush();
            var light=(DrawingGroup)((DrawingGroup)brush.Drawing).Children[1];
            var drift=new TranslateTransform();
            light.Transform=drift;
            window.Background=brush;
            var moving=false; var phase=0.0; var last=TimeSpan.Zero; EventHandler render=null;
            Action update=delegate {
                bool active=Motion.Enabled && ReferenceEquals(window.Background,brush) &&
                    window.IsVisible && window.IsActive && window.WindowState!=WindowState.Minimized;
                if(active==moving) return; moving=active;
                if(moving) {last=TimeSpan.Zero;CompositionTarget.Rendering+=render;} else CompositionTarget.Rendering-=render;
            };
            render=delegate(object sender,EventArgs args) {
                if (!Motion.Enabled) { update(); return; }
                var time=((RenderingEventArgs)args).RenderingTime;
                var delta=last==TimeSpan.Zero ? 0.016 : Math.Min(0.064,Math.Max(0.001,(time-last).TotalSeconds));
                last=time; phase+=delta*0.44; if(phase>Math.PI*2) phase-=Math.PI*2;
                drift.X=Math.Sin(phase)*0.038; drift.Y=Math.Cos(phase)*0.021;
            };
            window.StateChanged+=delegate{update();}; window.Activated+=delegate{update();}; window.Deactivated+=delegate{update();}; window.IsVisibleChanged+=delegate{update();};
            window.Closed+=delegate{moving=false;CompositionTarget.Rendering-=render;}; update();
        }
    }
}
