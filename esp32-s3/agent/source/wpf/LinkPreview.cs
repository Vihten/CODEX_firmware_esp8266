using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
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

        static string[] PreviewMetadata(string html) {
            var flags = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
            var timeout = TimeSpan.FromMilliseconds(100);
            var tags = new Regex(@"<title\b[^>]*>(?<title>[^<]*)</title\s*>|<meta\b(?<attrs>(?:[^'""<>]|""[^""]*""|'[^']*')*)>", flags,timeout);
            var attrs = new Regex(@"\s+(?<key>name|property|content)\s*=\s*(?:""(?<v>[^""]*)""|'(?<v>[^']*)'|(?<v>[^\s>]+))",flags,timeout);
            string title = "", description = "";
            foreach (Match tag in tags.Matches(html)) {
                if (tag.Groups["title"].Success) title = PreviewClean(tag.Groups["title"].Value,140);
                else {
                    string key = "", value = "";
                    foreach (Match attr in attrs.Matches(tag.Groups["attrs"].Value)) {
                        if (attr.Groups["key"].Value.ToLowerInvariant() == "content") value = attr.Groups["v"].Value;
                        else key = attr.Groups["v"].Value.ToLowerInvariant();
                    }
                    if (key == "description" || key == "og:description") description = PreviewClean(value,240);
                    if (key == "og:title" && title == "") title = PreviewClean(value,140);
                }
                if (title != "" && description != "") break;
            }
            return title == "" && description == "" ? null : new [] {title,description};
        }

        static string[] PreviewResponse(Stream stream, CancellationToken stop) {
            byte[] data = new byte[98304];
            int count = 0, body = -1;
            while (count < data.Length && !stop.IsCancellationRequested) {
                int n = stream.Read(data,count,Math.Min(4096,data.Length-count));
                if (n == 0) break;
                count += n;
                if (body < 0) {
                    string header = Encoding.ASCII.GetString(data,0,count);
                    int end = header.IndexOf("\r\n\r\n",StringComparison.Ordinal);
                    if (end < 0) { if (count >= 16384) return null; continue; }
                    header = header.Substring(0,end);
                    if (!Regex.IsMatch(header,@"^HTTP/1\.[01] 200(?: |\r)") ||
                        !Regex.IsMatch(header,@"(?i)\r\nContent-Type:[ \t]*text/html(?:[; \t\r]|$)") ||
                        Regex.IsMatch(header,@"(?i)\r\n(?:Transfer|Content)-Encoding:")) return null;
                    body = end + 4;
                }
                int start = Math.Max(body,count-n-6);
                if (Encoding.ASCII.GetString(data,start,count-start).IndexOf("</head>",StringComparison.OrdinalIgnoreCase)>=0) break;
            }
            return body < 0 || stop.IsCancellationRequested ? null :
                PreviewMetadata(Encoding.UTF8.GetString(data,body,count-body));
        }

        static readonly SemaphoreSlim previewSlots = new SemaphoreSlim(3);
        static string[] ReadPreview(Uri u, CancellationToken stop) {
            if (!previewSlots.Wait(0)) return null;
            try {
                if (u.Scheme != "https" || u.Port != 443 || stop.IsCancellationRequested) return null;
                IPAddress target = null;
                foreach (var ip in Dns.GetHostAddresses(u.Host + ".")) {
                    if (ip.AddressFamily != AddressFamily.InterNetwork) continue;
                    if (!PreviewPublic(ip)) return null;
                    if (target == null) target = ip;
                }
                if (target == null || stop.IsCancellationRequested) return null;
                using (var client = new TcpClient(AddressFamily.InterNetwork))
                using (stop.Register(client.Close)) {
                    client.ReceiveTimeout = client.SendTimeout = 3500;
                    client.Connect(target,443);
                    using (var tls = new SslStream(client.GetStream(),false)) {
                        // Default certificate chain and hostname checks against the original DNS name.
                        tls.AuthenticateAsClient(u.Host,null,SslProtocols.Tls12,false);
                        string path = u.GetComponents(UriComponents.PathAndQuery,UriFormat.UriEscaped);
                        if (!Regex.IsMatch(path,@"\A/[!-~]*\z")) return null;
                        byte[] request = Encoding.ASCII.GetBytes("GET " + path + " HTTP/1.0\r\nHost: " + u.Host +
                            "\r\nAccept: text/html\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n");
                        tls.Write(request,0,request.Length);
                        return PreviewResponse(tls,stop);
                    }
                }
            } catch (Exception) { return null; }
            finally { previewSlots.Release(); }
        }

        static async Task<string[]> FetchPreview(Uri u) {
            using (var stop = new CancellationTokenSource()) {
                var token = stop.Token;
                var work = Task.Run(() => ReadPreview(u,token));
                if (await Task.WhenAny(work,Task.Delay(6000)).ConfigureAwait(false) == work) return await work;
                try { stop.Cancel(); } catch (AggregateException) { /* Socket already closing. */ }
                return null;
            }
        }

        // Session only. Reusing explicitly requested metadata never contacts the site again.
        readonly System.Collections.Generic.Dictionary<string,string[]> linkDetails =
            new System.Collections.Generic.Dictionary<string,string[]>();

        FrameworkElement LinkCard(string text) {
            Uri u = PreviewUri(text);
            if (u == null) return null;
            var panel = new Grid();
            panel.ColumnDefinitions.Add(new ColumnDefinition());
            panel.ColumnDefinitions.Add(new ColumnDefinition {Width=GridLength.Auto});
            var lines = new StackPanel();
            var host = new TextBlock { Text=u.Authority+" ↗",Foreground=SystemParameters.HighContrast ? Ink : Accent,
                FontWeight=FontWeights.SemiBold,TextTrimming=TextTrimming.CharacterEllipsis };
            string path = Uri.UnescapeDataString(u.AbsolutePath.Trim('/')).Replace('-',' ').Replace('_',' ');
            var title = new TextBlock { Text=path.Length==0 ? "Відкрити у браузері" : PreviewClean(path,140),
                Foreground=Ink,TextTrimming=TextTrimming.CharacterEllipsis };
            var detail = new TextBlock { Foreground=Muted,TextTrimming=TextTrimming.CharacterEllipsis,
                Visibility=Visibility.Collapsed };
            lines.Children.Add(host);
            lines.Children.Add(title);
            lines.Children.Add(detail);
            var open = ActionButton("Відкрити у браузері " + u.Authority,async delegate {
                try { await Task.Run(delegate { Process.Start(new ProcessStartInfo(u.AbsoluteUri){UseShellExecute=true}); }); }
                catch (Exception) { detail.Text="Не вдалося відкрити посилання"; detail.Visibility=Visibility.Visible; }
            });
            JournalActionFace(open);
            open.Content=lines;
            open.ToolTip=u.AbsoluteUri;
            open.HorizontalContentAlignment=HorizontalAlignment.Stretch;
            open.Padding=new Thickness(8,4,8,4);
            panel.Children.Add(open);
            if (u.Scheme == "https" && u.Port == 443) {
                Action<string[]> apply=delegate(string[] data) {
                    if(data[0].Length>0) {title.Text=data[0];title.ToolTip=data[0];}
                    detail.Text=data[1]; detail.ToolTip=data[1];
                    detail.Visibility=data[1].Length>0 ? Visibility.Visible : Visibility.Collapsed;
                };
                Button load = null;
                load = ActionButton("Завантажити опис",async delegate {
                    load.IsEnabled=false;
                    load.Content="…";
                    var result = await FetchPreview(u);
                    if (result == null) {
                        load.Content="Повторити";
                        load.ToolTip="Опис недоступний. Повторити запит до " + u.Host;
                        load.IsEnabled=true;
                        return;
                    }
                    if(linkDetails.Count>=64) linkDetails.Clear();
                    linkDetails[u.AbsoluteUri]=result;
                    apply(result);
                    load.Visibility=Visibility.Collapsed;
                });
                load.Content="Опис";
                load.Padding=new Thickness(8,2,8,2);
                load.VerticalAlignment=VerticalAlignment.Center;
                Grid.SetColumn(load,1);
                string[] cached;
                if(linkDetails.TryGetValue(u.AbsoluteUri,out cached)) {apply(cached);load.Visibility=Visibility.Collapsed;}
                load.ToolTip="Запросити назву й опис із " + u.Host;
                panel.Children.Add(load);
            }
            return new Border { Child=panel,Background=Surface,BorderBrush=ChromeEdge,BorderThickness=new Thickness(1),
                HorizontalAlignment=HorizontalAlignment.Left,CornerRadius=new CornerRadius(10),MaxWidth=360,Margin=new Thickness(0,4,0,4),Padding=new Thickness(2) };
        }
    }
}
