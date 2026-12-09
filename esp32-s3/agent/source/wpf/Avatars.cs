using System;
using System.Collections.Generic;
using System.Linq;
using System.IO;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace OfficeChat {
    // An aqua halo around an avatar: still and hidden while the person's AI is idle,
    // a slowly orbiting light ring with a breathing glow while it works.
    sealed class AiHalo : Grid {
        readonly Ellipse ring, glow, bead;
        readonly RotateTransform spin=new RotateTransform();
        readonly ScaleTransform breath=new ScaleTransform(1,1);
        bool working;

        public AiHalo(double size) {
            Width=size; Height=size; IsHitTestVisible=false;
            var glowBrush=new RadialGradientBrush(Color.FromArgb(170,0x5C,0xE1,0xFF),Color.FromArgb(0,0x5C,0xE1,0xFF));
            glowBrush.Freeze();
            glow=new Ellipse {Fill=glowBrush,Opacity=0,RenderTransformOrigin=new Point(0.5,0.5),RenderTransform=breath,Margin=new Thickness(-4)};
            var sweep=new LinearGradientBrush {StartPoint=new Point(0,0.5),EndPoint=new Point(1,0.5)};
            sweep.GradientStops.Add(new GradientStop(Color.FromArgb(0,0x7F,0xE9,0xFF),0));
            sweep.GradientStops.Add(new GradientStop(Color.FromArgb(255,0x34,0xC8,0xFF),0.6));
            sweep.GradientStops.Add(new GradientStop(Color.FromArgb(255,0xA4,0xFF,0xD2),1));
            sweep.Freeze();
            var spinner=new Grid {RenderTransformOrigin=new Point(0.5,0.5),RenderTransform=spin};
            ring=new Ellipse {Stroke=sweep,StrokeThickness=2.4,Opacity=0};
            // A small air bead rides the ring, so the motion reads even at avatar size.
            bead=new Ellipse {Width=6,Height=6,Fill=Brushes.White,Stroke=new SolidColorBrush(Color.FromArgb(200,0x34,0xC8,0xFF)),
                StrokeThickness=1,HorizontalAlignment=HorizontalAlignment.Right,VerticalAlignment=VerticalAlignment.Center,
                Margin=new Thickness(0,0,-1.8,0),Opacity=0};
            spinner.Children.Add(ring);
            spinner.Children.Add(bead);
            Children.Add(glow);
            Children.Add(spinner);
            AutomationProperties.SetItemStatus(this,"ШІ не працює");
        }

        public bool Working {
            get { return working; }
            set {
                if (value==working) return;
                working=value;
                AutomationProperties.SetItemStatus(this,working ? "ШІ працює" : "ШІ не працює");
                var fade=TimeSpan.FromMilliseconds(working ? 420 : 700);
                foreach (var part in new UIElement[] {ring,glow,bead})
                    part.BeginAnimation(OpacityProperty,new DoubleAnimation(working ? 1 : 0,fade) {EasingFunction=new SineEase()});
                if (working && Motion.Enabled) {
                    spin.BeginAnimation(RotateTransform.AngleProperty,new DoubleAnimation(0,360,TimeSpan.FromSeconds(2.2)) {RepeatBehavior=RepeatBehavior.Forever});
                    var pulse=new DoubleAnimation(0.9,1.14,TimeSpan.FromSeconds(1.2)) {AutoReverse=true,RepeatBehavior=RepeatBehavior.Forever,
                        EasingFunction=new SineEase {EasingMode=EasingMode.EaseInOut}};
                    breath.BeginAnimation(ScaleTransform.ScaleXProperty,pulse);
                    breath.BeginAnimation(ScaleTransform.ScaleYProperty,pulse);
                } else if (!working) {
                    // Let the fade finish before the orbit stops, so it never freezes mid-glow.
                    var stop=new DispatcherTimer {Interval=fade};
                    stop.Tick+=delegate {
                        stop.Stop();
                        if (this.working) return;
                        spin.BeginAnimation(RotateTransform.AngleProperty,null);
                        breath.BeginAnimation(ScaleTransform.ScaleXProperty,null);
                        breath.BeginAnimation(ScaleTransform.ScaleYProperty,null);
                    };
                    stop.Start();
                }
            }
        }
    }

    partial class ChatApp {
        // Accessories worn by the same glass person, one per group: on the head, on the face, and facial hair.
        // The look travels as "head.face.beard" with empty groups left out, so a lone legacy name stays readable
        // by older clients. "tie" and "scarf" are kept only to draw looks chosen before the groups existed.
        static readonly string[] AccessoryGroupTitles={"Голова","Обличчя","Борода й вуса"};
        static readonly string[][] AccessoryGroups={
            new[] {"cap","beanie","crown","hair","bun","bow","flower","headset","tophat","party"},
            new[] {"glasses","sunglasses","square","monocle","goggles","mask"},
            new[] {"mustache","handlebar","beard","goatee","stubble"}};
        static readonly string[] LegacyAccessories={"tie","scarf"};

        static int AccessoryGroup(string token) {
            for (int g=0;g<AccessoryGroups.Length;g++) if (Array.IndexOf(AccessoryGroups[g],token)>=0) return g;
            return Array.IndexOf(LegacyAccessories,token)>=0 ? AccessoryGroups.Length : -1;
        }

        // Canonical look string, or "" when anything in it is unknown or two items share a group.
        static string NormalizeLook(string look) {
            if (String.IsNullOrEmpty(look) || look.Length>40) return "";
            var slots=new string[AccessoryGroups.Length+1];
            foreach (var token in look.Split('.')) {
                int g=AccessoryGroup(token);
                if (g<0 || slots[g]!=null) return "";
                slots[g]=token;
            }
            return String.Join(".",slots.Where(s=>s!=null).ToArray());
        }

        static string LookSlot(string look,int group) {
            foreach (var token in (look ?? "").Split('.')) if (token.Length>0 && AccessoryGroup(token)==group) return token;
            return "";
        }

        static string WithSlot(string look,int group,string token) {
            // Picking anything retires a legacy tie or scarf, which the groups no longer offer.
            var slots=new string[AccessoryGroups.Length];
            for (int g=0;g<slots.Length;g++) slots[g]=g==group ? token : LookSlot(look,g);
            return NormalizeLook(String.Join(".",slots.Where(s=>!String.IsNullOrEmpty(s)).ToArray()));
        }

        static string AccessoryTitle(string token) {
            switch (token) {
                case "cap": return "Кепка"; case "beanie": return "Шапка"; case "crown": return "Корона";
                case "hair": return "Зачіска"; case "bun": return "Гулька"; case "bow": return "Бантик";
                case "flower": return "Квітка"; case "headset": return "Гарнітура"; case "tophat": return "Циліндр";
                case "party": return "Святковий ковпак"; case "glasses": return "Окуляри"; case "sunglasses": return "Сонцезахисні окуляри";
                case "square": return "Квадратні окуляри"; case "monocle": return "Монокль"; case "goggles": return "Окуляри-маска";
                case "mask": return "Карнавальна маска"; case "mustache": return "Вуса"; case "handlebar": return "Підкручені вуса";
                case "beard": return "Борода"; case "goatee": return "Цапина борідка"; case "stubble": return "Щетина";
            }
            return token;
        }
        static readonly string[][] AvatarPalettes={
            new[] {"#5BC0FF","#0B5FC4"}, new[] {"#5FF0D0","#0E8F86"}, new[] {"#A6EE6E","#2F9A3A"}, new[] {"#FFD36B","#E0700F"},
            new[] {"#FF9DB5","#C8325B"}, new[] {"#C4A9FF","#5B3CC4"}, new[] {"#9FE4FF","#2A7FB8"}, new[] {"#B9C6D4","#4A5A6E"},
            new[] {"#7FB2FF","#1B3F9E"}, new[] {"#7FF5F0","#0A8A9E"}, new[] {"#E4FF7A","#6E9E12"}, new[] {"#FFB08A","#D2462A"},
            new[] {"#FF8A8A","#B01E2E"}, new[] {"#FF9EF0","#A8288E"}, new[] {"#E7C29A","#7A4A22"}, new[] {"#8C98A8","#232B38"}};

        string selfEmoji="", selfPalette="", selfName="", selfColor="";
        readonly List<AvatarView> selfViews=new List<AvatarView>();
        readonly List<AiHalo> selfHalos=new List<AiHalo>();
        Popup selfPicker;
        FileSystemWatcher[] aiWatchers;
        long aiLastWriteTicks;
        DispatcherTimer aiTimer;

        // One avatar: a glass bubble with an initial or an emoji, optionally wrapped in an AI halo.
        sealed class AvatarView {
            public Grid Root;
            public Border Bubble;
            public TextBlock Initial;
            public Image Emoji;
            public Border Figure;
            public bool Bare;
            public AiHalo Halo;
        }

        string ProfilePath() {
            return System.IO.Path.Combine(Root,"profile.json");
        }

        void LoadProfile() {
            try {
                var path=ProfilePath();
                var file=new FileInfo(path);
                if (!file.Exists || file.Length>1024) return;
                var data=new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(File.ReadAllText(path));
                object v;
                if (data.TryGetValue("style",out v) && v is string) selfEmoji=NormalizeLook((string)v);
                if (data.TryGetValue("palette",out v) && v is string && System.Text.RegularExpressions.Regex.IsMatch((string)v,@"\A(?:[0-9]|1[0-5])?\z")) selfPalette=(string)v;
            } catch (Exception) {}
        }

        void SaveProfile() {
            try {
                var path=ProfilePath();
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path));
                var data=new Dictionary<string,object> {{"style",selfEmoji},{"palette",selfPalette}};
                var temp=path+"."+Guid.NewGuid().ToString("N");
                try {
                    File.WriteAllText(temp,new JavaScriptSerializer().Serialize(data));
                    if (File.Exists(path)) File.Replace(temp,path,null);
                    else File.Move(temp,path);
                } finally { File.Delete(temp); }
            } catch (Exception) {}
        }

        static Brush PaletteBrush(string key) {
            int index;
            if (!Int32.TryParse(key,out index) || index<0 || index>=AvatarPalettes.Length) return null;
            var brush=new LinearGradientBrush((Color)ColorConverter.ConvertFromString(AvatarPalettes[index][0]),
                (Color)ColorConverter.ConvertFromString(AvatarPalettes[index][1]),new Point(0.2,0),new Point(0.8,1));
            brush.Freeze();
            return brush;
        }

        // Glass bubble: color body, top gloss, bottom caustic light and a thin white rim.
        // A bare figure: the person alone, with no disc, rim or glass dome around it.
        AvatarView MakeBareFigure(double size) {
            var view=new AvatarView {Bare=true};
            view.Root=new Grid {Width=size,Height=size,VerticalAlignment=VerticalAlignment.Center};
            view.Halo=new AiHalo(size);
            view.Initial=new TextBlock();
            view.Emoji=new Image();
            view.Figure=new Border {IsHitTestVisible=false};
            view.Bubble=new Border {Width=size,Height=size,Child=view.Figure};
            view.Root.Children.Add(view.Bubble);
            return view;
        }

        AvatarView MakeAvatar(double size,bool halo) {
            var view=new AvatarView();
            view.Root=new Grid {Width=size,Height=size,VerticalAlignment=VerticalAlignment.Center};
            // AI state is shown by the figure itself (typing hands); the halo only tracks state, it is not drawn.
            if (halo) view.Halo=new AiHalo(size);
            view.Initial=ComposerLabel("",OnAccent);
            view.Initial.FontWeight=FontWeights.SemiBold;
            view.Initial.FontSize=Math.Max(10,size*0.42);
            view.Initial.HorizontalAlignment=HorizontalAlignment.Center;
            view.Initial.VerticalAlignment=VerticalAlignment.Center;
            view.Emoji=new Image {Width=size*0.62,Height=size*0.62,Visibility=Visibility.Collapsed,
                HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center};
            RenderOptions.SetBitmapScalingMode(view.Emoji,BitmapScalingMode.HighQuality);
            var faceElement=AvatarFace(view.Initial);
            var face=faceElement as Grid;
            if (face==null) {face=new Grid(); face.Children.Add(faceElement);}
            face.Children.Add(view.Emoji);
            view.Figure=new Border {IsHitTestVisible=false,
                Clip=new EllipseGeometry(new Point(size/2-1,size/2-1),size/2-1,size/2-1)};
            Grid.SetRowSpan(view.Figure,2);
            face.Children.Insert(0,view.Figure);
            view.Bubble=new Border {Width=size,Height=size,CornerRadius=new CornerRadius(size/2),Child=face,Background=Accent,
                HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center};
            view.Root.Children.Add(view.Bubble);
            return view;
        }

        void PaintAvatar(AvatarView view,string name,string color,string emoji,string palette) {
            string initial=String.IsNullOrWhiteSpace(name) ? "?" : System.Globalization.StringInfo.GetNextTextElement(name.Trim()).ToUpperInvariant();
            view.Initial.Text=initial;
            view.Initial.Visibility=Visibility.Collapsed;
            Color dark, light;
            FigureColors(color,palette,out light,out dark);
            // The disc behind the figure is pale sky glass; the person carries the color.
            var disc=new RadialGradientBrush(Color.FromRgb(0xFF,0xFF,0xFF),Mix(light,Colors.White,0.55)) {
                Center=new Point(0.5,0.35),GradientOrigin=new Point(0.45,0.2),RadiusX=0.75,RadiusY=0.75};
            disc.Freeze();
            view.Bubble.Background=view.Bare ? Brushes.Transparent : (Brush)disc;
            view.Bubble.BorderBrush=new SolidColorBrush(Mix(dark,Colors.White,0.45));
            view.Bubble.BorderThickness=new Thickness(view.Bare ? 0 : 1);
            // Rebuild the figure only when its look really changes: a periodic status refresh must not reset a
            // pose that is playing (a raised arm, typing hands) by swapping in a fresh figure.
            string look=light.ToString()+"|"+dark.ToString()+"|"+(emoji ?? "");
            if (view.Figure.Child==null || !Equals(view.Figure.Tag,look)) {
                view.Figure.Child=AeroFigure(light,dark,emoji ?? "");
                view.Figure.Tag=look;
            }
            if (selfViews.Contains(view)) SetTyping((FrameworkElement)view.Figure.Child,aiShownWorking);
        }

        static Color Mix(Color a,Color b,double t) {
            return Color.FromRgb((byte)(a.R+(b.R-a.R)*t),(byte)(a.G+(b.G-a.G)*t),(byte)(a.B+(b.B-a.B)*t));
        }

        static void FigureColors(string color,string palette,out Color light,out Color dark) {
            int index;
            if (Int32.TryParse(palette,out index) && index>=0 && index<AvatarPalettes.Length) {
                light=(Color)ColorConverter.ConvertFromString(AvatarPalettes[index][0]);
                dark=(Color)ColorConverter.ConvertFromString(AvatarPalettes[index][1]);
                return;
            }
            Color baseColor=Color.FromRgb(0x1E,0x88,0xD8);
            if (color!=null && System.Text.RegularExpressions.Regex.IsMatch(color,@"^#[a-fA-F0-9]{6}$"))
                baseColor=(Color)ColorConverter.ConvertFromString(color);
            light=Mix(baseColor,Colors.White,0.42);
            dark=baseColor;
        }

        sealed class FigureArms {
            public UIElement Resting, Typing;
            public TranslateTransform Left, Right;
            public bool On;
            public UIElement RestL, RestR, RaiseL, RaiseR;
            public RotateTransform HeadTurn; public TranslateTransform HeadShift;
            public int CatchSide; public bool CatchBoth; public double Look;
        }

        long activityExpiresMs;
        // Null selects transcript hints only after a legacy worker has identified itself.
        bool? selfTelemetry=false;

        bool RosterActivityFresh {
            get { return DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()<activityExpiresMs; }
        }

        void RefreshAvatarActivity() {
            bool fresh=RosterActivityFresh;
            foreach (var seat in composerSeats)
                SetTyping(FigureOf(seat.Avatar),fresh && seat.AiWorking);
            foreach (var desk in mapDesks)
                if (desk.Binding!=null && !selfViews.Contains(desk.Avatar))
                    SetTyping(FigureOf(desk.Avatar),fresh && desk.Binding.AiWorking);
            var current=composerSeats.FirstOrDefault(seat=>seat.Id==ConversationId);
            SetTyping(FigureOf(headerFigure),fresh && current!=null && current.AiWorking);
            bool working=AiWorkingNow();
            foreach (var halo in selfHalos) halo.Working=working;
            foreach (var view in selfViews) SetTyping(FigureOf(view),working);
        }

        static FrameworkElement FigureOf(AvatarView view) {
            return view==null || view.Figure==null ? null : view.Figure.Child as FrameworkElement;
        }

        // Catching a dragged file: the head turns towards it and the arm on its side lifts up to grab it;
        // with "both" (the file is right over this desk) both arms go up. side: -1 left, 1 right, 0 relax.
        static void SetCatch(FrameworkElement figure,int side,double look,bool both) {
            var arms=figure==null ? null : figure.Tag as FigureArms;
            if (arms==null || arms.RaiseL==null) return;
            look=side==0 ? 0 : Math.Max(-1,Math.Min(1,look));
            // Only re-aim when the gaze really changes, so the head glides instead of restarting every mouse move.
            if (Math.Abs(look-arms.Look)>0.12 || (side==0 && arms.Look!=0)) {
                arms.Look=look;
                var glide=new CubicEase {EasingMode=EasingMode.EaseOut};
                arms.HeadTurn.BeginAnimation(RotateTransform.AngleProperty,new DoubleAnimation(look*12,TimeSpan.FromMilliseconds(320)) {EasingFunction=glide});
                arms.HeadShift.BeginAnimation(TranslateTransform.XProperty,new DoubleAnimation(look*1.1,TimeSpan.FromMilliseconds(320)) {EasingFunction=glide});
            }
            both=false;
            bool left=side<0, right=side>0;
            if (arms.CatchSide==side) return;
            arms.CatchSide=side;
            Action<UIElement,UIElement,bool> lift=delegate(UIElement raise,UIElement rest,bool up) {
                var scale=(ScaleTransform)raise.RenderTransform;
                var glide=new CubicEase {EasingMode=up ? EasingMode.EaseOut : EasingMode.EaseInOut};
                raise.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(up ? 1 : 0,TimeSpan.FromMilliseconds(up ? 200 : 240)));
                scale.BeginAnimation(ScaleTransform.ScaleYProperty,new DoubleAnimation(up ? 1 : 0.35,TimeSpan.FromMilliseconds(up ? 340 : 280)) {EasingFunction=glide});
                rest.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(up || arms.On ? 0 : 1,TimeSpan.FromMilliseconds(up ? 160 : 260)));
            };
            lift(arms.RaiseL,arms.RestL,left);
            lift(arms.RaiseR,arms.RestR,right);
            arms.Typing.Opacity=(left || right) ? 0 : 1;
        }

        // Typing: the hands tap the keys in turns, slightly out of step like real fingers.
        static void SetTyping(FrameworkElement figure,bool on) {
            var arms=figure==null ? null : figure.Tag as FigureArms;
            if (arms==null || arms.On==on) return;
            arms.On=on;
            int ms=Motion.Enabled ? 260 : 0;
            UIElement show=on ? arms.Typing : arms.Resting, hide=on ? arms.Resting : arms.Typing;
            show.Visibility=Visibility.Visible;
            show.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0,1,TimeSpan.FromMilliseconds(ms)) {EasingFunction=new SineEase {EasingMode=EasingMode.EaseInOut}});
            var gone=new DoubleAnimation(0,TimeSpan.FromMilliseconds(ms)) {EasingFunction=new SineEase {EasingMode=EasingMode.EaseInOut}};
            bool want=on;
            gone.Completed+=delegate { if (arms.On==want) hide.Visibility=Visibility.Collapsed; };
            hide.BeginAnimation(UIElement.OpacityProperty,gone);
            if (on && Motion.Enabled) {
                arms.Left.BeginAnimation(TranslateTransform.YProperty,TapLoop(0));
                arms.Right.BeginAnimation(TranslateTransform.YProperty,TapLoop(430));
                arms.Left.BeginAnimation(TranslateTransform.XProperty,SwayLoop(1.0,1900));
                arms.Right.BeginAnimation(TranslateTransform.XProperty,SwayLoop(-0.9,2300));
            } else {
                foreach (var t in new[] {arms.Left,arms.Right}) {
                    t.BeginAnimation(TranslateTransform.YProperty,new DoubleAnimation(0,TimeSpan.FromMilliseconds(ms)));
                    t.BeginAnimation(TranslateTransform.XProperty,new DoubleAnimation(0,TimeSpan.FromMilliseconds(ms)));
                }
            }
        }

        // A soft key press: the hand eases down, rests a moment, lifts gently; two quick taps then a pause.
        static AnimationTimeline TapLoop(int offset) {
            var k=new DoubleAnimationUsingKeyFrames {RepeatBehavior=RepeatBehavior.Forever,Duration=TimeSpan.FromMilliseconds(1100),BeginTime=TimeSpan.FromMilliseconds(offset)};
            var soft=new KeySpline(0.45,0,0.55,1);
            k.KeyFrames.Add(new SplineDoubleKeyFrame(0,KeyTime.FromTimeSpan(TimeSpan.Zero)));
            k.KeyFrames.Add(new SplineDoubleKeyFrame(-0.8,KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(170)),soft));
            k.KeyFrames.Add(new SplineDoubleKeyFrame(0.25,KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(330)),soft));
            k.KeyFrames.Add(new SplineDoubleKeyFrame(-0.6,KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(500)),soft));
            k.KeyFrames.Add(new SplineDoubleKeyFrame(0,KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(700)),soft));
            k.KeyFrames.Add(new SplineDoubleKeyFrame(0,KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(1100))));
            return k;
        }
        static AnimationTimeline SwayLoop(double by,int ms) {
            return new DoubleAnimation(-by*0.5,by*0.5,TimeSpan.FromMilliseconds(ms)) {AutoReverse=true,RepeatBehavior=RepeatBehavior.Forever,EasingFunction=new SineEase {EasingMode=EasingMode.EaseInOut}};
        }

        static Geometry G(string data) { var g=Geometry.Parse(data); g.Freeze(); return g; }

        // A glossy jelly person in the classic Aero messenger style: a big glass head, a wide bell body
        // whose arms are rounded lobes merged into its sides, a dark rim, a bright cap of gloss on top
        // and cyan light glowing up from below.
        static FrameworkElement AeroFigure(Color light,Color dark,string style) {
            var canvas=new Canvas {Width=32,Height=36};
            Color glow=Mix(light,Color.FromRgb(0x5A,0xF4,0xF6),0.55);
            var edge=new SolidColorBrush(Mix(dark,Colors.Black,0.35)); edge.Freeze();
            var jelly=new LinearGradientBrush {StartPoint=new Point(0.5,0),EndPoint=new Point(0.5,1)};
            jelly.GradientStops.Add(new GradientStop(dark,0));
            jelly.GradientStops.Add(new GradientStop(Mix(dark,light,0.5),0.55));
            jelly.GradientStops.Add(new GradientStop(glow,1));
            jelly.Freeze();
            var headFill=new RadialGradientBrush {GradientOrigin=new Point(0.5,0.95),Center=new Point(0.5,0.75),RadiusX=0.75,RadiusY=0.75};
            headFill.GradientStops.Add(new GradientStop(glow,0));
            headFill.GradientStops.Add(new GradientStop(Mix(dark,light,0.35),0.65));
            headFill.GradientStops.Add(new GradientStop(dark,1));
            headFill.Freeze();
            var gloss=new LinearGradientBrush(Color.FromArgb(240,255,255,255),Color.FromArgb(30,255,255,255),90); gloss.Freeze();
            var soft=new LinearGradientBrush(Color.FromArgb(150,255,255,255),Color.FromArgb(0,255,255,255),90); soft.Freeze();
            var crease=new SolidColorBrush(Color.FromArgb(120,Mix(dark,Colors.Black,0.3).R,Mix(dark,Colors.Black,0.3).G,Mix(dark,Colors.Black,0.3).B)); crease.Freeze();
            var ink=new SolidColorBrush(Color.FromRgb(0x1C,0x2E,0x44)); ink.Freeze();
            Action<string,Brush,Brush,double> add=delegate(string d,Brush fill,Brush stroke,double width) {
                canvas.Children.Add(new System.Windows.Shapes.Path {Data=G(d),Fill=fill,Stroke=stroke,StrokeThickness=width,
                    StrokeLineJoin=PenLineJoin.Round,StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round});
            };
            style=NormalizeLook(style);
            var worn=new HashSet<string>(style.Split('.'));
            if (worn.Contains("bun")) add("M16,0.2 A2.4,2.4 0 1 1 15.99,0.2 Z",headFill,edge,0.7);
            // Bell body with the arms folded into its sides.
            int torsoSlot=canvas.Children.Count;
            add("M7.6,33 C7.2,26.6 8.4,21.6 11.4,19.6 C12.9,18.7 14.4,18.3 16,18.3 C17.6,18.3 19.1,18.7 20.6,19.6 C23.6,21.6 24.8,26.6 24.4,33 C24.3,34.5 23.3,35.3 21.8,35.3 H10.2 C8.7,35.3 7.7,34.5 7.6,33 Z",jelly,edge,0.9);
            // Shoulder gloss and the soft highlight on each arm lobe.
            add("M11.4,23.4 C12,20.9 13.8,19.6 16,19.6 C18.2,19.6 20,20.9 20.6,23.4 C18.8,22.5 13.2,22.5 11.4,23.4 Z",soft,null,0);
            if (worn.Contains("tie")) add("M16,18.8 L17.7,21 L16.8,28.2 L16,29.2 L15.2,28.2 L14.3,21 Z",new SolidColorBrush(Color.FromRgb(0xE8,0x4A,0x5F)),edge,0.45);
            int armSlot=canvas.Children.Count;
            // Head: glass sphere, cyan light pooling at its chin, a broad gloss cap.
            add("M16,1.9 A7.6,7.6 0 1 1 15.99,1.9 Z",headFill,edge,0.9);
            add("M10.6,7.4 C10.6,4.4 13,2.9 16,2.9 C19,2.9 21.4,4.4 21.4,7.4 C21.4,9 19.2,9.7 16,9.7 C12.8,9.7 10.6,9 10.6,7.4 Z",gloss,null,0);
            // Facial hair first, then what sits on the face, then the head wear on top of both.
            foreach (var token in new[] {LookSlot(style,3),LookSlot(style,2),LookSlot(style,1),LookSlot(style,0)})
            switch (token) {
                case "headset":
                    add("M7.6,11 C7.6,4.8 11.4,1.4 16,1.4 C20.6,1.4 24.4,4.8 24.4,11",null,ink,1.3);
                    add("M6.2,9.2 H9 V14 H6.2 Z",new SolidColorBrush(Color.FromRgb(0x2B,0x3F,0x5A)),ink,0.4);
                    add("M23,9.2 H25.8 V14 H23 Z",new SolidColorBrush(Color.FromRgb(0x2B,0x3F,0x5A)),ink,0.4);
                    add("M7.6,13.8 C7.6,16.6 10,17.2 12.6,16.4",null,ink,0.9);
                    break;
                case "glasses":
                    var lens=new SolidColorBrush(Color.FromArgb(110,255,255,255)); lens.Freeze();
                    add("M12.6,8.4 A2.4,2.4 0 1 1 12.59,8.4 Z",lens,ink,0.9);
                    add("M19.4,8.4 A2.4,2.4 0 1 1 19.39,8.4 Z",lens,ink,0.9);
                    add("M15,10.6 C15.6,10.1 16.4,10.1 17,10.6",null,ink,0.8);
                    break;
                case "sunglasses":
                    var shade=new LinearGradientBrush(Color.FromRgb(0x4A,0x5C,0x78),Color.FromRgb(0x10,0x18,0x26),90); shade.Freeze();
                    add("M10,8.4 H15 V11.2 C15,12.5 14,13 12.5,13 C10.9,13 10,12.4 10,11 Z",shade,ink,0.5);
                    add("M17,8.4 H22 V11 C22,12.4 21.1,13 19.5,13 C18,13 17,12.5 17,11.2 Z",shade,ink,0.5);
                    add("M15,9.2 H17",null,ink,0.8);
                    add("M10.8,9 L12.4,9",null,new SolidColorBrush(Color.FromArgb(180,255,255,255)),0.6);
                    break;
                case "beanie":
                    var wool=new LinearGradientBrush(Color.FromRgb(0xB9,0x8C,0xFF),Color.FromRgb(0x6A,0x3C,0xD0),90); wool.Freeze();
                    add("M8.4,8.2 C8.4,3.8 11.8,1.8 16,1.8 C20.2,1.8 23.6,3.8 23.6,8.2 Z",wool,edge,0.5);
                    add("M8,7.2 H24 C24.4,7.2 24.6,7.5 24.6,7.9 V9 C24.6,9.4 24.4,9.6 24,9.6 H8 C7.6,9.6 7.4,9.4 7.4,9 V7.9 C7.4,7.5 7.6,7.2 8,7.2 Z",wool,edge,0.5);
                    add("M16,0 A1.7,1.7 0 1 1 15.99,0 Z",new SolidColorBrush(Color.FromRgb(0xF4,0xEE,0xFF)),edge,0.4);
                    break;
                case "crown":
                    var gold=new LinearGradientBrush(Color.FromRgb(0xFF,0xE8,0x7A),Color.FromRgb(0xE0,0x9A,0x10),90); gold.Freeze();
                    add("M10.4,4.6 L11.6,0.6 L14,3.2 L16,0.2 L18,3.2 L20.4,0.6 L21.6,4.6 Z",gold,new SolidColorBrush(Color.FromRgb(0x9A,0x62,0x08)),0.5);
                    break;
                case "hair":
                    var hair=new LinearGradientBrush(Color.FromRgb(0x9A,0x62,0x34),Color.FromRgb(0x5A,0x32,0x16),90); hair.Freeze();
                    add("M8.6,9 C8.4,4.4 11.6,1.8 16,1.8 C20.6,1.8 23.8,4.6 23.4,9.4 C21.8,6.4 18.6,5 15,6.2 C12.6,7 10.4,8.4 8.6,9 Z",hair,edge,0.4);
                    break;
                case "bow":
                    var ribbon=new LinearGradientBrush(Color.FromRgb(0xFF,0x9E,0xC4),Color.FromRgb(0xE0,0x3C,0x7E),90); ribbon.Freeze();
                    add("M19.6,3.6 L23.4,1.4 L23.4,5.8 Z",ribbon,edge,0.4);
                    add("M19.6,3.6 L15.8,1.4 L15.8,5.8 Z",ribbon,edge,0.4);
                    add("M19.6,2.6 A1,1 0 1 1 19.59,2.6 Z",ribbon,edge,0.4);
                    break;
                case "flower":
                    var petal=new SolidColorBrush(Color.FromRgb(0xFF,0xD6,0xEC)); petal.Freeze();
                    foreach (var at in new[] {"M22.4,1.2","M24.8,3","M23.9,5.8","M20.9,5.8","M20,3"})
                        add(at+" a1.3,1.3 0 1 1 -0.01,0 Z",petal,new SolidColorBrush(Color.FromRgb(0xE0,0x5A,0x9A)),0.4);
                    add("M22.4,2.9 A0.9,0.9 0 1 1 22.39,2.9 Z",new SolidColorBrush(Color.FromRgb(0xFF,0xD0,0x3A)),null,0);
                    break;
                case "mustache":
                    var brown=new SolidColorBrush(Color.FromRgb(0x4A,0x2C,0x16)); brown.Freeze();
                    add("M12.2,13.6 C13.2,12.4 15,12.6 16,13.4 C17,12.6 18.8,12.4 19.8,13.6 C18.6,14.8 17,14.8 16,14.2 C15,14.8 13.4,14.8 12.2,13.6 Z",brown,null,0);
                    break;
                case "scarf":
                    var knit=new LinearGradientBrush(Color.FromRgb(0xFF,0x7A,0x6A),Color.FromRgb(0xC8,0x2A,0x32),90); knit.Freeze();
                    add("M9.6,18.2 C12,19.8 20,19.8 22.4,18.2 L22.8,20.4 C20.2,22.2 11.8,22.2 9.2,20.4 Z",knit,edge,0.4);
                    add("M18.6,20.8 L20.8,26.6 L18.4,27 L17.2,21.2 Z",knit,edge,0.4);
                    break;
                case "cap":
                    var capColor=new LinearGradientBrush(Color.FromRgb(0xFF,0x8A,0x5C),Color.FromRgb(0xD9,0x45,0x2E),90); capColor.Freeze();
                    add("M8.5,8 C8.5,4 11.8,1.8 16,1.8 C20.2,1.8 23.5,4 23.5,8 Z",capColor,edge,0.5);
                    add("M15,7.4 H27.2 C27.2,8.8 26.2,9.2 24.2,9.2 H15 Z",capColor,edge,0.5);
                    break;
                case "tophat":
                    var felt=new LinearGradientBrush(Color.FromRgb(0x4A,0x52,0x62),Color.FromRgb(0x14,0x18,0x22),90); felt.Freeze();
                    add("M11.2,6.8 V1.1 C11.2,0.6 11.6,0.3 12.1,0.3 H19.9 C20.4,0.3 20.8,0.6 20.8,1.1 V6.8 Z",felt,ink,0.5);
                    add("M11.2,4.6 H20.8 V6 H11.2 Z",new SolidColorBrush(Color.FromRgb(0xD8,0x3A,0x4A)),null,0);
                    add("M8.6,6.4 H23.4 C24.1,6.4 24.3,6.9 24,7.4 C23.8,7.8 23.4,8 22.9,8 H9.1 C8.6,8 8.2,7.8 8,7.4 C7.7,6.9 7.9,6.4 8.6,6.4 Z",felt,ink,0.5);
                    add("M12.2,1.4 V4",null,new SolidColorBrush(Color.FromArgb(120,255,255,255)),0.7);
                    break;
                case "party":
                    var paper=new LinearGradientBrush(Color.FromRgb(0x7F,0xE8,0xF0),Color.FromRgb(0x1C,0x9C,0xC8),90); paper.Freeze();
                    // A cone worn at a jaunty tilt, so it reads as a hat rather than a stripe on the head.
                    add("M12.4,5.4 C15.8,5.2 19.6,6 22.4,7.6 L23.8,0.7 Z",paper,edge,0.5);
                    var confetti=new SolidColorBrush(Color.FromRgb(0xFF,0xE0,0x4A)); confetti.Freeze();
                    foreach (var dot in new[] {"M16.4,4.3","M19.6,3.9","M22.4,3.4","M20.4,5.8"})
                        add(dot+" a0.6,0.6 0 1 1 -0.01,0 Z",confetti,null,0);
                    add("M23.8,-0.5 A1.2,1.2 0 1 1 23.79,-0.5 Z",new SolidColorBrush(Color.FromRgb(0xFF,0x6A,0x9A)),edge,0.4);
                    break;
                case "square":
                    var pane=new SolidColorBrush(Color.FromArgb(100,255,255,255)); pane.Freeze();
                    add("M10.6,8.6 H14.2 Q15,8.6 15,9.4 V11.6 Q15,12.4 14.2,12.4 H10.6 Q9.8,12.4 9.8,11.6 V9.4 Q9.8,8.6 10.6,8.6 Z",pane,ink,1);
                    add("M17.8,8.6 H21.4 Q22.2,8.6 22.2,9.4 V11.6 Q22.2,12.4 21.4,12.4 H17.8 Q17,12.4 17,11.6 V9.4 Q17,8.6 17.8,8.6 Z",pane,ink,1);
                    add("M15,9.8 H17",null,ink,0.9);
                    break;
                case "monocle":
                    var glassPane=new SolidColorBrush(Color.FromArgb(110,255,255,255)); glassPane.Freeze();
                    var brass=new SolidColorBrush(Color.FromRgb(0xC8,0x8E,0x1E)); brass.Freeze();
                    add("M19.4,8 A2.6,2.6 0 1 1 19.39,8 Z",glassPane,brass,0.9);
                    add("M21.6,11.9 C22.7,13.8 22.5,15.8 21.2,17.6",null,brass,0.5);
                    break;
                case "goggles":
                    var visor=new LinearGradientBrush(Color.FromArgb(210,0x8C,0xF2,0xFF),Color.FromArgb(220,0x1C,0x6E,0xC8),90); visor.Freeze();
                    add("M7.6,10.2 H24.4",null,ink,1.2);
                    add("M9.6,8.2 H22.4 Q23.6,8.2 23.6,9.4 V11.2 Q23.6,12.8 22,12.8 H18.4 Q17.2,12.8 16.6,11.8 Q16,11 15.4,11.8 Q14.8,12.8 13.6,12.8 H10 Q8.4,12.8 8.4,11.2 V9.4 Q8.4,8.2 9.6,8.2 Z",visor,ink,0.6);
                    add("M10,9.2 H13.6",null,new SolidColorBrush(Color.FromArgb(200,255,255,255)),0.6);
                    break;
                case "mask":
                    var velvet=new LinearGradientBrush(Color.FromRgb(0xB0,0x6C,0xF0),Color.FromRgb(0x5A,0x22,0xA8),90); velvet.Freeze();
                    add("F1 M9,8.8 C11,7.9 13.8,8.1 16,9.3 C18.2,8.1 21,7.9 23,8.8 C23.2,11.3 22,12.9 19.8,12.9 C18.2,12.9 17,12.1 16,11.3 C15,12.1 13.8,12.9 12.2,12.9 C10,12.9 8.8,11.3 9,8.8 Z M11,10.5 C11.4,9.7 13,9.6 13.8,10.3 C13.4,11.2 11.6,11.3 11,10.5 Z M21,10.5 C20.6,9.7 19,9.6 18.2,10.3 C18.6,11.2 20.4,11.3 21,10.5 Z",velvet,edge,0.45);
                    add("M23,8.8 C24.4,7.6 25.2,6 25,4.4",null,new SolidColorBrush(Color.FromRgb(0xFF,0xD0,0x3A)),0.7);
                    break;
                case "handlebar":
                    var wax=new SolidColorBrush(Color.FromRgb(0x4A,0x2C,0x16)); wax.Freeze();
                    add("M12.6,13.4 C13.6,12.4 15.2,12.6 16,13.4 C16.8,12.6 18.4,12.4 19.4,13.4 C20.2,14 21,13.6 21.4,12.4 C22,14.4 20.6,15.5 19.2,14.9 C18,14.5 17,14.4 16,14.1 C15,14.4 14,14.5 12.8,14.9 C11.4,15.5 10,14.4 10.6,12.4 C11,13.6 11.8,14 12.6,13.4 Z",wax,null,0);
                    break;
                case "beard":
                    var fur=new LinearGradientBrush(Color.FromRgb(0x7A,0x48,0x22),Color.FromRgb(0x4A,0x2A,0x12),90); fur.Freeze();
                    add("M8.5,11.4 C8.9,15.6 12,18.6 16,18.6 C20,18.6 23.1,15.6 23.5,11.4 C22.5,13.6 21,14.8 19.6,14.8 C18.2,14 17,13.8 16,13.8 C15,13.8 13.8,14 12.4,14.8 C11,14.8 9.5,13.6 8.5,11.4 Z",fur,edge,0.35);
                    add("M12.4,13.7 C13.4,12.6 15,12.7 16,13.4 C17,12.7 18.6,12.6 19.6,13.7 C18.4,14.6 17,14.6 16,14.2 C15,14.6 13.6,14.6 12.4,13.7 Z",fur,null,0);
                    add("M14.6,16 C15.4,16.4 16.6,16.4 17.4,16",null,new SolidColorBrush(Color.FromArgb(150,0x2A,0x16,0x08)),0.6);
                    break;
                case "goatee":
                    var tuft=new SolidColorBrush(Color.FromRgb(0x4A,0x2C,0x16)); tuft.Freeze();
                    add("M14.3,15.3 C14.5,17.2 15.2,18.6 16,18.8 C16.8,18.6 17.5,17.2 17.7,15.3 C16.8,15.8 15.2,15.8 14.3,15.3 Z",tuft,null,0);
                    add("M13.4,13.8 C14.6,13.1 17.4,13.1 18.6,13.8",null,tuft,0.9);
                    break;
                case "stubble":
                    var shadow=new SolidColorBrush(Color.FromArgb(120,0x4A,0x2A,0x12)); shadow.Freeze();
                    add("M8.7,11.8 C9.2,15.6 12.2,18.3 16,18.3 C19.8,18.3 22.8,15.6 23.3,11.8 C22.4,13.8 21,14.6 19.6,14.6 C18.2,14 17,13.9 16,13.9 C15,13.9 13.8,14 12.4,14.6 C11,14.6 9.6,13.8 8.7,11.8 Z",shadow,null,0);
                    break;
            }
            Action<Canvas,string,string,Transform> limb=delegate(Canvas layer,string shape,string shine,Transform move) {
                layer.Children.Add(new System.Windows.Shapes.Path {Data=G(shape),Fill=jelly,Stroke=edge,StrokeThickness=0.9,StrokeLineJoin=PenLineJoin.Round,RenderTransform=move});
                if (shine!=null) layer.Children.Add(new System.Windows.Shapes.Path {Data=G(shine),Fill=soft,RenderTransform=move});
            };
            // Resting: arms are lobes hanging beside the torso from the shoulders, ending above its base.
            var resting=new Canvas();
            var restL=new Canvas(); var restR=new Canvas(); resting.Children.Add(restL); resting.Children.Add(restR);
            limb(restL,"M11,19.8 C6,20.6 3.2,24.8 3,30.2 C2.9,32.6 3.6,33.8 5.3,33.9 C6.8,34 8,33.2 8.4,31.6 C8.1,27.6 8.8,23.2 11,19.8 Z",
                "M4.6,28.4 C4.7,25.2 6,22.9 8.2,21.6 C7.1,23.8 6.6,26.2 6.6,28.8 Z",null);
            limb(restR,"M21,19.8 C26,20.6 28.8,24.8 29,30.2 C29.1,32.6 28.4,33.8 26.7,33.9 C25.2,34 24,33.2 23.6,31.6 C23.9,27.6 23.2,23.2 21,19.8 Z",
                "M27.4,28.4 C27.3,25.2 26,22.9 23.8,21.6 C24.9,23.8 25.4,26.2 25.4,28.8 Z",null);
            // Typing: the same arms swing forward over the torso onto a glass keyboard and tap in turns.
            var typing=new Canvas {Visibility=Visibility.Collapsed};
            var keys=new LinearGradientBrush(Color.FromArgb(245,255,255,255),Color.FromArgb(225,0xB8,0xE4,0xFA),90); keys.Freeze();
            typing.Children.Add(new System.Windows.Shapes.Path {Data=G("M6.5,31.6 H25.5 C26.4,31.6 26.9,32.2 26.9,33 V35 H5.1 V33 C5.1,32.2 5.6,31.6 6.5,31.6 Z"),
                Fill=keys,Stroke=new SolidColorBrush(Color.FromRgb(0x5E,0xA9,0xD6)),StrokeThickness=0.5});
            for (int k=0;k<7;k++) typing.Children.Add(new System.Windows.Shapes.Path {
                Data=G(String.Format(System.Globalization.CultureInfo.InvariantCulture,"M{0},32.5 h1.7 v0.9 h-1.7 Z",7.2+k*2.6)),
                Fill=new SolidColorBrush(Color.FromArgb(150,0x4C,0x8E,0xBE))});
            var leftTap=new TranslateTransform();
            var rightTap=new TranslateTransform();
            limb(typing,"M12.6,22 C12.8,20.3 11.2,19.5 9.6,19.9 C7.1,20.5 5.7,23 5.8,26 C5.9,29.2 7.8,31.7 10.2,32.2 C11.6,32.5 12.9,32 13.4,31 C11.9,28.8 11.4,26 11.9,23.6 C12.1,22.9 12.4,22.4 12.6,22 Z",
                "M7.4,27.6 C7.2,25 8,22.8 9.6,21.6 C9,23.8 8.8,26 9,28.2 Z",leftTap);
            limb(typing,"M19.4,22 C19.2,20.3 20.8,19.5 22.4,19.9 C24.9,20.5 26.3,23 26.2,26 C26.1,29.2 24.2,31.7 21.8,32.2 C20.4,32.5 19.1,32 18.6,31 C20.1,28.8 20.6,26 20.1,23.6 C19.9,22.9 19.6,22.4 19.4,22 Z",
                "M24.6,27.6 C24.8,25 24,22.8 22.4,21.6 C23,23.8 23.2,26 23,28.2 Z",rightTap);
            // The head and everything worn on it move as one layer, so it can turn towards a dragged file.
            var head=new Canvas();
            var headTurn=new RotateTransform(0,16,10); var headShift=new TranslateTransform();
            var headTx=new TransformGroup(); headTx.Children.Add(headTurn); headTx.Children.Add(headShift); head.RenderTransform=headTx;
            while (canvas.Children.Count>armSlot) { var part=canvas.Children[armSlot]; canvas.Children.RemoveAt(armSlot); head.Children.Add(part); }
            canvas.Children.Add(head);
            // Catching: an arm lifts from the shoulder above the head, open lobe up, ready to grab.
            Func<string,string,Point,Canvas> raised=delegate(string shape,string shine,Point shoulder) {
                var layer=new Canvas {Opacity=0,RenderTransform=new ScaleTransform(1,0.35,shoulder.X,shoulder.Y)};
                limb(layer,shape,shine,null);
                return layer;
            };
            var raiseL=raised("M13,21.6 C10,20.8 6.4,18.4 4.4,14 C3.2,11.4 2.8,9 3.6,7.6 C4.4,6.4 6,6.4 6.9,7.6 C7.6,8.6 7.8,10.4 8.4,12.2 C9.4,15.2 11.2,17.6 13.6,19.2 Z",
                "M4.6,11 C4.2,9.4 4.6,8.2 5.6,8 C5.6,9.4 6,10.8 6.6,12 Z",new Point(12,21));
            var raiseR=raised("M19,21.6 C22,20.8 25.6,18.4 27.6,14 C28.8,11.4 29.2,9 28.4,7.6 C27.6,6.4 26,6.4 25.1,7.6 C24.4,8.6 24.2,10.4 23.6,12.2 C22.6,15.2 20.8,17.6 18.4,19.2 Z",
                "M27.4,11 C27.8,9.4 27.4,8.2 26.4,8 C26.4,9.4 26,10.8 25.4,12 Z",new Point(20,21));
            canvas.Children.Insert(armSlot,typing);
            canvas.Children.Insert(torsoSlot,resting);
            int headAt=canvas.Children.IndexOf(head); canvas.Children.Insert(headAt,raiseR); canvas.Children.Insert(headAt,raiseL);
            var view=new Viewbox {Child=canvas,Stretch=Stretch.Uniform,Margin=new Thickness(1.5,2.5,1.5,0)};
            view.Tag=new FigureArms {Resting=resting,Typing=typing,Left=leftTap,Right=rightTap,RestL=restL,RestR=restR,
                RaiseL=raiseL,RaiseR=raiseR,HeadTurn=headTurn,HeadShift=headShift};
            return view;
        }

        void RepaintSelfAvatars() {
            foreach (var view in selfViews) PaintAvatar(view,selfName,selfColor,selfEmoji,selfPalette);
        }

        AvatarView AddSelfAvatar(double size) {
            var view=MakeAvatar(size,true);
            selfViews.Add(view);
            selfHalos.Add(view.Halo);
            view.Halo.Working=AiWorkingNow();
            PaintAvatar(view,selfName,selfColor,selfEmoji,selfPalette);
            return view;
        }

        void UpdateSelfIdentity(string name,string color) {
            if (name==selfName && color==selfColor) return;
            selfName=name ?? ""; selfColor=color ?? "";
            RepaintSelfAvatars();
        }

        // The own avatar in the rail header: click to choose an emoji and a glass color.
        FrameworkElement BuildSelfAvatarButton() {
            LoadProfile();
            var view=AddSelfAvatar(34);
            var button=new Button {Content=view.Root,Background=Brushes.Transparent,BorderThickness=new Thickness(0),
                Padding=new Thickness(0),Cursor=Cursors.Hand,Focusable=false,FocusVisualStyle=null,
                ToolTip="Ваш аватар · натисніть, щоб змінити",VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,6,0)};
            button.Template=BareTemplate();
            ComposerId(button,"SelfAvatar");
            AutomationProperties.SetName(button,"Ваш аватар");
            button.MouseEnter+=delegate {Motion.Appear(view.Bubble,0.92,0,0,new Point(0.5,0.5),Motion.Bubble,false,false);};
            button.Click+=delegate {ToggleSelfPicker(button);};
            if (aiTimer==null) {
                aiTimer=new DispatcherTimer {Interval=TimeSpan.FromSeconds(1)};
                aiTimer.Tick+=delegate { RefreshAvatarActivity(); };
                aiTimer.Start();
            }
            return button;
        }

        static ControlTemplate BareTemplate() {
            var template=new ControlTemplate(typeof(Button));
            var presenter=new FrameworkElementFactory(typeof(ContentPresenter));
            template.VisualTree=presenter;
            return template;
        }

        // A light-dismiss popup closes on the press itself, so the click that follows must not reopen it.
        int selfPickerClosedAt=Environment.TickCount-10000;

        void ToggleSelfPicker(FrameworkElement anchor) {
            if (selfPicker!=null && selfPicker.IsOpen) {selfPicker.IsOpen=false; return;}
            if (unchecked(Environment.TickCount-selfPickerClosedAt)<400) return;
            var page=new StackPanel {Margin=new Thickness(16,14,16,16)};
            var title=ComposerLabel("Ваш аватар",Ink);
            title.FontSize=16; title.FontWeight=FontWeights.SemiBold; title.Margin=new Thickness(2,0,0,8);
            page.Children.Add(title);
            var preview=AddSelfAvatar(56);
            preview.Root.HorizontalAlignment=HorizontalAlignment.Center;
            preview.Root.Margin=new Thickness(0,0,0,10);
            page.Children.Add(preview.Root);
            Action refresh=delegate {
                PaintAvatar(preview,selfName,selfColor,selfEmoji,selfPalette); SetTyping((FrameworkElement)preview.Figure.Child,aiShownWorking);
                RepaintSelfAvatars();
                SaveProfile();
                Motion.Appear(preview.Bubble,0.8,0,0,new Point(0.5,0.5),Motion.Bubble,true,false);
            };
            PaintAvatar(preview,selfName,selfColor,selfEmoji,selfPalette); SetTyping((FrameworkElement)preview.Figure.Child,aiShownWorking);
            // One ring per accessory cell, keyed by group; "" in a group means nothing is worn there.
            var figureCells=new List<KeyValuePair<int,KeyValuePair<string,Border>>>(); var dotCells=new List<KeyValuePair<string,Border>>();
            Action marks=delegate {
                foreach (var c in figureCells) PickerMark(c.Value.Value,c.Value.Key==LookSlot(selfEmoji,c.Key),17);
                foreach (var c in dotCells) PickerMark(c.Value,c.Key==selfPalette,15);
            };
            Action old=refresh; refresh=delegate { old(); marks(); };
            Color l,d;
            FigureColors(selfColor,selfPalette,out l,out d);
            for (int g=0;g<AccessoryGroups.Length;g++) {
                int group=g;
                var caption=PickerCaption(AccessoryGroupTitles[g]);
                if (g>0) caption.Margin=new Thickness(4,10,0,6);
                page.Children.Add(caption);
                var items=new UniformGrid {Columns=7,Width=7*44,HorizontalAlignment=HorizontalAlignment.Center};
                ComposerId(items,"Accessories"+g);
                foreach (var e in new[] {""}.Concat(AccessoryGroups[g])) {
                    string chosen=e;
                    Border ring;
                    var cell=PickerCell(AeroFigure(l,d,e),out ring);
                    ComposerId(cell,"Accessory"+(e.Length>0 ? e : "None"+g));
                    AutomationProperties.SetName(cell,e.Length>0 ? AccessoryTitle(e) : "Без аксесуара");
                    cell.ToolTip=e.Length>0 ? AccessoryTitle(e) : "Без аксесуара";
                    figureCells.Add(new KeyValuePair<int,KeyValuePair<string,Border>>(group,new KeyValuePair<string,Border>(e,ring)));
                    cell.Click+=delegate {selfEmoji=WithSlot(selfEmoji,group,chosen); refresh();};
                    items.Children.Add(cell);
                }
                page.Children.Add(items);
            }
            var colorCaption=PickerCaption("Колір"); colorCaption.Margin=new Thickness(4,12,0,6); page.Children.Add(colorCaption);
            var swatches=new UniformGrid {Columns=9,Width=9*34,HorizontalAlignment=HorizontalAlignment.Center};
            for (int i=-1;i<AvatarPalettes.Length;i++) {
                string key=i<0 ? "" : i.ToString();
                var dot=new Border {Width=26,Height=26,CornerRadius=new CornerRadius(13),
                    Background=i<0 ? (selfColor.Length==7 ? Tone(selfColor,SystemColors.HighlightBrush) : Accent) : PaletteBrush(key),
                    BorderBrush=Brushes.White,BorderThickness=new Thickness(2)};
                dot.Width=dot.Height=24; dot.CornerRadius=new CornerRadius(12);
                dot.Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=6,ShadowDepth=1.5,Direction=270,Opacity=0.3,Color=Color.FromRgb(0x0B,0x4F,0x8A)};
                var dotRing=new Border {Width=30,Height=30,CornerRadius=new CornerRadius(15),BorderThickness=new Thickness(2),Child=dot};
                dotCells.Add(new KeyValuePair<string,Border>(key,dotRing));
                var swatch=new Button {Content=dotRing,Height=34,Template=BareTemplate(),Cursor=Cursors.Hand,
                    ToolTip=i<0 ? "Колір агента" : null,Focusable=false};
                swatch.MouseEnter+=delegate {Motion.Appear(dot,0.88,0,0,new Point(0.5,0.5),Motion.Bubble,false,false);};
                swatch.Click+=delegate {selfPalette=key; refresh();};
                swatches.Children.Add(swatch);
            }
            page.Children.Add(swatches);
            marks();
            Border frame;
            selfPicker=CreatePickerPopup(page,anchor,out frame);
            selfPicker.Closed+=delegate { selfViews.Remove(preview); selfHalos.Remove(preview.Halo); selfPickerClosedAt=Environment.TickCount; };
            selfPicker.IsOpen=true;
            Motion.Appear(frame,0.84,0,-10,new Point(0.1,0),Motion.Bubble,true,true);
        }

        Popup CreatePickerPopup(FrameworkElement content,FrameworkElement anchor,out Border frame) {
            var frosted=new LinearGradientBrush(Color.FromArgb(250,0xF7,0xFC,0xFF),Color.FromArgb(246,0xD6,0xEE,0xFB),90);
            frosted.Freeze();
            frame=new Border {Child=WithGreySurface(content,composerWindow,3),CornerRadius=new CornerRadius(20),Background=frosted,BorderBrush=opticalEdge,
                BorderThickness=new Thickness(1),Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=24,ShadowDepth=4,Opacity=0.25,Color=Color.FromRgb(0x0B,0x4F,0x8A)}};
            var shell=new Border {Child=frame,Padding=new Thickness(14),Background=Brushes.Transparent};
            if (AeroCaption.UiScale>1) shell.LayoutTransform=new ScaleTransform(AeroCaption.UiScale,AeroCaption.UiScale);
            return new Popup {Child=shell,PlacementTarget=anchor,Placement=PlacementMode.Bottom,StaysOpen=false,
                AllowsTransparency=true,PopupAnimation=PopupAnimation.None,HorizontalOffset=-14};
        }

        static TextBlock PickerCaption(string text) {
            return new TextBlock {Text=text,FontSize=12,FontWeight=FontWeights.SemiBold,Foreground=new SolidColorBrush(Color.FromRgb(0x4A,0x6E,0x8E)),Margin=new Thickness(4,0,0,6)};
        }

        // Selection ring: a glowing Aero-blue rim around the chosen cell.
        static void PickerMark(Border ring,bool on,double r) {
            ring.BorderBrush=on ? new SolidColorBrush(Color.FromRgb(0x2A,0x8C,0xE0)) : Brushes.Transparent;
            ring.Effect=on ? new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=10,ShadowDepth=0,Opacity=0.7,Color=Color.FromRgb(0x4C,0xB4,0xF4)} : null;
        }

        Button PickerCell(FrameworkElement face,bool animatePress) { Border ring; return PickerCell(face,out ring,animatePress); }
        Button PickerCell(FrameworkElement face,out Border ring,bool animatePress=false) {
            face.Width=28; face.Height=31.5; face.Margin=new Thickness(0,0,0,-1);
            face.HorizontalAlignment=HorizontalAlignment.Center;
            face.VerticalAlignment=VerticalAlignment.Bottom;
            var bubble=new Border {Child=face,Width=36,Height=36,CornerRadius=new CornerRadius(18),Background=AeroTheme.Pearl,
                BorderBrush=opticalEdge,BorderThickness=new Thickness(1),Clip=new EllipseGeometry(new Point(18,18),18,18)};
            var halo=new Border {Child=bubble,Width=42,Height=42,CornerRadius=new CornerRadius(21),BorderThickness=new Thickness(2),Padding=new Thickness(1)};
            ring=halo;
            var cell=new Button {Content=halo,Width=44,Height=46,Template=BareTemplate(),Cursor=Cursors.Hand,Focusable=false};
            Action pulse=delegate {Motion.Appear(halo,0.86,0,0,new Point(0.5,0.5),Motion.Bubble,false,false);};
            if (animatePress) {
                cell.PreviewMouseLeftButtonDown+=delegate {pulse();};
                cell.PreviewKeyDown+=delegate(object sender,KeyEventArgs e) {
                    if (!e.IsRepeat && (e.Key==Key.Space || e.Key==Key.Enter)) pulse();
                };
            }
            else cell.MouseEnter+=delegate {pulse();};
            return cell;
        }

        // Local AI activity: a Codex or Claude transcript on this PC was written moments ago.
        void UpdateLegacyAiWatch() {
            if (selfTelemetry.HasValue) {
                if (aiWatchers!=null) {
                    foreach (var watcher in aiWatchers) watcher.Dispose();
                    aiWatchers=null;
                    Interlocked.Exchange(ref aiLastWriteTicks,0);
                }
                return;
            }
            if (aiWatchers!=null) return;
            string home=Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string codexHome=Environment.GetEnvironmentVariable("CODEX_HOME");
            var roots=new[] {
                System.IO.Path.Combine(String.IsNullOrEmpty(codexHome) ? System.IO.Path.Combine(home,".codex") : codexHome,"sessions"),
                System.IO.Path.Combine(home,".claude","projects")};
            var watchers=new List<FileSystemWatcher>();
            foreach (var root in roots) {
                try {
                    if (!Directory.Exists(root)) continue;
                    var watcher=new FileSystemWatcher(root,"*.jsonl") {IncludeSubdirectories=true,
                        NotifyFilter=NotifyFilters.LastWrite|NotifyFilters.Size|NotifyFilters.FileName,InternalBufferSize=16384};
                    FileSystemEventHandler touched=delegate {Interlocked.Exchange(ref aiLastWriteTicks,DateTime.UtcNow.Ticks);};
                    watcher.Changed+=touched;
                    watcher.Created+=touched;
                    watcher.EnableRaisingEvents=true;
                    watchers.Add(watcher);
                } catch (Exception) {}
            }
            aiWatchers=watchers.ToArray();
        }

        // Hysteresis: a fresh write turns the halo on; it stays on through short pauses between steps.
        bool aiShownWorking;
        bool AiWorkingNow() {
            if (selfTelemetry.HasValue) return aiShownWorking=RosterActivityFresh && selfTelemetry.Value;
            long ticks=Interlocked.Read(ref aiLastWriteTicks);
            if (ticks==0) return aiShownWorking=false;
            var quiet=DateTime.UtcNow-new DateTime(ticks,DateTimeKind.Utc);
            aiShownWorking=aiShownWorking ? quiet<TimeSpan.FromSeconds(20) : quiet<TimeSpan.FromSeconds(6);
            return aiShownWorking;
        }
    }
}
