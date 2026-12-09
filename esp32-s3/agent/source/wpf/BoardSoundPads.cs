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
        FrameworkElement BuildBoardSoundPads(Action<string> preview, Action<string> select, out Action<string> refresh) {
            var panel = new StackPanel();
            ComposerId(panel, "BoardSoundPads");
            var tiles = new UniformGrid { Columns = 2 };
            panel.Children.Add(tiles);
            var names = new Dictionary<string, RadioButton>();
            bool restoring = false;
            Action<string,string,Panel> addName = (id, title, container) => {
                var name = new RadioButton {
                    GroupName = "BoardSoundChoices", Content = title, Cursor = Cursors.Hand,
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
                container.Children.Add(name);
            };
            Action<string,string,string,string,string> addPad = (id, title, light, dark, icon) => {
                var tile = new StackPanel { Margin = new Thickness(2,2,2,6) };
                var color = (Color)ColorConverter.ConvertFromString(dark);
                var glass = new LinearGradientBrush { StartPoint = new Point(.4,0), EndPoint = new Point(.6,1) };
                glass.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString(light),0));
                glass.GradientStops.Add(new GradientStop(color,.55));
                glass.GradientStops.Add(new GradientStop(Color.Multiply(color,.80f),1));
                glass.Freeze();
                var button = new Button {
                    Width = 56, Height = 52, HorizontalAlignment = HorizontalAlignment.Center,
                    Template = ComposerTemplate(typeof(Button), 26, false, true),
                    Background = SystemParameters.HighContrast ? SystemColors.HighlightBrush : (Brush)glass,
                    BorderBrush = SystemParameters.HighContrast ? SystemColors.WindowTextBrush : FrozenBrush(color),
                    BorderThickness = new Thickness(1,1,1,3), Cursor = Cursors.Hand, ToolTip = "Прослухати: " + title
                };
                var mark = ComposerIcon(icon,21);
                mark.Stroke = SystemParameters.HighContrast ? SystemColors.HighlightTextBrush : Brushes.White;
                mark.StrokeThickness = 2;
                button.Content = mark;
                ComposerId(button, "BoardPreview_" + id);
                AutomationProperties.SetName(button, "Прослухати: " + title);
                button.Click += delegate { preview(id); };
                tile.Children.Add(button);
                addName(id,title,tile);
                tiles.Children.Add(tile);
            };
            addPad("fart","Пук","#70CCD9","#217C99","M2 12 H5 L7 7 L10 17 L13 5 L15 15 L18 10 L20 12 H22");
            addPad("bell","Дзвінок","#93D7C4","#247E6F","M5 16 Q7 14 7 10 Q7 5 12 5 Q17 5 17 10 Q17 14 19 16 Z M10 19 Q12 22 14 19");
            addPad("pulse","Пульс","#A8B9F4","#5264A1","M2 15 H5 V8 H9 V15 H13 V8 H17 V15 H22");
            addPad("rise","Підйом","#F3C68C","#A46832","M3 18 H8 V14 H13 V10 H18 V6 H22");
            addName("mute","Без звуку",panel);
            refresh = id => {
                restoring = true;
                try {
                    RadioButton current;
                    if (!names.TryGetValue(id ?? "", out current)) current = names["fart"];
                    current.IsChecked = true;
                } finally { restoring = false; }
            };
            return panel;
        }
    }
}
