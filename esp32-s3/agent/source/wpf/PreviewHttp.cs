using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace OfficeChat {
    partial class ChatApp {
        static byte[] DownloadPreview(ref Uri uri, bool image, CancellationToken stop) {
            try {
                Uri current = uri;
                for (int hop = 0; hop <= 2; hop++) {
                    if (stop.IsCancellationRequested || current == null || !current.IsAbsoluteUri ||
                        current.Scheme != "https" || current.Port != 443) return null;
                    string url = current.AbsoluteUri;
                    current = PreviewUri(url);
                    // PreviewUri extracts links from prose. Never follow a substring or shortened URL.
                    if (current == null || current.AbsoluteUri != url) return null;
                    string path = current.GetComponents(UriComponents.PathAndQuery, UriFormat.UriEscaped);
                    if (!Regex.IsMatch(path, @"\A/[!-~]*\z")) return null;

                    IPAddress target = null;
                    foreach (IPAddress ip in Dns.GetHostAddresses(current.Host + ".")) {
                        if (ip.AddressFamily != AddressFamily.InterNetwork) continue;
                        if (!PreviewPublic(ip)) return null;
                        if (target == null) target = ip;
                    }
                    if (target == null || stop.IsCancellationRequested) return null;

                    string redirect;
                    byte[] data;
                    using (var client = new TcpClient(AddressFamily.InterNetwork))
                    using (stop.Register(client.Close)) {
                        client.ReceiveTimeout = client.SendTimeout = 3500;
                        client.Connect(target, 443);
                        using (var tls = new SslStream(client.GetStream(), false)) {
                            tls.AuthenticateAsClient(current.Host, null, SslProtocols.Tls12, false);
                            string accept = image ? "image/jpeg, image/png, image/gif, image/webp" : "text/html";
                            byte[] request = Encoding.ASCII.GetBytes("GET " + path + " HTTP/1.1\r\nHost: " +
                                current.Host + "\r\nAccept: " + accept +
                                "\r\nUser-Agent: OfficeChat-LinkPreview/1.0\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n");
                            tls.Write(request, 0, request.Length);
                            using (var input = new BufferedStream(tls, 4096))
                                data = ReadPreviewResponse(input, image, stop, out redirect);
                        }
                    }
                    if (stop.IsCancellationRequested) return null;
                    if (data != null) {
                        uri = current;
                        return data;
                    }
                    Uri next;
                    if (hop == 2 || redirect == null || !Uri.TryCreate(current, redirect, out next)) return null;
                    current = next;
                }
            } catch (Exception) { return null; }
            return null;
        }

        // Share a byte budget across lines so tiny chunks cannot incur unlimited overhead.
        static string PreviewHttpLine(Stream stream, CancellationToken stop, ref int budget) {
            var line = new StringBuilder();
            while (budget > 0) {
                stop.ThrowIfCancellationRequested();
                budget--;
                int c = stream.ReadByte();
                if (c == '\r') {
                    if (--budget < 0 || stream.ReadByte() != '\n') throw new InvalidDataException();
                    return line.ToString();
                }
                if (c < 32 && c != '\t' || c == 127 || line.Length >= 8192) throw new InvalidDataException();
                line.Append((char)c);
            }
            throw new InvalidDataException();
        }

        static byte[] ReadPreviewResponse(Stream stream, bool image, CancellationToken stop, out string redirect) {
            redirect = null;
            try {
                int budget = 16384;
                string status = PreviewHttpLine(stream, stop, ref budget);
                if (!Regex.IsMatch(status, @"\AHTTP/1\.[01] [0-9]{3}(?: |\z)")) return null;
                var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                while (true) {
                    string line = PreviewHttpLine(stream, stop, ref budget);
                    if (line.Length == 0) break;
                    int colon = line.IndexOf(':');
                    if (colon <= 0) return null;
                    string name = line.Substring(0, colon).ToLowerInvariant();
                    if (!Regex.IsMatch(name, @"\A[!#$%&'*+.^_`|~a-z0-9-]+\z")) return null;
                    switch (name) {
                        case "content-type": case "content-length": case "location":
                        case "transfer-encoding": case "content-encoding":
                            if (headers.ContainsKey(name)) return null;
                            headers.Add(name, line.Substring(colon + 1).Trim(' ', '\t'));
                            break;
                    }
                }
                switch (status.Substring(9, 3)) {
                    case "301": case "302": case "303": case "307": case "308":
                        string location;
                        if (!stop.IsCancellationRequested && headers.TryGetValue("location", out location) &&
                            location.Length <= 2048 && Regex.IsMatch(location, @"\A[!-~]+\z") &&
                            !location.Contains("\\") && !Regex.IsMatch(location, @"%(?![a-fA-F0-9]{2})"))
                            redirect = location;
                        return null;
                    case "200": break;
                    default: return null;
                }

                string value;
                if (!headers.TryGetValue("content-type", out value)) return null;
                string mime = value.Split(';')[0].Trim(' ', '\t').ToLowerInvariant();
                if (image ? mime != "image/jpeg" && mime != "image/png" && mime != "image/gif" &&
                    mime != "image/webp" : mime != "text/html") return null;
                if (headers.TryGetValue("content-encoding", out value) &&
                    !value.Equals("identity", StringComparison.OrdinalIgnoreCase)) return null;
                bool chunked = false;
                if (headers.TryGetValue("transfer-encoding", out value)) {
                    chunked = value.Equals("chunked", StringComparison.OrdinalIgnoreCase);
                    if (!chunked && !value.Equals("identity", StringComparison.OrdinalIgnoreCase)) return null;
                }
                long length = 0;
                bool known = headers.TryGetValue("content-length", out value);
                if (known && (chunked || !long.TryParse(value, NumberStyles.None,
                    CultureInfo.InvariantCulture, out length))) return null;

                int limit = image ? 2 * 1024 * 1024 : 1024 * 1024;
                if (image && length > limit) return null;
                budget = 65536;
                using (var body = new MemoryStream()) {
                    byte[] buffer = new byte[4096];
                    do {
                        if (chunked) {
                            string size = PreviewHttpLine(stream, stop, ref budget).Split(';')[0];
                            if (!long.TryParse(size, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture,
                                out length) || length < 0) return null;
                            if (length == 0) {
                                while (PreviewHttpLine(stream, stop, ref budget).Length != 0) { }
                                break;
                            }
                            if (image && length > limit - body.Length) return null;
                        }
                        bool untilClose = !known && !chunked;
                        while (untilClose || length > 0) {
                            stop.ThrowIfCancellationRequested();
                            int room = limit - (int)body.Length;
                            if (room == 0) {
                                if (stream.ReadByte() != -1) return null;
                                break;
                            }
                            int want = Math.Min(room, buffer.Length);
                            if (!untilClose) want = (int)Math.Min(want, length);
                            int n = stream.Read(buffer, 0, want);
                            if (n == 0) {
                                if (!untilClose) return null;
                                break;
                            }
                            int start = Math.Max(0, (int)body.Length - 6);
                            body.Write(buffer, 0, n);
                            if (!untilClose) length -= n;
                            if (!image) {
                                // Include overlap for closing tags split across reads or chunks.
                                string tail = Encoding.ASCII.GetString(body.GetBuffer(), start, (int)body.Length - start);
                                int end = tail.IndexOf("</head>", StringComparison.OrdinalIgnoreCase);
                                if (end >= 0) body.SetLength(start + end + 7);
                                if (end >= 0 || body.Length == limit)
                                    return stop.IsCancellationRequested ? null : body.ToArray();
                            }
                        }
                        if (chunked && PreviewHttpLine(stream, stop, ref budget).Length != 0) return null;
                    } while (chunked);
                    return body.Length == 0 || stop.IsCancellationRequested ? null : body.ToArray();
                }
            } catch (Exception) { return null; }
        }
    }
}
