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
        readonly Brush Ink = Tone("#191D1C", SystemColors.WindowTextBrush);
        readonly Brush Muted = Tone("#3F4947", SystemColors.WindowTextBrush);
        readonly Brush Accent = Tone("#006B60", SystemColors.HighlightBrush);
        readonly Brush Surface = Tone("#FFFFFF", SystemColors.WindowBrush);
        readonly Brush Canvas = Tone("#F4FAF8", SystemColors.ControlBrush);

        static readonly string[] sizeUnits = { "Б","КБ","МБ","ГБ","ТБ","ПБ","ЕБ" };
        static readonly System.Globalization.CultureInfo transferCulture = System.Globalization.CultureInfo.GetCultureInfo("uk-UA");

        static int TransferUnit(double value) {
            int unit=0;
            while(value>=1000 && unit<sizeUnits.Length-1) { value/=1000; unit++; }
            return unit;
        }
        public static string FormatTransferProgress(long completed,long total,double bytesPerSecond) {
            total=Math.Max(0,total);
            completed=Math.Max(0,Math.Min(completed,total));
            int unit=TransferUnit(total);
            double divisor=Math.Pow(1000,unit);
            string text=(completed/divisor).ToString("0.##",transferCulture)+" з "+
                (total/divisor).ToString("0.##",transferCulture)+" "+sizeUnits[unit];
            if(!(bytesPerSecond>0) || double.IsInfinity(bytesPerSecond)) return text;
            int speedUnit=TransferUnit(bytesPerSecond);
            text+=" · "+(bytesPerSecond/Math.Pow(1000,speedUnit)).ToString("0.#",transferCulture)+" "+sizeUnits[speedUnit]+"/с";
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
                Background=Canvas, Foreground=Ink, FontFamily=new FontFamily("Roboto, Segoe UI"),
                FontSize=14, UseLayoutRounding=true, SnapsToDevicePixels=true,
                WindowStartupLocation=WindowStartupLocation.CenterScreen
            };
            TextOptions.SetTextFormattingMode(window,TextFormattingMode.Display);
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
                <Border x:Name='Frame' CornerRadius='64' Background='{TemplateBinding Background}'
                    BorderBrush='{TemplateBinding BorderBrush}' BorderThickness='{TemplateBinding BorderThickness}'/>
                <Border x:Name='Layer' CornerRadius='64' Background='{TemplateBinding Foreground}' Opacity='0'/>
                <ContentPresenter x:Name='Label' HorizontalAlignment='Center' VerticalAlignment='Center'
                    Margin='{TemplateBinding Padding}' RecognizesAccessKey='True'/>
              </Grid>
              <ControlTemplate.Triggers>
                <Trigger Property='IsMouseOver' Value='True'><Setter TargetName='Layer' Property='Opacity' Value='.08'/></Trigger>
                <Trigger Property='IsPressed' Value='True'><Setter TargetName='Layer' Property='Opacity' Value='.14'/></Trigger>
                <Trigger Property='IsKeyboardFocused' Value='True'><Setter TargetName='Frame' Property='BorderThickness' Value='2'/></Trigger>
                <Trigger Property='IsEnabled' Value='False'>
                  <Setter TargetName='Frame' Property='Background' Value='#DFE6E4'/>
                  <Setter TargetName='Frame' Property='BorderBrush' Value='#DFE6E4'/>
                  <Setter TargetName='Label' Property='TextElement.Foreground' Value='#596562'/>
                </Trigger>
              </ControlTemplate.Triggers>
            </ControlTemplate>"));
        Button ActionButton(string label, Action click) {
            var button = new Button {
                Content=label, Padding=new Thickness(12,5,12,5), Margin=new Thickness(2),
                MinHeight=30, Background=Surface, Foreground=Ink, FontWeight=FontWeights.Medium,
                BorderBrush=Tone("#879491",SystemColors.WindowTextBrush)
            };
            if(!SystemParameters.HighContrast) button.Template=capsule.Value;
            AutomationProperties.SetName(button,label);
            button.Click += delegate {
                try { click(); }
                catch(Exception ex) { MessageBox.Show(Window.GetWindow(button),ex.Message,"Офісний чат"); }
            };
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
                Background=Surface, Foreground=Ink, BorderThickness=new Thickness(0) };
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
            window=MakeWindow(String.IsNullOrEmpty(id)?"Стан зв’язку":"Стан зв’язку · "+id,590,430);
            var root=new DockPanel {Margin=new Thickness(16)};
            var title=new TextBlock { Text="Звіт про стан зв’язку",FontSize=18, FontWeight=FontWeights.Medium, Margin=new Thickness(0,0,0,10) };
            DockPanel.SetDock(title,Dock.Top);root.Children.Add(title);
            var actions=new WrapPanel {Margin=new Thickness(0,8,0,0)};
            DockPanel.SetDock(actions,Dock.Bottom);
            root.Children.Add(actions);
            var report=ReportBox();
            root.Children.Add(report);
            window.Content=root;
            string token="";
            Button test=null;
            Action refresh=delegate {
                var result=Call("diagnostic",id,token);
                string value=Detail(result,"text");
                if(report.Text!=value) report.Text=value;
                if(test!=null) test.IsEnabled=String.Equals(Detail(result,"can_test"),"True",StringComparison.OrdinalIgnoreCase);
            };
            if(id.Length>0) {
                test=ActionButton("Перевірити зв’язок",delegate {token=Detail(Call("probe",id),"token");refresh();});
                actions.Children.Add(test);
            }
            actions.Children.Add(ActionButton("Оновити",refresh));
            actions.Children.Add(ActionButton("Скопіювати",delegate {if(report.Text.Length>0) Clipboard.SetText(report.Text);}));
            actions.Children.Add(ActionButton("Зберегти…",delegate {
                var dialog=new SaveFileDialog {FileName="office-chat-report.txt",Filter="Текст (*.txt)|*.txt"};
                if(dialog.ShowDialog(window)==true) File.WriteAllText(dialog.FileName,report.Text);
            }));
            var timer=new DispatcherTimer {Interval=TimeSpan.FromSeconds(3)};
            Action update=delegate {try{refresh();}catch(Exception ex){report.Text=ex.Message;}};
            timer.Tick+=delegate{if(window.IsVisible && window.WindowState!=WindowState.Minimized) update();};
            window.Closed+=delegate{timer.Stop();diagnosticWindows.Remove(id);};
            diagnosticWindows[id]=window;
            window.Show();update();timer.Start();
        }
        Window boardPairWindow;
        void ShowBoardPair() {
            if(boardPairWindow!=null) {BringForward(boardPairWindow);return;}
            var record=Call("board-pair");
            var client=Detail(record,"client");
            var address=new Uri(Detail(record,"address"),UriKind.Absolute);
            if(address.Scheme!=Uri.UriSchemeHttp && address.Scheme!=Uri.UriSchemeHttps)
                throw new InvalidDataException("Некоректна адреса контролера.");
            var window=MakeWindow("Підключення табло",520,265);
            var panel=new StackPanel {Margin=new Thickness(18)};
            panel.Children.Add(new TextBlock {Text="ПК "+client+"   ·   Табло "+Detail(record,"device"),FontSize=17,Foreground=Ink});
            panel.Children.Add(new TextBlock {Text=address.Authority+"   ·   "+Detail(record,"fingerprint"),Foreground=Muted,
                Margin=new Thickness(0,6,0,14),TextWrapping=TextWrapping.Wrap});
            panel.Children.Add(new TextBlock {Text="Скопіюйте ключ у форму підключення на контролері.",TextWrapping=TextWrapping.Wrap});
            var actions=new WrapPanel {Margin=new Thickness(0,10,0,0)};
            actions.Children.Add(ActionButton("Скопіювати ключ",delegate {Clipboard.SetText(Detail(record,"key"));}));
            actions.Children.Add(ActionButton("Відкрити форму",delegate {
                var uri=new Uri(address,"/chat/pair?client="+Uri.EscapeDataString(client));
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(uri.AbsoluteUri){UseShellExecute=true});
            }));
            panel.Children.Add(actions);
            window.Content=panel; boardPairWindow=window;
            window.Closed+=delegate{record.Clear();boardPairWindow=null;};
            window.Show();
        }
        Window peersWindow;
        void ShowPeers() {
            if(peersWindow!=null) {BringForward(peersWindow);return;}
            var window=MakeWindow("Комп’ютери мережі",700,448);
            var layout=new StackPanel {Margin=new Thickness(18)};
            window.Content=new ScrollViewer {Content=layout,VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
            var local=new TextBlock {FontWeight=FontWeights.Medium,Margin=new Thickness(0,0,0,6)};
            var identityRow=new DockPanel();
            layout.Children.Add(identityRow);
            Dictionary<string,object> snapshot=null;
            var copyIdentity=ActionButton("Скопіювати ID та відбиток",delegate {
                if(snapshot!=null) Clipboard.SetText("ID "+Detail(snapshot,"self_id")+"   "+Detail(snapshot,"self_fingerprint"));
            });
            DockPanel.SetDock(copyIdentity,Dock.Right);
            identityRow.Children.Add(copyIdentity);
            local.VerticalAlignment=VerticalAlignment.Center;
            identityRow.Children.Add(local);
            var ownFingerprint=ReportBox();
            layout.Children.Add(ownFingerprint);
            var footer=new StackPanel();
            var details=ReportBox(); details.MinHeight=62;details.MaxHeight=112;footer.Children.Add(details);
            var confirmed=new CheckBox {Content="Звірено код на обох ПК",Margin=new Thickness(4,8,4,4)};
            footer.Children.Add(confirmed);
            var actions=new WrapPanel();footer.Children.Add(actions);
            var peerPicker=new StackPanel();
            layout.Children.Add(peerPicker);layout.Children.Add(footer);
            peerPicker.Children.Add(new TextBlock {Text="Інший ПК",FontWeight=FontWeights.Medium,Margin=new Thickness(0,8,0,4)});
            var list=new ComboBox {Background=Surface,Foreground=Ink,MinHeight=32};
            peerPicker.Children.Add(list);
            peerPicker.Children.Add(new TextBlock {Text="Виберіть один одного на обох ПК. Звірте цей код особисто або телефоном.",
                Foreground=Muted,TextWrapping=TextWrapping.Wrap,Margin=new Thickness(0,8,0,4)});
            Func<Dictionary<string,object>> selected=delegate {
                var row=list.SelectedItem as ComboBoxItem;
                return row==null? null : (Dictionary<string,object>)row.Tag;
            };
            Button approve=null;
            Action selection=delegate {
                var row=selected();
                string code=Detail(row,"code");
                details.Text=row==null?"":Detail(row,"id")+"   "+Detail(row,"fingerprint")+(code.Length>0?Environment.NewLine+"Код звірки: "+code:"");
                bool eligible=String.Equals(Detail(row,"can_approve"),"True",StringComparison.OrdinalIgnoreCase);
                confirmed.IsEnabled=eligible;
                if(approve!=null) approve.IsEnabled=eligible && confirmed.IsChecked==true;
            };
            Action refresh=delegate {
                snapshot=Call("peers"); list.Items.Clear();
                local.Text="Цей ПК   ·   "+Detail(snapshot,"self_id");
                ownFingerprint.Text=Detail(snapshot,"self_fingerprint");
                foreach(var row in DetailRows(snapshot,"candidates")) {
                    list.Items.Add(new ComboBoxItem {Content=Detail(row,"name")+"   "+Detail(row,"id"),Tag=row});
                }
                if(list.Items.Count>0) list.SelectedIndex=0;
                selection();
            };
            list.SelectionChanged+=delegate {confirmed.IsChecked=false;selection();};
            confirmed.Click+=delegate {selection();};
            actions.Children.Add(ActionButton("Оновити список",refresh));
            actions.Children.Add(ActionButton("Скопіювати відбиток",delegate {
                var value=Detail(selected() ?? snapshot,selected()==null?"self_fingerprint":"fingerprint");
                if(value.Length>0) Clipboard.SetText(value);
            }));
            approve=ActionButton("Підтвердити ПК",delegate {
                var row=selected(); if(row==null || confirmed.IsChecked!=true) return;
                Call("approve",Detail(row,"id"),Detail(row,"name"),Detail(row,"fingerprint"),Detail(snapshot,"self_id"),Detail(snapshot,"self_fingerprint"));
                refresh();
            });
            approve.Background=Accent;
            approve.BorderBrush=Accent;
            approve.Foreground=SystemParameters.HighContrast?SystemColors.HighlightTextBrush:Brushes.White;
            actions.Children.Add(approve);
            peersWindow=window;
            window.Closed+=delegate{peersWindow=null;};
            window.Show();refresh();
        }
    }
}
