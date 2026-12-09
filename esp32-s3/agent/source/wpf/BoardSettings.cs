using System;
using System.Globalization;
using System.IO;
using System.Media;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

namespace OfficeChat {
    partial class ChatApp {
        const string BoardSettingsTitle="Параметри табло";

        ComboBox boardSoundPicker;
        Button boardSoundLink;
        SoundPlayer boardPreview;
        MemoryStream boardPreviewStream;

        string BoardSound { get { return boardSoundPicker.SelectedValue as string ?? "fart"; } }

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

        void PreviewBoardSound(int gain) {
            StopBoardPreview();
            if (BoardSound=="mute" || gain==0) return;
            try {
                boardPreviewStream=new MemoryStream(BoardSounds.Wave(BoardSound,gain),false);
                boardPreview=new SoundPlayer(boardPreviewStream);
                boardPreview.Load();
                boardPreview.Play();
            } catch (InvalidOperationException) {
                StopBoardPreview();
                composerStatus.Text="Не вдалося відтворити звук.";
            }
        }

        static int ReadBoardPercent(string path,int minimum,int maximum,int fallback) {
            try {
                var file=new FileInfo(path);
                if (file.Exists && file.Length<=32 && (file.Attributes & FileAttributes.ReparsePoint)==0) {
                    var text=File.ReadAllText(path).Trim();
                    if (Regex.IsMatch(text,@"\A[0-9]{1,3}\z")) {
                        int value=int.Parse(text,CultureInfo.InvariantCulture);
                        if (value>=minimum && value<=maximum) return value;
                    }
                }
            } catch (IOException) {} catch (UnauthorizedAccessException) {}
            return fallback;
        }

        static void WriteBoardPercent(string path,int value) {
            var temp=path+"."+Guid.NewGuid().ToString("N");
            try {
                File.WriteAllText(temp,value.ToString(CultureInfo.InvariantCulture));
                if (!File.Exists(path)) {
                    try { File.Move(temp,path); return; }
                    catch (IOException) { if (!File.Exists(path)) throw; }
                }
                File.Replace(temp,path,null);
            } finally { File.Delete(temp); }
        }

        ToggleButton BuildBoardSettings(StackPanel destinations) {
            var trigger=new ToggleButton {Width=34,Height=36,Margin=new Thickness(2,0,0,0),Padding=new Thickness(5),
                VerticalAlignment=VerticalAlignment.Center,Template=ComposerTemplate(typeof(ToggleButton),12,true,false),
                Background=AeroTheme.Pearl,BorderBrush=ChromeEdge,BorderThickness=new Thickness(1),ToolTip=BoardSettingsTitle};
            ComposerId(trigger,"BoardSettingsButton");
            AutomationProperties.SetName(trigger,BoardSettingsTitle);
            var speaker=ComposerIcon("M3 9 H7 L12 5 V19 L7 15 H3 Z M15 9 Q18 12 15 15 M18 6 Q24 12 18 18",18);
            speaker.Stroke=Ink;
            trigger.Content=speaker;

            var body=new StackPanel();
            var panel=new Border {Child=body,Background=ActionFace,BorderBrush=ChromeEdge,BorderThickness=new Thickness(1),
                Padding=new Thickness(8,6,8,5),Margin=new Thickness(0,4,0,0),CornerRadius=new CornerRadius(8),Visibility=Visibility.Collapsed};
            destinations.Children.Add(panel);
            var soundArea=new StackPanel {Margin=new Thickness(0,0,0,6)};
            body.Children.Add(soundArea);
            soundArea.Children.Add(ComposerLabel("Звук повідомлення",Ink));
            var row=new DockPanel();
            soundArea.Children.Add(row);
            boardSoundPicker=new ComboBox {SelectedValuePath="Tag",MinHeight=30,VerticalContentAlignment=VerticalAlignment.Center};
            ComposerId(boardSoundPicker,"BoardSoundPicker");
            AutomationProperties.SetName(boardSoundPicker,"Звук повідомлення на табло");
            foreach (var item in new[] {
                new ComboBoxItem {Tag="fart",Content="Пук"},new ComboBoxItem {Tag="bell",Content="Дзвінок"},
                new ComboBoxItem {Tag="pulse",Content="Пульс"},new ComboBoxItem {Tag="rise",Content="Підйом"},
                new ComboBoxItem {Tag="mute",Content="Без звуку"}}) boardSoundPicker.Items.Add(item);
            boardSoundPicker.SelectedIndex=0;
            boardSoundPicker.SelectionChanged+=delegate {
                StopBoardPreview();
                if (composerSelection.ContainsKey("board")) ComposerEdited();
            };
            var volume=AddBoardSlider(body,trigger,"BoardVolume","Гучність сигналу табло","Гучність",
                "board-chime-volume.txt",0,400,200,"Без звуку");
            var preview=ComposerGlyph("Прослухати на цьому ПК","M7 4 L20 12 L7 20 Z",delegate { PreviewBoardSound((int)volume.Value); });
            ComposerId(preview,"BoardSoundPreview");
            AutomationProperties.SetName(preview,"Прослухати на цьому ПК");
            DockPanel.SetDock(preview,Dock.Right);
            row.Children.Add(preview);
            row.Children.Add(boardSoundPicker);
            boardSoundPicker.IsEnabledChanged+=delegate {
                soundArea.Visibility=boardSoundPicker.IsEnabled ? Visibility.Visible : Visibility.Collapsed;
                if (!boardSoundPicker.IsEnabled) StopBoardPreview();
            };
            body.Children.Add(new Border {Height=1,Background=ChromeEdge,Margin=new Thickness(0,6,0,6)});
            AddBoardSlider(body,trigger,"BoardTextSpeed","Швидкість тексту на табло","Швидкість тексту на табло",
                "board-text-speed.txt",50,400,100,"50%");
            trigger.Checked+=delegate { panel.Visibility=Visibility.Visible; if (boardSoundPicker.IsEnabled) boardSoundPicker.Focus(); else volume.Focus(); };
            trigger.Unchecked+=delegate { StopBoardPreview(); panel.Visibility=Visibility.Collapsed; };
            panel.PreviewKeyDown+=delegate(object sender,KeyEventArgs e) {
                if (e.Key==Key.Escape) { trigger.IsChecked=false; trigger.Focus(); e.Handled=true; }
            };
            composerWindow.Closing+=delegate { if (trigger.IsChecked==true) trigger.IsChecked=false; };
            return trigger;
        }

        Slider AddBoardSlider(StackPanel body,ToggleButton trigger,string id,string accessibleName,string title,
                              string filename,int minimum,int maximum,int fallback,string minimumLabel) {
            var header=new DockPanel();
            var percent=ComposerLabel("",Ink);
            ComposerId(percent,id+"Percent");
            DockPanel.SetDock(percent,Dock.Right);
            header.Children.Add(percent);
            header.Children.Add(ComposerLabel(title,Ink));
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
                    WriteBoardPercent(path,value);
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
