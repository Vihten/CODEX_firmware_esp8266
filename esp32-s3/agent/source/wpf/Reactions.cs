using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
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

        // ---- GIF: animated inline preview for a single attached .gif ----

        static bool IsGif(JournalItem item) {
            return item!=null && !item.Directory && item.Name.EndsWith(".gif",StringComparison.OrdinalIgnoreCase);
        }

        FrameworkElement GifPreview(JournalEntry entry) {
            if (entry.Items.Length!=1 || !IsGif(entry.Items[0])) return null;
            var item=entry.Items[0];
            var image=new Image {MaxWidth=280,MaxHeight=280,Stretch=Stretch.Uniform,HorizontalAlignment=HorizontalAlignment.Left,Margin=new Thickness(0,4,0,4),Cursor=Cursors.Hand};
            image.SizeChanged+=delegate { image.Clip=new RectangleGeometry(new Rect(image.RenderSize),12,12); };
            if (item.Actionable) image.MouseLeftButtonUp+=delegate {
                try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(JournalFilePath(entry.Id,item)) {UseShellExecute=true}); }
                catch (Exception ex) {image.ToolTip=ex.GetBaseException().Message;}
            };
            int attempts=0;
            var retry=new DispatcherTimer {Interval=TimeSpan.FromSeconds(2)};
            System.Threading.CancellationTokenSource pending=null;
            Action load=async delegate {
                retry.Stop();
                if (!image.IsLoaded || pending!=null || image.Source!=null) return;
                var request=pending=new System.Threading.CancellationTokenSource();
                try {
                    var frames=await LoadHistoryImage(entry.Id,item,DecodeHistoryGif,request.Token);
                    if (pending==request && frames!=null && frames.Frames.Count>0) PlayGif(image,frames);
                } catch (Exception) {
                    if (pending==request && ++attempts<30) retry.Start();
                } finally {
                    if (pending==request) pending=null;
                    request.Dispose();
                }
            };
            retry.Tick+=delegate {load();};
            image.Loaded+=delegate {load();};
            image.Unloaded+=delegate {
                retry.Stop(); attempts=0;
                if (pending!=null) {pending.Cancel(); pending=null;}
                var playback=image.Tag as DispatcherTimer;
                if (playback!=null) playback.Stop();
                image.Tag=null; image.Source=null;
            };
            return image;
        }

        sealed class GifFrames { public List<BitmapSource> Frames=new List<BitmapSource>(); public List<int> Delays=new List<int>(); }

        // GDI+ composes each GIF frame (offsets, disposal) for us; frames are frozen so they cross threads.
        static GifFrames DecodeHistoryGif(Stream stream) {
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
                    return DecodeGif(stream);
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

        static GifFrames DecodeGif(string path) {
            using (var stream=File.OpenRead(path)) return DecodeGif(stream);
        }
        static GifFrames DecodeGif(Stream stream) {
            var result=new GifFrames();
            using (var bitmap=new System.Drawing.Bitmap(stream)) {
                var dimension=new System.Drawing.Imaging.FrameDimension(bitmap.FrameDimensionsList[0]);
                int count=Math.Min(240,bitmap.GetFrameCount(dimension));
                byte[] delays=null;
                try { delays=bitmap.GetPropertyItem(0x5100).Value; } catch (Exception) { }
                double scale=Math.Min(1,560.0/Math.Max(bitmap.Width,bitmap.Height));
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

        static string GiphyKeyPath { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"CodexLanAgent","chat","giphy-key.txt"); } }
        static string GiphyKey() {
            try { var key=File.Exists(GiphyKeyPath) ? File.ReadAllText(GiphyKeyPath).Trim() : ""; return key.Length>0 ? key : (Environment.GetEnvironmentVariable("OFFICECHAT_GIPHY_KEY") ?? ""); }
            catch (Exception) { return ""; }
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
            var keyBox=new TextBox();
            var keyShell=capsule("Ключ API GIPHY",keyBox);
            var keySave=new Border {CornerRadius=new CornerRadius(18),Margin=new Thickness(8,0,0,0),Padding=new Thickness(16,0,16,0),Cursor=Cursors.Hand,
                BorderThickness=new Thickness(1),BorderBrush=new SolidColorBrush(Color.FromArgb(220,255,255,255)),
                Background=new LinearGradientBrush(Color.FromRgb(0x4D,0xB2,0xFF),Color.FromRgb(0x0E,0x6C,0xD0),90),
                Child=new TextBlock {Text="Зберегти",Foreground=Brushes.White,FontWeight=FontWeights.SemiBold,FontSize=13.5,VerticalAlignment=VerticalAlignment.Center}};
            var keyRow=new DockPanel {Margin=new Thickness(0,0,0,8)};
            DockPanel.SetDock(keySave,Dock.Right); keyRow.Children.Add(keySave); keyRow.Children.Add(keyShell);
            var footer=new TextBlock {Text="Powered by GIPHY",FontSize=11,FontWeight=FontWeights.SemiBold,Foreground=Muted,HorizontalAlignment=HorizontalAlignment.Right,Margin=new Thickness(0,6,6,0)};
            var stack=new StackPanel(); stack.Children.Add(searchShell); stack.Children.Add(keyRow); stack.Children.Add(status); stack.Children.Add(tray); stack.Children.Add(footer);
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
            // Before results arrive the tray shows glass placeholder tiles that breathe, never a blank box.
            Action skeleton=delegate {
                grid.Children.Clear();
                for (int i=0;i<9;i++) {
                    var tile=new Border {Height=90,Margin=new Thickness(3),CornerRadius=new CornerRadius(10),
                        Background=new LinearGradientBrush(Color.FromArgb(150,0xDD,0xEE,0xFB),Color.FromArgb(90,0xB8,0xDA,0xF4),45)};
                    tile.BeginAnimation(UIElement.OpacityProperty,new DoubleAnimation(0.45,1,TimeSpan.FromMilliseconds(700)) {AutoReverse=true,RepeatBehavior=new RepeatBehavior(4),BeginTime=TimeSpan.FromMilliseconds(60*i)});
                    grid.Children.Add(tile);
                }
            };
            int generation=0;
            var debounce=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(380)};
            Action refresh=null;
            refresh=delegate {
                string key=GiphyKey();
                keyRow.Visibility=key.Length==0 ? Visibility.Visible : Visibility.Collapsed;
                skeleton();
                if (key.Length==0) { status.Text="Щоб шукати гіфки, вставте безкоштовний ключ з developers.giphy.com"; status.Visibility=Visibility.Visible; return; }
                status.Visibility=Visibility.Collapsed;
                int mine=++generation;
                string query=search.Text.Trim();
                string url=query.Length==0
                    ? "https://api.giphy.com/v1/gifs/trending?api_key="+Uri.EscapeDataString(key)+"&limit=24&rating=pg-13&bundle=messaging_non_clips"
                    : "https://api.giphy.com/v1/gifs/search?api_key="+Uri.EscapeDataString(key)+"&q="+Uri.EscapeDataString(query)+"&limit=24&rating=pg-13&lang=uk&bundle=messaging_non_clips";
                Task.Run(delegate {
                    using (var web=new System.Net.WebClient()) { web.Encoding=System.Text.Encoding.UTF8; return web.DownloadString(url); }
                }).ContinueWith(task => {
                    if (mine!=generation) return;
                    if (task.IsFaulted) { grid.Children.Clear(); status.Visibility=Visibility.Visible; status.Text="GIPHY недоступний: "+task.Exception.GetBaseException().Message; return; }
                    var data=new System.Web.Script.Serialization.JavaScriptSerializer {MaxJsonLength=Int32.MaxValue}.DeserializeObject(task.Result) as Dictionary<string,object>;
                    var items=data!=null && data.ContainsKey("data") ? data["data"] as object[] : null;
                    if (items==null || items.Length==0) { grid.Children.Clear(); status.Visibility=Visibility.Visible; status.Text="Нічого не знайдено"; return; }
                    status.Visibility=Visibility.Collapsed;
                    grid.Children.Clear();
                    foreach (var raw in items) {
                        var gif=raw as Dictionary<string,object>; if (gif==null) continue;
                        var images=gif["images"] as Dictionary<string,object>;
                        string preview=GiphyUrl(images,"fixed_width_small"), full=GiphyUrl(images,"downsized");
                        if (preview==null || full==null) continue;
                        string id=Convert.ToString(gif["id"]);
                        var tile=new Image {Height=90,Stretch=Stretch.UniformToFill,Margin=new Thickness(3),Cursor=Cursors.Hand};
                        var cell=new Border {Child=tile,CornerRadius=new CornerRadius(10),Margin=new Thickness(2),Background=new SolidColorBrush(Color.FromArgb(90,255,255,255)),ClipToBounds=true};
                        tile.SizeChanged+=delegate { tile.Clip=new RectangleGeometry(new Rect(tile.RenderSize),10,10); };
                        tile.Unloaded+=delegate { var t=tile.Tag as DispatcherTimer; if (t!=null) t.Stop(); };
                        grid.Children.Add(cell);
                        LoadRemoteGif(preview,"p-"+id).ContinueWith(frames => { if (!frames.IsFaulted && frames.Result!=null && frames.Result.Frames.Count>0) PlayGif(tile,frames.Result); },
                            TaskScheduler.FromCurrentSynchronizationContext());
                        string fullUrl=full, gifId=id;
                        tile.MouseLeftButtonUp+=delegate {
                            popup.IsOpen=false;
                            Task.Run(delegate { return FetchGif(fullUrl,"giphy-"+gifId); }).ContinueWith(file => {
                                if (!file.IsFaulted) ChooseComposerSources(new[] {file.Result});
                            },TaskScheduler.FromCurrentSynchronizationContext());
                        };
                    }
                },TaskScheduler.FromCurrentSynchronizationContext());
            };
            debounce.Tick+=delegate { debounce.Stop(); refresh(); };
            search.TextChanged+=delegate { debounce.Stop(); debounce.Start(); };
            keySave.MouseLeftButtonUp+=delegate {
                try { Directory.CreateDirectory(Path.GetDirectoryName(GiphyKeyPath)); File.WriteAllText(GiphyKeyPath,keyBox.Text.Trim()); } catch (Exception) { }
                refresh();
            };
            popup.Opened+=delegate { refresh(); search.Focus(); if (Motion.Enabled) Motion.Appear(frame,0.9,0,12,new Point(0.9,1),Motion.Bubble,true,false); };
            return popup;
        }

        static string GiphyUrl(Dictionary<string,object> images,string kind) {
            object value; if (images==null || !images.TryGetValue(kind,out value)) return null;
            var entry=value as Dictionary<string,object>; object url;
            return entry!=null && entry.TryGetValue("url",out url) ? Convert.ToString(url) : null;
        }

        static string FetchGif(string url,string name) {
            string folder=Path.Combine(Path.GetTempPath(),"OfficeChatGif");
            Directory.CreateDirectory(folder);
            string path=Path.Combine(folder,name+".gif");
            if (!File.Exists(path)) using (var web=new System.Net.WebClient()) web.DownloadFile(url,path);
            return path;
        }

        static Task<GifFrames> LoadRemoteGif(string url,string name) {
            return Task.Run(delegate { return DecodeGif(FetchGif(url,name)); });
        }
    }
}
