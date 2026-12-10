using System;
using System.IO;
using System.IO.Compression;
using System.Linq;

namespace OfficeChat {
    partial class ChatApp {
        sealed class BundledGif {
            public readonly string Id, Title, Keywords;
            public BundledGif(string id,string title,string keywords) {
                Id=id; Title=title; Keywords=title+" "+keywords;
            }
        }

        static readonly BundledGif[] BundledGifs={
            new BundledGif("laugh","Сміх","смішно ха-ха регочу laugh funny lol"),
            new BundledGif("like","Клас","добре згода ок лайк like yes thumbs up"),
            new BundledGif("love","Любов","серце закоханість мило love heart"),
            new BundledGif("party","Вітаю","свято вітання день народження конфеті party celebrate birthday"),
            new BundledGif("clap","Оплески","браво молодець аплодисменти clap applause bravo"),
            new BundledGif("wave","Привіт","вітаю бувай махаю wave hello bye"),
            new BundledGif("think","Думаю","задумався питання хм think hmm"),
            new BundledGif("shock","Шок","вау ой здивування shock wow surprised"),
            new BundledGif("cry","Сльози","сум плачу сльози cry sad"),
            new BundledGif("sleep","Сплю","сон добраніч втома sleep tired night"),
            new BundledGif("thank","Дякую","дякую будь ласка прохання thank please"),
            new BundledGif("fire","Вогонь","круто гаряче запал fire hot lit"),
            new BundledGif("cat","Кіт","котик кошеня мяв cat kitten meow"),
            new BundledGif("eyes","Дивлюсь","очі бачу дивлюся eyes watch look"),
            new BundledGif("rocket","Ракета","поїхали старт запуск rocket launch")
        };

        static BundledGif[] FindBundledGifs(string query) {
            var words=query.Split((char[])null,StringSplitOptions.RemoveEmptyEntries);
            return BundledGifs.Where(gif=>words.All(word=>gif.Keywords.IndexOf(word,StringComparison.OrdinalIgnoreCase)>=0)).ToArray();
        }

        static byte[] ReadBundledGif(BundledGif gif) {
            using (var resource=typeof(ChatApp).Assembly.GetManifestResourceStream("OfficeChat.GifLibrary"))
            using (var library=new ZipArchive(resource,ZipArchiveMode.Read))
            using (var entry=library.GetEntry(gif.Id+".gif").Open())
            using (var data=new MemoryStream()) {
                entry.CopyTo(data);
                return data.ToArray();
            }
        }

        static GifFrames PreviewBundledGif(BundledGif gif) {
            using (var data=new MemoryStream(ReadBundledGif(gif),false)) return DecodeGif(data,112);
        }

        static string SaveBundledGif(string root,BundledGif gif) {
            var folder=Path.Combine(root,"clipboard-images");
            Directory.CreateDirectory(folder);
            var target=Path.Combine(folder,"Noto-"+gif.Id+".gif");
            var data=ReadBundledGif(gif);
            if (File.Exists(target) && File.ReadAllBytes(target).SequenceEqual(data)) return target;
            var temporary=Path.Combine(folder,Guid.NewGuid().ToString("N")+".tmp");
            try {
                File.WriteAllBytes(temporary,data);
                if (File.Exists(target)) File.Replace(temporary,target,null);
                else File.Move(temporary,target);
                return target;
            } finally { File.Delete(temporary); }
        }
    }
}
