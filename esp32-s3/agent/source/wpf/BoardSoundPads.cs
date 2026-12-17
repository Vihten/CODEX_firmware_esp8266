using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace OfficeChat {
    partial class ChatApp {
        FrameworkElement BuildBoardSoundPads(Action<string> preview, Action<string> select, out Action<string> refresh, out FrameworkElement selectedPreview) {
            var panel = new StackPanel();
            ComposerId(panel, "BoardSoundPads");
            var caption = PickerCaption("Звук повідомлення");
            if (SystemParameters.HighContrast) caption.Foreground = Ink;
            var heading = new DockPanel();
            panel.Children.Add(heading);
            var tiles = new UniformGrid { Columns = 2 };
            tiles.SizeChanged += delegate {
                int count = Math.Max(1, (int)(tiles.ActualWidth / 92));
                tiles.Columns = Math.Min(4, count);
            };
            panel.Children.Add(tiles);
            var names = new Dictionary<string, RadioButton>();
            var titles = new Dictionary<string,string>();
            bool restoring = false;
            var selectedFace=new Grid();
            var selectedName=ComposerLabel("",Ink);
            selectedName.HorizontalAlignment=HorizontalAlignment.Center;
            var selectedPad=PickerCell(selectedFace,true);
            selectedPad.LayoutTransform=new ScaleTransform(1.3,1.3);
            selectedPad.Focusable=true;
            selectedPad.HorizontalAlignment=HorizontalAlignment.Center;
            ComposerId(selectedPad,"BoardCurrentPreview");
            var sample=new StackPanel {HorizontalAlignment=HorizontalAlignment.Center,Margin=new Thickness(0,0,0,10)};
            sample.Children.Add(selectedPad);
            sample.Children.Add(selectedName);
            selectedPreview=sample;
            var faces=new Dictionary<string,Func<FrameworkElement>>();
            string currentId="mute";
            selectedPad.Click+=delegate { if (currentId!="mute") preview(currentId); };
            Action<string,string,Panel> addName = (id, title, container) => {
                var name = new RadioButton {
                    GroupName = "BoardSoundChoices", Tag=id, Content = title, Cursor = Cursors.Hand,
                    Padding = new Thickness(5,2,5,2), MinHeight = 26,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalContentAlignment = VerticalAlignment.Center,
                    Template = ComposerTemplate(typeof(RadioButton), 12, true, false),
                    Background = Brushes.Transparent, BorderBrush = Brushes.Transparent,
                    Foreground = Ink, ToolTip = "Обрати для повідомлення: " + title
                };
                ComposerId(name, "BoardSelect_" + id);
                AutomationProperties.SetName(name, "Обрати: " + title);
                name.Checked += delegate {
                    name.Content = "✓ " + title;
                    if (!restoring) select(id);
                };
                name.Unchecked += delegate { name.Content = title; };
                names.Add(id, name);
                titles.Add(id,title);
                container.Children.Add(name);
            };
            addName("mute","Без звуку",heading);
            DockPanel.SetDock(names["mute"], Dock.Right);
            heading.Children.Add(caption);
            Action<string,string,string,string> addPad = (id, title, dark, icon) => {
                var tile = new StackPanel { Margin = new Thickness(2,2,2,6) };
                var color = (Color)ColorConverter.ConvertFromString(dark);
                Func<FrameworkElement> glyph=delegate {
                    var mark=ComposerIcon(icon,20);
                    mark.Stroke=SystemParameters.HighContrast ? SystemColors.WindowTextBrush : FrozenBrush(color);
                    mark.StrokeThickness=2;
                    mark.VerticalAlignment=VerticalAlignment.Center;
                    mark.HorizontalAlignment=HorizontalAlignment.Center;
                    return mark;
                };
                faces.Add(id,glyph);
                var face=new Grid();
                face.Children.Add(glyph());
                Border ring;
                var button=PickerCell(face,out ring,true);
                button.HorizontalAlignment=HorizontalAlignment.Center;
                button.Focusable=true;
                button.ToolTip="Прослухати: "+title;
                ComposerId(button,"BoardPreview_"+id);
                AutomationProperties.SetName(button,"Прослухати: "+title);
                button.Click+=delegate { preview(id); };
                tile.Children.Add(button);
                addName(id,title,tile);
                names[id].Checked += delegate {
                    PickerMark(ring,true,30);
                    if (SystemParameters.HighContrast) { ring.Effect = null; ring.BorderBrush = SystemColors.HighlightBrush; }
                };
                names[id].Unchecked += delegate { PickerMark(ring,false,30); };
                tiles.Children.Add(tile);
            };
            addPad("note","Нота","#20759B","M15 16 V4 L21 6 M15 16 A5 3.5 0 1 1 5 16 A5 3.5 0 1 1 15 16");
            addPad("duet","Дует","#226D84","M9 17 V6 L20 3 V14 M9 17 A3 2.5 0 1 1 3 17 A3 2.5 0 1 1 9 17 M20 14 A3 2.5 0 1 1 14 14 A3 2.5 0 1 1 20 14");
            addPad("chord","Акорд","#247669","M4 10 V14 M8 6 V18 M12 3 V21 M16 6 V18 M20 10 V14");
            addPad("echo","Луна","#445F9E","M4 10 Q6 12 4 14 M9 7 Q14 12 9 17 M14 4 Q22 12 14 20");
            addPad("meow","Няв","#516580","M4 11 L4 3 L10 7 Q12 6 14 7 L20 3 V11 Q23 21 12 21 Q1 21 4 11 Z M8 12 V13 M16 12 V13 M11 16 L12 17 L13 16");
            addPad("fart","Пук","#217C99","M2 12 H5 L7 7 L10 17 L13 5 L15 15 L18 10 L20 12 H22");
            addPad("siren","Сирена","#A74D35","M5 18 H19 V21 H5 Z M7 17 V12 A5 5 0 0 1 17 12 V17 M12 2 V4 M3 6 L5 8 M21 6 L19 8");
            addPad("pipe","Труба","#526481","M4 4 H10 V12 H20 V18 H9 Q4 18 4 13 Z M18 10 V20 M3 6 H11");
            addPad("gay","Гей","#805398","M3 17 Q3 7 12 7 Q21 7 21 17 M6 17 Q6 10 12 10 Q18 10 18 17 M9 17 Q9 13 12 13 Q15 13 15 17");
            addPad("pig","Хрюк","#974D6E","M4 13 L3 6 L9 8 Q12 6 15 8 L21 6 L20 13 Q20 20 12 20 Q4 20 4 13 Z M9 14 Q12 11 15 14 Q16 17 12 17 Q8 17 9 14 Z");
            addPad("clap","Оплески","#946129","M4 11 L8 14 L9 7 L11 7 L11 13 L14 6 L16 7 L14 14 L18 10 L20 12 L16 18 Q11 24 6 17 Z M4 4 L6 6 M13 2 V4 M20 4 L18 6");
            addPad("ahh","А-а-а!","#247E6F","M5 4 H19 Q21 4 21 7 V15 Q21 18 18 18 H11 L6 22 V18 H5 Q3 18 3 15 V7 Q3 4 5 4 Z M9 14 L12 7 L15 14 M10 12 H14");
            addPad("blyat","Блять!","#984A38","M3 10 L8 9 L7 3 L12 7 L17 3 L17 9 L22 10 L18 14 L20 20 L13 18 L8 22 L8 17 L2 16 Z M12 9 V13 M12 15 V16");
            refresh = id => {
                restoring = true;
                try {
                    RadioButton current;
                    if (!names.TryGetValue(id ?? "", out current)) current = names["fart"];
                    current.IsChecked = true;
                    currentId=(string)current.Tag;
                    selectedName.Text=titles[currentId];
                    selectedFace.Children.Clear();
                    if (currentId=="mute") {
                        var quiet=ComposerIcon("M4 10 H8 L13 6 V18 L8 14 H4 Z M16 9 L22 15 M22 9 L16 15",20);
                        quiet.Stroke=Muted;
                        selectedFace.Children.Add(quiet);
                    } else selectedFace.Children.Add(faces[currentId]());
                    selectedPad.IsEnabled=currentId!="mute";
                    AutomationProperties.SetName(selectedPad,"Прослухати: "+selectedName.Text);
                    selectedPad.ToolTip=AutomationProperties.GetName(selectedPad);
                } finally { restoring = false; }
            };
            return panel;
        }
    }
}
