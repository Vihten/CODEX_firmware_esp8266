using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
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
                    set(!get());
                    b.Background=get() ? (Brush)new LinearGradientBrush(Color.FromArgb(255,190,228,255),Color.FromArgb(255,92,168,232),90) : Brushes.Transparent;
                    b.ToolTip=label+(get() ? " · увімкнено" : "");
                });
                var art=CachedEmojiArt(emoji);
                b.Content=art!=null ? (object)new Image {Source=art,Width=20,Height=20} : (object)new TextBlock {Text=emoji};
                if (b.Content is Image) RenderOptions.SetBitmapScalingMode((Image)b.Content,BitmapScalingMode.HighQuality);
                ComposerId(b,label=="Анонімно" ? "AnonymousToggle" : "UrgentToggle");
                return b;
            };
            glyphs.Children.Insert(at,make("Терміново","‼️",delegate { return composeUrgent; },delegate(bool v) { composeUrgent=v; }));
            glyphs.Children.Insert(at,make("Анонімно","\U0001F3AD",delegate { return composeAnonymous; },delegate(bool v) { composeAnonymous=v; }));
        }

        void ResetMessageFlags(Panel glyphs) {
            composeAnonymous=composeUrgent=false;
            foreach (var b in glyphs.Children.OfType<Button>()) {
                var id=System.Windows.Automation.AutomationProperties.GetAutomationId(b);
                if (id=="AnonymousToggle" || id=="UrgentToggle") b.Background=Brushes.Transparent;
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
        void ShowUrgentBanner(JournalEntry msg) {
            var area=SystemParameters.WorkArea;
            var window=new Window {WindowStyle=WindowStyle.None,AllowsTransparency=true,Background=Brushes.Transparent,ResizeMode=ResizeMode.NoResize,
                Topmost=true,ShowInTaskbar=true,Title="ТЕРМІНОВО · "+msg.Sender,SizeToContent=SizeToContent.Height,Width=Math.Min(980,area.Width*0.72),FontFamily=ReadingFace,
                WindowStartupLocation=WindowStartupLocation.CenterScreen};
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
            var body=JournalBody(msg.Text);
            body.HorizontalAlignment=HorizontalAlignment.Center;
            body.FontSize=34; body.FontWeight=FontWeights.SemiBold; body.MaxHeight=area.Height*0.45;
            var bodyBox=body as Control; if (bodyBox!=null) bodyBox.HorizontalContentAlignment=HorizontalAlignment.Center;
            var flow=body as RichTextBox; if (flow!=null) { flow.Document.FontSize=34; flow.Document.TextAlignment=TextAlignment.Center; foreach (var img in FindImages(flow.Document)) img.Width=img.Height=44; flow.Width=Double.NaN; flow.Document.PageWidth=Double.NaN; }
            var tb=body as TextBox; if (tb!=null) tb.TextAlignment=TextAlignment.Center;
            stack.Children.Add(body);
            var open=ActionButton("Відкрити розмову",delegate { OpenConversation(msg.ConversationKey); window.Close(); });
            JournalActionFace(open); open.HorizontalAlignment=HorizontalAlignment.Center; open.Margin=new Thickness(0,22,0,0); open.FontSize=16; open.Padding=new Thickness(22,8,22,8);
            stack.Children.Add(open);
            var close=GlassClose(root,window.Close,40);
            close.HorizontalAlignment=HorizontalAlignment.Right; close.VerticalAlignment=VerticalAlignment.Top; close.Margin=new Thickness(0,14,14,0);
            root.Children.Add(close);
            window.Content=root;
            window.KeyDown+=delegate(object s,KeyEventArgs e) { if (e.Key==Key.Escape) window.Close(); };
            // Pulse the red glow so the eye is drawn to it.
            if (Motion.Enabled) glow.BeginAnimation(DropShadowEffect.OpacityProperty,new DoubleAnimation(0.35,1,TimeSpan.FromMilliseconds(700)) {AutoReverse=true,RepeatBehavior=RepeatBehavior.Forever});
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
