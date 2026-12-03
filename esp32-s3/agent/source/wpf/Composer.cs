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
            public TextBlock Caption;
            public string Name, Id = "", Pin = "", Status = "";
            public bool Eligible;
        }

        sealed class ComposerReceipt {
            public DockPanel Row;
            public TextBlock Label;
            public Button Retry, Cancel;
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
        StackPanel composerEditor, composerReceipts;
        TextBox composerText;
        TextBlock composerStatus, composerCount, composerHint, composerHeading;
        Button composerWrite, composerResults;
        bool composerExpanded;
        Button composerSend, composerClear, composerAttach, composerFolder, composerAll, composerPeersOnly;
        Button composerReload;
        DispatcherTimer composerDebounce;
        readonly List<ComposerSeat> composerSeats = new List<ComposerSeat>();
        readonly Dictionary<string,string> composerSelection = new Dictionary<string,string>(StringComparer.Ordinal);
        readonly Dictionary<string,ComposerReceipt> composerRows = new Dictionary<string,ComposerReceipt>();
        readonly HashSet<string> composerDelivered = new HashSet<string>();
        string composerOrigin, composerDelivery;
        bool composerLoaded, composerBusy, composerPolling, composerRosterReady, composerApplying, composerSyncingSeats;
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
            var face=new FrameworkElementFactory(typeof(ContentPresenter));
            face.SetValue(FrameworkElement.HorizontalAlignmentProperty,HorizontalAlignment.Center);
            face.SetValue(FrameworkElement.VerticalAlignmentProperty,VerticalAlignment.Center);
            frame.AppendChild(face);
            template.VisualTree=frame;
            var hover=new Trigger {Property=UIElement.IsMouseOverProperty,Value=true};
            hover.Setters.Add(new Setter(Border.BackgroundProperty,
                Tone(primary ? "#005A51" : "#E5F2EF",SystemColors.ControlLightBrush),"Frame"));
            template.Triggers.Add(hover);
            if (desk) {
                var selected=new Trigger {Property=ToggleButton.IsCheckedProperty,Value=true};
                selected.Setters.Add(new Setter(Border.BackgroundProperty,Tone("#CCE8E2",SystemColors.ControlLightBrush),"Frame"));
                selected.Setters.Add(new Setter(Border.BorderBrushProperty,Accent,"Frame"));
                selected.Setters.Add(new Setter(Border.BorderThicknessProperty,new Thickness(2),"Frame"));
                template.Triggers.Add(selected);
                var selectedHover=new MultiTrigger();
                selectedHover.Conditions.Add(new Condition(ToggleButton.IsCheckedProperty,true));
                selectedHover.Conditions.Add(new Condition(UIElement.IsMouseOverProperty,true));
                selectedHover.Setters.Add(new Setter(Border.BackgroundProperty,Tone("#BFDCD6",SystemColors.ControlLightBrush),"Frame"));
                template.Triggers.Add(selectedHover);
            }
            var focus=new Trigger {Property=UIElement.IsKeyboardFocusedProperty,Value=true};
            focus.Setters.Add(new Setter(Border.BorderBrushProperty,Accent,"Frame"));
            focus.Setters.Add(new Setter(Border.BorderThicknessProperty,new Thickness(2),"Frame"));
            template.Triggers.Add(focus);
            var disabled=new Trigger {Property=UIElement.IsEnabledProperty,Value=false};
            disabled.Setters.Add(new Setter(Border.BackgroundProperty,desk ? Canvas :
                radius<=4 ? Brushes.Transparent : Tone("#DFE5E4",SystemColors.ControlBrush),"Frame"));
            if (radius<=4) disabled.Setters.Add(new Setter(UIElement.OpacityProperty,0.65));
            if (!desk) disabled.Setters.Add(new Setter(Control.ForegroundProperty,SystemColors.GrayTextBrush));
            template.Triggers.Add(disabled);
            return template;
        }

        Button ComposerLink(string label, Action click) {
            var button=ActionButton(label,click);
            button.Foreground=Accent;
            button.Background=Brushes.Transparent;
            button.BorderThickness=new Thickness(0);
            button.Padding=new Thickness(4);
            button.Margin=new Thickness(8,0,8,0);
            button.Template=ComposerTemplate(typeof(Button),4,false,false);
            return button;
        }

        Button ComposerGlyph(string label, string geometry, Action click) {
            var button=ComposerLink(label,click);
            button.Width=34;
            button.Height=28;
            button.MinWidth=button.MinHeight=0;
            button.Margin=new Thickness(1,0,1,0);
            button.VerticalAlignment=VerticalAlignment.Top;
            button.ToolTip=label;
            button.Content=new System.Windows.Shapes.Path {Data=Geometry.Parse(geometry),Stroke=Accent,
                StrokeThickness=1.25,StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,
                StrokeLineJoin=PenLineJoin.Round,Stretch=Stretch.Uniform,Width=17,Height=17};
            return button;
        }

        void ExpandComposer(bool focus) {
            composerExpanded=true;
            UpdateComposerControls();
            if (focus) composerText.Focus();
        }

        void AddComposerSeat(Grid grid, string name, int column, int row, int columns, int rows) {
            bool board=name=="Табло";
            var button=new ToggleButton {Margin=new Thickness(4),Background=Surface,
                BorderBrush=Tone("#879491",SystemColors.WindowTextBrush),BorderThickness=new Thickness(1),
                Template=ComposerTemplate(typeof(ToggleButton),board ? 20 : 10,true,false),IsEnabled=false};
            if (board) { button.Width=118; button.Height=36; }
            var label=ComposerLabel(name,Ink);
            label.FontSize=14;
            label.FontWeight=FontWeights.Medium;
            var mark=new System.Windows.Shapes.Path {Data=Geometry.Parse("M1,6 L5,10 L13,1"),Stroke=Accent,
                StrokeThickness=2,VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,7,0)};
            mark.SetBinding(UIElement.VisibilityProperty,new System.Windows.Data.Binding("IsChecked") {
                Source=button,Converter=new BooleanToVisibilityConverter()});
            var nameLine=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Center};
            nameLine.Children.Add(mark);
            nameLine.Children.Add(label);
            var detail=ComposerLabel("Поза мережею",Muted);
            detail.FontSize=13;
            detail.Margin=new Thickness(0,2,0,0);
            detail.TextAlignment=TextAlignment.Center;
            var stack=new StackPanel();
            stack.Children.Add(nameLine);
            if (!board) stack.Children.Add(detail);
            button.Content = stack;
            var seat = new ComposerSeat {Name=name, Button=button, Caption=detail};
            composerSeats.Add(seat);
            Grid.SetColumn(button,column);
            Grid.SetRow(button,row);
            Grid.SetColumnSpan(button,columns);
            Grid.SetRowSpan(button,rows);
            grid.Children.Add(button);
            RoutedEventHandler selectionChanged = delegate {
                if (composerSyncingSeats) return;
                if (!CanSelectSeat(seat)) { UpdateComposerControls(); return; }
                if (button.IsChecked == true) composerSelection[seat.Id] = seat.Pin;
                else composerSelection.Remove(seat.Id);
                ComposerEdited();
                if (button.IsChecked == true && !composerExpanded) ExpandComposer(true);
            };
            button.Checked += selectionChanged;
            button.Unchecked += selectionChanged;
        }

        void BuildComposer() {
            composerWindow=MakeWindow("Офісний чат",784,306);
            composerWindow.ResizeMode=ResizeMode.CanMinimize;
            composerWindow.SizeToContent=SizeToContent.Height;
            composerWindow.MaxHeight=SystemParameters.WorkArea.Height;
            // WPF's native frame has a narrower client inset than the old fixed WinForms frame.
            var page=new StackPanel {Margin=new Thickness(17,9,17,16)};
            var scroll=new ScrollViewer {Content=page,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
            composerWindow.Content=scroll;
            var header=new DockPanel {Height=40,Margin=new Thickness(6,0,0,0)};
            page.Children.Add(header);
            var links=new StackPanel {Orientation=Orientation.Horizontal};
            DockPanel.SetDock(links,Dock.Right);
            header.Children.Add(links);
            var journalLink=ComposerLink("Журнал повідомлень",delegate { ShowJournal(); });
            journalLink.Margin=new Thickness(8,0,32,0);
            links.Children.Add(journalLink);
            composerResults=ComposerLink("Результати надсилання",delegate {
                ExpandComposer(false); composerReceipts.BringIntoView();
            });
            links.Children.Add(composerResults);
            links.Children.Add(ComposerLink("Комп’ютери мережі",ShowPeers));
            composerHeading=ComposerLabel("Оберіть отримувачів",Ink);
            composerHeading.FontSize=17;
            composerHeading.FontWeight=FontWeights.SemiBold;
            header.Children.Add(composerHeading);

            var seats=new Grid();
            for (int i=0;i<7;i++)
                seats.ColumnDefinitions.Add(new ColumnDefinition {Width=i==2 || i==5
                    ? new GridLength(20) : new GridLength(1,GridUnitType.Star)});
            seats.RowDefinitions.Add(new RowDefinition());
            seats.RowDefinitions.Add(new RowDefinition());
            AddComposerSeat(seats,"Табло",0,0,2,1);
            AddComposerSeat(seats,"Влад",0,1,1,1);
            AddComposerSeat(seats,"Олексій",1,1,1,1);
            AddComposerSeat(seats,"Нестор",3,0,1,1);
            AddComposerSeat(seats,"Дімасік",4,0,1,1);
            AddComposerSeat(seats,"Саша",3,1,1,1);
            AddComposerSeat(seats,"Микола",4,1,1,1);
            AddComposerSeat(seats,"Олег",6,0,1,2);
            page.Children.Add(new Border {Child=seats,Padding=new Thickness(8),Height=156,Background=Surface});
            composerEditor=new StackPanel {Background=Surface,Margin=new Thickness(3,3,3,2)};
            page.Children.Add(composerEditor);
            var field=new DockPanel {Margin=new Thickness(12,6,8,0)};
            composerEditor.Children.Add(field);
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
                e.Effects=composerLoaded && !composerBusy && !composerSelection.ContainsKey("board")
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
            composerFiles=new StackPanel {Background=Tone("#E4F1EE",SystemColors.ControlBrush)};
            composerEditor.Children.Add(composerFiles);

            var line=new Border {Height=1,Background=Tone("#879491",SystemColors.WindowTextBrush),
                Margin=new Thickness(12,0,8,4)};
            composerText.GotKeyboardFocus+=delegate {line.Height=2;line.Background=Accent;};
            composerText.LostKeyboardFocus+=delegate {line.Height=1;line.Background=Tone("#879491",SystemColors.WindowTextBrush);};
            composerEditor.Children.Add(line);
            composerAttach=ComposerGlyph("Додати файли…","M5,11 L11,3 C14,-1 19,3 16,7 L8,17 C4,22 -2,17 2,12 L10,2 M5,13 L12,4",delegate {
                var picker=new OpenFileDialog {Multiselect=true,CheckFileExists=true};
                if (picker.ShowDialog(composerWindow)==true) ChooseComposerSources(picker.FileNames);
            });
            ComposerId(composerAttach,"AttachFile");
            glyphs.Children.Add(composerAttach);
            composerFolder=ComposerGlyph("Додати папку…","M1,4 L7,4 L9,6 L18,6 L18,16 L1,16 Z",delegate {
                var owner=new ComposerDialogOwner {Handle=new System.Windows.Interop.WindowInteropHelper(composerWindow).Handle};
                using (var picker=new System.Windows.Forms.FolderBrowserDialog {Description="Оберіть папку",ShowNewFolderButton=false}) {
                    if (picker.ShowDialog(owner)==System.Windows.Forms.DialogResult.OK)
                        ChooseComposerSources(new[] {picker.SelectedPath});
                }
            });
            ComposerId(composerFolder,"AttachFolder");
            glyphs.Children.Add(composerFolder);
            var emojiMenu=new ContextMenu();
            var emojiButton=ComposerGlyph("Емодзі","M9,1 A8,8 0 1 1 8.99,1 M5,10 Q9,16 13,10 M6,6 L6.2,6 M12,6 L12.2,6",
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
            var groups=new StackPanel {Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center};
            DockPanel.SetDock(groups,Dock.Left);
            footer.Children.Add(groups);
            composerPeersOnly=ActionButton("Усім",delegate { SelectComposerGroup(false); });
            composerAll=ActionButton("Усім і на табло",delegate { SelectComposerGroup(true); });
            foreach (var chip in new[] {composerPeersOnly,composerAll}) {
                chip.Template=ComposerTemplate(typeof(Button),17.5,false,false);
                chip.Padding=new Thickness(6,2,6,2);
                chip.Width=chip==composerAll ? 134 : 76;
                chip.Height=35;
                chip.Margin=new Thickness(2,0,6,0);
                groups.Children.Add(chip);
            }
            composerSend=ActionButton("Надіслати",SendComposer);
            ComposerId(composerSend,"SendMessage");
            composerSend.ToolTip="Ctrl+Enter";
            composerWrite=ActionButton("Написати",delegate {ExpandComposer(true);});
            foreach (var primary in new[] {composerWrite,composerSend}) {
                primary.Template=ComposerTemplate(typeof(Button),24,false,true);
                primary.Width=132;
                primary.Height=46;
                primary.Background=Accent;
                primary.Foreground=SystemParameters.HighContrast ? SystemColors.HighlightTextBrush : Brushes.White;
                primary.BorderThickness=new Thickness(0);
                DockPanel.SetDock(primary,Dock.Right);
                footer.Children.Add(primary);
            }
            composerClear=ComposerGlyph("Очистити","M3,3 L13,13 M13,3 L3,13",ClearComposer);
            composerClear.VerticalAlignment=VerticalAlignment.Center;
            DockPanel.SetDock(composerClear,Dock.Right);
            footer.Children.Add(composerClear);
            composerCount=ComposerLabel("",Muted);
            composerCount.FontSize=12;
            DockPanel.SetDock(composerCount,Dock.Right);
            footer.Children.Add(composerCount);
            composerStatus=ComposerLabel("",Muted);
            composerStatus.FontSize=12;
            footer.Children.Add(composerStatus);
            composerReload=ActionButton("Завантажити чернетку",delegate { LoadComposer(false); });
            composerReload.HorizontalAlignment=HorizontalAlignment.Left;
            page.Children.Add(composerReload);
            composerReceipts=new StackPanel {Margin=new Thickness(0,8,0,0)};
            page.Children.Add(composerReceipts);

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

        public void OpenComposer() {
            if (composerExit) return;
            if (composerWindow==null) BuildComposer();
            composerWindow.Show();
            BringForward(composerWindow);
            if (!composerLoaded) LoadComposer(false);
            else PollComposer();
        }

        public void RecoverDraft() {
            if (composerWindow==null) BuildComposer();
            composerWindow.Show();
            BringForward(composerWindow);
            if (!composerBusy) LoadComposer(true);
        }

        async void LoadComposer(bool recover) {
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
                    if (composerText.Text.Length>0 || composerSources.Count>0 || composerSelection.Count>0) {
                        composerStatus.Text="Спершу завершіть поточну чернетку.";
                    } else {
                        var data=await ComposerWork(delegate { return Call("composer-recover"); });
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
                foreach (var item in DetailRows(data,"recipients")) {
                    string id=Detail(item,"id"), pin=Detail(item,"fingerprint");
                    if (ValidComposerIdentity(id,pin)) composerSelection[id]=pin;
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
                if (composerText.Text.Length>0 || composerSources.Count>0 || composerSelection.Count>0 || !String.IsNullOrEmpty(composerDelivery)) composerExpanded=true;
            } finally { composerApplying=false; }
        }

        static bool ValidComposerIdentity(string id,string pin) {
            return id=="board" || (Regex.IsMatch(id,@"\A[0-9A-F]{8}\z") && Regex.IsMatch(pin,@"\A[0-9A-F]{64}\z"));
        }

        bool CanSelectSeat(ComposerSeat seat) {
            return composerLoaded && !composerBusy && composerRosterReady && seat.Eligible &&
                !(seat.Id=="board" && composerSources.Count>0) &&
                !(composerOrigin==composerDelivery && composerDelivered.Contains(seat.Id));
        }

        void SelectComposerGroup(bool withBoard) {
            composerSelection.Clear();
            foreach (var seat in composerSeats)
                if (CanSelectSeat(seat) && (withBoard || seat.Id!="board")) composerSelection[seat.Id]=seat.Pin;
            ComposerEdited();
            ExpandComposer(true);
        }

        void UpdateComposerControls() {
            bool editable=composerLoaded && !composerBusy;
            composerEditor.IsEnabled=editable;
            bool anyPeer=false, anySeat=false;
            int selected=0;
            composerSyncingSeats=true;
            try { foreach (var seat in composerSeats) {
                bool available=CanSelectSeat(seat);
                string pin;
                bool chosen=available && composerSelection.TryGetValue(seat.Id,out pin) && pin==seat.Pin;
                seat.Button.IsEnabled=available;
                seat.Button.IsChecked=chosen;
                if (available) { anySeat=true; if (seat.Id!="board") anyPeer=true; }
                if (chosen) selected++;
            } } finally { composerSyncingSeats=false; }
            composerPeersOnly.IsEnabled=anyPeer;
            composerAll.IsEnabled=anySeat && composerSources.Count==0;
            composerClear.IsEnabled=editable && (composerText.Text.Length>0 || composerSources.Count>0 ||
                composerSelection.Count>0 || !String.IsNullOrEmpty(composerOrigin));
            composerAttach.IsEnabled=editable && !composerSelection.ContainsKey("board");
            bool hasFile=composerSources.Count>0;
            composerFolder.IsEnabled=composerAttach.IsEnabled;
            string body=composerText.Text.Replace("\r\n","\n");
            int bytes=Encoding.UTF8.GetByteCount(body);
            composerHint.Visibility=body.Length==0 ? Visibility.Visible : Visibility.Collapsed;
            composerHeading.Text=composerRosterReady ? "Оберіть отримувачів" : "Очікуємо список учасників";
            composerEditor.Visibility=composerExpanded ? Visibility.Visible : Visibility.Collapsed;
            composerSend.Visibility=composerEditor.Visibility;
            composerWrite.Visibility=composerExpanded ? Visibility.Collapsed : Visibility.Visible;
            composerWrite.IsEnabled=editable;
            composerClear.Visibility=composerExpanded && composerClear.IsEnabled ? Visibility.Visible : Visibility.Collapsed;
            composerReceipts.Visibility=composerExpanded && composerRows.Count>0 ? Visibility.Visible : Visibility.Collapsed;
            composerResults.Visibility=String.IsNullOrEmpty(composerDelivery) ? Visibility.Collapsed : Visibility.Visible;
            composerCount.Visibility=composerExpanded && bytes>=460 ? Visibility.Visible : Visibility.Collapsed;
            composerCount.Text=bytes+" / 512 Б";
            composerSend.IsEnabled=editable && selected>0 && selected==composerSelection.Count && bytes<=512 &&
                !Regex.IsMatch(body,@"[\x00-\x09\x0b-\x1f\x7f]") &&
                (hasFile ? composerSources.All(f=>f.Available) : !String.IsNullOrWhiteSpace(body));
            composerReload.Visibility=!composerLoaded && !composerBusy ? Visibility.Visible : Visibility.Collapsed;
        }

        string ComposerSnapshot() {
            var data=new Dictionary<string,object> {
                {"text",composerText.Text},
                {"recipients",composerSelection.Select(p=>new {id=p.Key,fingerprint=p.Value}).ToArray()},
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
            var remove=ComposerGlyph("Прибрати · "+source.Name,"M3,3 L13,13 M13,3 L3,13",delegate {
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
            if (composerBusy || !composerLoaded || composerExit || composerSelection.ContainsKey("board")) return;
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
                ExpandComposer(true);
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
                composerStatus.Text="Повідомлення в черзі.";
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
            ProbeComposerFile();
            try {
                var roster=await ComposerWork(delegate { return Call("composer-roster"); });
                if (composerExit || composerBusy || epoch!=composerEpoch) return;
                ApplyComposerRoster(roster);
                string id=composerDelivery;
                if (!String.IsNullOrEmpty(id)) {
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
        void ApplyComposerRoster(Dictionary<string,object> data) {
            composerRosterReceived=true;
            composerRosterReady=ComposerFlag(data,"ready");
            var members=DetailRows(data,"seats").ToList();
            foreach (var seat in composerSeats) {
                var row=members.FirstOrDefault(r=>Detail(r,"name")==seat.Name);
                seat.Id=Detail(row,"id");
                seat.Pin=Detail(row,"fingerprint");
                seat.Status=Detail(row,"status");
                seat.Eligible=row!=null && ComposerFlag(row,"enabled") && ValidComposerIdentity(seat.Id,seat.Pin);
                seat.Caption.Text=String.IsNullOrEmpty(seat.Status) ? "Поза мережею" : seat.Status;
                ComposerId(seat.Button,String.IsNullOrEmpty(seat.Id) ? "" : "Seat"+seat.Id);
                AutomationProperties.SetName(seat.Button,seat.Name+" · "+seat.Caption.Text);
            }
            if (composerRosterReady) {
                var invalid=composerSelection.Where(p=>!composerSeats.Any(s=>s.Eligible && s.Id==p.Key && s.Pin==p.Value) ||
                    (p.Key=="board" && composerSources.Count>0)).Select(p=>p.Key).ToArray();
                if (invalid.Length>0) {
                    foreach (string id in invalid) composerSelection.Remove(id);
                    composerStatus.Text="Вибір отримувачів змінився. Перевірте його перед надсиланням.";
                    ComposerEdited();
                }
            }
            UpdateComposerControls();
        }

        void SetComposerDelivery(string id) {
            if (id==composerDelivery) return;
            composerDelivery=id;
            composerDelivered.Clear();
            composerRows.Clear();
            composerReceipts.Children.Clear();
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
                case "delivered": label="доставлено"; break;
                case "canceled": case "cancelled": label="скасовано"; break;
                case "failed": label="не доставлено"; break;
                case "uncertain": label="доставку не підтверджено"; break;
                default: label="очікує"; break;
            }
            if (state!="failed" && state!="cancelled" && state!="canceled" && state!="delivered") {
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
            if (Int64.TryParse(Detail(row,"file_total"),out total)) {
                Int64.TryParse(Detail(row,"file_bytes"),out completed);
                object speed;
                double rate=row.TryGetValue("bytes_per_second",out speed) && speed!=null
                    ? Convert.ToDouble(speed,System.Globalization.CultureInfo.InvariantCulture) : 0;
                label+=" · "+FormatTransferProgress(completed,total,rate);
            }
            string error=Detail(row,"file_error");
            if (state!="delivered" && error.Length>0) {
                switch (error) {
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
            var active=new HashSet<string>();
            composerDelivered.Clear();
            foreach (var target in DetailRows(data,"targets")) {
                string id=Detail(target,"id");
                if (id.Length==0 || !active.Add(id)) continue;
                if (Detail(target,"state")=="delivered") composerDelivered.Add(id);
                ComposerReceipt receipt;
                if (!composerRows.TryGetValue(id,out receipt)) {
                    receipt=new ComposerReceipt {Row=new DockPanel(),Label=ComposerLabel("",Ink)};
                    receipt.Retry=ActionButton("Повторити",delegate { RetryComposer(id); });
                    DockPanel.SetDock(receipt.Retry,Dock.Right);
                    receipt.Row.Children.Add(receipt.Retry);
                    receipt.Cancel=ActionButton("Скасувати",delegate { CancelComposerTransfer(id); });
                    DockPanel.SetDock(receipt.Cancel,Dock.Right);
                    receipt.Row.Children.Add(receipt.Cancel);
                    receipt.Row.Children.Add(receipt.Label);
                    composerReceipts.Children.Add(receipt.Row);
                    composerRows[id]=receipt;
                }
                receipt.Label.Text=ComposerTargetName(target)+" — "+ComposerReceiptText(target);
                receipt.Retry.Visibility=ComposerFlag(target,"can_retry") ? Visibility.Visible : Visibility.Collapsed;
                receipt.Cancel.Visibility=ComposerFlag(target,"can_cancel") ? Visibility.Visible : Visibility.Collapsed;
                AutomationProperties.SetName(receipt.Cancel,"Скасувати · "+ComposerTargetName(target));
                ComposerId(receipt.Cancel,"CancelTransfer"+id);
                AutomationProperties.SetName(receipt.Retry,"Повторити · "+ComposerTargetName(target));
            }
            foreach (string old in composerRows.Keys.Where(id=>!active.Contains(id)).ToArray()) {
                composerReceipts.Children.Remove(composerRows[old].Row);
                composerRows.Remove(old);
            }
            if (!String.IsNullOrEmpty(composerOrigin) && composerOrigin==composerDelivery) {
                bool changed=false;
                foreach (string id in composerDelivered) changed=composerSelection.Remove(id) || changed;
                if (changed) ComposerEdited();
            }
            UpdateComposerControls();
        }

        async void CancelComposerTransfer(string target) {
            string id=composerDelivery;
            ComposerReceipt row;
            if (String.IsNullOrEmpty(id) || !composerRows.TryGetValue(target,out row) || !row.Cancel.IsEnabled) return;
            row.Cancel.IsEnabled=false;
            try {
                await ComposerWork(delegate { return Call("composer-cancel",id,target); });
                if (id==composerDelivery) composerStatus.Text="Запит на скасування надіслано.";
            } catch (Exception ex) { if (id==composerDelivery) composerStatus.Text=ex.GetBaseException().Message; }
            finally { row.Cancel.IsEnabled=true; PollComposer(); }
        }

        readonly HashSet<string> composerRetries=new HashSet<string>();
        async void RetryComposer(string target) {
            string id=composerDelivery;
            string key=id+"/"+target;
            if (String.IsNullOrEmpty(id) || !composerRetries.Add(key)) return;
            ComposerReceipt row=composerRows[target];
            row.Retry.IsEnabled=false;
            try {
                await ComposerWork(delegate { return Call("composer-retry",id,target); });
                composerStatus.Text="Повторне надсилання в черзі.";
            } catch (Exception ex) { composerStatus.Text=ex.GetBaseException().Message; }
            finally {
                composerRetries.Remove(key);
                row.Retry.IsEnabled=true;
                PollComposer();
            }
        }
    }
}
