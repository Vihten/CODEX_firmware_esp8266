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
            panel.Children.Add(caption);
            var tiles = new UniformGrid { Columns = 2 };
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
                    Padding = new Thickness(9,2,9,2), MinHeight = 26,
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
            addPad("fart","Пук","#217C99","M2 12 H5 L7 7 L10 17 L13 5 L15 15 L18 10 L20 12 H22");
            addPad("bell","Дзвінок","#247E6F","M5 16 Q7 14 7 10 Q7 5 12 5 Q17 5 17 10 Q17 14 19 16 Z M10 19 Q12 22 14 19");
            addPad("pulse","Пульс","#5264A1","M2 15 H5 V8 H9 V15 H13 V8 H17 V15 H22");
            addPad("rise","Підйом","#A46832","M3 18 H8 V14 H13 V10 H18 V6 H22");
            addName("mute","Без звуку",panel);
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
