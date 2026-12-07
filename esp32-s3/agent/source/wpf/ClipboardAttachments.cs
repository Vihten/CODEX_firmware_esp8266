using System;
using System.IO;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media.Imaging;

namespace OfficeChat {
    partial class ChatApp {
        [DllImport("user32.dll")]
        static extern bool IsClipboardFormatAvailable(uint format);
        [DllImport("user32.dll", CharSet=CharSet.Unicode)]
        static extern uint RegisterClipboardFormat(string name);
        static readonly uint ClipboardPng=RegisterClipboardFormat("PNG");
        static readonly uint ClipboardMimePng=RegisterClipboardFormat("image/png");

        static bool ClipboardHasAttachment() {
            return IsClipboardFormatAvailable(15) || IsClipboardFormatAvailable(2) ||
                IsClipboardFormatAvailable(8) || IsClipboardFormatAvailable(17) ||
                IsClipboardFormatAvailable(ClipboardPng) || IsClipboardFormatAvailable(ClipboardMimePng);
        }

        void ConfigureClipboardPaste(UIElement host) {
            CommandManager.AddPreviewCanExecuteHandler(host,delegate(object sender,CanExecuteRoutedEventArgs e) {
                if (e.Command!=ApplicationCommands.Paste || !ClipboardHasAttachment()) return;
                e.CanExecute=CanEditConversation();
                e.Handled=true;
            });
            CommandManager.AddPreviewExecutedHandler(host,delegate(object sender,ExecutedRoutedEventArgs e) {
                if (e.Command!=ApplicationCommands.Paste || !ClipboardHasAttachment()) return;
                e.Handled=true;
                try { PasteAttachment(Clipboard.GetDataObject()); }
                catch (Exception ex) { composerStatus.Text=ex.GetBaseException().Message; }
            });
        }

        async void PasteAttachment(IDataObject data) {
            if (data==null || !CanEditConversation() || composerExit) return;
            if (ConversationId=="board" || composerSelection.ContainsKey("board")) {
                composerStatus.Text="Для вкладення оберіть отримувачів без табло.";
                return;
            }
            try {
                var paths=data.GetData(DataFormats.FileDrop) as string[];
                BitmapSource bitmap=null;
                if (paths==null || paths.Length==0) {
                    var original=ClipboardBitmap(data);
                    if (original==null) throw new IOException("Не вдалося прочитати зображення з буфера.");
                    bitmap=new WriteableBitmap(original);
                    bitmap.Freeze();
                }
                string thread=ConversationId;
                var recipients=composerSelection.ToArray();
                composerBusy=true;
                try {
                    var folder=Path.Combine(Root,"clipboard-images");
                    var sources=await Task.Run(delegate {
                        var incoming=bitmap==null ? paths : new[]{SaveClipboardBitmap(folder,bitmap)};
                        return incoming.Select(InspectComposerSource).ToList();
                    });
                    if (composerExit || thread!=ConversationId || recipients.Length!=composerSelection.Count ||
                        recipients.Any(pair=>!composerSelection.Contains(pair))) return;
                    var existing=new HashSet<string>(composerSources.Select(f=>f.Path),StringComparer.OrdinalIgnoreCase);
                    if(existing.Union(sources.Select(f=>f.Path),StringComparer.OrdinalIgnoreCase).Count()>512)
                        throw new IOException("За одне повідомлення можна надіслати до 512 вкладень.");
                    foreach(var source in sources) if(existing.Add(source.Path)) AddComposerSource(source);
                    RestoreAttachmentCapsule();
                    composerStatus.Text="";
                    if (showingMap) ExpandMapEditor();
                } finally { composerBusy=false;UpdateComposerControls(); }
                ComposerEdited(); FlushComposerEdits(); composerText.Focus();
            } catch (Exception ex) { composerStatus.Text=ex.GetBaseException().Message; }
        }

        static BitmapSource ClipboardBitmap(IDataObject data) {
            foreach (var format in new[]{"PNG","image/png"}) {
                object value=data.GetData(format,false);
                var bytes=value as byte[];
                var stream=value as Stream;
                if (bytes!=null) stream=new MemoryStream(bytes,false);
                if (stream==null) continue;
                try {
                    if (stream.CanSeek) stream.Position=0;
                    return BitmapFrame.Create(stream,BitmapCreateOptions.PreservePixelFormat,BitmapCacheOption.OnLoad);
                } catch (System.IO.FileFormatException) { }
            }
            return data.GetData(DataFormats.Bitmap) as BitmapSource;
        }

        static string SaveClipboardBitmap(string folder,BitmapSource image) {
            Directory.CreateDirectory(folder);
            string temp=Path.Combine(folder,Guid.NewGuid().ToString("N")+".tmp");
            try {
                string digest;
                using (var file=new FileStream(temp,FileMode.CreateNew,FileAccess.ReadWrite,FileShare.None)) {
                    var encoder=new PngBitmapEncoder();
                    encoder.Frames.Add(BitmapFrame.Create(image));
                    encoder.Save(file);
                    file.Position=0;
                    using (var sha=SHA256.Create()) digest=BitConverter.ToString(sha.ComputeHash(file)).Replace("-","");
                }
                string target=Path.Combine(folder,"Зображення-"+digest+".png");
                try { File.Move(temp,target); }
                catch(IOException) { if (!File.Exists(target)) throw; }
                return target;
            } finally { File.Delete(temp); }
        }
    }
}
