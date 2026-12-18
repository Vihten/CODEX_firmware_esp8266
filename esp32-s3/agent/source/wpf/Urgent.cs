using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;

namespace OfficeChat {
    partial class ChatApp {
        // Message flags travel inside the text as an invisible prefix, like tapbacks: ⁣⟦a⟧⁣ anonymous, ⁣⟦u⟧⁣ urgent.
        // NOTE: "anonymous" hides the sender only in this interface; the transport still knows who sent it.
        const string AnonymousMark="⁣⟦a⟧⁣", UrgentMark="⁣⟦u⟧⁣";
        static readonly Regex FlagMarks=new Regex("^(?:⁣⟦[au]⟧⁣)+");
        bool composeAnonymous, composeUrgent;

        static string StripFlags(string text,out bool anonymous,out bool urgent) {
            anonymous=urgent=false;
            var m=FlagMarks.Match(text ?? "");
            if (!m.Success) return text;
            anonymous=m.Value.Contains("⟦a⟧"); urgent=m.Value.Contains("⟦u⟧");
            return text.Substring(m.Length);
        }

        string FlagPrefix() { return (composeAnonymous ? AnonymousMark : "")+(composeUrgent ? UrgentMark : ""); }

        // Composer toggles: a mask for anonymous, a red double-bang for urgent. Lit while on.
        void AddMessageFlagButtons(Panel glyphs,int at) {
            Func<string,string,Func<bool>,Action<bool>,Button> make=delegate(string label,string emoji,Func<bool> get,Action<bool> set) {
                Button b=null;
                b=ComposerGlyph(label,MaterialIcons.Close,delegate {
                    set(!get()); UpdateFlagVisuals();
                    b.Background=get() ? (Brush)new LinearGradientBrush(Color.FromArgb(255,190,228,255),Color.FromArgb(255,92,168,232),90) : Brushes.Transparent;
                    b.ToolTip=label+(get() ? " · увімкнено" : "");
                });
                var art=emoji==null ? null : CachedEmojiArt(emoji);
                if (emoji==null) { b.Content=IncognitoIcon(Tone("#FF2E5E86",SystemColors.ControlTextBrush),20); b.FocusVisualStyle=null; ComposerId(b,"AnonymousToggle"); return b; }
                b.FocusVisualStyle=null;
                b.Content=art!=null ? (object)new Image {Source=art,Width=20,Height=20} : (object)new TextBlock {Text=emoji};
                if (b.Content is Image) RenderOptions.SetBitmapScalingMode((Image)b.Content,BitmapScalingMode.HighQuality);
                ComposerId(b,label=="Анонімно" ? "AnonymousToggle" : "UrgentToggle");
                return b;
            };
            glyphs.Children.Insert(at,make("Терміново","‼️",delegate { return composeUrgent; },delegate(bool v) { composeUrgent=v; }));
            glyphs.Children.Insert(at,make("Анонімно",null,delegate { return composeAnonymous; },delegate(bool v) { composeAnonymous=v; }));
        }

        void ResetMessageFlags(Panel glyphs) {
            composeAnonymous=composeUrgent=false; UpdateFlagVisuals();
            foreach (var b in glyphs.Children.OfType<Button>()) {
                var id=System.Windows.Automation.AutomationProperties.GetAutomationId(b);
                if (id=="AnonymousToggle" || id=="UrgentToggle") b.Background=Brushes.Transparent;
            }
        }

        // The usual incognito mark: a brimmed hat over a pair of round glasses.
        // Received anonymous messages live in their own read-only conversation, listed above «Кабінет»
        // once the first one arrives. Nothing in it can be written to, so no draft or recipients bind to it.
        const string AnonThread="anon";
        ToggleButton anonThreadButton;
        TextBlock anonThreadUnread;
        FrameworkElement headerAnonIcon;
        Border composerShelf;

        FrameworkElement BuildAnonymousThreadButton() {
            var button=ComposerRosterButton(AnonThread);
            ComposerId(button,"AnonymousThread");
            AutomationProperties.SetName(button,"Анонімні повідомлення");
            var row=new DockPanel {Margin=new Thickness(6,7,5,7)};
            var disc=new Border {Width=34,Height=34,CornerRadius=new CornerRadius(17),Background=AeroTheme.Ice,
                BorderBrush=opticalEdge,BorderThickness=new Thickness(1),Margin=new Thickness(0,0,6,0),
                Child=IncognitoIcon(Tone("#FF2E5E86",SystemColors.ControlTextBrush),20)};
            row.Children.Add(disc);
            anonThreadUnread=ComposerLabel("",Ink);
            anonThreadUnread.FontSize=11; anonThreadUnread.FontWeight=FontWeights.SemiBold;
            anonThreadUnread.HorizontalAlignment=HorizontalAlignment.Center;
            var badge=new Border {Child=anonThreadUnread,Background=AeroTheme.Meadow,CornerRadius=new CornerRadius(9),MinWidth=18,Height=18,
                Padding=new Thickness(5,0,5,0),VerticalAlignment=VerticalAlignment.Center,Visibility=Visibility.Collapsed};
            DockPanel.SetDock(badge,Dock.Right);
            row.Children.Add(badge);
            var labels=new StackPanel {VerticalAlignment=VerticalAlignment.Center};
            var title=ComposerLabel("Анонімні",Ink);
            title.FontWeight=FontWeights.SemiBold; title.TextWrapping=TextWrapping.NoWrap; title.TextTrimming=TextTrimming.CharacterEllipsis;
            var caption=ComposerLabel("Без підпису",Muted);
            caption.FontSize=12; caption.TextWrapping=TextWrapping.NoWrap; caption.TextTrimming=TextTrimming.CharacterEllipsis;
            labels.Children.Add(title); labels.Children.Add(caption);
            row.Children.Add(labels);
            button.Content=row;
            button.Margin=new Thickness(4,6,4,0);
            button.Visibility=Visibility.Collapsed;
            DockPanel.SetDock(button,Dock.Bottom);
            anonThreadButton=button;
            headerAnonIcon=IncognitoIcon(Tone("#FF2E5E86",SystemColors.ControlTextBrush),20);
            return button;
        }

        void UpdateAnonymousThreadButton() {
            if (anonThreadButton==null) return;
            bool open=!showingMap && ConversationId==AnonThread;
            anonThreadButton.Visibility=open || threadMessages.Any(m=>m.Thread==AnonThread) ? Visibility.Visible : Visibility.Collapsed;
            anonThreadButton.IsEnabled=composerLoaded;
            SetComposerChecked(anonThreadButton,open);
            int unread=ConversationUnreadCount(AnonThread);
            string count=unread>0 ? unread.ToString() : "";
            var badge=(Border)anonThreadUnread.Parent;
            if (anonThreadUnread.Text!=count) {
                badge.Visibility=unread>0 ? Visibility.Visible : Visibility.Collapsed;
                if (unread>0) Motion.Appear(badge,0.95,0,2,new Point(0.5,0.5),Motion.Quick,false,false);
            }
            anonThreadUnread.Text=count;
            AutomationProperties.SetItemStatus(anonThreadButton,unread>0 ? "Непрочитані: "+unread : "");
        }

        static FrameworkElement IncognitoIcon(Brush ink,double size) {
            var g=new GeometryGroup {FillRule=FillRule.Nonzero};
            g.Children.Add(Geometry.Parse("M5,9 L7.5,3.2 C7.8,2.5 8.5,2.3 9.2,2.7 L12,4.2 L14.8,2.7 C15.5,2.3 16.2,2.5 16.5,3.2 L19,9 Z"));
            g.Children.Add(Geometry.Parse("M1.5,10.2 L22.5,10.2 L22.5,11.8 L1.5,11.8 Z"));
            var glasses=Geometry.Parse("M3.2,17 A3.6,3.6 0 1 1 10.4,17 A3.6,3.6 0 1 1 3.2,17 Z M13.6,17 A3.6,3.6 0 1 1 20.8,17 A3.6,3.6 0 1 1 13.6,17 Z");
            var canvas=new Grid {Width=24,Height=24};
            canvas.Children.Add(new System.Windows.Shapes.Path {Data=g,Fill=ink});
            canvas.Children.Add(new System.Windows.Shapes.Path {Data=glasses,Stroke=ink,StrokeThickness=1.9});
            canvas.Children.Add(new System.Windows.Shapes.Path {Data=Geometry.Parse("M10.4,16.4 C11.4,15.6 12.6,15.6 13.6,16.4"),Stroke=ink,StrokeThickness=1.6});
            return new Viewbox {Child=canvas,Width=size,Height=size,VerticalAlignment=VerticalAlignment.Center};
        }

        // While a mode is on the composer says so plainly. Each mode has its own capsule inside the field that pops in and
        // out on its own, so switching one never rebuilds the other. Urgent also lights the field red and makes it glow.
        Border anonChip, urgentChip; StackPanel flagChips; Brush fieldNormalBackground; Effect fieldNormalEffect; DropShadowEffect urgentGlow;
        Border flagChip;

        Border ModeChip(FrameworkElement icon,string label,Color top,Color bottom) {
            var row=new StackPanel {Orientation=Orientation.Horizontal};
            row.Children.Add(icon);
            row.Children.Add(new TextBlock {Text=label,FontSize=12.5,FontWeight=FontWeights.Bold,Foreground=Brushes.White,Margin=new Thickness(5,0,0,1),VerticalAlignment=VerticalAlignment.Center});
            var chip=new Border {Child=row,Padding=new Thickness(9,4,11,4),Margin=new Thickness(0,0,6,0),CornerRadius=new CornerRadius(13),BorderThickness=new Thickness(1),
                BorderBrush=new SolidColorBrush(Color.FromArgb(220,255,255,255)),VerticalAlignment=VerticalAlignment.Center,Visibility=Visibility.Collapsed,
                Background=new LinearGradientBrush(top,bottom,90),RenderTransformOrigin=new Point(0.5,0.5),RenderTransform=new ScaleTransform(1,1),
                Effect=new DropShadowEffect {BlurRadius=8,ShadowDepth=1.5,Opacity=0.3,Direction=270,Color=bottom}};
            return chip;
        }

        static void ToggleChip(Border chip,bool on) {
            bool shown=chip.Visibility==Visibility.Visible && chip.Tag==null;
            if (on==shown) return;
            var s=(ScaleTransform)chip.RenderTransform;
            if (on) {
                chip.Tag=null; chip.Visibility=Visibility.Visible;
                var grow=new DoubleAnimation(0.3,1,TimeSpan.FromMilliseconds(Motion.Enabled ? 420 : 0)) {EasingFunction=new ElasticEase {Oscillations=1,Springiness=5,EasingMode=EasingMode.EaseOut}};
                s.BeginAnimation(ScaleTransform.ScaleXProperty,grow); s.BeginAnimation(ScaleTransform.ScaleYProperty,grow);
                chip.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0,1,TimeSpan.FromMilliseconds(Motion.Enabled ? 180 : 0)));
            } else {
                chip.Tag="leaving";
                var shrink=new DoubleAnimation(0.3,TimeSpan.FromMilliseconds(Motion.Enabled ? 180 : 0)) {EasingFunction=new BackEase {Amplitude=0.4,EasingMode=EasingMode.EaseIn}};
                shrink.Completed+=delegate { if ((string)chip.Tag=="leaving") { chip.Visibility=Visibility.Collapsed; chip.Tag=null; } };
                s.BeginAnimation(ScaleTransform.ScaleXProperty,shrink); s.BeginAnimation(ScaleTransform.ScaleYProperty,shrink);
                chip.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0,TimeSpan.FromMilliseconds(Motion.Enabled ? 180 : 0)));
            }
        }

        void UpdateFlagVisuals() {
            if (composerFieldFrame==null || composerHint==null) return;
            if (fieldNormalBackground==null) { fieldNormalBackground=composerFieldFrame.Background; fieldNormalEffect=composerFieldFrame.Effect; }
            if (flagChips==null) {
                flagChips=new StackPanel {Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,4,0)};
                anonChip=ModeChip(IncognitoIcon(Brushes.White,16),"Анонімно",Color.FromRgb(0xA8,0x84,0xF0),Color.FromRgb(0x6A,0x3F,0xC8));
                var siren=CachedEmojiArt("\U0001F6A8");
                FrameworkElement sirenIcon=siren!=null ? (FrameworkElement)new Image {Source=siren,Width=16,Height=16} : new TextBlock {Text="!",Foreground=Brushes.White};
                urgentChip=ModeChip(sirenIcon,"ТЕРМІНОВО",Color.FromRgb(0xFF,0x6B,0x6B),Color.FromRgb(0xC8,0x14,0x28));
                flagChips.Children.Add(anonChip); flagChips.Children.Add(urgentChip);
                var dock=composerFieldFrame.Child as DockPanel;
                if (dock!=null) { DockPanel.SetDock(flagChips,Dock.Left); dock.Children.Insert(0,flagChips); }
                urgentGlow=new DropShadowEffect {Color=Color.FromRgb(0xE8,0x1E,0x32),BlurRadius=22,ShadowDepth=0,Opacity=0};
            }
            ToggleChip(anonChip,composeAnonymous);
            ToggleChip(urgentChip,composeUrgent);
            string hint="Повідомлення…";
            if (composeAnonymous) hint="Ваше ім'я не покажеться…";
            if (composeUrgent) hint="З'явиться на весь екран…";
            composerHint.Text=hint;
            var t=TimeSpan.FromMilliseconds(Motion.Enabled ? 260 : 0);
            if (composeUrgent) {
                composerFieldFrame.Background=new LinearGradientBrush(Color.FromArgb(150,0xFF,0xE4,0xE4),Color.FromArgb(170,0xFF,0xBE,0xBE),90);
                composerFieldFrame.Effect=urgentGlow;
                urgentGlow.BeginAnimation(DropShadowEffect.OpacityProperty,Motion.Enabled ? new DoubleAnimation(0.35,0.95,TimeSpan.FromMilliseconds(850)) {AutoReverse=true,RepeatBehavior=RepeatBehavior.Forever,EasingFunction=new SineEase()} : null);
                if (!Motion.Enabled) urgentGlow.Opacity=0.8;
            } else {
                urgentGlow.BeginAnimation(DropShadowEffect.OpacityProperty,null);
                composerFieldFrame.Effect=fieldNormalEffect;
                composerFieldFrame.Background=composeAnonymous ? new LinearGradientBrush(Color.FromArgb(120,0xEE,0xE6,0xFF),Color.FromArgb(150,0xD6,0xC8,0xF6),90) : fieldNormalBackground;
            }
        }

        // The close cross used on floating messages: a small round Aero glass bead that appears when the pointer is over.
        Button GlassClose(FrameworkElement hoverHost,Action close,double size) {
            var face=new Grid {Width=size,Height=size};
            var bead=new Border {CornerRadius=new CornerRadius(size/2),BorderThickness=new Thickness(1),
                BorderBrush=new LinearGradientBrush(Color.FromArgb(240,240,251,255),Color.FromArgb(200,10,72,150),90),
                Background=new LinearGradientBrush(Color.FromArgb(255,120,190,245),Color.FromArgb(255,22,98,182),90)};
            face.Children.Add(bead);
            face.Children.Add(new Border {Height=size*0.45,Margin=new Thickness(3,2,3,0),VerticalAlignment=VerticalAlignment.Top,CornerRadius=new CornerRadius(size/2,size/2,size/5,size/5),
                Background=new LinearGradientBrush(Color.FromArgb(190,255,255,255),Color.FromArgb(20,255,255,255),90),IsHitTestVisible=false});
            face.Children.Add(new System.Windows.Shapes.Path {Data=Geometry.Parse("M0,0 L1,1 M1,0 L0,1"),Stretch=Stretch.Fill,Width=size*0.32,Height=size*0.32,
                Stroke=Brushes.White,StrokeThickness=2,StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round,
                HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center});
            var button=new Button {Content=face,Width=size,Height=size,Cursor=Cursors.Hand,Focusable=false,ToolTip="Закрити",
                Template=new ControlTemplate(typeof(Button)) {VisualTree=new FrameworkElementFactory(typeof(ContentPresenter))},
                Opacity=0,RenderTransformOrigin=new Point(0.5,0.5),RenderTransform=new ScaleTransform(0.7,0.7)};
            System.Windows.Automation.AutomationProperties.SetName(button,"Закрити");
            button.Click+=delegate { close(); };
            button.MouseEnter+=delegate { bead.Background=new LinearGradientBrush(Color.FromArgb(255,150,210,255),Color.FromArgb(255,40,120,205),90); };
            button.MouseLeave+=delegate { bead.Background=new LinearGradientBrush(Color.FromArgb(255,120,190,245),Color.FromArgb(255,22,98,182),90); };
            Action<bool> show=delegate(bool on) {
                var t=TimeSpan.FromMilliseconds(Motion.Enabled ? 180 : 0);
                button.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(on ? 1 : 0,t));
                var s=(ScaleTransform)button.RenderTransform;
                var grow=new DoubleAnimation(on ? 1 : 0.7,t) {EasingFunction=new BackEase {Amplitude=0.4,EasingMode=EasingMode.EaseOut}};
                s.BeginAnimation(ScaleTransform.ScaleXProperty,grow); s.BeginAnimation(ScaleTransform.ScaleYProperty,grow);
            };
            hoverHost.MouseEnter+=delegate { show(true); };
            hoverHost.MouseLeave+=delegate { show(false); };
            return button;
        }

        // URGENT: a big banner in the middle of the screen the pointer is on, over everything, until it is closed.
        Window BuildUrgentBanner(JournalEntry msg) {
            var area=SystemParameters.WorkArea;
            var window=new Window {WindowStyle=WindowStyle.None,AllowsTransparency=true,Background=Brushes.Transparent,ResizeMode=ResizeMode.NoResize,
                Topmost=true,ShowInTaskbar=true,Title="ТЕРМІНОВО · "+msg.Sender,SizeToContent=SizeToContent.Height,Width=Math.Min(980,area.Width*0.72),FontFamily=ReadingFace,
                WindowStartupLocation=WindowStartupLocation.CenterScreen,MaxHeight=area.Height};
            JournalId(window,"UrgentBanner");
            var root=new Grid {Margin=new Thickness(30)};
            var glow=new DropShadowEffect {Color=Color.FromRgb(230,40,40),BlurRadius=40,ShadowDepth=0,Opacity=0.85};
            var card=new Border {CornerRadius=new CornerRadius(30),BorderThickness=new Thickness(2),Padding=new Thickness(40,30,40,34),Effect=glow,
                BorderBrush=new LinearGradientBrush(Color.FromArgb(255,255,235,235),Color.FromArgb(255,200,30,40),90),
                Background=new LinearGradientBrush(new GradientStopCollection {new GradientStop(Color.FromArgb(250,255,246,244),0),new GradientStop(Color.FromArgb(248,255,214,208),0.5),new GradientStop(Color.FromArgb(250,255,180,172),1)},90)};
            root.Children.Add(card);
            var stack=new StackPanel();
            card.Child=stack;
            var head=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Center};
            var bang=CachedEmojiArt("\U0001F6A8");
            if (bang!=null) head.Children.Add(new Image {Source=bang,Width=54,Height=54,Margin=new Thickness(0,0,14,0)});
            head.Children.Add(new TextBlock {Text="ТЕРМІНОВО",FontSize=46,FontWeight=FontWeights.Black,Foreground=new SolidColorBrush(Color.FromRgb(196,18,32)),VerticalAlignment=VerticalAlignment.Center});
            if (bang!=null) head.Children.Add(new Image {Source=bang,Width=54,Height=54,Margin=new Thickness(14,0,0,0)});
            stack.Children.Add(head);
            stack.Children.Add(new TextBlock {Text="від: "+msg.Sender,FontSize=20,FontWeight=FontWeights.SemiBold,Foreground=Ink,HorizontalAlignment=HorizontalAlignment.Center,Margin=new Thickness(0,6,0,18)});
            bool attachments=msg.Items.Length>0;
            var link=LinkCard(msg.Text);
            double contentBudget=Math.Max(100,area.Height-310-(link==null ? 0 : 94));
            double textHeight=Math.Min(area.Height*0.16,contentBudget*0.30);
            if(msg.Text.Length>0) {
                var body=JournalId(JournalBody(msg.Text),"UrgentText");
                body.HorizontalAlignment=HorizontalAlignment.Center;
                body.FontSize=34; body.FontWeight=FontWeights.SemiBold; body.MaxHeight=attachments ? textHeight : Math.Min(contentBudget,area.Height*0.45);
                var bodyBox=body as Control; if (bodyBox!=null) bodyBox.HorizontalContentAlignment=HorizontalAlignment.Center;
                var flow=body as RichTextBox; if (flow!=null) { flow.Document.FontSize=34; flow.Document.TextAlignment=TextAlignment.Center; foreach (var img in FindImages(flow.Document)) img.Width=img.Height=44; flow.Width=Double.NaN; flow.Document.PageWidth=Double.NaN; }
                var tb=body as TextBox; if (tb!=null) tb.TextAlignment=TextAlignment.Center;
                stack.Children.Add(body);
            }
            if(link!=null) {
                link.HorizontalAlignment=HorizontalAlignment.Center;
                stack.Children.Add(JournalId(link,"UrgentLinkPreview"));
            }
            if(attachments) {
                var media=JournalId(new ScrollViewer {Content=JournalFiles(msg,true,urgent:true),
                    MaxHeight=Math.Min(area.Height*0.38,contentBudget-(msg.Text.Length>0 ? textHeight : 0)),
                    VerticalScrollBarVisibility=ScrollBarVisibility.Auto,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,
                    Focusable=false,Margin=new Thickness(0,4,0,0)},"UrgentAttachments");
                AeroTheme.ApplyScrollbars(media);
                stack.Children.Add(media);
                window.SizeChanged+=delegate {
                    if(window.IsVisible && window.Top+window.ActualHeight>area.Bottom)
                        window.Top=Math.Max(area.Top,area.Bottom-window.ActualHeight);
                };
            }
            var open=JournalId(ActionButton("Відкрити розмову",delegate { OpenConversation(msg.ConversationKey); window.Close(); }),"UrgentOpenConversation");
            JournalActionFace(open); open.HorizontalAlignment=HorizontalAlignment.Center; open.Margin=new Thickness(0,22,0,0); open.FontSize=16; open.Padding=new Thickness(22,8,22,8);
            stack.Children.Add(open);
            var close=GlassClose(root,window.Close,40);
            close.HorizontalAlignment=HorizontalAlignment.Right; close.VerticalAlignment=VerticalAlignment.Top; close.Margin=new Thickness(0,14,14,0);
            root.Children.Add(close);
            AddGreySurface(root,window,2);
            window.Content=root;
            window.KeyDown+=delegate(object s,KeyEventArgs e) { if (e.Key==Key.Escape) window.Close(); };
            // Pulse the red glow so the eye is drawn to it.
            if (Motion.Enabled) glow.BeginAnimation(DropShadowEffect.OpacityProperty,new DoubleAnimation(0.35,1,TimeSpan.FromMilliseconds(700)) {AutoReverse=true,RepeatBehavior=RepeatBehavior.Forever});
            return window;
        }

        void ShowUrgentBanner(JournalEntry msg) {
            var window=BuildUrgentBanner(msg);
            var root=(Grid)window.Content;
            window.Opacity=0;
            window.ContentRendered+=delegate {
                var t=TimeSpan.FromMilliseconds(Motion.Enabled ? 260 : 0);
                window.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,t));
                var s=new ScaleTransform(0.85,0.85); root.RenderTransformOrigin=new Point(0.5,0.5); root.RenderTransform=s;
                var grow=new DoubleAnimation(1,TimeSpan.FromMilliseconds(Motion.Enabled ? 420 : 0)) {EasingFunction=new BackEase {Amplitude=0.45,EasingMode=EasingMode.EaseOut}};
                s.BeginAnimation(ScaleTransform.ScaleXProperty,grow); s.BeginAnimation(ScaleTransform.ScaleYProperty,grow);
                System.Media.SystemSounds.Exclamation.Play();
            };
            window.Show(); window.Activate();
        }

        static IEnumerable<Image> FindImages(System.Windows.Documents.FlowDocument doc) {
            foreach (var block in doc.Blocks.OfType<System.Windows.Documents.Paragraph>())
                foreach (var inline in block.Inlines.OfType<System.Windows.Documents.InlineUIContainer>())
                    if (inline.Child is Image) yield return (Image)inline.Child;
        }
    }
}
