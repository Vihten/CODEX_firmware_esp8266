using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace OfficeChat {
    partial class ChatApp {
        sealed class CommonsGif {
            public long Id;
            public string Title;
            public Uri Source, Preview;
        }

        const int CommonsGifLimit=3*1024*1024;
        const string CommonsApi="https://commons.wikimedia.org/w/api.php";
        static readonly SemaphoreSlim CommonsPreviews=new SemaphoreSlim(3);
        static readonly string[] FeaturedCommonsGifs={
            "File:Dog galloping.gif",
            "File:Propeller Dance 2014-11-23.gif",
            "File:Peterborough contra dance November 2007.gif",
            "File:Eadweard Muybridge, Animal Locomotion, Woman Dancing (fancy), 1887, plate 187.gif"
        };
        static readonly Dictionary<string,string> CommonsSearchAliases=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase) {
            {"кіт","cat"},{"котик","cat"},{"котики","cats"},{"кішка","cat"},
            {"собака","dog"},{"пес","dog"},{"песик","dog"},{"собаки","dogs"},
            {"танці","dance"},{"танець","dance"},{"танцює","dancing"},
            {"сміх","laughing"},{"привіт","waving"},{"кіно","film"},{"песики","dogs"}
        };

        static CommonsGif[] SearchCommonsGifs(string query,CancellationToken cancellation) {
            string term;
            if (!CommonsSearchAliases.TryGetValue(query,out term)) term=query;
            if (term.Length>100) term=term.Substring(0,100);
            string filters=term.Length==0
                ? "&titles="+Uri.EscapeDataString(String.Join("|",FeaturedCommonsGifs))
                : "&generator=search&gsrnamespace=6&gsrlimit=45&gsrsearch="+
                  Uri.EscapeDataString(term+" filemime:\"image/gif\" filesize:<3072");
            var endpoint=new Uri(CommonsApi+"?action=query&format=json&formatversion=2&prop=imageinfo"+
                "&iiprop=url%7Cmime%7Csize%7Cextmetadata&iiextmetadatafilter=LicenseShortName&iiurlwidth=160"+filters);
            return ParseCommonsGifs(Encoding.UTF8.GetString(ReadCommonsBytes(endpoint,512*1024,cancellation)));
        }

        static object CommonsField(object source,string name) {
            var fields=source as Dictionary<string,object>;
            object value;
            return fields!=null && fields.TryGetValue(name,out value) ? value : null;
        }

        static Uri CommonsMediaUri(object raw) {
            Uri uri;
            if (!Uri.TryCreate(raw as string,UriKind.Absolute,out uri) || uri.Scheme!="https" ||
                !uri.IsDefaultPort || uri.UserInfo.Length!=0 ||
                (uri.Host!="upload.wikimedia.org" && uri.Host!="thumb.wikimedia.org") ||
                !uri.AbsolutePath.StartsWith("/wikipedia/commons/",StringComparison.Ordinal)) return null;
            return new Uri(uri.GetLeftPart(UriPartial.Path));
        }

        static CommonsGif[] ParseCommonsGifs(string json) {
            var root=new JavaScriptSerializer {MaxJsonLength=512*1024}.DeserializeObject(json);
            var pages=CommonsField(CommonsField(root,"query"),"pages") as object[];
            var found=new List<CommonsGif>();
            foreach (var page in pages ?? new object[0]) {
                var images=CommonsField(page,"imageinfo") as object[];
                var info=images==null ? null : images.FirstOrDefault();
                if (!Object.Equals(CommonsField(info,"mime"),"image/gif")) continue;
                object sizeValue=CommonsField(info,"size"), durationValue=CommonsField(info,"duration");
                long id,size;
                double duration;
                if (!Int64.TryParse(Convert.ToString(CommonsField(page,"pageid"),CultureInfo.InvariantCulture),out id) || id<=0 ||
                    !Int64.TryParse(Convert.ToString(sizeValue,CultureInfo.InvariantCulture),out size) || size<=0 || size>CommonsGifLimit ||
                    !Double.TryParse(Convert.ToString(durationValue,CultureInfo.InvariantCulture),NumberStyles.Float,CultureInfo.InvariantCulture,out duration) ||
                    duration<=0 || Double.IsInfinity(duration) || Double.IsNaN(duration)) continue;
                var license=CommonsField(CommonsField(CommonsField(info,"extmetadata"),"LicenseShortName"),"value") as string;
                if (license!="Public domain" && license!="CC0") continue;
                var url=CommonsMediaUri(CommonsField(info,"url"));
                if (url==null || !url.AbsolutePath.EndsWith(".gif",StringComparison.OrdinalIgnoreCase)) continue;
                var title=CommonsField(page,"title") as string;
                if (String.IsNullOrWhiteSpace(title)) continue;
                if (title.StartsWith("File:",StringComparison.Ordinal)) title=title.Substring(5);
                if (title.EndsWith(".gif",StringComparison.OrdinalIgnoreCase)) title=title.Substring(0,title.Length-4);
                found.Add(new CommonsGif {Id=id,Title=title,Source=url,Preview=CommonsMediaUri(CommonsField(info,"thumburl")) ?? url});
                if (found.Count==12) break;
            }
            return found.ToArray();
        }

        static byte[] ReadCommonsBytes(Uri uri,int limit,CancellationToken cancellation) {
            cancellation.ThrowIfCancellationRequested();
            var request=(HttpWebRequest)WebRequest.Create(uri);
            request.UserAgent="OfficeChat/1.0 (https://github.com/Vihten/CODEX_firmware_esp8266)";
            request.AllowAutoRedirect=false;
            request.Timeout=12000;
            request.ReadWriteTimeout=8000;
            using (cancellation.Register(request.Abort))
            using (var response=request.GetResponse())
            using (var stream=response.GetResponseStream())
            using (var result=new MemoryStream()) {
                if (response.ContentLength>limit) throw new IOException("GIF завеликий.");
                var buffer=new byte[16384];
                int count;
                while ((count=stream.Read(buffer,0,buffer.Length))!=0) {
                    cancellation.ThrowIfCancellationRequested();
                    if (result.Length+count>limit) throw new IOException("GIF завеликий.");
                    result.Write(buffer,0,count);
                }
                return result.ToArray();
            }
        }

        static GifFrames PreviewCommonsGif(CommonsGif gif,CancellationToken cancellation) {
            CommonsPreviews.Wait(cancellation);
            try {
                if (gif.Preview!=gif.Source) {
                    try {
                        using (var data=new MemoryStream(ReadCommonsBytes(gif.Preview,CommonsGifLimit,cancellation),false)) {
                            var frames=DecodeHistoryGif(data,112);
                            if (frames!=null && frames.Frames.Count>1) return frames;
                        }
                    } catch (WebException) { cancellation.ThrowIfCancellationRequested(); }
                }
                using (var data=new MemoryStream(ReadCommonsBytes(gif.Source,CommonsGifLimit,cancellation),false)) {
                    var frames=DecodeHistoryGif(data,112);
                    return frames!=null && frames.Frames.Count>1 ? frames : null;
                }
            } finally { CommonsPreviews.Release(); }
        }

        static string SaveCommonsGif(string root,CommonsGif gif) {
            var folder=Path.Combine(root,"clipboard-images");
            Directory.CreateDirectory(folder);
            var target=Path.Combine(folder,"Commons-"+gif.Id.ToString(CultureInfo.InvariantCulture)+".gif");
            if (File.Exists(target)) return target;
            var bytes=ReadCommonsBytes(gif.Source,CommonsGifLimit,CancellationToken.None);
            using (var data=new MemoryStream(bytes,false)) {
                var frames=DecodeHistoryGif(data,112);
                if (frames==null || frames.Frames.Count<2) throw new IOException("Файл не є анімованим GIF.");
            }
            var temporary=Path.Combine(folder,Guid.NewGuid().ToString("N")+".tmp");
            try {
                File.WriteAllBytes(temporary,bytes);
                try { File.Move(temporary,target); }
                catch (IOException) { if (!File.Exists(target)) throw; }
                return target;
            } finally { File.Delete(temporary); }
        }
    }
}
