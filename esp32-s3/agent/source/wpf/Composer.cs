using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Microsoft.Win32;

namespace OfficeChat {
    partial class ChatApp {
        sealed class ComposerSeat {
            public ToggleButton Button;
            public TextBlock Title, Caption, Unread, Initial;
            public Border Color, Presence;
            public AvatarView Avatar;
            public string Hue="", AvatarStyle="", AvatarPalette="";
            public string Name, Id = "", Pin = "", Status = "";
            public bool Eligible, AiWorking;
            public long TypingExpiresMs;
        }


        sealed class ComposerSource {
            public string Path, Name, Kind;
            public bool Available;
            public TextBlock Label;
            public bool HasThumbnail;
        }

        readonly List<ComposerSource> composerSources=new List<ComposerSource>();
        WrapPanel composerFiles;
        Window composerWindow;
        StackPanel composerEditor;
        DockPanel conversationSurface;
        Border headerAvatar, headerPresence;
        TextBlock headerInitial, headerStatus;
        AvatarView headerFigure;
        FrameworkElement headerGroupIcon;
        TextBox composerText;
        Panel composerGlyphs;
        int sampleEffect=-1;
        TextBlock composerStatus, composerCount, composerHint, composerHeading, composerBindingHint, composerGroupTitle;
        StackPanel composerRoster;
        ToggleButton composerAll;
        CheckBox composerBoard;
        Button composerAttention;
        ContextMenu attentionMenu;
        readonly Dictionary<string,string> attentionRecipients=new Dictionary<string,string>(StringComparer.Ordinal);
        Button composerSend, composerClear, composerAttach, composerResume;
        TransferIndicator composerAttachIndicator;
        Border composerAttachDock, composerFieldFrame;
        Grid composerFieldSlot;
        TextBlock composerDropName, composerDropHint;
        System.Windows.Shapes.Path composerNeckFill, composerNeckEdge, composerNeckRim, composerCloud, composerDoc;
        System.Windows.Shapes.Rectangle composerDropInner; SolidColorBrush composerDropEdge, composerDropTint; Border composerDropSeg;
        double composerNeckC, composerNeckH, composerNeckTargetC, composerNeckTargetH;
        bool composerNeckDrawn, composerDropNear, composerDropNearSet; DateTime composerDropHold;
        bool composerAttachShown;
        string activeConversation="";
        public string ConversationId { get {return activeConversation;} private set {activeConversation=value ?? "";} }
        string draftConversation="", requestedConversation;
        Button composerReload, broadcast;
        ToggleButton composerBoardTop;
        DispatcherTimer composerDebounce;
        readonly List<ComposerSeat> composerSeats = new List<ComposerSeat>();
        readonly Dictionary<string,string> composerSelection = new Dictionary<string,string>(StringComparer.Ordinal);
        readonly Dictionary<string,long> lastMessages=new Dictionary<string,long>(StringComparer.Ordinal);
        readonly HashSet<string> composerDelivered = new HashSet<string>();
        string composerOrigin, composerDelivery;
        bool composerLoaded, composerBusy, composerPolling, composerRosterReady, composerApplying;
        bool composerDirty, composerSaving, composerProbing, composerExit, composerCommitPending;
        int composerVersion, composerEpoch;
        Task composerTail = Task.FromResult(0);

        // Submitted from the dispatcher in order. Background work never waits for the dispatcher:
        // shutdown can drain queued saves/sends without deadlocking or replaying an old snapshot.
        Task<T> ComposerWork<T>(Func<T> operation) {
            var next = composerTail.ContinueWith(delegate(Task previous) { return operation(); },
                CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
            composerTail = next;
            return next;
        }

        static bool ComposerFlag(Dictionary<string,object> data, string key) {
            object value;
            return data != null && data.TryGetValue(key,out value) && value is bool && (bool)value;
        }

        static void ComposerId(DependencyObject control, string id) {
            AutomationProperties.SetAutomationId(control,id);
        }

        TextBlock ComposerLabel(string text, Brush color) {
            return new TextBlock {Text=text, Foreground=color, TextWrapping=TextWrapping.Wrap,
                VerticalAlignment=VerticalAlignment.Center};
        }

        readonly Brush opticalEdge=Tone("#DFF8FDFF",SystemColors.WindowTextBrush);


        // Selected glass: a clear aqua lens with a bright sky edge, visible on both pearl chips and the bare rail.
        static readonly Brush PickBrush=FrozenPick();
        static readonly Brush PickEdge=FrozenBrush(Color.FromRgb(0x5E,0xBF,0xEF));
        static Brush FrozenPick() {
            if (SystemParameters.HighContrast) return SystemColors.HighlightBrush;
            var b=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(0,1)};
            b.GradientStops.Add(new GradientStop(Color.FromArgb(245,0xF2,0xFB,0xFF),0));
            b.GradientStops.Add(new GradientStop(Color.FromArgb(235,0xC4,0xEA,0xFC),0.5));
            b.GradientStops.Add(new GradientStop(Color.FromArgb(235,0xA2,0xDC,0xF8),1));
            b.Freeze();
            return b;
        }
        static Brush FrozenBrush(Color c) { var b=new SolidColorBrush(c); b.Freeze(); return b; }

        ControlTemplate ComposerTemplate(Type type, double radius, bool desk, bool primary) {
            var template=new ControlTemplate(type);
            var panel=new FrameworkElementFactory(typeof(Grid),"Root");
            panel.SetValue(UIElement.RenderTransformOriginProperty,new Point(0.5,0.5));
            panel.SetValue(UIElement.RenderTransformProperty,new ScaleTransform(1,1));
            var frame=new FrameworkElementFactory(typeof(Border),"Frame");
            frame.SetValue(Border.CornerRadiusProperty,new CornerRadius(radius));
            frame.SetValue(Border.BackgroundProperty,new TemplateBindingExtension(Control.BackgroundProperty));
            frame.SetValue(Border.BorderBrushProperty,new TemplateBindingExtension(Control.BorderBrushProperty));
            frame.SetValue(Border.BorderThicknessProperty,new TemplateBindingExtension(Control.BorderThicknessProperty));
            panel.AppendChild(frame);
            // State layers cross-fade over the resting frame, so hover, press and selection never snap.
            if (desk) {
                var pick=new FrameworkElementFactory(typeof(Border),"Pick");
                pick.SetValue(Border.CornerRadiusProperty,new CornerRadius(radius));
                pick.SetValue(Border.BackgroundProperty,PickBrush);
                pick.SetValue(Border.BorderBrushProperty,PickEdge);
                pick.SetValue(Border.BorderThicknessProperty,new Thickness(1));
                 pick.SetValue(UIElement.OpacityProperty,0.0);
                pick.SetValue(UIElement.IsHitTestVisibleProperty,false);
                panel.AppendChild(pick);
            }
            var tint=primary ? Tone("#000000",SystemColors.HighlightBrush) : Tone("#086BA2",SystemColors.WindowBrush);
            foreach (string layer in new[] {"HoverLayer","PressLayer"}) {
                var wash=new FrameworkElementFactory(typeof(Border),layer);
                wash.SetValue(Border.CornerRadiusProperty,new CornerRadius(radius));
                wash.SetValue(Border.BackgroundProperty,tint);
                wash.SetValue(UIElement.OpacityProperty,0.0);
                wash.SetValue(UIElement.IsHitTestVisibleProperty,false);
                panel.AppendChild(wash);
            }
            if (primary && !SystemParameters.HighContrast) {
                var reflection=new FrameworkElementFactory(typeof(Border));
                reflection.SetValue(Border.BackgroundProperty,AeroTheme.Gloss);
                reflection.SetValue(Border.CornerRadiusProperty,new CornerRadius(radius,radius,5,5));
                reflection.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Top);
                reflection.SetValue(FrameworkElement.HeightProperty,15.0);
                reflection.SetValue(FrameworkElement.MarginProperty,new Thickness(2,2,2,0));
                reflection.SetValue(UIElement.IsHitTestVisibleProperty,false);
                panel.AppendChild(reflection);
            }
            var face=new FrameworkElementFactory(typeof(ContentPresenter),"Face");
            face.SetValue(ContentPresenter.RecognizesAccessKeyProperty,true);
            face.SetValue(FrameworkElement.MarginProperty,new TemplateBindingExtension(Control.PaddingProperty));
            face.SetValue(FrameworkElement.HorizontalAlignmentProperty,desk ? HorizontalAlignment.Stretch : HorizontalAlignment.Center);
            face.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Center);
            panel.AppendChild(face);
            // Draw keyboard focus independently of the selected outline and content measurement.
            var ring=new FrameworkElementFactory(typeof(Border),"FocusRing");
            ring.SetValue(Border.CornerRadiusProperty,new CornerRadius(radius));
            ring.SetValue(Border.BorderThicknessProperty,new Thickness(2));
            ring.SetValue(Border.BorderBrushProperty,primary
                ? Tone("#FFFFFF",SystemColors.HighlightTextBrush) : Tone("#075982",SystemColors.WindowTextBrush));
            ring.SetValue(FrameworkElement.MarginProperty,new Thickness(2));
            ring.SetValue(UIElement.IsHitTestVisibleProperty,false);
            ring.SetValue(UIElement.VisibilityProperty,Visibility.Hidden);
            panel.AppendChild(ring);
            template.VisualTree=panel;
            var hover=new Trigger {Property=UIElement.IsMouseOverProperty,Value=true};
            Motion.Fade(hover,"HoverLayer",primary ? 0.14 : 0.08,Motion.Quick,Motion.Standard);
            template.Triggers.Add(hover);
            if (desk) {
                var selected=new Trigger {Property=ToggleButton.IsCheckedProperty,Value=true};
                Motion.Fade(selected,"Pick",1,240,320);
                template.Triggers.Add(selected);
            }
            var pressed=new Trigger {Property=ButtonBase.IsPressedProperty,Value=true};
            Motion.Fade(pressed,"PressLayer",primary ? 0.16 : 0.1,60,260);
            Motion.Dip(pressed,"Root",radius>=12 ? 0.97 : 0.94);
            template.Triggers.Add(pressed);
            // No focus outline: selection and hover already show where you are.
            var disabled=new Trigger {Property=UIElement.IsEnabledProperty,Value=false};
            disabled.Setters.Add(new Setter(Border.BackgroundProperty,desk ? Tone("#E4EDF0F7",SystemColors.ControlBrush) :
                radius<=4 ? Brushes.Transparent : Tone("#90E3E6F1",SystemColors.ControlBrush),"Frame"));
            if (!desk) disabled.Setters.Add(new Setter(TextBlock.ForegroundProperty,Tone("#506078",SystemColors.GrayTextBrush),"Face"));
            template.Triggers.Add(disabled);
            if (desk) {
                var ownDesk=new Trigger {Property=FrameworkElement.TagProperty,Value="OwnDesk"};
                ownDesk.Setters.Add(new Setter(Border.BackgroundProperty,AeroTheme.Pearl,"Frame"));
                template.Triggers.Add(ownDesk);
            }
            return template;
        }

        // Compact rounded ComboBox chrome; the named parts keep WPF's native
        // keyboard navigation, selection, and drop-down automation semantics.
        ControlTemplate ComboBoxTemplate(double radius) {
            var template=new ControlTemplate(typeof(ComboBox));
            var root=new FrameworkElementFactory(typeof(Grid),"Root");
            var frame=new FrameworkElementFactory(typeof(Border),"Frame");
            frame.SetValue(Border.CornerRadiusProperty,new CornerRadius(radius));
            frame.SetValue(Border.BackgroundProperty,new TemplateBindingExtension(Control.BackgroundProperty));
            frame.SetValue(Border.BorderBrushProperty,new TemplateBindingExtension(Control.BorderBrushProperty));
            frame.SetValue(Border.BorderThicknessProperty,new TemplateBindingExtension(Control.BorderThicknessProperty));
            root.AppendChild(frame);
            var selection=new FrameworkElementFactory(typeof(ContentPresenter),"SelectionBox");
            selection.SetValue(ContentPresenter.ContentSourceProperty,"SelectionBoxItem");
            selection.SetValue(FrameworkElement.MarginProperty,new TemplateBindingExtension(Control.PaddingProperty));
            selection.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Center);
            selection.SetValue(FrameworkElement.HorizontalAlignmentProperty,HorizontalAlignment.Left);
            root.AppendChild(selection);
            var toggle=new FrameworkElementFactory(typeof(ToggleButton),"ToggleButton");
            toggle.SetValue(ToggleButton.FocusableProperty,false);
            toggle.SetValue(ToggleButton.BackgroundProperty,Brushes.Transparent);
            toggle.SetValue(ToggleButton.BorderThicknessProperty,new Thickness(0));
            // The default ToggleButton template paints its own chrome and has no
            // reliable arrow when hosted by a hand-built ComboBox template. Keep
            // it transparent so the selection presenter remains visible, while
            // supplying an explicit chevron affordance on the right.
            var toggleTemplate=new ControlTemplate(typeof(ToggleButton));
            var toggleGrid=new FrameworkElementFactory(typeof(Grid));
            var toggleFace=new FrameworkElementFactory(typeof(Border));
            toggleFace.SetValue(Border.BackgroundProperty,Brushes.Transparent);
            toggleFace.SetValue(Border.BorderThicknessProperty,new Thickness(0));
            toggleGrid.AppendChild(toggleFace);
            var chevron=new FrameworkElementFactory(typeof(System.Windows.Shapes.Path),"Chevron");
            chevron.SetValue(System.Windows.Shapes.Path.DataProperty,Geometry.Parse("M 0 0 L 4 4 L 8 0"));
            chevron.SetValue(System.Windows.Shapes.Path.StrokeProperty,new TemplateBindingExtension(Control.ForegroundProperty));
            chevron.SetValue(System.Windows.Shapes.Path.StrokeThicknessProperty,1.5);
            chevron.SetValue(System.Windows.Shapes.Path.FillProperty,Brushes.Transparent);
            chevron.SetValue(FrameworkElement.WidthProperty,8.0);
            chevron.SetValue(FrameworkElement.HeightProperty,5.0);
            chevron.SetValue(FrameworkElement.HorizontalAlignmentProperty,HorizontalAlignment.Right);
            chevron.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Center);
            chevron.SetValue(FrameworkElement.MarginProperty,new Thickness(0,0,8,0));
            chevron.SetValue(UIElement.IsHitTestVisibleProperty,false);
            toggleGrid.AppendChild(chevron);
            toggleTemplate.VisualTree=toggleGrid;
            toggle.SetValue(Control.TemplateProperty,toggleTemplate);
            toggle.SetValue(ToggleButton.IsCheckedProperty,new Binding("IsDropDownOpen") {
                RelativeSource=new RelativeSource(RelativeSourceMode.TemplatedParent),Mode=BindingMode.TwoWay});
            root.AppendChild(toggle);
            var popup=new FrameworkElementFactory(typeof(Popup),"PART_Popup");
            popup.SetValue(Popup.PlacementProperty,PlacementMode.Bottom);
            popup.SetValue(Popup.AllowsTransparencyProperty,true);
            popup.SetValue(Popup.FocusableProperty,false);
            popup.SetValue(Popup.IsOpenProperty,new TemplateBindingExtension(ComboBox.IsDropDownOpenProperty));
            popup.SetValue(Popup.PopupAnimationProperty,PopupAnimation.Fade);
            var dropFrame=new FrameworkElementFactory(typeof(Border));
            dropFrame.SetValue(Border.BackgroundProperty,new TemplateBindingExtension(Control.BackgroundProperty));
            dropFrame.SetValue(Border.BorderBrushProperty,new TemplateBindingExtension(Control.BorderBrushProperty));
            dropFrame.SetValue(Border.BorderThicknessProperty,new Thickness(1));
            dropFrame.SetValue(Border.CornerRadiusProperty,new CornerRadius(radius));
            var scroll=new FrameworkElementFactory(typeof(ScrollViewer));
            scroll.SetValue(ScrollViewer.CanContentScrollProperty,true);
            var items=new FrameworkElementFactory(typeof(ItemsPresenter));
            scroll.AppendChild(items);
            dropFrame.AppendChild(scroll);
            popup.AppendChild(dropFrame);
            root.AppendChild(popup);
            template.VisualTree=root;
            return template;
        }

        Button ComposerLink(string label, Action click) {
            var button=ActionButton(label,click);
            button.Foreground=SystemParameters.HighContrast ? Ink : Accent;
            button.Background=Brushes.Transparent;
            button.BorderThickness=new Thickness(0);
            button.Padding=new Thickness(4);
            button.Margin=new Thickness(8,0,8,0);
            button.Template=ComposerTemplate(typeof(Button),4,false,false);
            return button;
        }

        Button ComposerGlyph(string label, string geometry, Action click) {
            var button=ComposerLink(label,click);
            button.Width=36;
            button.Height=36;
            button.MinWidth=button.MinHeight=0;
            button.Padding=new Thickness(0);
            button.Margin=new Thickness(1,0,1,0);
            button.VerticalAlignment=VerticalAlignment.Center;
            button.HorizontalContentAlignment=HorizontalAlignment.Center;
            button.VerticalContentAlignment=VerticalAlignment.Center;
            button.ToolTip=label;
            button.Foreground=Ink;
            button.Template=ComposerTemplate(typeof(Button),18,false,false);
            var icon=ComposerIcon(geometry,18);
            icon.SetBinding(System.Windows.Shapes.Shape.StrokeProperty,new System.Windows.Data.Binding {
                Source=icon,Path=new PropertyPath(TextBlock.ForegroundProperty)});
            button.Content=icon;
            return button;
        }

        static System.Windows.Shapes.Path ComposerIcon(string geometry,double size) {
            return new System.Windows.Shapes.Path {Data=MaterialIcons.Outline(geometry),Width=size,Height=size,
                Stretch=Stretch.Uniform,StrokeThickness=1.7,StrokeStartLineCap=PenLineCap.Round,
                StrokeEndLineCap=PenLineCap.Round,StrokeLineJoin=PenLineJoin.Round,IsHitTestVisible=false,
                HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center};
        }

        // The round send control carries the glyph alone. Its accessible name stays on the button.
        static DataTemplate ComposerGlyphFace(string geometry) {
            var icon=new FrameworkElementFactory(typeof(System.Windows.Shapes.Path));
            icon.SetValue(System.Windows.Shapes.Path.DataProperty,MaterialIcons.Outline(geometry));
            icon.SetValue(System.Windows.Shapes.Shape.StretchProperty,Stretch.Uniform);
            icon.SetValue(System.Windows.Shapes.Shape.StrokeThicknessProperty,2.2);
            icon.SetValue(System.Windows.Shapes.Shape.StrokeLineJoinProperty,PenLineJoin.Round);
            icon.SetValue(System.Windows.Shapes.Shape.StrokeStartLineCapProperty,PenLineCap.Round);
            icon.SetValue(System.Windows.Shapes.Shape.StrokeEndLineCapProperty,PenLineCap.Round);
            icon.SetBinding(System.Windows.Shapes.Shape.StrokeProperty,new System.Windows.Data.Binding {
                RelativeSource=System.Windows.Data.RelativeSource.Self,Path=new PropertyPath(TextBlock.ForegroundProperty)});
            icon.SetValue(FrameworkElement.WidthProperty,16.0);
            icon.SetValue(FrameworkElement.HeightProperty,16.0);
            icon.SetValue(FrameworkElement.HorizontalAlignmentProperty,HorizontalAlignment.Center);
            icon.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Center);
            return new DataTemplate {VisualTree=icon};
        }

        static DataTemplate ComposerActionFace(string geometry,bool selectionMark=false) {
            var row=new FrameworkElementFactory(typeof(StackPanel));
            row.SetValue(StackPanel.OrientationProperty,Orientation.Horizontal);
            row.SetValue(FrameworkElement.HorizontalAlignmentProperty,HorizontalAlignment.Center);
            var icon=new FrameworkElementFactory(typeof(System.Windows.Shapes.Path),"Icon");
            icon.SetValue(System.Windows.Shapes.Path.DataProperty,MaterialIcons.Outline(geometry));
            icon.SetValue(System.Windows.Shapes.Shape.StretchProperty,Stretch.Uniform);
            icon.SetValue(System.Windows.Shapes.Shape.StrokeThicknessProperty,1.7);
            icon.SetValue(System.Windows.Shapes.Shape.StrokeLineJoinProperty,PenLineJoin.Round);
            icon.SetBinding(System.Windows.Shapes.Shape.StrokeProperty,new System.Windows.Data.Binding {
                RelativeSource=System.Windows.Data.RelativeSource.Self,Path=new PropertyPath(TextBlock.ForegroundProperty)});
            icon.SetValue(FrameworkElement.WidthProperty,15.0);
            icon.SetValue(FrameworkElement.HeightProperty,15.0);
            icon.SetValue(FrameworkElement.MarginProperty,new Thickness(0,0,5,0));
            row.AppendChild(icon);
            var label=new FrameworkElementFactory(typeof(TextBlock));
            label.SetBinding(TextBlock.TextProperty,new System.Windows.Data.Binding());
            row.AppendChild(label);
            var template=new DataTemplate {VisualTree=row};
            if (selectionMark) {
                var uncheckedState=new DataTrigger {Value=false,Binding=new System.Windows.Data.Binding("IsChecked") {
                    RelativeSource=new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.FindAncestor,typeof(CheckBox),1)}};
                uncheckedState.Setters.Add(new Setter(UIElement.VisibilityProperty,Visibility.Collapsed,"Icon"));
                template.Triggers.Add(uncheckedState);
            }
            return template;
        }

        FrameworkElement GroupIcon(Brush stroke) {
            var icon=ComposerIcon(MaterialIcons.Group,18);
            icon.Stroke=stroke;
            return icon;
        }

        ToggleButton ComposerRosterButton(string id) {
            var button=new ToggleButton {Margin=new Thickness(0,2,0,2), Background=Brushes.Transparent, Foreground=Ink,
                BorderBrush=Brushes.Transparent, BorderThickness=new Thickness(1), MinHeight=40,
                Padding=new Thickness(1),Template=ComposerTemplate(typeof(ToggleButton),18,true,false)};
            ComposerId(button,id=="all" ? "SeatAll" : "Seat"+id);
            RoutedEventHandler choose=delegate {
                if (composerSyncingSelection) return;
                // The rail always navigates: a click opens that conversation, even from the office layout.
                if (showingMap) {SetOfficeView(false); SelectConversation(id); return;}
                // A second click on the open conversation keeps it open; the office layout lives behind «Кабінет».
                if (button.IsChecked!=true && ConversationId==id) {SetComposerChecked(button,true); return;}
                string target=button.IsChecked==true || (ConversationId=="all" && id!="all" && !showingMap) ? id : "";
                SetOfficeView(false);
                SelectConversation(target);
                // Nothing selected: show the office layout to pick recipients instead of an empty pane.
                if (target=="") SetOfficeView(true);
            };
            button.Checked+=choose;
            button.Unchecked+=choose;
            Motion.BubbleToggle(button);
            return button;
        }

        // A soft top light gives the flat agent color some depth without changing the color itself.
        static FrameworkElement AvatarFace(TextBlock initial) {
            if (SystemParameters.HighContrast) return initial;
            // Glass bubble: caustic light pooling at the bottom, a bright cap of gloss and a thin white rim.
            var caustic=new RadialGradientBrush(Color.FromArgb(120,255,255,255),Color.FromArgb(0,255,255,255)) {
                Center=new Point(0.5,1),GradientOrigin=new Point(0.5,1.05),RadiusX=0.75,RadiusY=0.6};
            caustic.Freeze();
            var gloss=new LinearGradientBrush(Color.FromArgb(165,255,255,255),Color.FromArgb(10,255,255,255),90);
            gloss.Freeze();
            var rim=new SolidColorBrush(Color.FromArgb(150,255,255,255));
            rim.Freeze();
            var face=new Grid();
            face.RowDefinitions.Add(new RowDefinition {Height=new GridLength(0.5,GridUnitType.Star)});
            face.RowDefinitions.Add(new RowDefinition {Height=new GridLength(0.5,GridUnitType.Star)});
            var lower=new System.Windows.Shapes.Ellipse {Fill=caustic,IsHitTestVisible=false};
            Grid.SetRowSpan(lower,2);
            face.Children.Add(lower);
            var cap=new System.Windows.Shapes.Ellipse {Fill=gloss,IsHitTestVisible=false,Margin=new Thickness(3,1.5,3,0)};
            face.Children.Add(cap);
            var edge=new System.Windows.Shapes.Ellipse {Stroke=rim,StrokeThickness=1,IsHitTestVisible=false};
            Grid.SetRowSpan(edge,2);
            face.Children.Add(edge);
            Grid.SetRowSpan(initial,2);
            initial.VerticalAlignment=VerticalAlignment.Center;
            initial.Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=3,ShadowDepth=1,Opacity=0.35,Color=Color.FromRgb(0x05,0x30,0x60)};
            face.Children.Add(initial);
            return face;
        }

        ComposerSeat AddComposerSeat(string id) {
            var seat=new ComposerSeat {Id=id,Button=ComposerRosterButton(id),Title=ComposerLabel("",Ink),
                Caption=ComposerLabel("",Muted),Unread=ComposerLabel("",Accent)};
            var row=new DockPanel {Margin=new Thickness(6,7,5,7)};
            seat.Initial=ComposerLabel("",OnAccent);
            seat.Initial.FontWeight=FontWeights.SemiBold;
            seat.Initial.HorizontalAlignment=HorizontalAlignment.Center;
            seat.Avatar=MakeAvatar(34,false);
            seat.Color=seat.Avatar.Bubble;
            seat.Avatar.Root.Margin=new Thickness(0,0,6,0);
            row.Children.Add(seat.Avatar.Root);
            seat.Unread.Foreground=Ink;
            seat.Unread.FontSize=11;
            seat.Unread.FontWeight=FontWeights.SemiBold;
            seat.Unread.HorizontalAlignment=HorizontalAlignment.Center;
            var badge=new Border {Child=seat.Unread,Background=AeroTheme.Meadow,CornerRadius=new CornerRadius(9),MinWidth=18,Height=18,
                Padding=new Thickness(5,0,5,0),VerticalAlignment=VerticalAlignment.Center,Visibility=Visibility.Collapsed};
            DockPanel.SetDock(badge,Dock.Right);
            row.Children.Add(badge);
            var labels=new StackPanel();
            seat.Title.FontWeight=FontWeights.SemiBold;
            seat.Title.TextWrapping=TextWrapping.NoWrap;
            seat.Title.TextTrimming=TextTrimming.CharacterEllipsis;
            seat.Caption.TextWrapping=TextWrapping.NoWrap;
            seat.Caption.TextTrimming=TextTrimming.CharacterEllipsis;
            AutomationProperties.SetLabeledBy(seat.Button,seat.Title);
            seat.Caption.FontSize=12;
            labels.Children.Add(seat.Title);
            var statusLine=new DockPanel();
            seat.Presence=new Border {Width=7,Height=7,CornerRadius=new CornerRadius(4),
                BorderThickness=new Thickness(1),Margin=new Thickness(0,0,5,0),VerticalAlignment=VerticalAlignment.Center};
            statusLine.Children.Add(seat.Presence);
            statusLine.Children.Add(seat.Caption);
            labels.Children.Add(statusLine);
            row.Children.Add(labels);
            seat.Button.Content=row;
            composerRoster.Children.Add(seat.Button);
            composerSeats.Add(seat);
            return seat;
        }

        void BuildComposer() {
            composerWindow=MakeWindow("Офісний чат",900,610);
            composerWindow.PreviewKeyDown+=delegate(object s,KeyEventArgs e) {
                if (e.Key==Key.T && (Keyboard.Modifiers&(ModifierKeys.Control|ModifierKeys.Shift))==(ModifierKeys.Control|ModifierKeys.Shift)) {e.Handled=true; ShowSampleToast(); return;}
                if (e.Key==Key.U && (Keyboard.Modifiers&(ModifierKeys.Control|ModifierKeys.Shift))==(ModifierKeys.Control|ModifierKeys.Shift)) {e.Handled=true; ShowSampleUrgent(); return;}
                if (e.Key==Key.P && (Keyboard.Modifiers&(ModifierKeys.Control|ModifierKeys.Shift))==(ModifierKeys.Control|ModifierKeys.Shift)) {e.Handled=true; PlayUploadSent("Звіт.pdf"); return;}
                if (e.Key==Key.D && (Keyboard.Modifiers&(ModifierKeys.Control|ModifierKeys.Shift))==(ModifierKeys.Control|ModifierKeys.Shift)) {e.Handled=true; LiquidDemo(); return;}
                if (e.Key==Key.E && (Keyboard.Modifiers&(ModifierKeys.Control|ModifierKeys.Shift))==(ModifierKeys.Control|ModifierKeys.Shift)) {e.Handled=true; sampleEffect=(sampleEffect+1)%EffectWords.Length; PlayTextEffect(threadLayers,EffectWords[sampleEffect][1]); return;}
                HandleSelectAllKey(e);
            };
            composerWindow.MinWidth=Math.Min(520,SystemParameters.WorkArea.Width);
            composerWindow.MinHeight=Math.Min(380,SystemParameters.WorkArea.Height);
            var root=new Grid {UseLayoutRounding=true,SnapsToDevicePixels=true};
            // Keep artwork visible through the shell; grouped work surfaces carry the contrast.
            var shell=new Grid();
            shell.Children.Add(new Border {Background=Tone("#5E68C1F7",SystemColors.WindowBrush),BorderBrush=opticalEdge,
                BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(20)});
            shell.Children.Add(new Border {Background=AeroTheme.Gloss,Opacity=0.42,
                CornerRadius=new CornerRadius(20,20,10,10),Height=42,VerticalAlignment=VerticalAlignment.Top,
                Margin=new Thickness(2,2,2,0),IsHitTestVisible=false});
            root.Margin=new Thickness(12);
            shell.Children.Add(root);
            AddGreySurface(shell,composerWindow,1);
            AeroTheme.ApplyScrollbars(composerWindow);
            composerWindow.Content=new AeroCaption(composerWindow,shell);
            InitLiquid();
            root.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(1,GridUnitType.Star),MinWidth=164,MaxWidth=224});
            root.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(3,GridUnitType.Star)});
            var rail=new DockPanel {Background=Brushes.Transparent};
            AutomationProperties.SetName(rail,"Навігація розмовами");
            root.Children.Add(new Border {Background=Tone("#B8E8F2F4",SystemColors.WindowBrush),CornerRadius=new CornerRadius(16),Child=rail,
                BorderBrush=opticalEdge,BorderThickness=new Thickness(1),
                Padding=new Thickness(4,7,4,7),Margin=new Thickness(0,0,10,0)});
            var rosterHeader=ComposerLabel("Розмови",Ink);
            rosterHeader.FontSize=19;
            rosterHeader.Margin=new Thickness(12,6,8,10);
            rosterHeader.FontWeight=FontWeights.SemiBold;
            var headerRow=new DockPanel {LastChildFill=true};
            var selfButton=BuildSelfAvatarButton();
            DockPanel.SetDock(selfButton,Dock.Right);
            headerRow.Children.Add(selfButton);
            headerRow.Children.Add(rosterHeader);
            DockPanel.SetDock(headerRow,Dock.Top);
            rail.Children.Add(headerRow);
            broadcast=ActionButton("Кабінет",ToggleOfficeMap);
            ComposerId(broadcast,"NewBroadcast");
            broadcast.Background=AeroTheme.Ice;
            broadcast.BorderBrush=opticalEdge;
            broadcast.BorderThickness=new Thickness(1);
            broadcast.Padding=new Thickness(3);
            broadcast.ContentTemplate=ComposerActionFace(MaterialIcons.Office);
            UpdateBroadcastNavigation();
            broadcast.MinHeight=36;
            broadcast.MinHeight=40;
            broadcast.Margin=new Thickness(5,8,5,2);
            broadcast.ToolTip="Кабінет · вибрати отримувачів на плані";
            DockPanel.SetDock(broadcast,Dock.Bottom);
            // Kept for automation and the map toggle state; the visible entry points are the two chips below.
            var destinations=new StackPanel {Margin=new Thickness(5,0,5,10)};
            DockPanel.SetDock(destinations,Dock.Top);
            rail.Children.Add(destinations);
            var boardRow=new DockPanel();
            destinations.Children.Add(boardRow);
            var quick=new UniformGrid {Rows=1,Columns=2};
            rail.Children.Add(broadcast);
            rail.Children.Add(BuildAiStatsButton());
            rail.Children.Add(BuildAnonymousThreadButton());
            composerAll=ComposerRosterButton("all");
            composerGroupTitle=ComposerLabel("Усі",Ink);
            composerBoardTop=ComposerRosterButton("board");
            ComposerId(composerBoardTop,"SeatBoardTop");
            var boardTitle=ComposerLabel("Табло",Ink);
            var screen=ComposerIcon("M3.5 5 H20.5 V15.5 H3.5 Z M8.5 19.5 H15.5 M12 15.5 V19.5",18);
            screen.Stroke=Accent;
            foreach (var chip in new[] {new {Button=composerAll,Icon=GroupIcon(Accent),Title=composerGroupTitle,Side=new Thickness(0,0,3,0)},
                                         new {Button=composerBoardTop,Icon=(FrameworkElement)screen,Title=boardTitle,Side=new Thickness(3,0,0,0)}}) {
                var face=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center};
                chip.Icon.Width=20; chip.Icon.Height=20; chip.Icon.Margin=new Thickness(0,0,7,0); chip.Icon.VerticalAlignment=VerticalAlignment.Center;
                chip.Title.FontWeight=FontWeights.SemiBold; chip.Title.VerticalAlignment=VerticalAlignment.Center;
                face.Children.Add(chip.Icon); face.Children.Add(chip.Title);
                chip.Button.Content=face; chip.Button.MinHeight=40; chip.Button.Margin=chip.Side;
                chip.Button.Background=AeroTheme.Pearl; chip.Button.BorderBrush=opticalEdge;
                chip.Button.HorizontalContentAlignment=HorizontalAlignment.Center;
                quick.Children.Add(chip.Button);
                quick.SizeChanged+=delegate { chip.Icon.Visibility=quick.ActualWidth<150 ? Visibility.Collapsed : Visibility.Visible; };
            }
            var soundButton=BuildBoardSettings();
            DockPanel.SetDock(soundButton,Dock.Right);
            boardRow.Children.Add(soundButton);
            boardRow.Children.Add(quick);
            destinations.Children.Add(BuildBoardPageLink());
            KeyboardNavigation.SetTabIndex(composerAll,0);
            KeyboardNavigation.SetTabIndex(composerBoardTop,1);
            KeyboardNavigation.SetTabIndex(soundButton,2);
            KeyboardNavigation.SetTabNavigation(boardRow,KeyboardNavigationMode.Local);
            composerRoster=new StackPanel {Margin=new Thickness(4)};
            rail.Children.Add(new ScrollViewer {Content=composerRoster,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled});
            var right=new DockPanel {LastChildFill=true};
            Grid.SetColumn(right,1);
            root.Children.Add(right);
            composerHeading=ComposerLabel("",Ink);
            composerHeading.FontSize=22;
            composerHeading.TextWrapping=TextWrapping.NoWrap;
            composerHeading.TextTrimming=TextTrimming.CharacterEllipsis;
            composerHeading.FontWeight=FontWeights.SemiBold;
            var chatHeader=new DockPanel {Margin=new Thickness(11,9,11,9)};
            ComposerId(chatHeader,"ConversationHeader");
            headerAvatar=new Border {Width=34,Height=34,CornerRadius=new CornerRadius(17),Margin=new Thickness(0,0,8,0)};
            headerInitial=ComposerLabel("",OnAccent);
            headerInitial.HorizontalAlignment=HorizontalAlignment.Center;
            headerGroupIcon=GroupIcon(Accent);
            chatHeader.Children.Add(headerAvatar);
            var headerLabels=new StackPanel();
            headerLabels.Children.Add(composerHeading);
            var headerLine=new DockPanel();
            headerPresence=new Border {Width=7,Height=7,CornerRadius=new CornerRadius(4),BorderThickness=new Thickness(1),
                VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,4,0)};
            headerStatus=ComposerLabel("",Muted);
            headerStatus.FontSize=12;
            headerStatus.TextWrapping=TextWrapping.NoWrap;
            headerStatus.TextTrimming=TextTrimming.CharacterEllipsis;
            headerLine.Children.Add(headerPresence);
            headerLine.Children.Add(headerStatus);
            headerLabels.Children.Add(headerLine);
            InitializeTypingExpiry();
            chatHeader.Children.Add(headerLabels);
            conversationSurface=new DockPanel {LastChildFill=true};
            var headerFrame=new Border {Background=Tone("#D8F1F6F6",SystemColors.ControlBrush),BorderBrush=opticalEdge,
                BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(14),Child=chatHeader,
                Margin=new Thickness(2,2,2,7)};
            DockPanel.SetDock(headerFrame,Dock.Top);
            conversationSurface.Children.Add(headerFrame);
            var page=new StackPanel();
            var bottom=new ScrollViewer {Content=page,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
            composerWindow.SizeChanged+=delegate {bottom.MaxHeight=Math.Max(130,composerWindow.ActualHeight*0.48);};
            var shelf=new Border {Child=bottom,Background=Tone("#DDF4F8F7",SystemColors.WindowBrush),BorderBrush=opticalEdge,
                BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(16),
                Padding=new Thickness(7,5,7,4),Margin=new Thickness(2,0,2,2)};
            DockPanel.SetDock(shelf,Dock.Bottom);
            composerShelf=shelf;
            right.Children.Add(shelf);
            right.Children.Add(BuildDeskActions());
            conversationSurface.Children.Add(BuildConversationPane());
            // The window supplies one continuous wallpaper behind the header, thread and composer.
            threadPane.Background=Brushes.Transparent;
            var views=new Grid();
            views.Children.Add(conversationSurface);
            right.Children.Add(views);
            composerEditor=new StackPanel {Margin=new Thickness(3)};
            page.Children.Add(composerEditor);
            var field=new DockPanel();
            composerFiles=new WrapPanel();
            var fieldLayout=new DockPanel();
            var shelfFiles=new ScrollViewer {Content=composerFiles,MaxHeight=112,
                VerticalScrollBarVisibility=ScrollBarVisibility.Auto,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
            DockPanel.SetDock(shelfFiles,Dock.Top);
            var contextStrip=BuildComposerContextStrip();
            DockPanel.SetDock(contextStrip,Dock.Top);
            fieldLayout.Children.Add(contextStrip);
            fieldLayout.Children.Add(shelfFiles);
            fieldLayout.Children.Add(field);
            var fieldFrame=new Border {Child=fieldLayout,CornerRadius=new CornerRadius(26),Background=Tone("#C9EDF4F2",SystemColors.ControlBrush),
                Padding=new Thickness(14,4,4,4),Margin=new Thickness(4,4,4,3),
                BorderBrush=opticalEdge,BorderThickness=new Thickness(1)};
            // The field and the drop capsule share one slot: while a file is dragged the capsule takes the
            // field's place at the same size, so nothing below or above moves (no layout jumps, no flicker).
            composerFieldSlot=new Grid();
            composerFieldSlot.Children.Add(fieldFrame);
            composerFieldFrame=fieldFrame;
            composerEditor.Children.Add(composerFieldSlot);
            var glyphs=new StackPanel {Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center};
            var glyphIsland=new Border {Child=glyphs,Background=Tone("#AEE0F1F4",SystemColors.WindowBrush),
                BorderBrush=opticalEdge,BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(21),
                Padding=new Thickness(3),Margin=new Thickness(6,0,0,0),VerticalAlignment=VerticalAlignment.Center};
            DockPanel.SetDock(glyphIsland,Dock.Right);
            field.Children.Add(glyphIsland);
            var input=new Grid();
            field.Children.Add(input);
            composerText=new TextBox {AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,MinLines=1,MaxLines=5,
                MaxLength=262144,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,Padding=new Thickness(3,3,3,2),
                Margin=new Thickness(0),BorderThickness=new Thickness(0),Background=Brushes.Transparent,Foreground=Ink,
                VerticalAlignment=VerticalAlignment.Center,FontSize=14};
            ComposerId(composerText,"MessageText");
            AutomationProperties.SetName(composerText,"Повідомлення");
            input.Children.Add(composerText);
            ColorEmojiMirror(composerText,input,Ink);
            composerHint=ComposerLabel("Повідомлення…",Muted);
            composerHint.Margin=new Thickness(5,0,0,0);
            composerHint.VerticalAlignment=VerticalAlignment.Center;
            composerHint.IsHitTestVisible=false;
            input.Children.Add(composerHint);
            BuildDraftPreview();
            composerText.TextChanged += delegate { if (!composerApplying) {ComposerEdited(); PublishTypingPulse(); GreyNoticeTyping();} };
            composerText.PreviewKeyDown += delegate(object sender,KeyEventArgs e) {
                // Enter sends; Shift+Enter breaks the line. Ctrl+Enter still sends for old habits.
                if (e.Key==Key.Enter && (Keyboard.Modifiers==ModifierKeys.None || Keyboard.Modifiers==ModifierKeys.Control)) {
                    e.Handled=true;
                    if (composerSend.IsEnabled) SendComposer();
                } else if (e.Key==Key.Enter && Keyboard.Modifiers==ModifierKeys.Shift) {
                    e.Handled=true;
                    int at=composerText.SelectionStart;
                    composerText.SelectedText=Environment.NewLine;
                    composerText.CaretIndex=at+Environment.NewLine.Length;
                }
            };
            composerWindow.AllowDrop=true;
            DragEventHandler drag=delegate(object sender,DragEventArgs e) {
                if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
                if (RouteDeskDrop(e,false)) return;
                e.Effects=CanEditConversation() && ConversationId!="board" && !composerSelection.ContainsKey("board")
                    ? e.AllowedEffects & DragDropEffects.Copy : DragDropEffects.None;
                var paths=e.Data.GetData(DataFormats.FileDrop) as string[];
                if (composerAttachIndicator!=null && e.Effects==DragDropEffects.Copy && paths!=null && paths.Length>0) {
                    string name=Path.GetFileName(paths[0].TrimEnd(Path.DirectorySeparatorChar,Path.AltDirectorySeparatorChar));
                    if (String.IsNullOrEmpty(name)) name="Вкладення";
                    ShowAttachDock(true);
                    composerDropName.Text=name;
                    bool fresh=composerAttachDock.Visibility!=Visibility.Visible;
                    Point at=e.GetPosition(composerAttachDock);
                    composerNeckTargetC=Math.Max(40,Math.Min(composerAttachDock.ActualWidth-40,at.X));
                    double above=-at.Y;
                    composerNeckTargetH=above>2 ? Math.Min(110,above-2) : 0;
                    if (fresh) { composerNeckC=composerNeckTargetC; composerNeckH=0; }
                    SetDropNear(above<140);
                    LiquidAim(e.GetPosition(liquidLayer),name,above<140);
                }
                e.Handled=true;
            };
            composerWindow.PreviewDragEnter+=drag;
            composerWindow.PreviewDragOver+=drag;
            var leaveDelay=new System.Windows.Threading.DispatcherTimer {Interval=TimeSpan.FromMilliseconds(320)};
            leaveDelay.Tick+=delegate { leaveDelay.Stop(); RestoreAttachmentCapsule(); };
            composerWindow.PreviewDragEnter+=delegate { leaveDelay.Stop(); };
            composerWindow.PreviewDragOver+=delegate { leaveDelay.Stop(); };
            composerWindow.PreviewDragLeave+=delegate {
                leaveDelay.Stop(); leaveDelay.Start();
            };
            composerWindow.PreviewDrop+=delegate(object sender,DragEventArgs e) {
                if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
                if (RouteDeskDrop(e,true)) return;
                drag(sender,e);
                if (e.Effects==DragDropEffects.Copy) {
                    var paths=e.Data.GetData(DataFormats.FileDrop) as string[];
                    AbsorbDrop();
                    if (paths!=null && paths.Length>0) LiquidDropped(paths.Length==1 ? Path.GetFileName(paths[0].TrimEnd('\\','/')) : paths.Length+" файли");
                    if (paths!=null) ChooseComposerSources(paths);
                } else RestoreAttachmentCapsule();
            };


            composerText.GotKeyboardFocus+=delegate {fieldFrame.BorderBrush=Accent;};
            composerText.LostKeyboardFocus+=delegate {fieldFrame.BorderBrush=opticalEdge;};
            composerAttach=ComposerGlyph("Додати файли…",MaterialIcons.Attach,delegate {
                var picker=new OpenFileDialog {Multiselect=true,CheckFileExists=true};
                if (picker.ShowDialog(composerWindow)==true) ChooseComposerSources(picker.FileNames);
                else RestoreAttachmentCapsule();
            });
            ComposerId(composerAttach,"AttachFile");
            AutomationProperties.SetName(composerAttach,"Додати файли або папки");
            glyphs.Children.Add(composerAttach);
            // The file capsule is not a permanent control: it floats up as a bubble only while a file is
            // dragged over the window or waits in the draft, and dissolves again when it is gone.
            composerAttachIndicator=new TransferIndicator(42);
            composerAttachIndicator.Idle();
            var dockGlass=new LinearGradientBrush(Color.FromArgb(235,0xEE,0xF9,0xFF),Color.FromArgb(225,0xBF,0xE6,0xFA),90); dockGlass.Freeze();
            // Drop zone, frame for frame after the reference "Upload Button V2": the field becomes a pill with a white
            // rim, a cloud segment on the left and a hint on the right. Near the file it tints and its outline turns
            // dashed, and a jelly neck grows out of its top edge up to the file, following it. On release the neck
            // sinks back, the document drops into the left segment and the file name replaces the hint.
            composerDropName=new TextBlock {FontSize=16,FontWeight=FontWeights.SemiBold,Foreground=new SolidColorBrush(Color.FromRgb(0x10,0x3A,0x5C)),
                TextTrimming=TextTrimming.CharacterEllipsis,VerticalAlignment=VerticalAlignment.Center,Opacity=0};
            composerDropHint=new TextBlock {Text="Перетягніть файл сюди",FontSize=16,FontWeight=FontWeights.SemiBold,
                Foreground=new SolidColorBrush(Color.FromRgb(0x23,0x4E,0x72)),VerticalAlignment=VerticalAlignment.Center};
            composerDropEdge=new SolidColorBrush(Color.FromRgb(0x9C,0xC6,0xE4));
            composerDropTint=new SolidColorBrush(Color.FromArgb(240,0xEC,0xF3,0xF9));
            var dash=new DoubleCollection(new double[]{2.6,2});
            var dockGrid=new Grid();
            var rim=new Border {CornerRadius=new CornerRadius(30),Background=new SolidColorBrush(Color.FromArgb(235,255,255,255)),
                Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=14,ShadowDepth=2,Opacity=0.16,Color=Color.FromRgb(0x2A,0x5F,0x8C)}};
            dockGrid.Children.Add(rim);
            composerDropInner=new System.Windows.Shapes.Rectangle {RadiusX=25,RadiusY=25,Margin=new Thickness(5),Fill=composerDropTint,Stroke=composerDropEdge,StrokeThickness=1.6};
            dockGrid.Children.Add(composerDropInner);
            var neckLayer=new System.Windows.Controls.Canvas {ClipToBounds=false};
            composerNeckFill=new System.Windows.Shapes.Path {Fill=composerDropTint};
            composerNeckEdge=new System.Windows.Shapes.Path {Stroke=composerDropEdge,StrokeThickness=1.6,StrokeLineJoin=PenLineJoin.Round};
            var neckRim=new System.Windows.Shapes.Path {Stroke=Brushes.White,StrokeThickness=10,StrokeLineJoin=PenLineJoin.Round,Opacity=0.92};
            composerNeckRim=neckRim;
            neckLayer.Children.Add(neckRim); neckLayer.Children.Add(composerNeckFill); neckLayer.Children.Add(composerNeckEdge);
            dockGrid.Children.Add(neckLayer);
            composerCloud=new System.Windows.Shapes.Path {Data=Geometry.Parse("M7 18 A4.5 4.5 0 0 1 6.5 9 A6 6 0 0 1 18 8.5 A4.5 4.5 0 0 1 17.5 18 M12 12 V19 M9.6 14.3 L12 12 L14.4 14.3"),
                Stroke=new SolidColorBrush(Color.FromRgb(0x3E,0x6A,0x8E)),StrokeThickness=1.6,StrokeLineJoin=PenLineJoin.Round,
                StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,Width=22,Height=22,Stretch=Stretch.Uniform};
            composerDoc=new System.Windows.Shapes.Path {Data=Geometry.Parse("M2 0 H11 L16 5 V20 H2 Z M11 0 V5 H16 M5 8 H12 M5 11 H13 M5 14 H10"),
                Stroke=new SolidColorBrush(Color.FromRgb(0x6E,0x9C,0xC2)),Fill=new SolidColorBrush(Color.FromArgb(200,255,255,255)),StrokeThickness=1.2,
                StrokeLineJoin=PenLineJoin.Round,Width=26,Height=32,Stretch=Stretch.Uniform,Opacity=0,RenderTransformOrigin=new Point(0.5,0.5),
                RenderTransform=new TranslateTransform(0,-40)};
            var segGrid=new Grid(); segGrid.Children.Add(composerCloud); segGrid.Children.Add(composerDoc);
            composerDropSeg=new Border {Child=segGrid,Width=62,CornerRadius=new CornerRadius(22,6,6,22),Margin=new Thickness(9),HorizontalAlignment=HorizontalAlignment.Left,
                Background=new SolidColorBrush(Color.FromArgb(120,255,255,255)),ClipToBounds=true};
            dockGrid.Children.Add(composerDropSeg);
            dockGrid.Children.Add(new Border {Width=1.5,Margin=new Thickness(74,12,0,12),HorizontalAlignment=HorizontalAlignment.Left,Background=new SolidColorBrush(Color.FromArgb(90,0x7A,0xA8,0xCC))});
            var texts=new Grid {Margin=new Thickness(92,0,24,0)};
            texts.Children.Add(composerDropHint); texts.Children.Add(composerDropName);
            dockGrid.Children.Add(texts);
            composerAttachDock=new Border {Child=dockGrid,Margin=new Thickness(2,2,2,1),Visibility=Visibility.Collapsed,IsHitTestVisible=false};
            EventHandler follow=delegate {
                if (composerAttachDock.Visibility!=Visibility.Visible) return;
                double nc=composerNeckC+(composerNeckTargetC-composerNeckC)*0.22, nh=composerNeckH+(composerNeckTargetH-composerNeckH)*0.2;
                if (Math.Abs(nc-composerNeckC)<0.05 && Math.Abs(nh-composerNeckH)<0.05 && composerNeckDrawn) return;
                composerNeckC=nc; composerNeckH=nh; composerNeckDrawn=true;
                DrawNeck();
            };
            CompositionTarget.Rendering+=follow;
            composerAttachDock.SetBinding(FrameworkElement.HeightProperty,new Binding("ActualHeight") {Source=composerFieldFrame});
            composerFieldSlot.Children.Add(composerAttachDock);
            dockGrid.Visibility=Visibility.Hidden; // the liquid layer draws the drop zone now
            Popup emojiPicker=null;
            var emojiButton=ComposerGlyph("Емодзі",MaterialIcons.Emoji,delegate {emojiPicker.IsOpen=!emojiPicker.IsOpen;});
            ComposerId(emojiButton,"EmojiPicker");
            emojiPicker=BuildEmojiPicker(emojiButton);
            composerWindow.PreviewMouseDown+=delegate {
                if(emojiPicker.IsOpen && !emojiButton.IsMouseOver) emojiPicker.IsOpen=false;
            };
            composerWindow.Deactivated+=delegate {
                composerWindow.Dispatcher.BeginInvoke(new Action(delegate {
                    if(!composerWindow.IsActive && !emojiPicker.Child.IsKeyboardFocusWithin)
                        emojiPicker.IsOpen=false;
                }),System.Windows.Threading.DispatcherPriority.Input);
            };
            glyphs.Children.Add(emojiButton);
            // GIF: pick an animated GIF; it travels as a file and plays inline in the conversation.
            Popup gifPanel=null;
            var gifButton=ComposerGlyph("GIF",MaterialIcons.Attach,delegate { gifPanel.IsOpen=!gifPanel.IsOpen; });
            gifPanel=BuildGifPanel(gifButton);
            gifButton.Content=new TextBlock {Text="GIF",FontSize=12.5,FontWeight=FontWeights.Bold,Foreground=Tone("#FF2E5E86",SystemColors.ControlTextBrush),
                HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center};
            ComposerId(gifButton,"GifPicker");
            glyphs.Children.Insert(glyphs.Children.IndexOf(emojiButton),gifButton);
            AddMessageFlagButtons(glyphs,glyphs.Children.IndexOf(gifButton));
            composerGlyphs=glyphs;
            var footer=new DockPanel {Margin=new Thickness(3,2,3,0)};
            page.Children.Add(footer);
            composerBoard=new CheckBox {Content="На табло",Foreground=Ink,VerticalAlignment=VerticalAlignment.Center,
                Background=AeroTheme.Pearl,BorderBrush=opticalEdge,BorderThickness=new Thickness(0,1,0,0),MinHeight=32,
                ContentTemplate=ComposerActionFace(MaterialIcons.Check,true),Padding=new Thickness(8,3,8,3),
                Template=ComposerTemplate(typeof(CheckBox),8,true,false),
                Margin=new Thickness(6,0,8,0)};
            ComposerId(composerBoard,"IncludeBoard");
            RoutedEventHandler changeBoard=delegate {
                if (composerSyncingSelection) return;
                if (composerBoard.IsChecked==true) composerSelection["board"]="";
                else composerSelection.Remove("board");
                ComposerEdited();
            };
            composerBoard.Checked+=changeBoard;
            composerBoard.Unchecked+=changeBoard;
            footer.Children.Add(composerBoard);
            composerSend=ActionButton("Надіслати",SendComposer);
            ComposerId(composerSend,"SendMessage");
            AutomationProperties.SetAcceleratorKey(composerSend,"Enter");
            composerSend.Template=ComposerTemplate(typeof(Button),18,false,true);
            composerSend.ContentTemplate=ComposerGlyphFace(MaterialIcons.ArrowUp);
            composerSend.Padding=new Thickness(0);
            composerSend.Width=36;
            composerSend.Height=36;
            composerSend.Margin=new Thickness(3,0,0,0);
            composerSend.VerticalAlignment=VerticalAlignment.Center;
            composerSend.HorizontalContentAlignment=HorizontalAlignment.Center;
            composerSend.VerticalContentAlignment=VerticalAlignment.Center;
            composerSend.ToolTip="Надіслати · Enter (новий рядок · Shift+Enter)";
            composerSend.Background=AeroTheme.Lagoon;
            composerSend.Foreground=OnAccent;
            composerSend.BorderThickness=new Thickness(0);
            glyphs.Children.Add(composerSend);
            composerClear=ComposerLink("Очистити",ClearComposer);
            composerClear.ToolTip="Очистити чернетку";
            AutomationProperties.SetName(composerClear,"Очистити чернетку");
            ComposerId(composerClear,"ClearDraft");
            composerClear.VerticalAlignment=VerticalAlignment.Center;
            DockPanel.SetDock(composerClear,Dock.Right);
            footer.Children.Add(composerClear);
            composerCount=ComposerLabel("",Muted);
            composerCount.FontSize=12;
            DockPanel.SetDock(composerCount,Dock.Right);
            footer.Children.Add(composerCount);
            composerStatus=ComposerLabel("",Muted);
            composerStatus.FontSize=12;
            // An empty status line must not leave a gap under the field.
            System.ComponentModel.DependencyPropertyDescriptor.FromProperty(TextBlock.TextProperty,typeof(TextBlock)).AddValueChanged(composerStatus,delegate {
                composerStatus.Visibility=String.IsNullOrEmpty(composerStatus.Text) ? Visibility.Collapsed : Visibility.Visible; });
            composerStatus.Visibility=Visibility.Collapsed;
            page.Children.Add(composerStatus);
            composerBindingHint=ComposerLabel("",Muted);
            composerBindingHint.Margin=new Thickness(8,0,4,4);
            page.Children.Add(composerBindingHint);
            composerResume=ComposerLink("Повернутися до чернетки",delegate {if (mapSubset) OpenOfficeMap(); else SelectConversation(draftConversation);});
            page.Children.Add(composerResume);
            composerReload=ActionButton("Завантажити чернетку",delegate { LoadComposer(false); });
            composerReload.Template=ComposerTemplate(typeof(Button),16,false,false);
            composerReload.HorizontalAlignment=HorizontalAlignment.Left;
            page.Children.Add(composerReload);
            BuildOfficeMap(footer);
            officeMap.Visibility=Visibility.Collapsed;
            views.Children.Add(officeMap);
            composerDebounce=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(220)};
            composerDebounce.Tick += delegate { composerDebounce.Stop(); FlushComposerEdits(); };
            composerWindow.StateChanged+=delegate { if (composerWindow.WindowState!=WindowState.Minimized) WindowFade.Restore(composerWindow); };
            composerWindow.Closing += delegate(object sender,System.ComponentModel.CancelEventArgs e) {
                if (composerExit) return;
                e.Cancel=true;
                WindowFade.Hide(composerWindow,composerWindow.Hide);
                composerDebounce.Stop();
                FlushComposerEdits();
            };
            UpdateComposerControls();
        }

        public void OpenConversation(string id) {
            if (id=="all" || id=="board" || id==AnonThread || IsPeerId(id)) requestedConversation=id;
            OpenComposer();
            ApplyRequestedConversation();
        }

        void ApplyRequestedConversation() {
            if (composerLoaded && !composerBusy && requestedConversation!=null) {
                string target=requestedConversation;
                requestedConversation=null;
                SetOfficeView(false);
                NavigateConversation(target,false);
            }
        }

        public void OpenComposer() {
            if (composerExit) return;
            if (composerWindow==null) BuildComposer();
            ShowComposerWindow();
        }

        void ShowComposerWindow() {
            if (!composerWindow.IsVisible) Motion.Reveal(composerWindow.Content as FrameworkElement);
            if (composerWindow.IsVisible) BringForward(composerWindow);
            else WindowFade.Show(composerWindow,delegate { composerWindow.Show(); BringForward(composerWindow); });
            if (!composerLoaded) LoadComposer(false);
            else PollComposer();
        }

        public void RecoverConversationDraft(string rawId) {
            Guid parsed;
            if (!Guid.TryParseExact(rawId,"D",out parsed) || composerBusy || composerExit) return;
            if (composerWindow==null) BuildComposer();
            LoadComposer(true,rawId);
        }

        public void RecoverDraft() {
            if (composerWindow==null) BuildComposer();
            composerWindow.Show();
            BringForward(composerWindow);
            if (!composerBusy) LoadComposer(true);
        }

        async void LoadComposer(bool recover,string rawId=null) {
            if (composerBusy || composerExit) return;
            composerBusy=true;
            composerEpoch++;
            UpdateComposerControls();
            try {
                if (!composerLoaded) {
                    var saved=await ComposerWork(delegate { return Call("composer-load"); });
                    ApplyComposerDraft(saved);
                    composerLoaded=true;
                }
                if (recover) {
                    if (HasComposerDraft()) {
                        composerStatus.Text="Спершу завершіть поточну чернетку.";
                    } else {
                        var data=await ComposerWork(delegate { return rawId==null ? Call("composer-recover") : Call("composer-recover-id",rawId); });
                        ApplyComposerDraft(data);
                        composerStatus.Text=String.IsNullOrEmpty(composerDelivery) && String.IsNullOrEmpty(composerOrigin) &&
                            composerText.Text.Length==0 && composerSources.Count==0
                            ? "Немає повідомлень для відновлення." : "Перевірте результати перед повторним надсиланням.";
                    }
                }
            } catch (Exception ex) {
                composerStatus.Text=ex.GetBaseException().Message;
                RestoreAttachmentCapsule();
            }
            finally { composerBusy=false; UpdateComposerControls(); PollComposer(); }
        }

        void ApplyComposerDraft(Dictionary<string,object> data) {
            composerApplying=true;
            try {
                bool draftAnon,draftUrgent; string draftQuote,draftLine,draftForward;
                string draftText=StripContext(StripFlags(Detail(data,"text"),out draftAnon,out draftUrgent),out draftQuote,out draftLine,out draftForward);
                RestoreComposerContext(draftQuote,draftLine,draftForward);
                composerText.Text=draftText.Replace("\r\n","\n").Replace("\n",Environment.NewLine);
                composerSelection.Clear();
                pinnedDesks.Clear();
                foreach (var item in DetailRows(data,"recipients")) {
                    string id=Detail(item,"id"), pin=Detail(item,"fingerprint");
                    if (ValidComposerIdentity(id,pin)) {
                        composerSelection[id]=pin;
                        string slot=Detail(item,"seat");
                        if (slot.Length>0) pinnedDesks[id]=slot;
                    }
                }
                SetBoardSound(composerSelection.ContainsKey("board") ? Detail(data,"board_sound") : defaultBoardSound);
                attentionRecipients.Clear();
                if (composerSelection.ContainsKey("board")) {
                    foreach (var row in DetailRows(data,"attention_recipients")) {
                        string id=Detail(row,"id"), pin=Detail(row,"fingerprint");
                        if (IsPeerId(id) && id!=rosterSelfId && ValidComposerIdentity(id,pin))
                            attentionRecipients[id]=pin;
                    }
                }
                composerSources.Clear();
                composerFiles.Children.Clear();
                var sources=DetailRows(data,"attachments").ToList();
                object legacy;
                if (sources.Count==0 && data.TryGetValue("attachment",out legacy) && legacy is Dictionary<string,object>)
                    sources.Add((Dictionary<string,object>)legacy);
                foreach (var source in sources)
                    AddComposerSource(new ComposerSource {Path=Detail(source,"Path"),Name=Detail(source,"Name"),
                        Kind=Detail(source,"Kind")=="folder" ? "folder" : "file"});
                RestoreAttachmentCapsule();
                composerOrigin=Detail(data,"recovered_id");
                SetComposerDelivery(Detail(data,"delivery_id"));
                if (String.IsNullOrEmpty(composerDelivery)) SetComposerDelivery(composerOrigin);
                composerDirty=false;
                composerVersion++;
                var peers=composerSelection.Keys.Where(id=>id!="board").ToArray();
                string saved=Detail(data,"conversation_id");
                mapSubset=peers.Length>1 && saved!="all";
                draftConversation=(saved=="board" && peers.Length==0 && composerSelection.ContainsKey("board")) || saved=="all" || (peers.Length==1 && saved==peers[0]) ? saved :
                    peers.Length==1 ? peers[0] : "";
                ConversationId=draftConversation;
                if (showingMap) mapExpanded=HasComposerDraft() || composerSelection.Count>0;
            } finally { composerApplying=false; }
        }

        static bool IsPeerId(string id) {
            return id!=null && Regex.IsMatch(id,@"\A[0-9A-F]{8}\z");
        }

        static bool ValidComposerIdentity(string id,string pin) {
            return id=="board" || (Regex.IsMatch(id,@"\A[0-9A-F]{8}\z") && Regex.IsMatch(pin,@"\A[0-9A-F]{64}\z"));
        }

        bool CanSelectSeat(ComposerSeat seat) {
            return composerLoaded && !composerBusy && composerRosterReady && seat.Eligible &&
                !(seat.Id=="board" && composerSources.Count>0) &&
                !(composerOrigin==composerDelivery && composerDelivered.Contains(seat.Id));
        }

        bool HasComposerDraft() {
            return (composerSelection.ContainsKey("board") && BoardSound!=defaultBoardSound) || attentionRecipients.Count>0 || composerText.Text.Length>0 || composerSources.Count>0 || !String.IsNullOrEmpty(composerOrigin);
        }

        bool CanEditConversation() {
            return deskDrop==null && composerLoaded && !composerBusy && (showingMap || (!mapSubset && ConversationId==draftConversation));
        }

        void BindComposerTargets(string id) {
            draftConversation=id;
            attentionRecipients.Clear();
            pinnedDesks.Clear();
            mapSubset=false;
            composerSelection.Clear();
            foreach (var seat in composerSeats)
                if ((seat.Id==id || (id=="all" && seat.Id!="board")) && composerRosterReady && seat.Eligible)
                    composerSelection[seat.Id]=seat.Pin;
        }

        void SelectConversation(string id) {
            NavigateConversation(id,true);
        }

        // Each conversation keeps its own draft: leaving one parks its text and files, opening it brings them back.
        readonly Dictionary<string,string> parkedDrafts=new Dictionary<string,string>(StringComparer.Ordinal);
        const string MapDraftKey="map";

        void ParkDraftFor(string id) {
            if (!HasComposerDraft() || !String.IsNullOrEmpty(composerOrigin)) return;
            string key=mapSubset ? MapDraftKey : draftConversation;
            if (String.IsNullOrEmpty(key) && composerSelection.ContainsKey("board")) key="board";
            if (String.IsNullOrEmpty(key) || key==id) return;
            parkedDrafts[key]=ComposerSnapshot();
            ConversationId=id;
            ResetComposerDraft();
        }

        void RestoreParkedDraft(string key) {
            string json;
            if (HasComposerDraft() || !parkedDrafts.TryGetValue(key,out json)) return;
            parkedDrafts.Remove(key);
            try {
                var data=new JavaScriptSerializer {MaxJsonLength=1<<20}.Deserialize<Dictionary<string,object>>(json);
                ApplyComposerDraft(data);
                composerDirty=true;
            } catch (Exception) {}
        }

        void NavigateConversation(string id,bool explicitSelection) {
            if (composerBusy || !composerLoaded) return;
            ParkDraftFor(id);
            ConversationId=id;
            RestoreParkedDraft(id);
            ConversationId=id;
            bool unaddressed=composerSelection.Count==0 && (draftConversation=="" || draftConversation==id);
            bool alreadyBound=draftConversation==id && composerSelection.Count>0;
            if (!alreadyBound && (!HasComposerDraft() || (explicitSelection && unaddressed))) {
                BindComposerTargets(id);
                ComposerEdited();
            }
            UpdateComposerControls();
            RefreshConversation();
        }

        void SetComposerChecked(ToggleButton button,bool value) {
            composerSyncingSelection=true;
            try {button.IsChecked=value;}
            finally {composerSyncingSelection=false;}
        }

        void UpdateComposerControls() {
            bool editable=CanEditConversation();
            // Drafts are per conversation now, so the composer is never "away" from another chat's draft.
            bool away=false;
            // Background saves briefly set composerBusy; on the layout that must not blink the field disabled.
            composerEditor.IsEnabled=editable || (showingMap && composerLoaded);
            int selected=0;
            var board=composerSeats.FirstOrDefault(s=>s.Id=="board");
            foreach (var seat in composerSeats) {
                string pin;
                if (CanSelectSeat(seat) && composerSelection.TryGetValue(seat.Id,out pin) && pin==seat.Pin) selected++;
                if (seat.Button==null) continue;
                seat.Button.IsEnabled=composerLoaded;
                SetComposerChecked(seat.Button,!showingMap && (ConversationId==seat.Id || (ConversationId=="all" && seat.Id!="board")));
                seat.Button.ToolTip=seat.Button.IsChecked==true ? "Скасувати вибір розмови" : seat.Name+" · "+seat.Id;
            }
            composerAll.IsEnabled=composerLoaded;
            SetComposerChecked(composerAll,!showingMap && ConversationId=="all");
            composerBoardTop.IsEnabled=composerLoaded;
            SetComposerChecked(composerBoardTop,!showingMap && ConversationId=="board");
            UpdateAnonymousThreadButton();
            bool anonymous=ConversationId==AnonThread;
            if (composerLoaded && !composerBusy && !showingMap && String.IsNullOrEmpty(ConversationId) && !HasComposerDraft() && composerSelection.Count==0)
                composerWindow.Dispatcher.BeginInvoke(new Action(delegate {
                    if (!showingMap && String.IsNullOrEmpty(ConversationId)) SetOfficeView(true); }));
            composerAll.ToolTip=composerAll.IsChecked==true ? "Скасувати вибір розмови" : "Групова розмова";
            int groupUnread=ConversationUnreadCount("all");
            composerGroupTitle.Text=groupUnread>0 ? "Усі · "+groupUnread : "Усі";
            AutomationProperties.SetName(composerAll,groupUnread>0 ? "Усі · Непрочитані: "+groupUnread : "Усі");
            SetComposerChecked(composerBoard,composerSelection.ContainsKey("board"));
            composerBoard.Content=String.IsNullOrEmpty(ConversationId) ? "Лише на табло" : "На табло";
            composerBoard.IsEnabled=editable &&
                (composerBoard.IsChecked==true || (board!=null && CanSelectSeat(board)));
            composerClear.IsEnabled=editable && HasComposerDraft();
            composerAttach.IsEnabled=editable && ConversationId!="board" && !composerSelection.ContainsKey("board");
            bool hasFile=composerSources.Count>0;
            string body=composerText.Text.Replace("\r\n","\n");
            // A reply or forward header shares the message's 512 bytes.
            int bytes=Encoding.UTF8.GetByteCount(ContextPrefix()+body);
            composerHint.Visibility=body.Length==0 ? Visibility.Visible : Visibility.Collapsed;
            var current=composerSeats.FirstOrDefault(seat=>seat.Id==ConversationId);
            composerHeading.Text=ConversationId=="all" ? "Усі" : anonymous ? "Анонімні повідомлення" : current!=null ? current.Name :
                String.IsNullOrEmpty(ConversationId) ? (composerBoard.IsChecked==true && !away ? "Табло" : "Оберіть розмову") : ConversationId;
            bool group=ConversationId=="all";
            bool showAvatar=group || anonymous || current!=null;
            headerAvatar.Visibility=showAvatar ? Visibility.Visible : Visibility.Collapsed;
            if (group) {headerAvatar.Background=AeroTheme.Ice; headerAvatar.BorderThickness=new Thickness(0); headerAvatar.Child=headerGroupIcon;}
            else if (anonymous) {headerAvatar.Background=AeroTheme.Ice; headerAvatar.BorderThickness=new Thickness(0); headerAvatar.Child=headerAnonIcon;}
            else {
                if (headerFigure==null) headerFigure=MakeAvatar(34,false);
                PaintAvatar(headerFigure,current!=null ? current.Name : "",current!=null ? current.Hue : null,
                    current!=null ? current.AvatarStyle : "",current!=null ? current.AvatarPalette : "");
                headerFigure.Root.Width=headerFigure.Root.Height=34;
                if (headerAvatar.Child!=headerFigure.Root) {headerAvatar.Child=null; headerAvatar.Child=headerFigure.Root;}
                headerAvatar.Background=Brushes.Transparent;
            }
            SetTyping(FigureOf(headerFigure),RosterActivityFresh && current!=null && current.AiWorking);
            headerInitial.Text=current!=null && current.Initial!=null ? current.Initial.Text : "";
            headerStatus.Text=group ? "Групова розмова" : anonymous ? "Відправників не видно" : current!=null ? PeerCaption(current,DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()) : "";
            headerStatus.Visibility=showAvatar ? Visibility.Visible : Visibility.Collapsed;
            headerPresence.Visibility=current!=null && current.Presence!=null ? Visibility.Visible : Visibility.Collapsed;
            if (headerPresence.Visibility==Visibility.Visible) {
                headerPresence.Background=current.Presence.Background;
                headerPresence.BorderBrush=current.Presence.BorderBrush;
            }
            // Anonymous messages are read here; there is nobody to write back to in this list.
            composerEditor.Visibility=away || anonymous ? Visibility.Collapsed : Visibility.Visible;
            composerShelf.Visibility=anonymous && !showingMap ? Visibility.Collapsed : Visibility.Visible;
            composerSend.Visibility=composerEditor.Visibility;
            composerBoard.Visibility=Visibility.Collapsed; // the "Табло" conversation covers board posts; no extra toggle under the field
            composerClear.Visibility=Visibility.Collapsed; // no "Очистити" link under the field; the draft is cleared by editing or sending
            composerResume.Visibility=away ? Visibility.Visible : Visibility.Collapsed;
            composerCount.Visibility=!away && bytes>=460 ? Visibility.Visible : Visibility.Collapsed;
            composerCount.Text=bytes+" / 512 Б";
            bool boardOnly=ConversationId=="" && composerSelection.Count==1 && composerSelection.ContainsKey("board");
            bool bound=selected>0 && selected==composerSelection.Count &&
                (showingMap || boardOnly || ConversationId=="all" || composerSelection.ContainsKey(ConversationId));
            composerBindingHint.Text=away ? "Чернетка в іншій розмові." :
                editable && HasComposerDraft() && !bound && !String.IsNullOrEmpty(ConversationId) ?
                    "Отримувачі недоступні. Перевірте підключення та прив’язку." : "";
            composerBindingHint.Visibility=composerBindingHint.Text.Length==0 ? Visibility.Collapsed : Visibility.Visible;
            composerSend.IsEnabled=editable && bound && bytes<=512 &&
                !Regex.IsMatch(body,@"[\x00-\x09\x0b-\x1f\x7f]") &&
                (hasFile ? composerSources.All(f=>f.Available) : !String.IsNullOrWhiteSpace(body));
            composerReload.Visibility=!composerLoaded && !composerBusy ? Visibility.Visible : Visibility.Collapsed;
            UpdateMapControls();
            bool hasBoard=composerSelection.ContainsKey("board");
            boardSoundPads.IsEnabled=!hasBoard || editable;
            if (!hasBoard) SetBoardSound(defaultBoardSound);
            UpdateAttentionControls(editable);
        }

        bool EligibleForAttention(ComposerSeat seat) {
            return composerRosterReady && seat.Eligible && IsPeerId(seat.Id) && seat.Id!=rosterSelfId;
        }

        bool MatchesAttentionPin(string id,string pin) {
            return composerSeats.Any(s=>s.Id==id && s.Pin==pin && EligibleForAttention(s));
        }

        void UpdateAttentionControls(bool editable) {
            bool board=composerSelection.ContainsKey("board");
            if (!board) attentionRecipients.Clear();
            if (IsPeerId(rosterSelfId)) attentionRecipients.Remove(rosterSelfId);
            composerAttention.Visibility=board ? Visibility.Visible : Visibility.Collapsed;
            composerAttention.IsEnabled=editable && (attentionRecipients.Count>0 || composerSeats.Any(EligibleForAttention));
            if ((!board || !editable) && attentionMenu!=null) attentionMenu.IsOpen=false;
            composerAttention.Content=attentionRecipients.Count==0 ? "Сповістити…" : "Сповістити… ("+attentionRecipients.Count+")";
            AutomationProperties.SetName(composerAttention,(string)composerAttention.Content);
            if (attentionRecipients.Any(p=>!MatchesAttentionPin(p.Key,p.Value))) {
                composerSend.IsEnabled=false;
                composerBindingHint.Text="Перевірте список сповіщень: отримувач недоступний або його прив’язка змінилася.";
                composerBindingHint.Visibility=Visibility.Visible;
            }
        }

        void OpenAttentionMenu() {
            if (!composerAttention.IsEnabled || !composerSelection.ContainsKey("board")) return;
            attentionMenu=new ContextMenu {PlacementTarget=composerAttention,Placement=PlacementMode.Bottom};
            foreach (var seat in composerSeats.Where(EligibleForAttention)) {
                string id=seat.Id, pin=seat.Pin, selectedPin;
                bool selected=attentionRecipients.TryGetValue(id,out selectedPin);
                var item=new MenuItem {Header=seat.Name,IsCheckable=true,IsChecked=selected && selectedPin==pin,
                    IsEnabled=!selected || selectedPin==pin,StaysOpenOnClick=true};
                ComposerId(item,"BoardAttention_"+id);
                item.Click+=delegate {
                    if (!CanEditConversation() || !composerSelection.ContainsKey("board") || !MatchesAttentionPin(id,pin)) {
                        attentionMenu.IsOpen=false;
                        return;
                    }
                    if (item.IsChecked) attentionRecipients[id]=pin;
                    else attentionRecipients.Remove(id);
                    ComposerEdited();
                };
                attentionMenu.Items.Add(item);
            }
            if (attentionRecipients.Any(p=>!MatchesAttentionPin(p.Key,p.Value))) {
                var remove=new MenuItem {Header="Зняти вибір недоступних отримувачів"};
                remove.Click+=delegate {
                    foreach (var pair in attentionRecipients.ToArray())
                        if (!MatchesAttentionPin(pair.Key,pair.Value)) attentionRecipients.Remove(pair.Key);
                    ComposerEdited();
                };
                attentionMenu.Items.Add(remove);
            }
            attentionMenu.IsOpen=true;
        }

        string ComposerSnapshot(string prefix="") {
            var data=new Dictionary<string,object> {
                {"text",prefix+ContextPrefix()+composerText.Text},{"conversation_id",draftConversation=="" && composerSelection.Count==1 && composerSelection.ContainsKey("board") ? "board" : draftConversation},
                {"recipients",composerSelection.Select(p=>new {id=p.Key,fingerprint=p.Value,seat=pinnedDesks.ContainsKey(p.Key) ? pinnedDesks[p.Key] : null}).ToArray()},
                {"attachments",composerSources.Select(f=>new {f.Path,f.Name,f.Kind}).ToArray()},
                {"recovered_id",composerOrigin},{"delivery_id",composerDelivery}
            };
            if (composerSelection.ContainsKey("board")) data["board_sound"]=BoardSound;
            if (composerSelection.ContainsKey("board") && attentionRecipients.Count>0)
                data["attention_recipients"]=attentionRecipients.Select(p=>new {id=p.Key,fingerprint=p.Value}).ToArray();
            return new JavaScriptSerializer().Serialize(data);
        }

        void ComposerEdited() {
            if (!composerLoaded || composerApplying || composerBusy || composerExit) return;
            composerStatus.Text="";
            composerDirty=true;
            composerVersion++;
            composerDebounce.Stop();
            composerDebounce.Start();
            UpdateComposerControls();
        }

        async void FlushComposerEdits() {
            if (!composerDirty || composerBusy || composerSaving || composerExit) return;
            string json=ComposerSnapshot();
            int version=composerVersion;
            composerSaving=true;
            try {
                await ComposerWork(delegate { return Call("composer-save",json); });
                if (version==composerVersion) composerDirty=false;
            } catch (Exception ex) {
                if (version==composerVersion && !composerCommitPending) composerStatus.Text=ex.GetBaseException().Message;
            } finally {
                composerSaving=false;
                if (version!=composerVersion && composerDirty) FlushComposerEdits();
            }
        }

        public void SaveOnExit() {
            composerExit=true;
            if (composerWindow==null) {
                // A tray-only AirDrop may still be committing its envelope.
                composerTail.GetAwaiter().GetResult();
                return;
            }
            composerDebounce.Stop();
            if (composerLoaded && composerDirty && !composerCommitPending) {
                string json=ComposerSnapshot();
                ComposerWork(delegate { return Call("composer-save",json); });
            }
            composerTail.GetAwaiter().GetResult();
        }

        void RestoreAttachmentCapsule() {
            if (composerAttachIndicator==null) return;
            double wait=(composerDropHold-DateTime.Now).TotalMilliseconds;
            if (wait>0) {
                var later=new System.Windows.Threading.DispatcherTimer {Interval=TimeSpan.FromMilliseconds(wait+10)};
                later.Tick+=delegate { later.Stop(); RestoreAttachmentCapsule(); };
                later.Start(); return;
            }
            ShowAttachDock(false);
            composerNeckTargetH=0;
        }

        // Release: the swell sinks into the pill (the file is "swallowed") and the file name takes the hint's place.
        void AbsorbDrop() {
            if (composerDoc==null) return;
            composerDropHold=DateTime.Now.AddMilliseconds(900);
            composerNeckTargetH=0;
            var d=TimeSpan.FromMilliseconds(240);
            composerCloud.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0,TimeSpan.FromMilliseconds(120)));
            composerDoc.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,d));
            ((TranslateTransform)composerDoc.RenderTransform).BeginAnimation(TranslateTransform.YProperty,
                new DoubleAnimation(-40,0,TimeSpan.FromMilliseconds(420)) {EasingFunction=new BackEase {Amplitude=0.5,EasingMode=EasingMode.EaseOut}});
            composerDropHint.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0,d));
            composerDropName.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,d) {BeginTime=TimeSpan.FromMilliseconds(200)});
            SetDropNear(false);
        }

        void SetDropNear(bool near) {
            if (composerDropInner==null || (near==composerDropNear && composerDropNearSet)) return;
            composerDropNear=near; composerDropNearSet=true;
            var d=TimeSpan.FromMilliseconds(220);
            composerDropTint.BeginAnimation(SolidColorBrush.ColorProperty,new ColorAnimation(near ? Color.FromArgb(245,0xD4,0xEC,0xFC) : Color.FromArgb(240,0xEC,0xF3,0xF9),d));
            composerDropEdge.BeginAnimation(SolidColorBrush.ColorProperty,new ColorAnimation(near ? Color.FromRgb(0x3A,0x9A,0xE0) : Color.FromRgb(0x9C,0xC6,0xE4),d));
            
            composerDropHint.Text=near ? "Відпустіть, щоб прикріпити" : "Перетягніть файл сюди";
        }

        // One closed jelly neck rising from the pill's top edge: concave fillets at its foot, a rounded cap at the file.
        void DrawNeck() {
            double top=5, c=composerNeckC, h=composerNeckH, w=54, f=Math.Min(16,h*0.9+2), r=Math.Min(12,h/2);
            if (h<0.6) { composerNeckFill.Data=null; composerNeckEdge.Data=null; composerNeckRim.Data=null; return; }
            double x0=c-w/2, x1=c+w/2, yt=top-h;
            var edge=new StreamGeometry();
            using (var g=edge.Open()) {
                g.BeginFigure(new Point(x0-f,top),false,false);
                g.QuadraticBezierTo(new Point(x0,top),new Point(x0,Math.Max(yt+r,top-f)),true,true);
                g.LineTo(new Point(x0,yt+r),true,true);
                g.QuadraticBezierTo(new Point(x0,yt),new Point(x0+r,yt),true,true);
                g.LineTo(new Point(x1-r,yt),true,true);
                g.QuadraticBezierTo(new Point(x1,yt),new Point(x1,yt+r),true,true);
                g.LineTo(new Point(x1,Math.Max(yt+r,top-f)),true,true);
                g.QuadraticBezierTo(new Point(x1,top),new Point(x1+f,top),true,true);
            }
            edge.Freeze();
            var fill=new StreamGeometry();
            using (var g=fill.Open()) {
                g.BeginFigure(new Point(x0-f,top+2.5),true,true);
                g.LineTo(new Point(x0-f,top),false,false);
                g.QuadraticBezierTo(new Point(x0,top),new Point(x0,Math.Max(yt+r,top-f)),false,false);
                g.LineTo(new Point(x0,yt+r),false,false);
                g.QuadraticBezierTo(new Point(x0,yt),new Point(x0+r,yt),false,false);
                g.LineTo(new Point(x1-r,yt),false,false);
                g.QuadraticBezierTo(new Point(x1,yt),new Point(x1,yt+r),false,false);
                g.LineTo(new Point(x1,Math.Max(yt+r,top-f)),false,false);
                g.QuadraticBezierTo(new Point(x1,top),new Point(x1+f,top),false,false);
                g.LineTo(new Point(x1+f,top+2.5),false,false);
            }
            fill.Freeze();
            composerNeckRim.Data=edge; composerNeckFill.Data=fill; composerNeckEdge.Data=edge;
            
        }

        void ShowAttachDock(bool show) {
            if (composerAttachDock==null || show==composerAttachShown) return;
            composerAttachShown=show;
            var swap=TimeSpan.FromMilliseconds(180);
            if (show) {
                if (composerAttachDock.Visibility!=Visibility.Visible) { composerAttachDock.Opacity=0; composerAttachDock.Visibility=Visibility.Visible; }
                composerDropHint.BeginAnimation(UIElement.OpacityProperty,null); composerDropHint.Opacity=1;
                composerDropName.BeginAnimation(UIElement.OpacityProperty,null); composerDropName.Opacity=0;
                composerCloud.BeginAnimation(UIElement.OpacityProperty,null); composerCloud.Opacity=1;
                composerDoc.BeginAnimation(UIElement.OpacityProperty,null); composerDoc.Opacity=0;
                composerDropNearSet=false; SetDropNear(false); composerNeckH=0; composerNeckDrawn=false;
                composerAttachDock.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,swap));
                composerFieldFrame.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0,swap));
            } else {
                LiquidHide();
                var fade=new DoubleAnimation(0,swap);
                fade.Completed+=delegate {
                    if (composerAttachShown) return;
                    composerAttachDock.Visibility=Visibility.Collapsed;
                };
                composerAttachDock.BeginAnimation(UIElement.OpacityProperty,fade);
                composerFieldFrame.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,swap));
            }
        }

        void AddComposerSource(ComposerSource source) {
            composerSources.Add(source);
            composerFiles.Children.Add(CreateAttachmentChip(source));
        }

        static void UpdateSourceLabel(ComposerSource source) {
            source.Label.Visibility=source.HasThumbnail && source.Available ? Visibility.Collapsed : Visibility.Visible;
            source.Label.Text=(source.Available ? "" : "Недоступно · ")+
                (source.Kind=="folder" ? "Папка · " : "")+source.Name;
        }

        ComposerSource InspectComposerSource(string path) {
            string full=Path.GetFullPath(path);
            string draft=Path.Combine(Root,"composer-draft.json");
            if (full.StartsWith(@"\\.\",StringComparison.Ordinal) || full.StartsWith(@"\\?\",StringComparison.Ordinal) ||
                String.Equals(full,draft,StringComparison.OrdinalIgnoreCase) ||
                String.Equals(full,draft+".new",StringComparison.OrdinalIgnoreCase))
                throw new IOException("Оберіть інший файл або папку.");
            if (String.Equals(Path.GetPathRoot(full).TrimEnd('\\'),full.TrimEnd('\\'),StringComparison.OrdinalIgnoreCase))
                throw new IOException("Оберіть папку на диску.");
            bool folder=Directory.Exists(full);
            if (!folder && !File.Exists(full)) throw new IOException("Вкладення недоступне: "+path);
            full=full.TrimEnd(Path.DirectorySeparatorChar,Path.AltDirectorySeparatorChar);
            string name=Path.GetFileName(full);
            if (String.IsNullOrEmpty(name)) throw new IOException("Оберіть папку на диску.");
            if (name.Length>120) throw new IOException("Скоротіть назву вкладення до 120 символів.");
            return new ComposerSource {Path=full,Name=name,Kind=folder ? "folder" : "file",Available=true};
        }

        async void ChooseComposerSources(string[] paths) {
            if (!CanEditConversation() || composerExit || ConversationId=="board" || composerSelection.ContainsKey("board")) return;
            composerBusy=true;
            UpdateComposerControls();
            try {
                var sources=await Task.Run(delegate { return paths.Select(InspectComposerSource).ToList(); });
                if (composerExit) return;
                var existing=new HashSet<string>(composerSources.Select(f=>f.Path),StringComparer.OrdinalIgnoreCase);
                foreach (var source in sources)
                    if (existing.Add(source.Path)) AddComposerSource(source);
                RestoreAttachmentCapsule();
                composerStatus.Text="";
                composerBusy=false;
                if (showingMap) ExpandMapEditor(); else composerText.Focus();
                ComposerEdited();
            } catch (Exception ex) { composerStatus.Text=ex.GetBaseException().Message; }
            finally { composerBusy=false; RestoreAttachmentCapsule(); UpdateComposerControls(); FlushComposerEdits(); }
        }

        async void ProbeComposerFile() {
            if (composerProbing || composerSources.Count==0) return;
            var sources=composerSources.ToArray();
            composerProbing=true;
            try {
                var available=await Task.Run(delegate { return sources.Select(f=>f.Kind=="folder"
                    ? Directory.Exists(f.Path) : File.Exists(f.Path)).ToArray(); });
                for (int i=0;i<sources.Length;i++) {
                    if (sources[i].Available==available[i]) continue;
                    sources[i].Available=available[i];
                    UpdateSourceLabel(sources[i]);
                }
            } finally { composerProbing=false; UpdateComposerControls(); }
        }

        async void ClearComposer() {
            if (composerBusy || !composerLoaded) return;
            composerBusy=true;
            composerCommitPending=true;
            composerEpoch++;
            composerDebounce.Stop();
            UpdateComposerControls();
            try {
                await ComposerWork(delegate { return Call("composer-clear"); });
                ResetComposerDraft();
                composerStatus.Text="";
            } catch (Exception ex) { composerStatus.Text=ex.GetBaseException().Message; }
            finally { composerBusy=composerCommitPending=false; UpdateComposerControls(); FlushComposerEdits(); }
        }

        void ResetComposerDraft() {
            composerApplying=true;
            try {
                StopBoardPreview();
                SetBoardSound(defaultBoardSound);
                attentionRecipients.Clear();
                composerText.Clear();
                SetComposerContext("","","",false);
                composerSelection.Clear();
                composerSources.Clear();
                composerFiles.Children.Clear();
                RestoreAttachmentCapsule();
                composerOrigin=null;
                if (showingMap || mapSubset) {
                    pinnedDesks.Clear();
                    ConversationId=draftConversation="";
                    mapSubset=false;
                } else BindComposerTargets(ConversationId);
                composerDirty=false;
                composerVersion++;
            } finally { composerApplying=false; }
        }

        async void SendComposer() {
            if (composerBusy || !composerSend.IsEnabled || composerExit) return;
            string json=ComposerSnapshot(FlagPrefix());
            string sentFiles=composerSources.Count==0 ? null : composerSources.Count==1 ? composerSources[0].Name : composerSources.Count+" файли";
            composerBusy=true;
            composerCommitPending=true;
            composerEpoch++;
            composerDebounce.Stop();
            composerStatus.Text="";
            UpdateComposerControls();
            bool reconcile=false;
            bool snapshotSaved=false;
            try {
                var result=await ComposerWork(delegate {
                    Call("composer-save",json);
                    snapshotSaved=true;
                    return Call("composer-send",json);
                });
                string id=Detail(result,"id");
                Guid parsed;
                if (!Guid.TryParseExact(id,"D",out parsed))
                    throw new InvalidOperationException("Перевірте результат надсилання.");
                if (sentFiles!=null) PlayUploadSent(sentFiles);
                ResetComposerDraft();
                if (composerGlyphs!=null) ResetMessageFlags(composerGlyphs);
                SetComposerDelivery(id);
                composerStatus.Text="";
            } catch (Exception ex) {
                // A lost reply can follow successful publication. Only the durable backend
                // state can say whether this text is still eligible for another send.
                composerStatus.Text=ex.GetBaseException().Message;
                if (snapshotSaved) {
                    composerLoaded=false;
                    composerDirty=false;
                    reconcile=true;
                } else {
                    composerDirty=true;
                }
            }
            try {
                if (reconcile) {
                    var saved=await ComposerWork(delegate { return Call("composer-load"); });
                    ApplyComposerDraft(saved);
                    composerLoaded=true;
                }
            } catch (Exception loadError) { composerStatus.Text=loadError.GetBaseException().Message; }
            finally { composerBusy=composerCommitPending=false; UpdateComposerControls(); PollComposer(); }
        }

        public async void PollComposer() {
            if (composerWindow==null || !composerWindow.IsVisible || composerWindow.WindowState==WindowState.Minimized ||
                !composerLoaded || composerBusy || composerPolling || composerExit) return;
            int epoch=composerEpoch;
            composerPolling=true;
            ApplyRequestedConversation();
            RefreshConversation();
            ProbeComposerFile();
            try {
                var roster=await ComposerWork(delegate { return Call("composer-roster"); });
                if (composerExit || composerBusy || epoch!=composerEpoch) return;
                ApplyComposerRoster(roster);
                if (showingMap && deskDelivery!=null) await PollDeskDelivery();
                string id=composerDelivery;
                if (!String.IsNullOrEmpty(composerOrigin) && id==composerOrigin) {
                    var result=await ComposerWork(delegate { return Call("composer-delivery",id); });
                    if (!composerExit && !composerBusy && epoch==composerEpoch && id==composerDelivery)
                        ApplyComposerReceipts(result);
                }
                if (!composerExit && epoch==composerEpoch) {
                    if (Object.ReferenceEquals(composerStatus.Text,composerPollError)) composerStatus.Text="";
                    composerPollError=null;
                }
            } catch (Exception ex) {
                if (!composerExit && epoch==composerEpoch) {
                    // Background refresh must not replace an actionable send error.
                    if (composerStatus.Text.Length==0 || Object.ReferenceEquals(composerStatus.Text,composerPollError)) {
                        composerPollError=ex.GetBaseException().Message;
                        composerStatus.Text=composerPollError;
                    }
                    if (!String.IsNullOrEmpty(composerOrigin) || !composerRosterReceived) composerRosterReady=false;
                }
            } finally {
                composerPolling=false;
                composerRosterReceived=false;
                UpdateComposerControls();
            }
        }

        string composerPollError;
        bool composerRosterReceived;
        bool composerSyncingSelection;
        string rosterSelfId="";
        List<Dictionary<string,object>> liveComposerRoster=new List<Dictionary<string,object>>();
        List<Dictionary<string,object>> historyComposerRoster=new List<Dictionary<string,object>>();

        void ApplyComposerHistory(IEnumerable<Dictionary<string,object>> conversations) {
            var history=conversations.ToList();
            lastMessages.Clear();
            foreach (var row in history) {
                long timestamp;
                if (Int64.TryParse(Detail(row,"last_message"),out timestamp)) lastMessages[Detail(row,"id")]=timestamp;
            }
            historyComposerRoster=history.Where(row=>IsPeerId(Detail(row,"id")) || Detail(row,"id")=="board").Select(row=>
                new Dictionary<string,object> {
                    {"id",Detail(row,"id")},{"name",Detail(row,"name")},{"color",Detail(row,"color")},
                    {"unread",Detail(row,"unread")},{"status","Не підключено"}
                }).ToList();
            if (composerRoster!=null) UpdateComposerRoster();
        }

        void ApplyComposerRoster(Dictionary<string,object> data) {
            composerRosterReceived=true;
            composerRosterReady=ComposerFlag(data,"ready");
            Int64.TryParse(Detail(data,"activity_expires_ms"),out activityExpiresMs);
            CacheEdgeRoster(data);
            if (data.ContainsKey("self_ai_working")) selfTelemetry=ComposerFlag(data,"self_ai_working");
            else selfTelemetry=IsPeerId(Detail(data,"self_id")) ? (bool?)null : false;
            UpdateLegacyAiWatch();
            ApplyMapRoster(data);
            liveComposerRoster=DetailRows(data,"seats").ToList();
            var selfRow=liveComposerRoster.FirstOrDefault(r=>Detail(r,"id")==Detail(data,"self_id"));
            if (selfRow!=null) UpdateSelfIdentity(Detail(selfRow,"name"),Detail(selfRow,"color"));
            rosterSelfId=Detail(data,"self_id");
            UpdateAiStats();
            UpdateComposerRoster();
            RefreshAvatarActivity();
        }

        void UpdateComposerRoster() {
            var seen=new HashSet<string>(StringComparer.Ordinal);
            foreach (var row in liveComposerRoster.Concat(historyComposerRoster)) {
                string id=Detail(row,"id");
                if ((id!="board" && !IsPeerId(id)) || id==rosterSelfId || !seen.Add(id)) continue;
                var seat=composerSeats.FirstOrDefault(s=>s.Id==id);
                if (seat==null) seat=AddComposerSeat(id);
                if (id=="board") {
                    long timestamp;
                    timestamp=0; seat.Button.Visibility=Visibility.Collapsed; // reachable from the "Табло" chip at the top
                }
                seat.Name=Detail(row,"name");
                if (String.IsNullOrWhiteSpace(seat.Name)) seat.Name=id;
                seat.Pin=Detail(row,"fingerprint");
                seat.Status=Detail(row,"status");
                seat.Eligible=ComposerFlag(row,"enabled") && ValidComposerIdentity(id,seat.Pin);
                if (seat.Button==null) continue;
                seat.Title.Text=seat.Name;
                seat.Initial.Text=System.Globalization.StringInfo.GetNextTextElement(seat.Name.Trim()).ToUpperInvariant();
                bool online=seat.Status=="У мережі";
                object expiry;
                seat.TypingExpiresMs=online && seat.Eligible && IsPeerId(id) &&
                    row.TryGetValue("typing_expires_ms",out expiry) && expiry is long ? (long)expiry : 0;
                seat.Presence.BorderBrush=online ? Accent : Muted;
                seat.Presence.Background=online ? Accent : Brushes.Transparent;
                string color=Detail(row,"color");
                string style=Detail(row,"avatar_style"), palette=Detail(row,"avatar_palette");
                if (seat.Hue!=color || seat.AvatarStyle!=style || seat.AvatarPalette!=palette ||
                    seat.Avatar.Figure.Child==null) {
                    seat.Hue=color;
                    seat.AvatarStyle=style;
                    seat.AvatarPalette=palette;
                    PaintAvatar(seat.Avatar,seat.Name,color,style,palette);
                }
                seat.AiWorking=seat.Eligible && online && ComposerFlag(row,"ai_working");
                SetTyping(FigureOf(seat.Avatar),RosterActivityFresh && seat.AiWorking);
                int unread;
                if (!Int32.TryParse(Detail(row,"unread"),out unread)) unread=ConversationUnreadCount(id);
                string count=unread>0 ? unread.ToString() : "";
                var badge=seat.Unread.Parent as Border;
                if (badge!=null && seat.Unread.Text!=count) {
                    badge.Visibility=unread>0 ? Visibility.Visible : Visibility.Collapsed;
                    if (unread>0) Motion.Appear(badge,0.95,0,2,new Point(0.5,0.5),Motion.Quick,false,false);
                }
                seat.Unread.Text=count;
            }
            foreach (var removed in composerSeats.Where(seat=>!seen.Contains(seat.Id)).ToArray()) {
                SetTyping(FigureOf(removed.Avatar),false);
                if (removed.Button!=null) composerRoster.Children.Remove(removed.Button);
                composerSeats.Remove(removed);
            }
            var buttons=composerSeats.Where(seat=>seat.Button!=null).ToDictionary(seat=>seat.Id,seat=>seat.Button);
            int index=0;
            foreach (var item in buttons.OrderByDescending(entry=>lastMessages.ContainsKey(entry.Key) ? lastMessages[entry.Key] : 0L)
                .ThenBy(entry=>entry.Key,StringComparer.Ordinal)) {
                if (composerRoster.Children[index]!=item.Value) {
                    bool focused=item.Value.IsKeyboardFocused;
                    composerRoster.Children.Remove(item.Value);
                    composerRoster.Children.Insert(index,item.Value);
                    if (focused) item.Value.Focus();
                }
                index++;
            }
            // Pin recipients before text or attachments enter the draft. Polls must never widen a pending send.
            if (!showingMap && composerRosterReady && !HasComposerDraft() && composerSelection.Count==0)
                BindComposerTargets(ConversationId);
            UpdateComposerControls();
            RefreshTypingStatus();
        }

        void SetComposerDelivery(string id) {
            if (id==composerDelivery) return;
            composerDelivery=id;
            composerDelivered.Clear();
        }

        string ComposerTargetName(Dictionary<string,object> row) {
            string id=Detail(row,"id"), name=Detail(row,"name");
            if (name.Length>0 && name!=id) return name;
            var seat=composerSeats.FirstOrDefault(s=>s.Id==id);
            return seat==null ? id : seat.Name;
        }

        static string ComposerReceiptText(Dictionary<string,object> row) {
            string state=Detail(row,"state"), phase=Detail(row,"file_phase");
            string label;
            switch (state) {
                case "delivered": return "✓✓ доставлено";
                case "canceled": case "cancelled": label="скасовано"; break;
                case "failed": label="не доставлено"; break;
                case "uncertain": label="доставку не підтверджено"; break;
                default: label="у черзі"; break;
            }
            if (state=="pending") {
                switch (phase) {
                    case "waiting": label="очікує"; break;
                    case "preparing": label="підготовка"; break;
                    case "paused": label="на паузі"; break;
                    case "verifying": label="перевірка"; break;
                    case "sending": label="надсилання"; break;
                    case "saving": label="очікуємо збереження на ПК"; break;
                    case "receipt": label="отримано підтвердження"; break;
                    case "cancelled": case "canceled": label="скасовано"; break;
                }
            }
            long total, completed;
            if (state=="pending" && phase!="cancelled" && phase!="canceled") label="✓ "+label;
            if (state=="pending" && phase!="cancelled" && phase!="canceled" && Int64.TryParse(Detail(row,"file_total"),out total)) {
                Int64.TryParse(Detail(row,"file_bytes"),out completed);
                object speed;
                double rate=row.TryGetValue("bytes_per_second",out speed) && speed!=null
                    ? Convert.ToDouble(speed,System.Globalization.CultureInfo.InvariantCulture) : 0;
                label+=" · "+FormatTransferProgress(completed,total,rate);
            }
            string error=Detail(row,"file_error");
            if (state!="delivered" && error.Length>0) {
                switch (error) {
                    case "peer-update-required": error="оновіть агент на ПК отримувача й повторіть передачу"; break;
                    case "legacy-unsupported": error="оновіть агент отримувача для передачі папок і кількох файлів"; break;
                    case "invalid-name": error="перевірте назви у папці, до 120 символів кожна"; break;
                    case "unsafe-path": error="у вкладенні є посилання на інший шлях. Виберіть оригінали"; break;
                    case "cloud-offline": error="завантажте всі файли папки на ПК і повторіть надсилання"; break;
                    case "too-many-files": error="розділіть вкладення на частини до 32 768 файлів і папок"; break;
                    case "manifest-too-large": error="список файлів завеликий, надішліть папку частинами"; break;
                    case "invalid-attachment": error="не вдалося перевірити вкладення, додайте його знову"; break;
                    case "invalid-receipt": error="агент отримувача надіслав некоректне підтвердження"; break;
                    case "remote-conflict": error="дані попередньої передачі відрізняються, надішліть файл заново"; break;
                    case "remote-rejected": error="ПК отримувача відхилив вкладення"; break;
                    case "remote-space": error="на ПК отримувача бракує місця"; break;
                    case "remote-integrity": error=state=="pending" ? "контрольна сума не збіглася, повторюємо" : "контрольна сума не збіглася"; break;
                    case "source-changed": error="оригінал змінився, додайте його знову"; break;
                    case "local-source-io": error="перевірте доступ до оригіналу файлу"; break;
                    case "local-busy": error="очікуємо завершення інших передач"; break;
                    case "no-receipt": error="немає підтвердження від отримувача"; break;
                    case "interrupted": error="передача перервалася"; break;
                    case "tls-rejected": case "binding-changed": error="перевірте підключення та ключ отримувача"; break;
                    case "cancelled": error="передачу скасовано"; break;
                    case "peer-offline": error="ПК поза мережею"; break;
                    case "peer-untrusted": error="перевірте прив’язку ПК"; break;
                    case "remote-save-io": error="на ПК не вдалося зберегти файл"; break;
                    case "remote-inbox-full": error="чергу отримувача заповнено"; break;
                    case "remote-dnd": error="отримувач тимчасово вимкнув приймання файлів"; break;
                    case "legacy-manifest": error="для цієї папки потрібно оновити агент отримувача"; break;
                    case "remote-busy": error="ПК отримувача зайнятий"; break;
                    case "connection-lost": error="з’єднання перервано"; break;
                    case "connect-failed": error="немає з’єднання з ПК"; break;
                    default: error="перевірте стан передачі в діагностиці"; break;
                }
                label+=" · "+error;
            }
            return label;
        }

        void ApplyComposerReceipts(Dictionary<string,object> data) {
            if (Detail(data,"id")!=composerDelivery) return;
            composerDelivered.Clear();
            foreach (var target in DetailRows(data,"targets")) {
                if (Detail(target,"state")=="delivered") composerDelivered.Add(Detail(target,"id"));
            }
            if (!String.IsNullOrEmpty(composerOrigin) && composerOrigin==composerDelivery) {
                bool changed=false;
                foreach (string id in composerDelivered) changed=composerSelection.Remove(id) || changed;
                if (changed) ComposerEdited();
            }
            UpdateComposerControls();
        }

    }
}
