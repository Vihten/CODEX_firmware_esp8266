using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Media;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

namespace OfficeChat {
    partial class ChatApp {
        const string BoardSettingsTitle="Параметри табло";

        Button BuildBoardPageLink() {
            var link=ComposerLink("Сторінка табло",delegate {});
            ComposerId(link,"BoardPageLink");
            link.ToolTip="Відкрити вебсторінку табло у браузері";
            link.ContentTemplate=ComposerActionFace("M14 4 H20 V10 M20 4 L10 14 M10 5 H4 V20 H19 V14");
            link.FontSize=13;
            link.MinHeight=30;
            link.Margin=new Thickness(0,3,0,0);
            link.Click+=async delegate {
                if (!link.IsEnabled) return;
                link.IsEnabled=false;
                string error="Адреса табло ще невідома. Перевірте підключення в меню «Мережа і діагностика».";
                try {
                    var data=await ComposerWork(delegate {return Call("board-url");});
                    var url=new Uri(Detail(data,"url"),UriKind.Absolute);
                    if (url.Scheme!=Uri.UriSchemeHttp || url.HostNameType!=UriHostNameType.IPv4 ||
                        url.UserInfo.Length!=0 || url.PathAndQuery!="/" || url.Fragment.Length!=0)
                        throw new UriFormatException();
                    error="Не вдалося відкрити браузер. Адреса табло — "+url.AbsoluteUri;
                    await Task.Run(delegate {Process.Start(new ProcessStartInfo(url.AbsoluteUri){UseShellExecute=true});});
                } catch (Exception) {
                    if (link.IsVisible) MessageBox.Show(Window.GetWindow(link),error,"Офісний чат");
                } finally { link.IsEnabled=true; }
            };
            return link;
        }

        string defaultBoardSound="note";
        string BoardSound="note";
        Action<string> refreshBoardSound;
        FrameworkElement boardSoundPads;
        Popup boardSettingsPopup;
        SoundPlayer boardPreview;
        MemoryStream boardPreviewStream;

        static string NormalizeBoardSound(string id) {
            switch (id) {
                case "note": case "duet": case "chord": case "echo": case "meow": return id;
                case "bark": return "siren";
                case "siren": case "pipe": case "gay": case "pig":
                case "clap": case "ahh": case "blyat": case "mute": return id;
                default: return "fart";
            }
        }

        void SetBoardSound(string id) {
            id=NormalizeBoardSound(id);
            if (id==BoardSound) return;
            BoardSound=id;
            refreshBoardSound(id);
        }

        void StopBoardPreview() {
            if (boardPreview!=null) {
                boardPreview.Stop();
                boardPreview.Dispose();
                boardPreview=null;
            }
            if (boardPreviewStream!=null) {
                boardPreviewStream.Dispose();
                boardPreviewStream=null;
            }
        }

        void PreviewBoardSound(string id,int gain) {
            StopBoardPreview();
            if (id=="mute" || gain==0) return;
            try {
                boardPreviewStream=new MemoryStream(BoardSounds.Wave(id,gain),false);
                boardPreview=new SoundPlayer(boardPreviewStream);
                boardPreview.Load();
                boardPreview.Play();
            } catch (InvalidOperationException) {
                StopBoardPreview();
                composerStatus.Text="Не вдалося відтворити звук.";
            }
        }

        static string ReadBoardSetting(string path) {
            try {
                var file=new FileInfo(path);
                if (file.Exists && file.Length<=32 && (file.Attributes & FileAttributes.ReparsePoint)==0) {
                    return File.ReadAllText(path).Trim();
                }
            } catch (IOException) {} catch (UnauthorizedAccessException) {}
            return "";
        }

        static int ReadBoardPercent(string path,int minimum,int maximum,int fallback) {
            string text=ReadBoardSetting(path);
            int value;
            return Regex.IsMatch(text,@"\A[0-9]{1,3}\z") && int.TryParse(text,out value) &&
                value>=minimum && value<=maximum ? value : fallback;
        }

        static void WriteBoardSetting(string path,string value) {
            var temp=path+"."+Guid.NewGuid().ToString("N");
            try {
                File.WriteAllText(temp,value);
                if (!File.Exists(path)) {
                    try { File.Move(temp,path); return; }
                    catch (IOException) { if (!File.Exists(path)) throw; }
                }
                File.Replace(temp,path,null);
            } finally { File.Delete(temp); }
        }

        ToggleButton BuildBoardSettings() {
            var trigger=new ToggleButton {Width=34,Height=36,Margin=new Thickness(2,0,0,0),Padding=new Thickness(5),
                VerticalAlignment=VerticalAlignment.Center,Template=ComposerTemplate(typeof(ToggleButton),12,true,false),
                Background=AeroTheme.Pearl,BorderBrush=ChromeEdge,BorderThickness=new Thickness(1),ToolTip=BoardSettingsTitle};
            ComposerId(trigger,"BoardSettingsButton");
            AutomationProperties.SetName(trigger,BoardSettingsTitle);
            var speaker=ComposerIcon("M3 9 H7 L12 5 V19 L7 15 H3 Z M15 9 Q18 12 15 15 M18 6 Q24 12 18 18",18);
            speaker.Stroke=Ink;
            trigger.Content=speaker;

            var content=new StackPanel();
            var scroll=new ScrollViewer {Content=content,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Focusable=false};
            var panel=new Border {Child=scroll,Padding=new Thickness(16,14,16,16)};
            ComposerId(panel,"BoardSettingsPanel");
            AutomationProperties.SetName(panel,BoardSettingsTitle);
            KeyboardNavigation.SetTabNavigation(panel,KeyboardNavigationMode.Cycle);
            KeyboardNavigation.SetControlTabNavigation(panel,KeyboardNavigationMode.Cycle);

            var header=new DockPanel {Margin=new Thickness(0,0,0,14)};
            content.Children.Add(header);
            var close=ComposerGlyph("Закрити параметри табло","M6 6 L18 18 M18 6 L6 18",delegate {trigger.IsChecked=false;});
            ComposerId(close,"BoardSettingsClose");
            AutomationProperties.SetName(close,"Закрити параметри табло");
            DockPanel.SetDock(close,Dock.Right);
            header.Children.Add(close);
            var title=ComposerLabel(BoardSettingsTitle,Ink);
            title.FontSize=16;
            title.FontWeight=FontWeights.SemiBold;
            title.VerticalAlignment=VerticalAlignment.Center;
            header.Children.Add(title);

            var columns=new Grid();
            columns.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(1,GridUnitType.Star)});
            columns.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(16)});
            columns.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(2,GridUnitType.Star)});
            content.Children.Add(columns);
            var levels=new StackPanel();
            ComposerId(levels,"BoardSettingsLevels");
            columns.Children.Add(levels);
            var volume=AddBoardSlider(levels,trigger,"BoardVolume","Гучність сигналу табло","Гучність",
                "board-chime-volume.txt",0,400,200,"Без звуку");
            levels.Children.Add(new Border {Height=1,Background=ChromeEdge,Margin=new Thickness(0,16,0,16)});
            AddBoardSlider(levels,trigger,"BoardTextSpeed","Швидкість тексту на табло","Швидкість тексту",
                "board-text-speed.txt",50,400,100,"50%");
            composerAttention=ComposerLink("Сповістити…",OpenAttentionMenu);
            ComposerId(composerAttention,"BoardAttention");
            composerAttention.HorizontalAlignment=HorizontalAlignment.Left;
            levels.Children.Add(composerAttention);
            string soundPath=Path.Combine(Root,"board-sound.txt");
            string savedSound=ReadBoardSetting(soundPath);
            defaultBoardSound=String.IsNullOrEmpty(savedSound) ? "note" : NormalizeBoardSound(savedSound);
            BoardSound=defaultBoardSound;
            FrameworkElement selectedPreview;
            boardSoundPads=BuildBoardSoundPads(id=>PreviewBoardSound(id,(int)volume.Value),id=>{
                bool boardDraft=composerSelection.ContainsKey("board");
                if (boardDraft && !CanEditConversation()) return;
                try {
                    if (id!=defaultBoardSound) WriteBoardSetting(soundPath,id);
                } catch (Exception ex) {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    refreshBoardSound(BoardSound);
                    composerStatus.Text="Не вдалося зберегти обраний звук.";
                    return;
                }
                defaultBoardSound=id;
                SetBoardSound(id);
                if (boardDraft) ComposerEdited();
            },out refreshBoardSound,out selectedPreview);
            levels.Children.Insert(0,selectedPreview);
            ComposerId(boardSoundPads,"BoardSoundPads");
            Grid.SetColumn(boardSoundPads,2);
            columns.Children.Add(boardSoundPads);
            refreshBoardSound(BoardSound);

            Border popupFrame;
            boardSettingsPopup=CreatePickerPopup(panel,trigger,out popupFrame);
            int dismissedAt=unchecked(Environment.TickCount-400);
            boardSettingsPopup.Closed+=delegate {
                if (Mouse.LeftButton==MouseButtonState.Pressed &&
                    new Rect(trigger.RenderSize).Contains(Mouse.GetPosition(trigger))) dismissedAt=Environment.TickCount;
                trigger.IsChecked=false;
                StopBoardPreview();
            };
            panel.PreviewKeyDown+=delegate(object sender,KeyEventArgs e) {
                if (e.Key==Key.Escape) {
                    trigger.IsChecked=false;
                    trigger.Focus();
                    e.Handled=true;
                }
            };
            trigger.Checked+=delegate {
                if (unchecked((uint)(Environment.TickCount-dismissedAt))<400) {
                    trigger.IsChecked=false;
                    return;
                }
                double scale=Math.Max(1,AeroCaption.UiScale);
                panel.Width=Math.Min(660,Math.Max(260,Math.Min(composerWindow.ActualWidth-28,SystemParameters.WorkArea.Width/scale-28)));
                panel.MaxHeight=Math.Max(120,SystemParameters.WorkArea.Height/scale-36);
                boardSettingsPopup.IsOpen=true;
                Motion.Appear(popupFrame,0.84,0,-10,new Point(0.1,0),Motion.Bubble,true,true);
                volume.Focus();
            };
            trigger.Unchecked+=delegate { boardSettingsPopup.IsOpen=false; };
            composerWindow.IsVisibleChanged+=delegate {
                if (!composerWindow.IsVisible) trigger.IsChecked=false;
            };
            composerWindow.Closing+=delegate { trigger.IsChecked=false; };
            return trigger;
        }

        Slider AddBoardSlider(StackPanel body,ToggleButton trigger,string id,string accessibleName,string title,
                              string filename,int minimum,int maximum,int fallback,string minimumLabel) {
            var header=new DockPanel();
            var percent=ComposerLabel("",Ink);
            ComposerId(percent,id+"Percent");
            DockPanel.SetDock(percent,Dock.Right);
            header.Children.Add(percent);
            var caption=PickerCaption(title);
            caption.Margin=new Thickness(0);
            if (SystemParameters.HighContrast) caption.Foreground=Ink;
            header.Children.Add(caption);
            body.Children.Add(header);
            var slider=new Slider {Minimum=minimum,Maximum=maximum,SmallChange=1,LargeChange=25,TickFrequency=1,
                IsSnapToTickEnabled=true,IsMoveToPointEnabled=true,MinHeight=26,VerticalContentAlignment=VerticalAlignment.Center};
            ComposerId(slider,id+"Slider");
            AutomationProperties.SetName(slider,accessibleName);
            AutomationProperties.SetHelpText(slider,minimum==0 ? "У відсотках. Нуль вимикає звук." : "У відсотках. Звичайна швидкість — 100%.");
            body.Children.Add(slider);
            var ends=new DockPanel();
            var max=ComposerLabel(maximum.ToString(CultureInfo.InvariantCulture)+"%",Muted);
            max.FontSize=11;
            DockPanel.SetDock(max,Dock.Right);
            ends.Children.Add(max);
            var min=ComposerLabel(minimumLabel,Muted);
            min.FontSize=11;
            ends.Children.Add(min);
            body.Children.Add(ends);
            var error=ComposerLabel("Не вдалося зберегти значення.",Ink);
            error.TextWrapping=TextWrapping.Wrap;
            error.Visibility=Visibility.Collapsed;
            body.Children.Add(error);

            string path=null;
            int saved=fallback;
            bool dragging=false;
            Action save=delegate {
                int value=(int)slider.Value;
                if (value==saved) return;
                try {
                    WriteBoardSetting(path,value.ToString(CultureInfo.InvariantCulture));
                    saved=value;
                    error.Visibility=Visibility.Collapsed;
                    return;
                } catch (IOException) {} catch (UnauthorizedAccessException) {}
                error.Visibility=Visibility.Visible;
                slider.Value=saved;
            };
            slider.ValueChanged+=delegate {
                percent.Text=((int)slider.Value).ToString(CultureInfo.InvariantCulture)+"%";
                if (!dragging) save();
            };
            slider.AddHandler(Thumb.DragStartedEvent,new DragStartedEventHandler(delegate {dragging=true;}));
            slider.AddHandler(Thumb.DragCompletedEvent,new DragCompletedEventHandler(delegate {dragging=false;save();}));
            trigger.Checked+=delegate {
                path=Path.Combine(Root,filename);
                saved=ReadBoardPercent(path,minimum,maximum,fallback);
                slider.Value=saved;
                percent.Text=saved.ToString(CultureInfo.InvariantCulture)+"%";
                error.Visibility=Visibility.Collapsed;
            };
            trigger.Unchecked+=delegate { save(); };
            return slider;
        }
    }
}
