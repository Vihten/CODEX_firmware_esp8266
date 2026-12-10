using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace OfficeChat {
    partial class ChatApp {
        static Brush Tone(string hex, Brush contrast) {
            if (SystemParameters.HighContrast) return contrast;
            var brush = (SolidColorBrush)new BrushConverter().ConvertFromString(hex);
            brush.Freeze();
            return brush;
        }
        readonly Brush Ink = Tone("#102F48", SystemColors.WindowTextBrush);
        readonly Brush Muted = Tone("#38566B", SystemColors.WindowTextBrush);
        readonly Brush Accent = Tone("#125A91", SystemColors.HighlightBrush);
        readonly Brush ActionFace = Tone("#F5FBFF", SystemColors.ControlBrush);
        readonly Brush ChromeEdge = Tone("#A7C5D5", SystemColors.WindowTextBrush);
        readonly Brush Surface = AeroTheme.Pearl;
        readonly Brush Canvas = AeroTheme.Horizon;

        readonly Brush Outline = Tone("#7A8798", SystemColors.WindowTextBrush);
        readonly Brush OnAccent = Tone("#FFFFFF", SystemColors.HighlightTextBrush);
        readonly Brush Container = AeroTheme.Ice;
        static readonly FontFamily BodyFont = new FontFamily("Segoe UI, Roboto");
        const double LabelSize = 14;

        static readonly string[] sizeUnits = { "Б","КБ","МБ","ГБ","ТБ","ПБ","ЕБ" };
        static readonly System.Globalization.CultureInfo transferCulture = System.Globalization.CultureInfo.GetCultureInfo("uk-UA");

        const int BytesPerUnit=1024;

        static int TransferUnit(double value) {
            int unit=0;
            while(value>=BytesPerUnit && unit<sizeUnits.Length-1) { value/=BytesPerUnit; unit++; }
            return unit;
        }
        static string FormatByteSize(double bytes,string format) {
            int unit=TransferUnit(bytes);
            return (bytes/Math.Pow(BytesPerUnit,unit)).ToString(format,transferCulture)+" "+sizeUnits[unit];
        }
        public static string FormatTransferProgress(long completed,long total,double bytesPerSecond) {
            total=Math.Max(0,total);
            completed=Math.Max(0,Math.Min(completed,total));
            double divisor=Math.Pow(BytesPerUnit,TransferUnit(total));
            string text=(completed/divisor).ToString("0.##",transferCulture)+" / "+
                FormatByteSize(total,"0.##");
            if(!(bytesPerSecond>0) || double.IsInfinity(bytesPerSecond)) return text;
            text+=" · "+FormatByteSize(bytesPerSecond,"0.#")+"/с";
            double seconds=Math.Ceiling((total-completed)/bytesPerSecond);
            if(seconds>=1 && seconds<TimeSpan.MaxValue.TotalSeconds) {
                double duration=seconds;
                string suffix=" с";
                if(seconds>=3600){duration=seconds/3600;suffix=" год";}
                else if(seconds>=60){duration=seconds/60;suffix=" хв";}
                text+=" · ~"+Math.Round(duration,MidpointRounding.AwayFromZero).ToString("0",transferCulture)+suffix;
            }
            return text;
        }

        Window MakeWindow(string title, double w, double h) {
            var area = SystemParameters.WorkArea;
            var window = new Window {
                Title=title, Width=Math.Min(w,area.Width), Height=Math.Min(h,area.Height),
                Background=Canvas, Foreground=Ink, FontFamily=BodyFont,
                FontSize=LabelSize, UseLayoutRounding=true, SnapsToDevicePixels=true,
                WindowStartupLocation=WindowStartupLocation.CenterScreen
            };
            TextOptions.SetTextFormattingMode(window,TextFormattingMode.Display);
            AeroTheme.AttachAmbientLight(window);
            var icon=System.Drawing.Icon.ExtractAssociatedIcon(System.Reflection.Assembly.GetExecutingAssembly().Location);
            if(icon!=null) using(icon) {
                var bitmap=System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(icon.Handle,Int32Rect.Empty,
                    System.Windows.Media.Imaging.BitmapSizeOptions.FromEmptyOptions());
                bitmap.Freeze();
                window.Icon=bitmap;
            }
            return window;
        }
        static readonly Lazy<ControlTemplate> capsule = new Lazy<ControlTemplate>(() =>
            (ControlTemplate)System.Windows.Markup.XamlReader.Parse(@"
            <ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'
                 xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' TargetType='{x:Type Button}'>
              <Grid>
                <Border x:Name='Frame' CornerRadius='8' Background='{TemplateBinding Background}'
                    BorderBrush='{TemplateBinding BorderBrush}' BorderThickness='{TemplateBinding BorderThickness}'/>
                <Border x:Name='Layer' CornerRadius='8' Background='{TemplateBinding Foreground}' Opacity='0'/>
                <Border x:Name='FocusRing' CornerRadius='8' Margin='2' BorderThickness='2'
                    BorderBrush='{TemplateBinding Foreground}' Visibility='Collapsed' IsHitTestVisible='False'/>
                <ContentPresenter x:Name='Label' HorizontalAlignment='{TemplateBinding HorizontalContentAlignment}'
                    VerticalAlignment='{TemplateBinding VerticalContentAlignment}'
                    Margin='{TemplateBinding Padding}' RecognizesAccessKey='True'/>
              </Grid>
              <ControlTemplate.Triggers>
                <Trigger Property='IsMouseOver' Value='True'>
                  <Setter TargetName='Layer' Property='Opacity' Value='.06'/>
                </Trigger>
                <Trigger Property='IsPressed' Value='True'>
                  <Setter TargetName='Layer' Property='Opacity' Value='.12'/>
                </Trigger>
                <Trigger Property='IsKeyboardFocused' Value='True'><Setter TargetName='FocusRing' Property='Visibility' Value='Visible'/></Trigger>
                <Trigger Property='IsEnabled' Value='False'>
                  <Setter TargetName='Frame' Property='Background' Value='#E8EBF1'/>
                  <Setter TargetName='Frame' Property='BorderBrush' Value='#E8EBF1'/>
                  <Setter TargetName='Label' Property='TextElement.Foreground' Value='#556073'/>
                </Trigger>
              </ControlTemplate.Triggers>
            </ControlTemplate>"));
        static readonly Lazy<Style> actionStyle = new Lazy<Style>(() => {
            var style=new Style(typeof(Button));
            style.Setters.Add(new Setter(Control.HorizontalContentAlignmentProperty,HorizontalAlignment.Center));
            style.Setters.Add(new Setter(Control.VerticalContentAlignmentProperty,VerticalAlignment.Center));
            var autoSize=new Trigger {Property=FrameworkElement.HeightProperty,Value=Double.NaN};
            autoSize.Setters.Add(new Setter(FrameworkElement.MinHeightProperty,40.0));
            style.Triggers.Add(autoSize);
            return style;
        });

        Button ActionButton(string label, Action click) {
            var button = new Button {
                Content=label, Padding=new Thickness(16,4,16,4), Margin=new Thickness(2),
                Style=actionStyle.Value, Background=ActionFace, Foreground=SystemParameters.HighContrast ? Ink : Accent,
                FontFamily=BodyFont, FontSize=LabelSize, FontWeight=FontWeights.Medium,
                BorderThickness=new Thickness(SystemParameters.HighContrast ? 1 : 0), BorderBrush=Outline
            };
            if(!SystemParameters.HighContrast) button.Template=capsule.Value;
            AutomationProperties.SetName(button,label);
            button.Click += delegate {
                try { click(); }
                catch(Exception ex) { MessageBox.Show(Window.GetWindow(button),ex.Message,"Офісний чат"); }
            };
            return button;
        }
        Button IconActionButton(string label,string geometry,Action click) {
            var button=ActionButton(label,click);
            var path=new System.Windows.Shapes.Path {
                Data=MaterialIcons.Outline(geometry), StrokeThickness=1.8,
                StrokeStartLineCap=PenLineCap.Round, StrokeEndLineCap=PenLineCap.Round,
                StrokeLineJoin=PenLineJoin.Round
            };
            path.SetBinding(System.Windows.Shapes.Shape.StrokeProperty,
                new System.Windows.Data.Binding("Foreground") { Source=button });
            var canvas=new Canvas {Width=24,Height=24};
            canvas.Children.Add(path);
            var row=new StackPanel {Orientation=Orientation.Horizontal};
            row.Children.Add(new Viewbox {Width=18,Height=18,Child=canvas,Margin=new Thickness(0,0,8,0)});
            row.Children.Add(new TextBlock {Text=label,VerticalAlignment=VerticalAlignment.Center});
            button.Content=row;
            return button;
        }

        static string Detail(IDictionary<string,object> data,string key) {
            object value;
            return data != null && data.TryGetValue(key,out value) ? Convert.ToString(value) : "";
        }
        static IEnumerable<Dictionary<string,object>> DetailRows(Dictionary<string,object> data,string key) {
            object raw;
            if(!data.TryGetValue(key,out raw) || !(raw is IEnumerable)) yield break;
            foreach(var row in (IEnumerable)raw)
                if(row is Dictionary<string,object>) yield return (Dictionary<string,object>)row;
        }
        TextBox ReportBox() {
            return new TextBox { IsReadOnly=true, TextWrapping=TextWrapping.Wrap, AcceptsReturn=true,
                VerticalScrollBarVisibility=ScrollBarVisibility.Auto, Padding=new Thickness(10),
                Background=Surface, Foreground=Ink, BorderBrush=Outline, BorderThickness=new Thickness(1) };
        }
        static void BringForward(Window window) {
            if(window.WindowState==WindowState.Minimized) window.WindowState=WindowState.Normal;
            window.Activate();
        }
        readonly Dictionary<string,Window> diagnosticWindows = new Dictionary<string,Window>();
        void ShowDiagnostics(string id=null) {
            id=id ?? "";
            Window window;
            if(diagnosticWindows.TryGetValue(id,out window)) { BringForward(window); return; }
            if(id.Length==0) { ShowNetwork(true); return; }
            window=MakeWindow("Стан зв’язку · "+id,590,430);
            window.Content=WithGreySurface(DiagnosticPanel(window,id),window,2);
            window.Closed+=delegate{diagnosticWindows.Remove(id);};
            diagnosticWindows[id]=window;
            window.Show();
        }
        FrameworkElement DiagnosticPanel(Window window,string id) {
            var root=new DockPanel {Margin=new Thickness(20,16,20,12)};
            var title=new TextBlock { Text="Звіт про стан зв’язку",FontSize=22, FontWeight=FontWeights.SemiBold, Margin=new Thickness(0,0,0,16) };
            DockPanel.SetDock(title,Dock.Top);root.Children.Add(title);
            var actions=new WrapPanel {Margin=new Thickness(0,14,0,0)};
            DockPanel.SetDock(actions,Dock.Bottom);
            root.Children.Add(actions);
            var report=ReportBox();
            if(SystemParameters.HighContrast) root.Children.Add(report);
            else {
                report.BorderThickness=new Thickness(0);
                report.Background=Brushes.Transparent;
                root.Children.Add(new Border {Background=Surface,CornerRadius=new CornerRadius(8),
                    BorderBrush=ChromeEdge,BorderThickness=new Thickness(1),
                    Padding=new Thickness(6),Child=report});
            }
            string token="";
            Button test=null;
            Action refresh=delegate {
                var result=Call("diagnostic",id,token);
                string value=Detail(result,"text");
                if(report.Text!=value) report.Text=value;
                if(test!=null) test.IsEnabled=String.Equals(Detail(result,"can_test"),"True",StringComparison.OrdinalIgnoreCase);
            };
            if(id.Length>0) {
                test=IconActionButton("Перевірити зв’язок",MaterialIcons.Network,delegate {token=Detail(Call("probe",id),"token");refresh();});
                actions.Children.Add(test);
            }
            actions.Children.Add(IconActionButton("Оновити",MaterialIcons.Refresh,refresh));
            actions.Children.Add(IconActionButton("Скопіювати",MaterialIcons.Copy,delegate {if(report.Text.Length>0) Clipboard.SetText(report.Text);}));
            actions.Children.Add(IconActionButton("Зберегти…",MaterialIcons.Save,delegate {
                var dialog=new SaveFileDialog {FileName="office-chat-report.txt",Filter="Текст (*.txt)|*.txt"};
                if(dialog.ShowDialog(window)==true) File.WriteAllText(dialog.FileName,report.Text);
            }));
            var timer=new DispatcherTimer {Interval=TimeSpan.FromSeconds(3)};
            Action update=delegate {try{refresh();}catch(Exception ex){report.Text=ex.Message;}};
            timer.Tick+=delegate{if(root.IsVisible && window.WindowState!=WindowState.Minimized) update();};
            root.IsVisibleChanged+=delegate {
                if(root.IsVisible) {update();timer.Start();}
                else timer.Stop();
            };
            window.Closed+=delegate{timer.Stop();};
            return root;
        }
        static readonly Lazy<ControlTemplate> networkTabTemplate = new Lazy<ControlTemplate>(() =>
            (ControlTemplate)System.Windows.Markup.XamlReader.Parse(@"
            <ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'
                xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' TargetType='{x:Type TabItem}'>
              <Grid Background='Transparent' MinHeight='48'>
                <Border x:Name='Hover' Background='{TemplateBinding Background}' CornerRadius='6' Opacity='0'/>
                <Border x:Name='Focus' Margin='2,3' BorderThickness='2' CornerRadius='5'
                    BorderBrush='{TemplateBinding BorderBrush}' Visibility='Collapsed'/>
                <Grid Margin='{TemplateBinding Padding}'>
                  <ContentPresenter x:Name='Label' ContentSource='Header' RecognizesAccessKey='True'
                      HorizontalAlignment='Center' VerticalAlignment='Center'/>
                  <Border x:Name='Indicator' Height='2' VerticalAlignment='Bottom' CornerRadius='2,2,0,0'
                      Background='{TemplateBinding BorderBrush}' Visibility='Collapsed'/>
                </Grid>
              </Grid>
              <ControlTemplate.Triggers>
                <Trigger Property='IsMouseOver' Value='True'><Setter TargetName='Hover' Property='Opacity' Value='1'/></Trigger>
                <Trigger Property='IsSelected' Value='True'>
                  <Setter TargetName='Hover' Property='Opacity' Value='1'/>
                  <Setter TargetName='Indicator' Property='Visibility' Value='Visible'/>
                  <Setter TargetName='Label' Property='TextElement.Foreground'
                      Value='{Binding BorderBrush,RelativeSource={RelativeSource TemplatedParent}}'/>
                </Trigger>
                <Trigger Property='IsKeyboardFocused' Value='True'><Setter TargetName='Focus' Property='Visibility' Value='Visible'/></Trigger>
              </ControlTemplate.Triggers>
            </ControlTemplate>"));

        TabItem NetworkTab(string header,FrameworkElement content) {
            var tab=new TabItem {Header=header,Content=content,Padding=new Thickness(16,0,16,0)};
            if(!SystemParameters.HighContrast) {
                tab.Template=networkTabTemplate.Value;
                tab.Background=ActionFace;
                tab.BorderBrush=Accent;
                tab.Foreground=Muted;
                tab.FontWeight=FontWeights.Medium;
            }
            return tab;
        }
        Window networkWindow;
        TabControl networkTabs;
        void ShowPeers() {ShowNetwork(false);}
        void ShowNetwork(bool report) {
            if(networkWindow!=null) {
                networkTabs.SelectedIndex=report ? 1 : 0;
                BringForward(networkWindow);
                return;
            }
            var window=MakeWindow("Мережа і діагностика",700,490);
            var tabs=new TabControl {Margin=new Thickness(12)};
            if(!SystemParameters.HighContrast) {
                tabs.Background=Brushes.Transparent;
                tabs.BorderThickness=new Thickness(0);
                tabs.Padding=new Thickness(0);
            }
            tabs.Items.Add(NetworkTab("Комп’ютери мережі",PeersPanel()));
            tabs.Items.Add(NetworkTab("Стан зв’язку",DiagnosticPanel(window,"")));
            tabs.SelectedIndex=report ? 1 : 0;
            window.Content=WithGreySurface(tabs,window,2);
            networkWindow=window;
            networkTabs=tabs;
            window.Closed+=delegate{networkWindow=null;networkTabs=null;};
            window.Show();
        }
        FrameworkElement PeersPanel() {
            var panel=new DockPanel();
            var confirmation=new WrapPanel {Margin=new Thickness(0,8,0,0)};
            DockPanel.SetDock(confirmation,Dock.Bottom);
            panel.Children.Add(confirmation);
            var layout=new StackPanel();
            panel.Children.Add(new ScrollViewer {Content=layout,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled});

            var local=new TextBlock {FontWeight=FontWeights.Medium,VerticalAlignment=VerticalAlignment.Center,
                TextWrapping=TextWrapping.Wrap};
            var identityRow=new DockPanel();
            layout.Children.Add(identityRow);
            Dictionary<string,object> snapshot=null;
            var copyIdentity=IconActionButton("Скопіювати ID та відбиток",MaterialIcons.Copy,delegate {
                Clipboard.SetText("ID "+Detail(snapshot,"self_id")+"   "+Detail(snapshot,"self_fingerprint"));
            });
            copyIdentity.IsEnabled=false;
            DockPanel.SetDock(copyIdentity,Dock.Right);
            identityRow.Children.Add(copyIdentity);
            identityRow.Children.Add(local);
            var ownFingerprint=ReportBox();
            layout.Children.Add(ownFingerprint);

            var list=new ComboBox {Background=Surface,Foreground=Ink,MinHeight=32};
            var picker=new DockPanel {Margin=new Thickness(0,8,0,4)};
            layout.Children.Add(picker);
            var peerLabel=new TextBlock {Text="Інший ПК",FontWeight=FontWeights.Medium,
                VerticalAlignment=VerticalAlignment.Center};
            layout.Children.Add(list);
            layout.Children.Add(new TextBlock {Text="Звірте код або повний відбиток із власником ПК особисто чи телефоном.",
                Foreground=Muted,TextWrapping=TextWrapping.Wrap,Margin=new Thickness(0,8,0,4)});
            var details=ReportBox();
            layout.Children.Add(details);
            var confirmed=new CheckBox {Content="Звірено код або відбиток",Margin=new Thickness(4,0,12,0),
                VerticalAlignment=VerticalAlignment.Center};
            confirmation.Children.Add(confirmed);
            Func<Dictionary<string,object>> selected=delegate {
                var item=list.SelectedItem as ComboBoxItem;
                return item==null ? null : (Dictionary<string,object>)item.Tag;
            };
            var copyPeer=IconActionButton("Скопіювати відбиток",MaterialIcons.Copy,delegate {
                Clipboard.SetText(Detail(selected(),"fingerprint"));
            });
            copyPeer.HorizontalAlignment=HorizontalAlignment.Left;
            layout.Children.Add(copyPeer);
            Button approve=null;
            Action selection=delegate {
                var row=selected();
                string code=Detail(row,"code");
                details.Text=row==null?"":Detail(row,"id")+"   "+Detail(row,"fingerprint")+(code.Length>0?Environment.NewLine+"Код звірки: "+code:"");
                details.Visibility=row==null?Visibility.Collapsed:Visibility.Visible;
                copyPeer.IsEnabled=!String.IsNullOrWhiteSpace(Detail(row,"fingerprint"));
                bool eligible=String.Equals(Detail(row,"can_approve"),"True",StringComparison.OrdinalIgnoreCase);
                confirmed.IsEnabled=eligible;
                approve.IsEnabled=eligible && confirmed.IsChecked==true;
            };
            Action refresh=delegate {
                snapshot=null;
                list.Items.Clear();
                confirmed.IsChecked=false;
                selection();
                ownFingerprint.Visibility=Visibility.Collapsed;
                copyIdentity.IsEnabled=false;
                local.Text="Цей ПК";
                snapshot=Call("peers");
                string id=Detail(snapshot,"self_id");
                string fingerprint=Detail(snapshot,"self_fingerprint");
                if(!String.IsNullOrWhiteSpace(id)) local.Text+="   ·   "+id;
                ownFingerprint.Text=fingerprint;
                if(!String.IsNullOrWhiteSpace(fingerprint)) ownFingerprint.Visibility=Visibility.Visible;
                copyIdentity.IsEnabled=!String.IsNullOrWhiteSpace(id) && !String.IsNullOrWhiteSpace(fingerprint);
                foreach(var row in DetailRows(snapshot,"candidates")) {
                    string suffix=Detail(row,"old_fingerprint").Length>0 ? "  ·  Новий ключ" : "";
                    list.Items.Add(new ComboBoxItem {Content=Detail(row,"name")+"   "+Detail(row,"id")+suffix,Tag=row});
                }
                if(list.Items.Count>0) list.SelectedIndex=0;
            };
            list.SelectionChanged+=delegate {confirmed.IsChecked=false;selection();};
            confirmed.Click+=delegate {selection();};
            var reload=IconActionButton("Оновити список",MaterialIcons.Refresh,refresh);
            DockPanel.SetDock(reload,Dock.Right);
            picker.Children.Add(reload);
            picker.Children.Add(peerLabel);
            approve=IconActionButton("Підтвердити ПК",MaterialIcons.Check,delegate {
                var row=selected(); if(row==null || confirmed.IsChecked!=true) return;
                string oldPin=Detail(row,"old_fingerprint");
                if(oldPin.Length>0)
                    Call("replace-peer",Detail(row,"id"),Detail(row,"name"),Detail(row,"fingerprint"),Detail(snapshot,"self_id"),Detail(snapshot,"self_fingerprint"),oldPin);
                else
                    Call("approve",Detail(row,"id"),Detail(row,"name"),Detail(row,"fingerprint"),Detail(snapshot,"self_id"),Detail(snapshot,"self_fingerprint"));
                refresh();
            });
            approve.Background=Accent;
            approve.BorderBrush=Accent;
            approve.Foreground=OnAccent;
            confirmation.Children.Add(approve);
            if(!SystemParameters.HighContrast) {
                var disabledInk=Tone("#556073",SystemColors.GrayTextBrush);
                foreach(var action in new[] {copyIdentity,copyPeer,approve}) {
                    var normalInk=action.Foreground;
                    action.IsEnabledChanged+=delegate {action.Foreground=action.IsEnabled ? normalInk : disabledInk;};
                    if(!action.IsEnabled) action.Foreground=disabledInk;
                }
            }
            layout.IsVisibleChanged+=delegate {
                if(layout.IsVisible) {
                    try {refresh();}
                    catch(Exception ex) {details.Visibility=Visibility.Visible;details.Text=ex.Message;}
                }
            };
            return new Border {Background=Surface, CornerRadius=new CornerRadius(8),
                Margin=new Thickness(0,8,0,0), Padding=new Thickness(16,8,16,8), Child=panel};
        }
    }
}
