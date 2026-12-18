using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Collections.Generic;
using System.Net.Sockets;
using System.Linq;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;

namespace OfficeChat {
    partial class ChatApp {
        static Uri PreviewUri(string text) {
            if (String.IsNullOrEmpty(text)) return null;
            var m = Regex.Match(text.Length > 16384 ? text.Substring(0,16385) : text,
                @"(?i)(?<![\w:/])https?://[^\s<>""“”]+", RegexOptions.CultureInvariant);
            if (!m.Success || m.Length > 2048 || m.Index + m.Length > 16384) return null;
            string raw = m.Value.TrimEnd('.',',',';',':','!','?','\'',']','}');
            if (raw.EndsWith(")") && !raw.Contains("(")) raw = raw.TrimEnd(')');
            Uri u;
            if (Regex.IsMatch(raw, @"[\\\p{Cc}\p{Cf}]|%(?![a-fA-F0-9]{2})|%(?:0[adAD]|00)") ||
                !Regex.IsMatch(raw, @"\Ahttps?://[A-Za-z0-9.-]+(?::[0-9]{1,5})?(?:[/?#]|$)",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant) ||
                !Uri.TryCreate(raw,UriKind.Absolute,out u) || u.AbsoluteUri.Length > 2048 ||
                (u.Scheme != "https" && u.Scheme != "http") || u.Port < 1 || u.UserInfo.Length != 0 ||
                u.Host.Length > 253 || !u.Host.Contains(".") || u.HostNameType != UriHostNameType.Dns ||
                !Regex.IsMatch(u.Host, @"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$") ||
                Regex.IsMatch(u.Host, @"(^|\.)(localhost|local|localdomain|lan|home|internal|corp|intranet|arpa|onion|invalid|test|example|alt)$"))
                return null;
            return u;
        }

        // Only IPv4 sockets are used. Reject special-purpose networks before connecting.
        static bool PreviewPublic(IPAddress ip) {
            if (ip.AddressFamily != AddressFamily.InterNetwork) return false;
            byte[] b = ip.GetAddressBytes();
            int x = b[0], y = b[1], z = b[2];
            return !(x == 0 || x == 10 || x == 127 || x >= 224 ||
                x == 100 && y >= 64 && y <= 127 || x == 169 && y == 254 ||
                x == 172 && y >= 16 && y <= 31 ||
                x == 192 && (y == 168 || y == 0 && (z == 0 || z == 2) ||
                    y == 31 && z == 196 || y == 52 && z == 193 || y == 88 && z == 99 || y == 175 && z == 48) ||
                x == 198 && (y == 18 || y == 19 || y == 51 && z == 100) ||
                x == 203 && y == 0 && z == 113 ||
                ip.Equals(IPAddress.Parse("168.63.129.16")));
        }

        static string PreviewClean(string value, int limit) {
            string s = Regex.Replace(WebUtility.HtmlDecode(value), @"[\s\p{Cc}\p{Cf}]+"," ").Trim();
            if (s.Length <= limit) return s;
            if (Char.IsHighSurrogate(s[limit-1])) limit--;
            return s.Substring(0,limit) + "…";
        }

        // Prefer Open Graph, then Twitter cards, then ordinary HTML metadata.
        static string[] PreviewMetadata(string html) {
            var flags = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
            var timeout = TimeSpan.FromMilliseconds(100);
            var tags = new Regex(@"<title\b[^>]*>(?<title>[^<]*)</title\s*>|<meta\b(?<attrs>(?:[^'""<>]|""[^""]*""|'[^']*')*)>", flags,timeout);
            var attrs = new Regex(@"\s+(?<key>name|property|content)\s*=\s*(?:""(?<v>[^""]*)""|'(?<v>[^']*)'|(?<v>[^\s>]+))",flags,timeout);
            var values=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
            int limit=512;
            foreach (Match tag in tags.Matches(html)) {
                if(--limit<0) break;
                string key="",value="";
                if(tag.Groups["title"].Success) {
                    key="title";value=tag.Groups["title"].Value;
                } else foreach(Match attr in attrs.Matches(tag.Groups["attrs"].Value)) {
                    if(attr.Groups["key"].Value.Equals("content",StringComparison.OrdinalIgnoreCase))
                        value=attr.Groups["v"].Value;
                    else key=attr.Groups["v"].Value.Trim();
                }
                if(key.Length>0 && key.Length<40 && !String.IsNullOrWhiteSpace(value) && !values.ContainsKey(key))
                    values[key]=value;
            }
            Func<string[],string> first=keys=>keys.Where(values.ContainsKey).Select(k=>values[k]).FirstOrDefault()??"";
            string title=PreviewClean(first(new[]{"og:title","twitter:title","title"}),140);
            string description=PreviewClean(first(new[]{"og:description","twitter:description","description"}),240);
            string image=WebUtility.HtmlDecode(first(new[]{"og:image:secure_url","og:image","og:image:url","twitter:image","twitter:image:src"})).Trim();
            return title=="" && description=="" && image=="" ? null : new[]{title,description,image};
        }

        static Uri PreviewImageUri(Uri page,string source) {
            Uri result;
            if(String.IsNullOrWhiteSpace(source) || source.Length>2048 || source.Contains("\\") ||
                !Uri.TryCreate(page,source,out result) || result.Scheme!="https" || result.Port!=443 ||
                !String.IsNullOrEmpty(result.UserInfo)) return null;
            return PreviewUri(result.AbsoluteUri);
        }

        static BitmapSource PreviewThumbnail(byte[] bytes) {
            if(bytes==null || bytes.Length<16 || bytes.Length>2097152) return null;
            using(var stream=new MemoryStream(bytes,false)) {
                var options=BitmapCreateOptions.DelayCreation|BitmapCreateOptions.IgnoreColorProfile;
                BitmapDecoder decoder;
                if(bytes[0]==137 && bytes[1]==80 && bytes[2]==78 && bytes[3]==71)
                    decoder=new PngBitmapDecoder(stream,options,BitmapCacheOption.None);
                else if(bytes[0]==255 && bytes[1]==216 && bytes[2]==255)
                    decoder=new JpegBitmapDecoder(stream,options,BitmapCacheOption.None);
                else if(Encoding.ASCII.GetString(bytes,0,4)=="GIF8")
                    decoder=new GifBitmapDecoder(stream,options,BitmapCacheOption.None);
                else if(Encoding.ASCII.GetString(bytes,0,4)=="RIFF" && Encoding.ASCII.GetString(bytes,8,4)=="WEBP")
                    decoder=BitmapDecoder.Create(stream,options,BitmapCacheOption.None);
                else return null;
                var frame=decoder.Frames[0];
                int w=frame.PixelWidth,h=frame.PixelHeight;
                if(w<16 || h<16 || w>8192 || h>8192 || (long)w*h>16000000) return null;
                stream.Position=0;
                var image=new BitmapImage();
                image.BeginInit();
                image.CacheOption=BitmapCacheOption.OnLoad;
                image.CreateOptions=BitmapCreateOptions.IgnoreColorProfile;
                image.StreamSource=stream;
                if(w>=h) image.DecodePixelWidth=Math.Min(w,256);
                else image.DecodePixelHeight=Math.Min(h,256);
                image.EndInit();
                image.Freeze();
                return image;
            }
        }

        sealed class PreviewPage {
            public string[] Meta;
            public BitmapSource Image;
            public DateTime Expires=DateTime.UtcNow.AddMinutes(1);
        }

        static readonly SemaphoreSlim previewSlots=new SemaphoreSlim(3);
        readonly Dictionary<string,Task<PreviewPage>> linkDetails=new Dictionary<string,Task<PreviewPage>>();

        static async Task<PreviewPage> FetchPreview(Uri url) {
            var page=new PreviewPage();
            if(!await previewSlots.WaitAsync(4000).ConfigureAwait(false)) return page;
            try {
                using(var timeout=new CancellationTokenSource(8000)) {
                    await Task.Run(delegate {
                        var token=timeout.Token;
                        var html=DownloadPreview(ref url,false,token);
                        if(html==null) return;
                        page.Meta=PreviewMetadata(Encoding.UTF8.GetString(html));
                        if(page.Meta==null) return;
                        var picture=PreviewImageUri(url,page.Meta[2]);
                        if(picture!=null && !token.IsCancellationRequested)
                            page.Image=PreviewThumbnail(DownloadPreview(ref picture,true,token));
                        page.Expires=DateTime.UtcNow.AddMinutes(20);
                    }).ConfigureAwait(false);
                }
            } catch(Exception) { /* Retain the destination and any usable metadata. */ }
            finally { previewSlots.Release(); }
            return page;
        }

        // Dispatcher-owned, bounded and memory only. Share in-flight work between
        // the draft and the sent message, without transmitting metadata to peers.
        Task<PreviewPage> PreviewFor(Uri url) {
            string key=url.GetLeftPart(UriPartial.Query);
            Task<PreviewPage> work;
            if(linkDetails.TryGetValue(key,out work) &&
                (!work.IsCompleted || (work.Status==TaskStatus.RanToCompletion && work.Result.Expires>DateTime.UtcNow))) return work;
            if(linkDetails.Count>=48) {
                var old=linkDetails.FirstOrDefault(p=>p.Value.IsCompleted).Key;
                if(old==null) return Task.FromResult(new PreviewPage());
                linkDetails.Remove(old);
            }
            return linkDetails[key]=FetchPreview(url);
        }

        FrameworkElement LinkCard(string text) { return BuildLinkCard(text,null); }

        FrameworkElement BuildLinkCard(string text,Action ready) {
            var u=PreviewUri(text);
            if(u==null) return null;
            var panel=new Grid();
            panel.ColumnDefinitions.Add(new ColumnDefinition {Width=GridLength.Auto});
            panel.ColumnDefinitions.Add(new ColumnDefinition());
            var tile=new Border {Width=72,Height=72,CornerRadius=new CornerRadius(7),Margin=new Thickness(0,0,10,0),
                Visibility=Visibility.Collapsed};
            panel.Children.Add(tile);
            var lines=new StackPanel {VerticalAlignment=VerticalAlignment.Center};
            Grid.SetColumn(lines,1);panel.Children.Add(lines);
            var host=new TextBlock {Text=u.Authority+" ↗",Foreground=SystemParameters.HighContrast?Ink:Accent,
                FontSize=12,FontWeight=FontWeights.SemiBold,TextTrimming=TextTrimming.CharacterEllipsis};
            string path=Uri.UnescapeDataString(u.AbsolutePath.Trim('/')).Replace('-',' ').Replace('_',' ');
            var title=new TextBlock {Text=path.Length==0?"Відкрити у браузері":PreviewClean(path,140),
                FontSize=14,FontWeight=FontWeights.SemiBold,Foreground=Ink,TextTrimming=TextTrimming.CharacterEllipsis};
            var detail=new TextBlock {Foreground=Muted,FontSize=12,TextWrapping=TextWrapping.Wrap,
                LineHeight=16,MaxHeight=32,TextTrimming=TextTrimming.CharacterEllipsis,Visibility=Visibility.Collapsed};
            lines.Children.Add(host);lines.Children.Add(title);lines.Children.Add(detail);
            var open=ActionButton("Відкрити у браузері "+u.Authority,async delegate {
                try {await Task.Run(delegate {Process.Start(new ProcessStartInfo(u.AbsoluteUri){UseShellExecute=true});});}
                catch(Exception) {detail.Text="Не вдалося відкрити посилання";detail.Visibility=Visibility.Visible;}
            });
            JournalActionFace(open);
            open.Content=panel;open.ToolTip=u.AbsoluteUri;
            open.HorizontalContentAlignment=HorizontalAlignment.Stretch;
            open.Padding=new Thickness(7,5,7,5);
            var card=new Border {Child=open,Background=Surface,BorderBrush=ChromeEdge,BorderThickness=new Thickness(1),
                CornerRadius=new CornerRadius(10),MaxWidth=360,Height=86,Margin=new Thickness(0,4,0,4)};
            if(!u.IsDefaultPort) return card;
            // Upgrade plain HTTP for automatic requests. The click still opens the original URL.
            Uri target=u.Scheme=="https"?u:new UriBuilder(u){Scheme="https",Port=443}.Uri;
            bool started=false;
            ScrollViewer feed=null;
            Action start=async delegate {
                if(started || !card.IsVisible || !card.IsLoaded || card.ActualWidth<=0) return;
                if(feed!=null && feed.IsAncestorOf(card)) {
                    var bounds=card.TransformToAncestor(feed).TransformBounds(new Rect(card.RenderSize));
                    if(bounds.Bottom<=0 || bounds.Top>=feed.ActualHeight) return;
                }
                started=true;
                var result=await PreviewFor(target);
                if(ready!=null) ready();
                if(result.Meta==null) return;
                if(result.Meta[0].Length>0) {title.Text=result.Meta[0];title.ToolTip=title.Text;}
                detail.Text=result.Meta[1];
                if(detail.Text.Length>0) {detail.ToolTip=detail.Text;detail.Visibility=Visibility.Visible;}
                if(result.Image!=null) {
                    tile.Background=new ImageBrush(result.Image){Stretch=Stretch.UniformToFill};
                    tile.Visibility=Visibility.Visible;
                }
            };
            ScrollChangedEventHandler scroll=delegate {start();};
            card.Loaded+=delegate {
                if(started) return;
                if(threadScroll!=null && threadScroll.IsAncestorOf(card)) {
                    feed=threadScroll;
                    feed.ScrollChanged+=scroll;
                }
                start();
            };
            card.Unloaded+=delegate {if(feed!=null) feed.ScrollChanged-=scroll;feed=null;};
            card.IsVisibleChanged+=delegate {start();};
            card.SizeChanged+=delegate {start();};
            return card;
        }
    }
}
