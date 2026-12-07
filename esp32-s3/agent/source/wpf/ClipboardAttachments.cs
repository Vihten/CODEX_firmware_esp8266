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
                var items=new List<PreviewItem>();
                if (paths!=null && paths.Length>0) {
                    items.AddRange(paths.Select(path=>new PreviewItem {Path=path}));
                } else {
                    var bitmap=ClipboardBitmap(data);
                    if (bitmap==null) throw new IOException("Не вдалося прочитати зображення з буфера.");
                    var copy=new WriteableBitmap(bitmap);
                    copy.Freeze();
                    items.Add(new PreviewItem {Bitmap=copy});
                }
                string caption=composerText.Text;
                string thread=ConversationId;
                var recipients=composerSelection.ToArray();
                bool send;
                composerBusy=true;
                try {
                    if (!ConfirmClipboardItems(items,ref caption,out send) || composerExit) return;
                    var folder=Path.Combine(Root,"clipboard-images");
                    var sources=await Task.Run(delegate {
                        return items.Select(item=>InspectComposerSource(item.Path ?? SaveClipboardBitmap(folder,item.Bitmap))).ToList();
                    });
                    if (composerExit || thread!=ConversationId || recipients.Length!=composerSelection.Count ||
                        recipients.Any(pair=>!composerSelection.Contains(pair))) return;
                    var existing=new HashSet<string>(composerSources.Select(f=>f.Path),StringComparer.OrdinalIgnoreCase);
                    if(existing.Union(sources.Select(f=>f.Path),StringComparer.OrdinalIgnoreCase).Count()>512)
                        throw new IOException("За одне повідомлення можна надіслати до 512 вкладень.");
                    foreach(var source in sources) if(existing.Add(source.Path)) AddComposerSource(source);
                    composerText.Text=caption;
                    RestoreAttachmentCapsule();
                    if (showingMap) ExpandMapEditor();
                } finally { composerBusy=false;UpdateComposerControls(); }
                ComposerEdited();
                if (send && composerSend.IsEnabled) SendComposer();
                else { FlushComposerEdits(); composerText.Focus(); }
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
