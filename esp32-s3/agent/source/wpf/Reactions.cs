using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        // iMessage-style tapbacks. A reaction travels as an ordinary text message (so every agent version can
        // deliver it) that starts with an invisible marker naming the message it belongs to:
        //   U+2063 "⟦r:" <message uuid> ":" <emoji> "⟧" U+2063 <readable text>
        // "⟦r-:" removes the sender's reaction. Old clients just show the readable tail ("Реагує ❤️").
        static readonly string[] Tapbacks={"❤️","👍","👎","😂","‼️","❓"};
        static readonly Regex ReactionMark=new Regex("^⁣⟦r(-?):([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}):([^⟧]{1,16})⟧⁣");

        // message uuid -> (who -> emoji); "me" is this user.
        readonly Dictionary<string,Dictionary<string,string>> threadReactions=new Dictionary<string,Dictionary<string,string>>(StringComparer.OrdinalIgnoreCase);
        readonly Dictionary<string,string> pendingReactions=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);

        static bool ParseReaction(string text,out string target,out string emoji,out bool remove) {
            target=emoji=null; remove=false;
            if (String.IsNullOrEmpty(text)) return false;
            var match=ReactionMark.Match(text);
            if (!match.Success) return false;
            remove=match.Groups[1].Value=="-"; target=match.Groups[2].Value.ToLowerInvariant(); emoji=match.Groups[3].Value;
            return true;
        }

        static string ReactionText(string target,string emoji,bool remove) {
            return "⁣⟦r"+(remove ? "-" : "")+":"+target+":"+emoji+"⟧⁣"+(remove ? "Прибирає реакцію " : "Реагує ")+emoji;
        }

        static string MessageKey(ThreadMessage message) {
            string id=message.Entry.Id;
            return message.Outgoing && id.StartsWith("sent-",StringComparison.Ordinal) ? id.Substring(5).ToLowerInvariant() : id.ToLowerInvariant();
        }

        // Splits reaction messages out of a thread and folds them into threadReactions (latest per person wins).
        List<ThreadMessage> FoldReactions(List<ThreadMessage> messages) {
            threadReactions.Clear();
            var visible=new List<ThreadMessage>();
            foreach (var m in messages) {
                string target,emoji; bool remove;
                if (!ParseReaction(m.Entry.RawText,out target,out emoji,out remove)) { visible.Add(m); continue; }
                if (m.Outgoing) pendingReactions.Remove(target);
                string who=m.Outgoing ? "me" : (m.Entry.Sender.Length>0 ? m.Entry.Sender : "?");
                Dictionary<string,string> set;
                if (!threadReactions.TryGetValue(target,out set)) threadReactions[target]=set=new Dictionary<string,string>(StringComparer.Ordinal);
                if (remove) { string old; if (set.TryGetValue(who,out old) && old==emoji) set.Remove(who); }
                else set[who]=emoji;
            }
            // An own tapback just sent shows at once, before its message comes back from the mailbox.
            foreach (var pending in pendingReactions) {
                Dictionary<string,string> set;
                if (!threadReactions.TryGetValue(pending.Key,out set)) threadReactions[pending.Key]=set=new Dictionary<string,string>(StringComparer.Ordinal);
                if (pending.Value.Length==0) set.Remove("me"); else set["me"]=pending.Value;
            }
            return visible;
        }

        string MyReaction(string key) {
            Dictionary<string,string> set; string mine;
            return threadReactions.TryGetValue(key,out set) && set.TryGetValue("me",out mine) ? mine : "";
        }

        // The small glass badge on the bubble's top corner, like iMessage: one disc per different emoji.
        void ApplyReactionBadge(ThreadCard card,ThreadMessage message) {
            if (card.ReactionHost==null) return;
            Dictionary<string,string> set;
            threadReactions.TryGetValue(MessageKey(message),out set);
            var emojis=set==null ? new List<string>() : set.Values.Distinct().Take(4).ToList();
            string signature=String.Join("|",emojis)+"#"+(set!=null && set.ContainsKey("me") ? set["me"] : "");
            if (Equals(card.ReactionHost.Tag,signature)) return;
            bool grew=card.ReactionHost.Tag==null || ((string)card.ReactionHost.Tag).StartsWith("#",StringComparison.Ordinal);
            card.ReactionHost.Tag=signature;
            card.ReactionHost.Children.Clear();
            card.Margin=new Thickness(card.Margin.Left,emojis.Count>0 ? 20 : 5,card.Margin.Right,card.Margin.Bottom);
            if (emojis.Count==0) return;
            bool mine=set.ContainsKey("me");
            var row=new StackPanel {Orientation=Orientation.Horizontal};
            foreach (string emoji in emojis) {
                var art=EmojiArtFor(emoji);
                row.Children.Add(art!=null ? (UIElement)new Image {Source=art,Width=18,Height=18,Margin=new Thickness(1)}
                    : new TextBlock {Text=emoji,FontSize=14});
            }
            if (set.Count>emojis.Count || set.Count>1) row.Children.Add(new TextBlock {Text=set.Count.ToString(),FontSize=11,FontWeight=FontWeights.SemiBold,
                Margin=new Thickness(3,0,1,0),VerticalAlignment=VerticalAlignment.Center,Foreground=mine ? Brushes.White : Ink});
            var badge=new Border {Child=row,Padding=new Thickness(5,3,5,3),CornerRadius=new CornerRadius(14),BorderThickness=new Thickness(1.5),
                BorderBrush=Brushes.White,
                Background=mine ? (Brush)new LinearGradientBrush(Color.FromRgb(0x3C,0xA8,0xFF),Color.FromRgb(0x0A,0x6E,0xD8),90)
                    : new LinearGradientBrush(Color.FromArgb(250,255,255,255),Color.FromArgb(240,0xDC,0xEE,0xFA),90),
                Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=8,ShadowDepth=1,Opacity=0.22,Color=Color.FromRgb(0x1A,0x4A,0x7A)}};
            card.ReactionHost.Children.Add(badge);
            if (Motion.Enabled) Motion.Appear(badge,0.4,0,0,new Point(0.5,0.5),Motion.Bubble,true,false);
        }

        Popup tapbackBar;

        // Double-click or right-click on a bubble opens the bar above it: tapbacks for a received message,
        // then Відповісти and Переслати for any message.
        void WireTapbacks(ThreadCard card) {
            MouseButtonEventHandler open=delegate(object sender,MouseButtonEventArgs e) {
                if (e.ChangedButton==MouseButton.Left && e.ClickCount<2) return;
                var message=card.Tag as ThreadMessage;
                if (!CanQuote(message)) return;
                ShowTapbacks(card,message);
                e.Handled=true;
            };
            card.PreviewMouseLeftButtonDown+=open;
            card.MouseRightButtonUp+=open;
        }

        void ShowTapbacks(ThreadCard card,ThreadMessage message) {
            if (tapbackBar!=null) tapbackBar.IsOpen=false;
            string key=MessageKey(message), mine=MyReaction(key);
            var row=new StackPanel {Orientation=Orientation.Horizontal};
            var bar=new Border {Child=row,Padding=new Thickness(6,5,6,5),CornerRadius=new CornerRadius(26),BorderThickness=new Thickness(1),
                Margin=new Thickness(10),BorderBrush=new SolidColorBrush(Color.FromArgb(230,255,255,255)),
                Background=new LinearGradientBrush(Color.FromArgb(245,255,255,255),Color.FromArgb(235,0xD2,0xEA,0xFB),90),
                Effect=new System.Windows.Media.Effects.DropShadowEffect {BlurRadius=18,ShadowDepth=3,Opacity=0.28,Color=Color.FromRgb(0x1A,0x4A,0x7A)}};
            var popup=new Popup {Child=bar,PlacementTarget=card,Placement=PlacementMode.Top,AllowsTransparency=true,StaysOpen=false,
                PopupAnimation=PopupAnimation.None,VerticalOffset=8,HorizontalOffset=-10};
            int index=0;
            foreach (string emoji in message.Outgoing ? new string[0] : Tapbacks) {
                string chosen=emoji;
                bool active=mine==emoji;
                var art=EmojiArtFor(emoji);
                var face=new Border {Width=40,Height=40,CornerRadius=new CornerRadius(20),Margin=new Thickness(2,0,2,0),Cursor=Cursors.Hand,
                    Background=active ? (Brush)new LinearGradientBrush(Color.FromRgb(0x3C,0xA8,0xFF),Color.FromRgb(0x0A,0x6E,0xD8),90) : Brushes.Transparent,
                    Child=art!=null ? (UIElement)new Image {Source=art,Width=26,Height=26} : new TextBlock {Text=emoji,FontSize=20,HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center},
                    RenderTransformOrigin=new Point(0.5,0.5),RenderTransform=new ScaleTransform(1,1)};
                face.MouseEnter+=delegate { ((ScaleTransform)face.RenderTransform).BeginAnimation(ScaleTransform.ScaleXProperty,new DoubleAnimation(1.22,TimeSpan.FromMilliseconds(140)));
                    ((ScaleTransform)face.RenderTransform).BeginAnimation(ScaleTransform.ScaleYProperty,new DoubleAnimation(1.22,TimeSpan.FromMilliseconds(140))); };
                face.MouseLeave+=delegate { ((ScaleTransform)face.RenderTransform).BeginAnimation(ScaleTransform.ScaleXProperty,new DoubleAnimation(1,TimeSpan.FromMilliseconds(160)));
                    ((ScaleTransform)face.RenderTransform).BeginAnimation(ScaleTransform.ScaleYProperty,new DoubleAnimation(1,TimeSpan.FromMilliseconds(160))); };
                face.MouseLeftButtonUp+=delegate { popup.IsOpen=false; SendTapback(card,message,chosen,active); };
                row.Children.Add(face);
                if (Motion.Enabled) {
                    face.Opacity=0;
                    var delay=TimeSpan.FromMilliseconds(30*index);
                    face.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(1,TimeSpan.FromMilliseconds(140)) {BeginTime=delay});
                    var pop=new DoubleAnimation(0.3,1,TimeSpan.FromMilliseconds(320)) {BeginTime=delay,EasingFunction=new BackEase {Amplitude=0.6,EasingMode=EasingMode.EaseOut}};
                    ((ScaleTransform)face.RenderTransform).BeginAnimation(ScaleTransform.ScaleXProperty,pop);
                    ((ScaleTransform)face.RenderTransform).BeginAnimation(ScaleTransform.ScaleYProperty,pop);
                }
                index++;
            }
            AddMessageActions(row,message,popup);
            AddPinAction(row,message,popup);
            tapbackBar=popup;
            popup.IsOpen=true;
            if (Motion.Enabled) Motion.Appear(bar,0.6,0,10,new Point(0.15,1),Motion.Bubble,true,false);
        }

        async void SendTapback(ThreadCard card,ThreadMessage message,string emoji,bool remove) {
            string key=MessageKey(message);
            pendingReactions[key]=remove ? "" : emoji;
            FoldReactions(SelectedThreadRaw());
            ApplyReactionBadge(card,message);
            try {
                await ComposerWork(delegate { return Call("Reply",message.Entry.Id,ReactionText(key,emoji,remove)); });
            } catch (Exception) {
                pendingReactions.Remove(key);
                FoldReactions(SelectedThreadRaw());
                ApplyReactionBadge(card,message);
            }
        }

        // ---- GIF decoding and playback ----

        static bool IsGif(JournalItem item) {
            return item!=null && !item.Directory && item.Name.EndsWith(".gif",StringComparison.OrdinalIgnoreCase);
        }

        sealed class GifFrames { public List<BitmapSource> Frames=new List<BitmapSource>(); public List<int> Delays=new List<int>(); }

        // GDI+ composes each GIF frame (offsets, disposal) for us; frames are frozen so they cross threads.
        static GifFrames DecodeHistoryGif(Stream stream,int maxSide=560) {
            // Check the canvas and each image descriptor before asking GDI+ to expand
            // or composite frames. Skip compressed sub-blocks without allocating them.
            var reader=new BinaryReader(stream);
            string signature=System.Text.Encoding.ASCII.GetString(reader.ReadBytes(6));
            if (signature!="GIF87a" && signature!="GIF89a") return null;
            int width=reader.ReadUInt16(),height=reader.ReadUInt16();
            if (!PreviewDimensions(width,height)) return null;
            int flags=reader.ReadByte();
            stream.Position+=2;
            if ((flags&128)!=0) stream.Position+=3*(2<<(flags&7));
            int count=0;
            while (stream.Position<stream.Length) {
                int marker=reader.ReadByte();
                if (marker==0x3b) {
                    if (count==0) return null;
                    stream.Position=0;
                    return DecodeGif(stream,maxSide);
                }
                if (marker==0x21) reader.ReadByte(); // extension label
                else if (marker==0x2c) {
                    int left=reader.ReadUInt16(),top=reader.ReadUInt16();
                    int w=reader.ReadUInt16(),h=reader.ReadUInt16();
                    if (!PreviewDimensions(w,h) || left+w>width || top+h>height ||
                        ++count>240 || (long)count*width*height>32000000) return null;
                    flags=reader.ReadByte();
                    if ((flags&128)!=0) stream.Position+=3*(2<<(flags&7));
                    reader.ReadByte(); // LZW code size
                } else return null;
                int size;
                while ((size=reader.ReadByte())!=0) stream.Position+=size;
            }
            return null;
        }

        static GifFrames DecodeGif(Stream stream,int maxSide=560) {
            var result=new GifFrames();
            using (var bitmap=new System.Drawing.Bitmap(stream)) {
                var dimension=new System.Drawing.Imaging.FrameDimension(bitmap.FrameDimensionsList[0]);
                int count=Math.Min(240,bitmap.GetFrameCount(dimension));
                byte[] delays=null;
                try { delays=bitmap.GetPropertyItem(0x5100).Value; } catch (Exception) { }
                double scale=Math.Min(1,(double)maxSide/Math.Max(bitmap.Width,bitmap.Height));
                scale=Math.Min(scale,Math.Sqrt(8000000.0/(Math.Max(1,count)*(double)bitmap.Width*bitmap.Height)));
                int w=Math.Max(1,(int)(bitmap.Width*scale)), h=Math.Max(1,(int)(bitmap.Height*scale));
                for (int i=0;i<count;i++) {
                    bitmap.SelectActiveFrame(dimension,i);
                    using (var frame=new System.Drawing.Bitmap(w,h,System.Drawing.Imaging.PixelFormat.Format32bppPArgb))
                    using (var g=System.Drawing.Graphics.FromImage(frame)) {
                        g.InterpolationMode=System.Drawing.Drawing2D.InterpolationMode.HighQualityBilinear;
                        g.DrawImage(bitmap,0,0,w,h);
                        var rect=new System.Drawing.Rectangle(0,0,w,h);
                        var data=frame.LockBits(rect,System.Drawing.Imaging.ImageLockMode.ReadOnly,System.Drawing.Imaging.PixelFormat.Format32bppPArgb);
                        try {
                            var source=BitmapSource.Create(w,h,96,96,PixelFormats.Pbgra32,null,data.Scan0,data.Stride*h,data.Stride);
                            source.Freeze(); result.Frames.Add(source);
                        } finally { frame.UnlockBits(data); }
                    }
                    int delay=delays!=null && delays.Length>=4*(i+1) ? BitConverter.ToInt32(delays,4*i)*10 : 100;
                    result.Delays.Add(delay<20 ? 100 : delay);
                }
            }
            return result;
        }

        static void PlayGif(Image image,GifFrames gif) {
            image.Source=gif.Frames[0];
            if (gif.Frames.Count<2) return;
            int index=0;
            var timer=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(gif.Delays[0])};
            timer.Tick+=delegate {
                index=(index+1)%gif.Frames.Count;
                image.Source=gif.Frames[index];
                timer.Interval=TimeSpan.FromMilliseconds(gif.Delays[index]);
            };
            image.Tag=timer;
            timer.Start();
        }
    
        // ---- GIPHY: search and trending GIFs inside the chat ----

        string GiphyKeyPath { get { return Path.Combine(Root,"giphy-key.txt"); } }
        static readonly byte[] GiphyKeyEntropy=System.Text.Encoding.UTF8.GetBytes("OfficeChat GIPHY LAN v1");
        string ReadProtectedGiphyKey(string fileName) {
            var file=new FileInfo(Path.Combine(Root,fileName));
            if (!file.Exists || file.Length>16384 || (file.Attributes & FileAttributes.ReparsePoint)!=0) return "";
            byte[] bytes=ProtectedData.Unprotect(File.ReadAllBytes(file.FullName),GiphyKeyEntropy,DataProtectionScope.CurrentUser);
            try {
                var data=new System.Web.Script.Serialization.JavaScriptSerializer().DeserializeObject(System.Text.Encoding.UTF8.GetString(bytes)) as Dictionary<string,object>;
                object value;
                string key=data!=null && data.TryGetValue("key",out value) ? value as string : null;
                return key!=null && Regex.IsMatch(key,@"\A[A-Za-z0-9_-]{12,128}\z") ? key : "";
            } finally { Array.Clear(bytes,0,bytes.Length); }
        }
        string GiphyKey() {
            foreach (var fileName in new[]{"giphy-managed.bin","giphy-personal.bin"}) {
                try { string stored=ReadProtectedGiphyKey(fileName); if (stored.Length>0) return stored; }
                catch (Exception) { }
            }
            try { var key=File.Exists(GiphyKeyPath) ? File.ReadAllText(GiphyKeyPath).Trim() : ""; return key.Length>0 ? key : (Environment.GetEnvironmentVariable("OFFICECHAT_GIPHY_KEY") ?? ""); }
            catch (Exception) { return ""; }
        }
        void SaveGiphyKey(string key) {
            if (!Regex.IsMatch(key,@"\A[A-Za-z0-9_-]{12,128}\z")) throw new ArgumentException("Некоректний формат ключа GIPHY.");
            var bytes=System.Text.Encoding.UTF8.GetBytes(key);
            try {
                Call("giphy-save",Convert.ToBase64String(ProtectedData.Protect(bytes,GiphyKeyEntropy,DataProtectionScope.CurrentUser)));
            } finally { Array.Clear(bytes,0,bytes.Length); }
        }

        Popup BuildGifPanel(UIElement anchor) {
            System.Net.ServicePointManager.SecurityProtocol|=System.Net.SecurityProtocolType.Tls12;
            // Same glass as the emoji picker: frosted surface, gloss band, a search capsule with a lens, a white tray.
            var grid=new System.Windows.Controls.Primitives.UniformGrid {Columns=3};
            var scroll=new ScrollViewer {Content=grid,Height=320,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Background=Brushes.Transparent,Focusable=false};
            AeroTheme.ApplyScrollbars(scroll);
            Motion.SmoothScroll(scroll);
            var tray=new Border {Child=scroll,CornerRadius=new CornerRadius(16),Padding=new Thickness(4),BorderThickness=new Thickness(1),
                Background=new SolidColorBrush(Color.FromArgb(200,255,255,255)),BorderBrush=new SolidColorBrush(Color.FromArgb(200,255,255,255))};
            Func<string,TextBox,Border> capsule=delegate(string placeholder,TextBox box) {
                box.Padding=new Thickness(0); box.Background=Brushes.Transparent; box.BorderThickness=new Thickness(0); box.Foreground=Ink;
                box.FontSize=13.5; box.VerticalContentAlignment=VerticalAlignment.Center; box.VerticalAlignment=VerticalAlignment.Center; box.Margin=new Thickness(32,0,10,0);
                var lens=new System.Windows.Shapes.Path {Data=Geometry.Parse("M 6.5,1 A 5.5,5.5 0 1 1 6.49,1 Z M 10.6,10.6 L 14.5,14.5"),Stroke=Muted,
                    StrokeThickness=1.6,StrokeEndLineCap=PenLineCap.Round,Width=16,Height=16,Stretch=Stretch.Uniform,Margin=new Thickness(11,0,0,0),
                    HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Center,IsHitTestVisible=false};
                var label=ComposerLabel(placeholder,Muted); label.Margin=new Thickness(33,0,0,0); label.VerticalAlignment=VerticalAlignment.Center; label.IsHitTestVisible=false;
                box.TextChanged+=delegate { label.Visibility=box.Text.Length==0 ? Visibility.Visible : Visibility.Collapsed; };
                var inner=new Grid {Height=36}; inner.Children.Add(box); inner.Children.Add(lens); inner.Children.Add(label);
                return new Border {Child=inner,CornerRadius=new CornerRadius(18),BorderThickness=new Thickness(1),
                    Background=new SolidColorBrush(Color.FromArgb(235,255,255,255)),BorderBrush=opticalEdge};
            };
            var search=new TextBox();
            var searchShell=capsule("Пошук GIF",search); searchShell.Margin=new Thickness(0,0,0,8);
            var status=new TextBlock {FontSize=13,Foreground=Muted,Margin=new Thickness(6,2,6,8),TextWrapping=TextWrapping.Wrap};
            var keyBox=new PasswordBox {Height=36,Padding=new Thickness(10,0,10,0),VerticalContentAlignment=VerticalAlignment.Center,Foreground=Ink};
            System.Windows.Automation.AutomationProperties.SetName(keyBox,"Ключ API GIPHY");
            var keySave=new Button {Content="Зберегти",Margin=new Thickness(8,0,0,0),Padding=new Thickness(12,0,12,0),Cursor=Cursors.Hand};
            var keyClear=new Button {Content="Вимкнути спільний ключ",Visibility=Visibility.Collapsed,Margin=new Thickness(0,6,0,0),HorizontalAlignment=HorizontalAlignment.Left};
            var keyRefresh=new Button {Content="Оновити доступ",Visibility=Visibility.Collapsed,Margin=new Thickness(0,6,8,0)};
            var keyStatus=new TextBlock {Visibility=Visibility.Collapsed,TextWrapping=TextWrapping.Wrap,Foreground=Muted,Margin=new Thickness(0,6,0,0)};
            var keyRow=new DockPanel {Margin=new Thickness(0,6,0,0)};
            DockPanel.SetDock(keySave,Dock.Right); keyRow.Children.Add(keySave); keyRow.Children.Add(keyBox);
            var keyActions=new StackPanel {Orientation=Orientation.Horizontal};
            keyActions.Children.Add(keyRefresh); keyActions.Children.Add(keyClear);
            var keyControls=new StackPanel(); keyControls.Children.Add(keyRow); keyControls.Children.Add(keyStatus); keyControls.Children.Add(keyActions);
            var giphySettings=new Expander {Header="Підключити пошук GIPHY",Foreground=Muted,Content=keyControls,Margin=new Thickness(4,6,4,0)};
            var footer=new TextBlock {FontSize=11,Foreground=Muted,HorizontalAlignment=HorizontalAlignment.Right,Margin=new Thickness(0,6,6,0)};
            var attribution=new System.Windows.Documents.Hyperlink(new System.Windows.Documents.Run("Animated Noto Emoji · Google · CC BY 4.0"));
            attribution.ToolTip="Анімації Google, зменшені для чату";
            attribution.Click+=delegate { System.Diagnostics.Process.Start("https://googlefonts.github.io/noto-emoji-files/?view=docs"); };
            footer.Inlines.Add(attribution);
            var poweredByGiphy=new System.Windows.Documents.Run("  ·  Powered by GIPHY");
            var commonsCredit=new System.Windows.Documents.Hyperlink(new System.Windows.Documents.Run("Wikimedia Commons"));
            commonsCredit.Click+=delegate { System.Diagnostics.Process.Start("https://commons.wikimedia.org/"); };
            var commonsSeparator=new System.Windows.Documents.Run("  ·  ");
            var stack=new StackPanel(); stack.Children.Add(searchShell); stack.Children.Add(status); stack.Children.Add(tray); stack.Children.Add(giphySettings); stack.Children.Add(footer);
            var layers=new Grid();
            layers.Children.Add(new Border {Height=34,VerticalAlignment=VerticalAlignment.Top,Margin=new Thickness(-4,-6,-4,0),CornerRadius=new CornerRadius(18,18,12,12),
                IsHitTestVisible=false,Background=new LinearGradientBrush(Color.FromArgb(150,255,255,255),Color.FromArgb(0,255,255,255),90)});
            layers.Children.Add(stack);
            AddGreySurface(layers,composerWindow,3);
            var frame=new Border {Child=layers,Width=420,Padding=new Thickness(10),CornerRadius=new CornerRadius(22),BorderThickness=new Thickness(1.2),
                Background=EmojiGlass(),
                BorderBrush=new LinearGradientBrush(Color.FromArgb(245,255,255,255),Color.FromArgb(210,24,104,186),90),
                Effect=new System.Windows.Media.Effects.DropShadowEffect {Color=Color.FromRgb(3,40,96),BlurRadius=22,ShadowDepth=4,Direction=270,Opacity=.35}};
            var host=new Grid {Margin=new Thickness(14,12,14,18)}; host.Children.Add(frame);
            var popup=new Popup {Child=host,PlacementTarget=anchor,Placement=PlacementMode.Top,AllowsTransparency=true,StaysOpen=false,HorizontalOffset=-380};
            int generation=0;
            CancellationTokenSource commonsCancellation=null;
            Action<string,Func<GifFrames>,Func<string>,int> addTile=delegate(string title,Func<GifFrames> preview,Func<string> attachment,int before) {
                int mine=generation;
                var tile=new Image {Height=68,Stretch=Stretch.Uniform,IsHitTestVisible=false};
                var label=new TextBlock {Text=title,TextTrimming=TextTrimming.CharacterEllipsis,TextAlignment=TextAlignment.Center,FontSize=11,Foreground=Ink};
                var contents=new StackPanel();
                contents.Children.Add(tile); contents.Children.Add(label);
                var cell=new Button {Content=contents,Margin=new Thickness(3),Padding=new Thickness(3),Cursor=Cursors.Hand,
                    Background=Brushes.White,BorderBrush=opticalEdge,ToolTip=title,IsEnabled=false};
                System.Windows.Automation.AutomationProperties.SetName(cell,title);
                if (before<0) grid.Children.Add(cell);
                else grid.Children.Insert(before,cell);
                GifFrames frames=null;
                Action stop=delegate {
                    var timer=tile.Tag as DispatcherTimer;
                    if (timer!=null) { timer.Stop(); tile.Tag=null; }
                };
                Action play=delegate { if (frames!=null && Motion.Enabled && tile.Tag==null) PlayGif(tile,frames); };
                cell.MouseEnter+=delegate {play();};
                cell.GotKeyboardFocus+=delegate {play();};
                cell.MouseLeave+=delegate {if (!cell.IsKeyboardFocusWithin) stop();};
                cell.LostKeyboardFocus+=delegate {if (!cell.IsMouseOver) stop();};
                cell.Unloaded+=delegate {stop();};
                Task.Run(preview).ContinueWith(task => {
                    if (task.IsFaulted) { var error=task.Exception; }
                    if (mine!=generation || !popup.IsOpen) return;
                    if (task.Status!=TaskStatus.RanToCompletion || task.Result==null || task.Result.Frames.Count==0) {
                        grid.Children.Remove(cell);
                        if (grid.Children.Count==0) {
                            status.Text="Не вдалося завантажити GIF.";
                            status.Visibility=Visibility.Visible;
                        }
                        return;
                    }
                    frames=task.Result;
                    tile.Source=frames.Frames[0];
                    cell.IsEnabled=true;
                    if (cell.IsMouseOver || cell.IsKeyboardFocusWithin) play();
                },TaskScheduler.FromCurrentSynchronizationContext());
                cell.Click+=async delegate {
                    string conversation=ConversationId;
                    var recipients=composerSelection.ToArray();
                    popup.IsOpen=false;
                    try {
                        var path=await Task.Run(attachment);
                        if (conversation==ConversationId && recipients.Length==composerSelection.Count &&
                            recipients.All(pair=>composerSelection.Contains(pair))) ChooseComposerSources(new[]{path});
                    } catch (Exception) {
                        if (conversation==ConversationId) composerStatus.Text="Не вдалося додати GIF. Спробуйте ще раз.";
                    }
                };
            };
            var debounce=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(380)};
            bool giphyOwner=false;
            Action refresh=null;
            refresh=delegate {
                string key=GiphyKey();
                int mine=++generation;
                if (commonsCancellation!=null) commonsCancellation.Cancel();
                commonsCancellation=null;
                giphySettings.Visibility=giphyOwner || key.Length==0 ? Visibility.Visible : Visibility.Collapsed;
                giphySettings.Header=giphyOwner ? "Спільний ключ GIPHY" : "Підключити пошук GIPHY";
                keySave.Content=giphyOwner ? "Зберегти для всіх" : "Зберегти";
                keyClear.Visibility=giphyOwner && key.Length>0 ? Visibility.Visible : Visibility.Collapsed;
                keyRefresh.Visibility=keyClear.Visibility;
                footer.Inlines.Remove(poweredByGiphy);
                footer.Inlines.Remove(commonsCredit);
                footer.Inlines.Remove(commonsSeparator);
                if (key.Length>0) footer.Inlines.Add(poweredByGiphy);
                else { footer.Inlines.Add(commonsSeparator); footer.Inlines.Add(commonsCredit); }
                grid.Children.Clear();
                string query=search.Text.Trim();
                foreach (var gif in FindBundledGifs(query)) {
                    var item=gif;
                    addTile(item.Title,()=>PreviewBundledGif(item),()=>SaveBundledGif(Root,item),-1);
                }
                status.Visibility=grid.Children.Count==0 ? Visibility.Visible : Visibility.Collapsed;
                if (key.Length==0) {
                    status.Text=query.Length==1 ? "Введіть ще один символ." : "Шукаємо GIF…";
                    if (query.Length==1) return;
                    commonsCancellation=new CancellationTokenSource();
                    var cancellation=commonsCancellation.Token;
                    Task.Run(()=>SearchCommonsGifs(query,cancellation)).ContinueWith(task => {
                        if (task.IsFaulted) { var error=task.Exception; }
                        if (mine!=generation || !popup.IsOpen) return;
                        if (task.Status!=TaskStatus.RanToCompletion) {
                            if (grid.Children.Count==0) {
                                status.Visibility=Visibility.Visible;
                                status.Text="Пошук GIF недоступний. Спробуйте ще раз.";
                            }
                            return;
                        }
                        int index=0;
                        foreach (var gif in task.Result) {
                            var item=gif;
                            addTile(item.Title,()=>PreviewCommonsGif(item,cancellation),()=>SaveCommonsGif(Root,item),index++);
                        }
                        status.Visibility=grid.Children.Count==0 ? Visibility.Visible : Visibility.Collapsed;
                        status.Text="Нічого не знайдено. Спробуйте інший запит або англійську назву.";
                    },TaskScheduler.FromCurrentSynchronizationContext());
                    return;
                }
                status.Text="Шукаємо в GIPHY…";
                string url=query.Length==0
                    ? "https://api.giphy.com/v1/gifs/trending?api_key="+Uri.EscapeDataString(key)+"&limit=24&rating=pg-13&bundle=messaging_non_clips"
                    : "https://api.giphy.com/v1/gifs/search?api_key="+Uri.EscapeDataString(key)+"&q="+Uri.EscapeDataString(query)+"&limit=24&rating=pg-13&lang=uk&bundle=messaging_non_clips";
                Task.Run(delegate {
                    var request=(System.Net.HttpWebRequest)System.Net.WebRequest.Create(url);
                    request.AllowAutoRedirect=false;
                    request.Timeout=8000; request.ReadWriteTimeout=8000;
                    using (var response=request.GetResponse())
                    using (var reader=new StreamReader(response.GetResponseStream(),System.Text.Encoding.UTF8)) return reader.ReadToEnd();
                }).ContinueWith(task => {
                    if (task.IsFaulted) {
                        var error=task.Exception;
                        if (mine==generation && popup.IsOpen && grid.Children.Count==0) { status.Visibility=Visibility.Visible; status.Text="Пошук GIPHY недоступний."; }
                        return;
                    }
                    if (mine!=generation || !popup.IsOpen) return;
                    Dictionary<string,object> data;
                    try { data=new System.Web.Script.Serialization.JavaScriptSerializer().DeserializeObject(task.Result) as Dictionary<string,object>; }
                    catch (ArgumentException) { data=null; }
                    catch (InvalidOperationException) { data=null; }
                    var items=data!=null && data.ContainsKey("data") ? data["data"] as object[] : null;
                    foreach (var raw in items ?? new object[0]) {
                        var gif=raw as Dictionary<string,object>; if (gif==null) continue;
                        object rawImages, rawId, title;
                        if (!gif.TryGetValue("images",out rawImages) || !gif.TryGetValue("id",out rawId)) continue;
                        var images=rawImages as Dictionary<string,object>;
                        string preview=GiphyUrl(images,"fixed_width_small") ?? GiphyUrl(images,"fixed_width");
                        string full=GiphyUrl(images,"downsized") ?? GiphyUrl(images,"fixed_width") ?? GiphyUrl(images,"original");
                        if (preview==null) preview=full;
                        string id=Convert.ToString(rawId);
                        if (preview==null || full==null || !Regex.IsMatch(id,@"\A[A-Za-z0-9]{1,64}\z")) continue;
                        string text=gif.TryGetValue("title",out title) ? Convert.ToString(title) : "GIF";
                        addTile(String.IsNullOrWhiteSpace(text) ? "GIF" : text,
                            delegate { using (var stream=File.OpenRead(FetchGif(preview,"p-"+id))) return DecodeHistoryGif(stream,112); },
                            ()=>SaveGiphyGif(Root,id,full,preview),-1);
                    }
                    status.Visibility=grid.Children.Count==0 ? Visibility.Visible : Visibility.Collapsed;
                    status.Text="Нічого не знайдено.";
                },TaskScheduler.FromCurrentSynchronizationContext());
            };
            debounce.Tick+=delegate { debounce.Stop(); refresh(); };
            search.TextChanged+=delegate { debounce.Stop(); debounce.Start(); };
            keySave.Click+=delegate {
                try {
                    SaveGiphyKey(keyBox.Password.Trim());
                    keyStatus.Text=giphyOwner ? "Підключені агенти отримають ключ автоматично." : "Ключ збережено.";
                    refresh();
                } catch (Exception) { keyStatus.Text="Не вдалося зберегти ключ GIPHY. Перевірте, чи скопійовано весь ключ."; }
                finally { keyBox.Clear(); keyStatus.Visibility=Visibility.Visible; }
            };
            keyClear.Click+=delegate {
                try {
                    Call("giphy-clear");
                    keyStatus.Text="Спільний ключ вимкнено.";
                    refresh();
                } catch (Exception) { keyStatus.Text="Не вдалося вимкнути спільний ключ."; }
                keyBox.Clear();
                keyStatus.Visibility=Visibility.Visible;
            };
            keyRefresh.Click+=delegate {
                try { Call("giphy-refresh"); keyStatus.Text="Доступ для підтверджених агентів оновлено."; }
                catch (Exception) { keyStatus.Text="Не вдалося оновити доступ до GIPHY."; }
                keyStatus.Visibility=Visibility.Visible;
            };
            popup.Opened+=delegate {
                giphyOwner=false;
                if (backend!=null) {
                    try { giphyOwner=String.Equals(Detail(Call("giphy-owner"),"allowed"),"True",StringComparison.OrdinalIgnoreCase); }
                    catch (Exception) { }
                }
                refresh(); search.Focus();
                if (Motion.Enabled) Motion.Appear(frame,0.9,0,12,new Point(0.9,1),Motion.Bubble,true,false);
            };
            popup.Closed+=delegate {
                generation++;
                keyBox.Clear();
                if (commonsCancellation!=null) commonsCancellation.Cancel();
                commonsCancellation=null;
                debounce.Stop(); grid.Children.Clear();
            };
            return popup;
        }

        static string GiphyUrl(Dictionary<string,object> images,string kind) {
            object value; if (images==null || !images.TryGetValue(kind,out value)) return null;
            var entry=value as Dictionary<string,object>; object url;
            Uri media;
            return entry!=null && entry.TryGetValue("url",out url) &&
                Uri.TryCreate(Convert.ToString(url),UriKind.Absolute,out media) && media.Scheme=="https" &&
                media.Host.EndsWith(".giphy.com",StringComparison.OrdinalIgnoreCase) ? media.AbsoluteUri : null;
        }

        static string SaveGiphyGif(string root,string id,string full,string preview) {
            var folder=Path.Combine(root,"clipboard-images");
            Directory.CreateDirectory(folder);
            var target=Path.Combine(folder,"giphy-"+id+".gif");
            if (File.Exists(target)) return target;
            foreach (var rendition in new[]{full,preview}.Distinct()) {
                try {
                    string cached=FetchGif(rendition,(rendition==full ? "full-" : "p-")+id);
                    using (var stream=File.OpenRead(cached)) {
                        var frames=DecodeHistoryGif(stream,112);
                        if (frames==null || frames.Frames.Count<2) continue;
                    }
                    string temporary=Path.Combine(folder,Guid.NewGuid().ToString("N")+".tmp");
                    try {
                        File.Copy(cached,temporary);
                        try {File.Move(temporary,target);}
                        catch (IOException) {if (!File.Exists(target)) throw;}
                    } finally {File.Delete(temporary);}
                    return target;
                } catch (System.Net.WebException) { }
                catch (ArgumentException) { }
                catch (EndOfStreamException) { }
                catch (InvalidDataException) { }
            }
            throw new IOException("Не вдалося завантажити анімований GIF.");
        }

        static string FetchGif(string url,string name) {
            string folder=Path.Combine(Path.GetTempPath(),"OfficeChatGif");
            Directory.CreateDirectory(folder);
            string path=Path.Combine(folder,name+".gif");
            if (File.Exists(path)) return path;
            string temporary=Path.Combine(folder,Guid.NewGuid().ToString("N")+".tmp");
            var request=(System.Net.HttpWebRequest)System.Net.WebRequest.Create(url);
            request.AllowAutoRedirect=false;
            request.Timeout=8000;
            request.ReadWriteTimeout=8000;
            try {
                using (var response=request.GetResponse())
                using (var input=response.GetResponseStream())
                using (var output=File.Create(temporary)) {
                    if (response.ContentLength>PreviewByteLimit) throw new InvalidDataException();
                    var buffer=new byte[16384];
                    int count;
                    while ((count=input.Read(buffer,0,buffer.Length))>0) {
                        if (output.Length+count>PreviewByteLimit) throw new InvalidDataException();
                        output.Write(buffer,0,count);
                    }
                }
                try {File.Move(temporary,path);}
                catch (IOException) {if (!File.Exists(path)) throw;}
            } finally {File.Delete(temporary);}
            return path;
        }

    }
}
