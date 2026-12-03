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
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace OfficeChat {
    partial class ChatApp {
        sealed class ComposerSeat {
            public ToggleButton Button;
            public TextBlock Title, Caption, Unread, Initial;
            public Border Color, Presence;
            public string Name, Id = "", Pin = "", Status = "";
            public bool Eligible;
        }

        sealed class ComposerDialogOwner : System.Windows.Forms.IWin32Window {
            public IntPtr Handle {get;set;}
        }

        sealed class ComposerSource {
            public string Path, Name, Kind;
            public bool Available;
            public TextBlock Label;
        }

        readonly List<ComposerSource> composerSources=new List<ComposerSource>();
        StackPanel composerFiles;
        Window composerWindow;
        StackPanel composerEditor;
        DockPanel conversationSurface;
        Border headerAvatar, headerPresence;
        TextBlock headerInitial, headerStatus;
        FrameworkElement headerGroupIcon;
        TextBox composerText;
        TextBlock composerStatus, composerCount, composerHint, composerHeading, composerBindingHint, composerGroupTitle;
        StackPanel composerRoster;
        ToggleButton composerAll;
        CheckBox composerBoard;
        Button composerSend, composerClear, composerAttach, composerFolder, composerResume;
        string activeConversation="";
        public string ConversationId { get {return activeConversation;} private set {activeConversation=value ?? "";} }
        string draftConversation="", requestedConversation;
        Button composerReload, broadcast;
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

        // One border renders each interaction state, keeping desk labels fixed while the outline changes.
        ControlTemplate ComposerTemplate(Type type, double radius, bool desk, bool primary) {
            var template=new ControlTemplate(type);
            var frame=new FrameworkElementFactory(typeof(Border),"Frame");
            frame.SetValue(Border.CornerRadiusProperty,new CornerRadius(radius));
            frame.SetValue(Border.BackgroundProperty,new TemplateBindingExtension(Control.BackgroundProperty));
            frame.SetValue(Border.BorderBrushProperty,new TemplateBindingExtension(Control.BorderBrushProperty));
            frame.SetValue(Border.BorderThicknessProperty,new TemplateBindingExtension(Control.BorderThicknessProperty));
            var panel=new FrameworkElementFactory(typeof(Grid));
            panel.AppendChild(frame);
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
                ? Tone("#FFFFFF",SystemColors.HighlightTextBrush) : Tone("#005149",SystemColors.WindowTextBrush));
            ring.SetValue(FrameworkElement.MarginProperty,new Thickness(2));
            ring.SetValue(UIElement.IsHitTestVisibleProperty,false);
            ring.SetValue(UIElement.VisibilityProperty,Visibility.Hidden);
            panel.AppendChild(ring);
            template.VisualTree=panel;
            var hover=new Trigger {Property=UIElement.IsMouseOverProperty,Value=true};
            hover.Setters.Add(new Setter(Border.BackgroundProperty,
                Tone(primary ? "#005A51" : "#E5F2EF",primary ? SystemColors.HighlightBrush : SystemColors.WindowBrush),"Frame"));
            template.Triggers.Add(hover);
            if (desk) {
                var selected=new Trigger {Property=ToggleButton.IsCheckedProperty,Value=true};
                selected.Setters.Add(new Setter(Border.BackgroundProperty,Tone("#CCE8E2",SystemColors.WindowBrush),"Frame"));
                selected.Setters.Add(new Setter(Border.BorderBrushProperty,Accent,"Frame"));
                selected.Setters.Add(new Setter(Border.BorderThicknessProperty,new Thickness(2),"Frame"));
                template.Triggers.Add(selected);
                var selectedHover=new MultiTrigger();
                selectedHover.Conditions.Add(new Condition(ToggleButton.IsCheckedProperty,true));
                selectedHover.Conditions.Add(new Condition(UIElement.IsMouseOverProperty,true));
                selectedHover.Setters.Add(new Setter(Border.BackgroundProperty,Tone("#BFDCD6",SystemColors.WindowBrush),"Frame"));
                template.Triggers.Add(selectedHover);
            }
            var pressed=new Trigger {Property=ButtonBase.IsPressedProperty,Value=true};
            pressed.Setters.Add(new Setter(Border.BackgroundProperty,Tone(primary ? "#004C44" : "#C8DFDA",
                primary ? SystemColors.HighlightBrush : SystemColors.WindowBrush),"Frame"));
            pressed.Setters.Add(new Setter(Border.BorderBrushProperty,Accent,"Frame"));
            template.Triggers.Add(pressed);
            var focus=new Trigger {Property=UIElement.IsKeyboardFocusedProperty,Value=true};
            focus.Setters.Add(new Setter(UIElement.VisibilityProperty,Visibility.Visible,"FocusRing"));
            template.Triggers.Add(focus);
            var disabled=new Trigger {Property=UIElement.IsEnabledProperty,Value=false};
            disabled.Setters.Add(new Setter(Border.BackgroundProperty,desk ? Canvas :
                radius<=4 ? Brushes.Transparent : Tone("#DFE5E4",SystemColors.ControlBrush),"Frame"));
            if (!desk) disabled.Setters.Add(new Setter(TextBlock.ForegroundProperty,Tone("#54615E",SystemColors.GrayTextBrush),"Face"));
            template.Triggers.Add(disabled);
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
            button.Width=32;
            button.Height=32;
            button.MinWidth=button.MinHeight=0;
            button.Margin=new Thickness(1,0,1,0);
            button.VerticalAlignment=VerticalAlignment.Top;
            button.ToolTip=label;
            var icon=ComposerIcon(geometry,18);
            icon.SetBinding(System.Windows.Shapes.Shape.StrokeProperty,new System.Windows.Data.Binding {
                Source=icon,Path=new PropertyPath(TextBlock.ForegroundProperty)});
            button.Content=icon;
            return button;
        }

        static System.Windows.Shapes.Path ComposerIcon(string geometry,double size) {
            return new System.Windows.Shapes.Path {Data=MaterialIcons.Outline(geometry),Width=size,Height=size,
                Stretch=Stretch.Uniform,StrokeThickness=1.7,StrokeStartLineCap=PenLineCap.Round,
                StrokeEndLineCap=PenLineCap.Round,StrokeLineJoin=PenLineJoin.Round,IsHitTestVisible=false};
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
            var button=new ToggleButton {Margin=new Thickness(0,2,0,2), Background=Surface, Foreground=Ink,
                BorderBrush=Canvas, BorderThickness=new Thickness(1), MinHeight=40,
                Padding=new Thickness(1),Template=ComposerTemplate(typeof(ToggleButton),18,true,false)};
            ComposerId(button,id=="all" ? "SeatAll" : "Seat"+id);
            RoutedEventHandler choose=delegate {
                if (composerSyncingSelection) return;
                string target=button.IsChecked==true ? id : "";
                SetOfficeView(false);
                SelectConversation(target);
            };
            button.Checked+=choose;
            button.Unchecked+=choose;
            return button;
        }

        ComposerSeat AddComposerSeat(string id) {
            var seat=new ComposerSeat {Id=id,Button=ComposerRosterButton(id),Title=ComposerLabel("",Ink),
                Caption=ComposerLabel("",Muted),Unread=ComposerLabel("",Accent)};
            var row=new DockPanel {Margin=new Thickness(8,5,8,5)};
            seat.Initial=ComposerLabel("",OnAccent);
            seat.Initial.FontWeight=FontWeights.SemiBold;
            seat.Initial.HorizontalAlignment=HorizontalAlignment.Center;
            seat.Color=new Border {Width=26, Height=26, CornerRadius=new CornerRadius(13),Child=seat.Initial,
                Margin=new Thickness(0,0,8,0), VerticalAlignment=VerticalAlignment.Center};
            row.Children.Add(seat.Color);
            DockPanel.SetDock(seat.Unread,Dock.Right);
            row.Children.Add(seat.Unread);
            var labels=new StackPanel();
            seat.Title.FontWeight=FontWeights.SemiBold;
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
            composerWindow.MinWidth=Math.Min(520,SystemParameters.WorkArea.Width);
            composerWindow.MinHeight=Math.Min(380,SystemParameters.WorkArea.Height);
            var root=new Grid {Margin=new Thickness(8),UseLayoutRounding=true,SnapsToDevicePixels=true};
            composerWindow.Content=root;
            root.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(1,GridUnitType.Star),MinWidth=152,MaxWidth=228});
            root.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(3,GridUnitType.Star)});
            var rail=new DockPanel();
            AutomationProperties.SetName(rail,"Навігація розмовами");
            root.Children.Add(new Border {Background=Surface,CornerRadius=new CornerRadius(16),Child=rail,
                Padding=new Thickness(2,4,2,4),Margin=new Thickness(0,0,6,0)});
            var rosterHeader=ComposerLabel("Розмови",Ink);
            rosterHeader.Margin=new Thickness(10,8,8,4);
            rosterHeader.FontWeight=FontWeights.SemiBold;
            DockPanel.SetDock(rosterHeader,Dock.Top);
            rail.Children.Add(rosterHeader);
            broadcast=ActionButton("Нова розсилка",OpenOfficeMap);
            ComposerId(broadcast,"NewBroadcast");
            broadcast.Padding=new Thickness(3);
            broadcast.ContentTemplate=ComposerActionFace(MaterialIcons.Network);
            UpdateBroadcastNavigation();
            broadcast.MinHeight=36;
            broadcast.Margin=new Thickness(6,2,6,8);
            DockPanel.SetDock(broadcast,Dock.Top);
            rail.Children.Add(broadcast);
            composerRoster=new StackPanel {Margin=new Thickness(4)};
            rail.Children.Add(new ScrollViewer {Content=composerRoster,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled});
            composerAll=ComposerRosterButton("all");
            composerGroupTitle=ComposerLabel("Усі",Ink);
            var groupRow=new DockPanel {Margin=new Thickness(8,5,8,5)};
            groupRow.Children.Add(new Border {Width=26,Height=26,CornerRadius=new CornerRadius(13),Background=Canvas,
                Margin=new Thickness(0,0,8,0),Child=GroupIcon(Accent)});
            groupRow.Children.Add(composerGroupTitle);
            composerAll.Content=groupRow;
            composerRoster.Children.Add(composerAll);
            var right=new DockPanel();
            Grid.SetColumn(right,1);
            root.Children.Add(right);
            composerHeading=ComposerLabel("",Ink);
            composerHeading.FontSize=18;
            composerHeading.FontWeight=FontWeights.SemiBold;
            var chatHeader=new DockPanel {Margin=new Thickness(10,6,8,8)};
            ComposerId(chatHeader,"ConversationHeader");
            headerAvatar=new Border {Width=34,Height=34,CornerRadius=new CornerRadius(17),Margin=new Thickness(0,0,8,0)};
            headerInitial=ComposerLabel("",OnAccent);
            headerInitial.HorizontalAlignment=HorizontalAlignment.Center;
            headerGroupIcon=GroupIcon(Accent);
            chatHeader.Children.Add(headerAvatar);
            var headerLabels=new StackPanel();
            headerLabels.Children.Add(composerHeading);
            var headerLine=new StackPanel {Orientation=Orientation.Horizontal};
            headerPresence=new Border {Width=7,Height=7,CornerRadius=new CornerRadius(4),BorderThickness=new Thickness(1),
                VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,4,0)};
            headerStatus=ComposerLabel("",Muted);
            headerStatus.FontSize=12;
            headerLine.Children.Add(headerPresence);
            headerLine.Children.Add(headerStatus);
            headerLabels.Children.Add(headerLine);
            chatHeader.Children.Add(headerLabels);
            conversationSurface=new DockPanel();
            DockPanel.SetDock(chatHeader,Dock.Top);
            conversationSurface.Children.Add(chatHeader);
            var page=new StackPanel {Background=Surface};
            var bottom=new ScrollViewer {Content=page,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
            composerWindow.SizeChanged+=delegate {bottom.MaxHeight=Math.Max(130,composerWindow.ActualHeight*0.48);};
            DockPanel.SetDock(bottom,Dock.Bottom);
            right.Children.Add(bottom);
            conversationSurface.Children.Add(BuildConversationPane());
            var views=new Grid();
            views.Children.Add(conversationSurface);
            right.Children.Add(views);
            composerEditor=new StackPanel {Background=Surface,Margin=new Thickness(3)};
            page.Children.Add(composerEditor);
            var field=new DockPanel();
            var fieldFrame=new Border {Child=field,CornerRadius=new CornerRadius(8),Background=Surface,
                Padding=new Thickness(6,3,3,3),Margin=new Thickness(8,4,6,3),
                BorderBrush=Outline,BorderThickness=new Thickness(1)};
            composerEditor.Children.Add(fieldFrame);
            var glyphs=new StackPanel {Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Top};
            DockPanel.SetDock(glyphs,Dock.Right);
            field.Children.Add(glyphs);
            var input=new Grid();
            field.Children.Add(input);
            composerText=new TextBox {AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,MinLines=1,MaxLines=5,
                MaxLength=262144,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,Padding=new Thickness(3,3,3,2),
                Margin=new Thickness(0),BorderThickness=new Thickness(0),Background=Surface,Foreground=Ink,
                VerticalAlignment=VerticalAlignment.Center,FontSize=14};
            ComposerId(composerText,"MessageText");
            AutomationProperties.SetName(composerText,"Повідомлення");
            input.Children.Add(composerText);
            composerHint=ComposerLabel("Повідомлення…",Muted);
            composerHint.Margin=new Thickness(4,0,0,0);
            composerHint.IsHitTestVisible=false;
            input.Children.Add(composerHint);
            composerText.TextChanged += delegate { if (!composerApplying) ComposerEdited(); };
            composerText.PreviewKeyDown += delegate(object sender,KeyEventArgs e) {
                if (e.Key==Key.Enter && Keyboard.Modifiers==ModifierKeys.Control) {
                    e.Handled=true;
                    if (composerSend.IsEnabled) SendComposer();
                }
            };
            composerWindow.AllowDrop=true;
            DragEventHandler drag=delegate(object sender,DragEventArgs e) {
                if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
                e.Effects=CanEditConversation() && ConversationId!="board" && !composerSelection.ContainsKey("board")
                    ? e.AllowedEffects & DragDropEffects.Copy : DragDropEffects.None;
                e.Handled=true;
            };
            composerWindow.PreviewDragEnter+=drag;
            composerWindow.PreviewDragOver+=drag;
            composerWindow.PreviewDrop+=delegate(object sender,DragEventArgs e) {
                if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
                drag(sender,e);
                if (e.Effects==DragDropEffects.Copy) {
                    var paths=e.Data.GetData(DataFormats.FileDrop) as string[];
                    if (paths!=null) ChooseComposerSources(paths);
                }
            };
            composerFiles=new StackPanel {Background=Container};
            composerEditor.Children.Add(new ScrollViewer {Content=composerFiles,MaxHeight=110,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,VerticalScrollBarVisibility=ScrollBarVisibility.Auto});

            composerText.GotKeyboardFocus+=delegate {fieldFrame.BorderBrush=Accent;fieldFrame.BorderThickness=new Thickness(2);fieldFrame.Padding=new Thickness(5,2,2,2);};
            composerText.LostKeyboardFocus+=delegate {fieldFrame.BorderBrush=Outline;fieldFrame.BorderThickness=new Thickness(1);fieldFrame.Padding=new Thickness(6,3,3,3);};
            composerAttach=ComposerGlyph("Додати файли…",MaterialIcons.Attach,delegate {
                var picker=new OpenFileDialog {Multiselect=true,CheckFileExists=true};
                if (picker.ShowDialog(composerWindow)==true) ChooseComposerSources(picker.FileNames);
            });
            ComposerId(composerAttach,"AttachFile");
            glyphs.Children.Add(composerAttach);
            composerFolder=ComposerGlyph("Додати папку…",MaterialIcons.Folder,delegate {
                var owner=new ComposerDialogOwner {Handle=new System.Windows.Interop.WindowInteropHelper(composerWindow).Handle};
                using (var picker=new System.Windows.Forms.FolderBrowserDialog {Description="Оберіть папку",ShowNewFolderButton=false}) {
                    if (picker.ShowDialog(owner)==System.Windows.Forms.DialogResult.OK)
                        ChooseComposerSources(new[] {picker.SelectedPath});
                }
            });
            ComposerId(composerFolder,"AttachFolder");
            glyphs.Children.Add(composerFolder);
            var emojiMenu=new ContextMenu();
            var emojiButton=ComposerGlyph("Емодзі",MaterialIcons.Emoji,
                delegate {emojiMenu.IsOpen=true;});
            emojiMenu.PlacementTarget=emojiButton;
            emojiMenu.Placement=PlacementMode.Bottom;
            foreach (string symbol in new[] {"🙂","👍","✅","👋","❤️","🎉"}) {
                string insert=symbol;
                var item=new MenuItem {Header=insert};
                item.Click+=delegate {
                    int caret=composerText.SelectionStart+insert.Length;
                    composerText.SelectedText=insert;
                    composerText.Select(caret,0);
                    composerText.Focus();
                };
                emojiMenu.Items.Add(item);
            }
            glyphs.Children.Add(emojiButton);
            var footer=new DockPanel {MinHeight=52,Margin=new Thickness(3,3,3,0)};
            page.Children.Add(footer);
            composerBoard=new CheckBox {Content="На табло",Foreground=Ink,VerticalAlignment=VerticalAlignment.Center,
                Background=Surface,BorderBrush=Outline,BorderThickness=new Thickness(1),MinHeight=32,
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
            composerSend.ToolTip="Ctrl+Enter";
            AutomationProperties.SetAcceleratorKey(composerSend,"Ctrl+Enter");
            composerSend.Template=ComposerTemplate(typeof(Button),20,false,true);
            composerSend.ContentTemplate=ComposerActionFace(MaterialIcons.Send);
            composerSend.Padding=new Thickness(4,2,4,2);
            composerSend.Width=100;
            composerSend.Height=36;
            composerSend.Background=Accent;
            composerSend.Foreground=OnAccent;
            composerSend.BorderThickness=new Thickness(0);
            DockPanel.SetDock(composerSend,Dock.Right);
            footer.Children.Add(composerSend);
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
            composerWindow.Closing += delegate(object sender,System.ComponentModel.CancelEventArgs e) {
                if (composerExit) return;
                e.Cancel=true;
                composerWindow.Hide();
                composerDebounce.Stop();
                FlushComposerEdits();
            };
            UpdateComposerControls();
        }

        public void OpenConversation(string id) {
            if (id=="all" || id=="board" || IsPeerId(id)) requestedConversation=id;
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
            composerWindow.Show();
            BringForward(composerWindow);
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
            } catch (Exception ex) { composerStatus.Text=ex.GetBaseException().Message; }
            finally { composerBusy=false; UpdateComposerControls(); PollComposer(); }
        }

        void ApplyComposerDraft(Dictionary<string,object> data) {
            composerApplying=true;
            try {
                composerText.Text=Detail(data,"text").Replace("\r\n","\n").Replace("\n",Environment.NewLine);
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
                composerSources.Clear();
                composerFiles.Children.Clear();
                var sources=DetailRows(data,"attachments").ToList();
                object legacy;
                if (sources.Count==0 && data.TryGetValue("attachment",out legacy) && legacy is Dictionary<string,object>)
                    sources.Add((Dictionary<string,object>)legacy);
                foreach (var source in sources)
                    AddComposerSource(new ComposerSource {Path=Detail(source,"Path"),Name=Detail(source,"Name"),
                        Kind=Detail(source,"Kind")=="folder" ? "folder" : "file"});
                composerOrigin=Detail(data,"recovered_id");
                SetComposerDelivery(Detail(data,"delivery_id"));
                if (String.IsNullOrEmpty(composerDelivery)) SetComposerDelivery(composerOrigin);
                composerDirty=false;
                composerVersion++;
                var peers=composerSelection.Keys.Where(id=>id!="board").ToArray();
                string saved=Detail(data,"conversation_id");
                mapSubset=peers.Length>1 && saved!="all";
                draftConversation=saved=="all" || (peers.Length==1 && saved==peers[0]) ? saved :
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
            return composerText.Text.Length>0 || composerSources.Count>0 || !String.IsNullOrEmpty(composerOrigin);
        }

        bool CanEditConversation() {
            return composerLoaded && !composerBusy && (showingMap || (!mapSubset && ConversationId==draftConversation));
        }

        void BindComposerTargets(string id) {
            draftConversation=id;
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

        void NavigateConversation(string id,bool explicitSelection) {
            if (composerBusy || !composerLoaded) return;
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
            bool away=composerLoaded && !showingMap && (mapSubset || ConversationId!=draftConversation);
            composerEditor.IsEnabled=editable;
            int selected=0;
            var board=composerSeats.FirstOrDefault(s=>s.Id=="board");
            foreach (var seat in composerSeats) {
                string pin;
                if (CanSelectSeat(seat) && composerSelection.TryGetValue(seat.Id,out pin) && pin==seat.Pin) selected++;
                if (seat.Button==null) continue;
                seat.Button.IsEnabled=composerLoaded && !composerBusy;
                SetComposerChecked(seat.Button,!showingMap && ConversationId==seat.Id);
                seat.Button.ToolTip=seat.Button.IsChecked==true ? "Скасувати вибір розмови" : seat.Name+" · "+seat.Id;
            }
            composerAll.IsEnabled=composerLoaded && !composerBusy;
            SetComposerChecked(composerAll,!showingMap && ConversationId=="all");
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
            composerFolder.IsEnabled=composerAttach.IsEnabled;
            string body=composerText.Text.Replace("\r\n","\n");
            int bytes=Encoding.UTF8.GetByteCount(body);
            composerHint.Visibility=body.Length==0 ? Visibility.Visible : Visibility.Collapsed;
            var current=composerSeats.FirstOrDefault(seat=>seat.Id==ConversationId);
            composerHeading.Text=ConversationId=="all" ? "Усі" : current!=null ? current.Name :
                String.IsNullOrEmpty(ConversationId) ? (composerBoard.IsChecked==true && !away ? "Табло" : "Оберіть розмову") : ConversationId;
            bool group=ConversationId=="all";
            bool showAvatar=group || current!=null;
            headerAvatar.Visibility=showAvatar ? Visibility.Visible : Visibility.Collapsed;
            headerAvatar.Background=group ? Canvas : current!=null && current.Color!=null ? current.Color.Background : Accent;
            headerAvatar.Child=group ? headerGroupIcon : headerInitial;
            headerInitial.Text=current!=null && current.Initial!=null ? current.Initial.Text : "";
            headerStatus.Text=group ? "Групова розмова" : current!=null ? current.Status : "";
            headerStatus.Visibility=showAvatar ? Visibility.Visible : Visibility.Collapsed;
            headerPresence.Visibility=current!=null && current.Presence!=null ? Visibility.Visible : Visibility.Collapsed;
            if (headerPresence.Visibility==Visibility.Visible) {
                headerPresence.Background=current.Presence.Background;
                headerPresence.BorderBrush=current.Presence.BorderBrush;
            }
            composerEditor.Visibility=away ? Visibility.Collapsed : Visibility.Visible;
            composerSend.Visibility=composerEditor.Visibility;
            composerBoard.Visibility=ConversationId=="board" ? Visibility.Collapsed : composerEditor.Visibility;
            composerClear.Visibility=composerClear.IsEnabled ? Visibility.Visible : Visibility.Collapsed;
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
        }

        string ComposerSnapshot() {
            var data=new Dictionary<string,object> {
                {"text",composerText.Text},{"conversation_id",draftConversation=="" && composerSelection.Count==1 && composerSelection.ContainsKey("board") ? "board" : draftConversation},
                {"recipients",composerSelection.Select(p=>new {id=p.Key,fingerprint=p.Value,seat=pinnedDesks.ContainsKey(p.Key) ? pinnedDesks[p.Key] : null}).ToArray()},
                {"attachments",composerSources.Select(f=>new {f.Path,f.Name,f.Kind}).ToArray()},
                {"recovered_id",composerOrigin},{"delivery_id",composerDelivery}
            };
            return new JavaScriptSerializer().Serialize(data);
        }

        void ComposerEdited() {
            if (!composerLoaded || composerApplying || composerBusy || composerExit) return;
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
            } catch (Exception ex) { composerStatus.Text=ex.GetBaseException().Message; }
            finally {
                composerSaving=false;
                if (version!=composerVersion && composerDirty) FlushComposerEdits();
            }
        }

        public void SaveOnExit() {
            composerExit=true;
            if (composerWindow==null) return;
            composerDebounce.Stop();
            if (composerLoaded && composerDirty && !composerCommitPending) {
                string json=ComposerSnapshot();
                ComposerWork(delegate { return Call("composer-save",json); });
            }
            composerTail.GetAwaiter().GetResult();
        }

        void AddComposerSource(ComposerSource source) {
            composerSources.Add(source);
            var row=new DockPanel();
            var remove=ComposerGlyph("Прибрати · "+source.Name,MaterialIcons.Close,delegate {
                composerSources.Remove(source);
                composerFiles.Children.Remove(row);
                ComposerEdited();
            });
            DockPanel.SetDock(remove,Dock.Right);
            row.Children.Add(remove);
            source.Label=ComposerLabel("",Muted);
            source.Label.Margin=new Thickness(12,0,4,0);
            source.Label.ToolTip=source.Path;
            UpdateSourceLabel(source);
            row.Children.Add(source.Label);
            composerFiles.Children.Add(row);
        }

        static void UpdateSourceLabel(ComposerSource source) {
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
                composerStatus.Text="";
                composerBusy=false;
                if (showingMap) ExpandMapEditor(); else composerText.Focus();
                ComposerEdited();
            } catch (Exception ex) { composerStatus.Text=ex.GetBaseException().Message; }
            finally { composerBusy=false; UpdateComposerControls(); FlushComposerEdits(); }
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
                composerText.Clear();
                composerSelection.Clear();
                composerSources.Clear();
                composerFiles.Children.Clear();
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
            string json=ComposerSnapshot();
            composerBusy=true;
            composerCommitPending=true;
            composerEpoch++;
            composerDebounce.Stop();
            composerStatus.Text="Додаємо до черги…";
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
                ResetComposerDraft();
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
                string id=composerDelivery;
                if (!String.IsNullOrEmpty(composerOrigin) && id==composerOrigin) {
                    var result=await ComposerWork(delegate { return Call("composer-delivery",id); });
                    if (!composerExit && !composerBusy && epoch==composerEpoch && id==composerDelivery)
                        ApplyComposerReceipts(result);
                }
            } catch (Exception ex) {
                if (!composerExit && epoch==composerEpoch) {
                    composerStatus.Text=ex.GetBaseException().Message;
                    if (!String.IsNullOrEmpty(composerOrigin) || !composerRosterReceived) composerRosterReady=false;
                }
            } finally {
                composerPolling=false;
                composerRosterReceived=false;
                UpdateComposerControls();
            }
        }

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
                    {"unread",Detail(row,"unread")},{"status","Поза мережею"}
                }).ToList();
            if (composerRoster!=null) UpdateComposerRoster();
        }

        void ApplyComposerRoster(Dictionary<string,object> data) {
            composerRosterReceived=true;
            composerRosterReady=ComposerFlag(data,"ready");
            ApplyMapRoster(data);
            liveComposerRoster=DetailRows(data,"seats").ToList();
            rosterSelfId=Detail(data,"self_id");
            UpdateComposerRoster();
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
                    seat.Button.Visibility=(lastMessages.TryGetValue(id,out timestamp) && timestamp>0) || ConversationId==id
                        ? Visibility.Visible : Visibility.Collapsed;
                }
                seat.Name=Detail(row,"name");
                if (String.IsNullOrWhiteSpace(seat.Name)) seat.Name=id;
                seat.Pin=Detail(row,"fingerprint");
                seat.Status=Detail(row,"status");
                seat.Eligible=ComposerFlag(row,"enabled") && ValidComposerIdentity(id,seat.Pin);
                if (seat.Button==null) continue;
                seat.Title.Text=seat.Name;
                seat.Initial.Text=System.Globalization.StringInfo.GetNextTextElement(seat.Name.Trim()).ToUpperInvariant();
                seat.Caption.Text=seat.Status;
                bool online=seat.Status=="У мережі";
                seat.Presence.BorderBrush=online ? Accent : Muted;
                seat.Presence.Background=online ? Accent : Brushes.Transparent;
                string color=Detail(row,"color");
                if (Regex.IsMatch(color,@"^#[a-fA-F0-9]{6}$")) {
                    if (!Equals(seat.Color.Tag,color)) {seat.Color.Background=Tone(color,SystemColors.HighlightBrush); seat.Color.Tag=color;}
                } else {seat.Color.Background=Accent; seat.Color.Tag=null;}
                int unread;
                if (!Int32.TryParse(Detail(row,"unread"),out unread)) unread=ConversationUnreadCount(id);
                seat.Unread.Text=unread>0 ? unread.ToString() : "";
                AutomationProperties.SetName(seat.Button,seat.Name+" · "+seat.Status+
                    (unread>0 ? " · Непрочитані: "+unread : ""));
            }
            foreach (var removed in composerSeats.Where(seat=>!seen.Contains(seat.Id)).ToArray()) {
                if (removed.Button!=null) composerRoster.Children.Remove(removed.Button);
                composerSeats.Remove(removed);
            }
            var buttons=composerSeats.Where(seat=>seat.Button!=null).ToDictionary(seat=>seat.Id,seat=>seat.Button);
            buttons.Add("all",composerAll);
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
                    case "peer-offline": error="ПК поза мережею"; break;
                    case "peer-untrusted": error="перевірте прив’язку ПК"; break;
                    case "remote-save-io": error="на ПК не вдалося зберегти файл"; break;
                    case "remote-inbox-full": error="чергу отримувача заповнено"; break;
                    case "remote-busy": error="ПК отримувача зайнятий"; break;
                    case "connection-lost": error="з’єднання перервано"; break;
                    case "connect-failed": error="немає з’єднання з ПК"; break;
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
