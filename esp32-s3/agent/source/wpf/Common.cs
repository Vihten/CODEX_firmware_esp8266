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
        readonly Brush Muted = Tone("#45504D", SystemColors.WindowTextBrush);
        readonly Brush Accent = Tone("#006B60", SystemColors.HighlightBrush);
        readonly Brush Surface = Tone("#FFFFFF", SystemColors.WindowBrush);
        readonly Brush Canvas = Tone("#F4FAF8", SystemColors.ControlBrush);

        Window MakeWindow(string title, double w, double h) {
            var area = SystemParameters.WorkArea;
            var window = new Window {
                Title=title, Width=Math.Min(w,area.Width), Height=Math.Min(h,area.Height),
                Background=Canvas, Foreground=Ink, FontFamily=new FontFamily("Segoe UI"),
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
        Button ActionButton(string label, Action click) {
            var button = new Button {
                Content=label, Padding=new Thickness(12,5,12,5), Margin=new Thickness(2),
                MinHeight=30, Background=Surface, Foreground=Ink,
                BorderBrush=Tone("#879491",SystemColors.WindowTextBrush)
            };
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
            var root=new DockPanel {Margin=new Thickness(12)};
            var actions=new WrapPanel();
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
            var window=MakeWindow("Комп’ютери мережі",560,440);
            var layout=new DockPanel {Margin=new Thickness(14)};
            window.Content=layout;
            var local=new TextBlock {TextWrapping=TextWrapping.Wrap,Foreground=Muted,Margin=new Thickness(2,0,2,10)};
            DockPanel.SetDock(local,Dock.Top);layout.Children.Add(local);
            var footer=new StackPanel();
            DockPanel.SetDock(footer,Dock.Bottom);layout.Children.Add(footer);
            var details=ReportBox(); details.MinHeight=62;details.MaxHeight=112;footer.Children.Add(details);
            var confirmed=new CheckBox {Content="Звірено код на обох ПК",Margin=new Thickness(4,8,4,4)};
            footer.Children.Add(confirmed);
            var actions=new WrapPanel();footer.Children.Add(actions);
            var list=new ListBox {Background=Surface,Foreground=Ink,DisplayMemberPath="Content"};
            layout.Children.Add(list);
            Dictionary<string,object> snapshot=null;
            Func<Dictionary<string,object>> selected=delegate {
                var row=list.SelectedItem as ListBoxItem;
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
                local.Text="Цей ПК: "+Detail(snapshot,"self_id")+"   "+Detail(snapshot,"self_fingerprint");
                foreach(var row in DetailRows(snapshot,"candidates")) {
                    list.Items.Add(new ListBoxItem {Content=Detail(row,"name")+"   "+Detail(row,"id"),Tag=row});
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
            actions.Children.Add(approve);
            peersWindow=window;
            window.Closed+=delegate{peersWindow=null;};
            window.Show();refresh();
        }
    }
}
