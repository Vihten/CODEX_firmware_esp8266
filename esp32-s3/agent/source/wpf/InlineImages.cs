using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        const long PreviewByteLimit=16L*1024*1024;
        const long PreviewPixelLimit=16000000;
        static readonly SemaphoreSlim previewWorkers=new SemaphoreSlim(2);

        static bool HistoryImage(JournalItem item) {
            return !item.Directory && IsPreviewImage(item.Name);
        }

        // The bridge checks attachment identity and ownership. Recheck the local path
        // before opening a stream; never give an attachment name or URI to an image loader.
        static bool LocalPreviewFile(string path) {
            if (String.IsNullOrEmpty(path) || path.Length<4 || path[1]!=':' || path[2]!='\\' ||
                !((path[0]>='A' && path[0]<='Z') || (path[0]>='a' && path[0]<='z')) ||
                path.IndexOf(':',2)>=0 || Path.GetFullPath(path)!=path) return false;
            string root=Path.GetPathRoot(path);
            var drive=new DriveInfo(root).DriveType;
            if (drive!=DriveType.Fixed && drive!=DriveType.Removable && drive!=DriveType.Ram) return false;
            string current=root;
            foreach (string part in path.Substring(root.Length).Split('\\')) {
                current=Path.Combine(current,part);
                var attributes=File.GetAttributes(current);
                if ((attributes & (FileAttributes.ReparsePoint|FileAttributes.Offline))!=0) return false;
            }
            return true;
        }

        async Task<T> LoadHistoryImage<T>(string id,JournalItem item,Func<Stream,T> decode,CancellationToken stop) where T:class {
            await previewWorkers.WaitAsync(stop).ConfigureAwait(false);
            try {
                return await Task.Run(delegate {
                    stop.ThrowIfCancellationRequested();
                    string path=Detail(Call("ImagePreviewPath",id,String.IsNullOrEmpty(item.Key) ? "legacy" : item.Key),"path");
                    if (!LocalPreviewFile(path)) return null;
                    using (var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read)) {
                        if (stream.Length==0 || stream.Length>PreviewByteLimit) return null;
                        stop.ThrowIfCancellationRequested();
                        return decode(stream);
                    }
                },stop).ConfigureAwait(false);
            } finally { previewWorkers.Release(); }
        }

        static bool PreviewDimensions(int w,int h) {
            return w>0 && h>0 && Math.Max(w,h)<=16384 && (long)w*h<=PreviewPixelLimit;
        }

        static BitmapSource DecodeHistoryRaster(Stream stream,string name) {
            // Ask only the expected raster codec for frame metadata before loading pixels.
            const BitmapCreateOptions options=BitmapCreateOptions.DelayCreation|BitmapCreateOptions.IgnoreColorProfile;
            const BitmapCacheOption cache=BitmapCacheOption.None;
            BitmapDecoder decoder;
            switch (Path.GetExtension(name).ToLowerInvariant()) {
                case ".gif": decoder=new GifBitmapDecoder(stream,options,cache); break;
                case ".png": decoder=new PngBitmapDecoder(stream,options,cache); break;
                case ".jpg": case ".jpeg": decoder=new JpegBitmapDecoder(stream,options,cache); break;
                case ".bmp": decoder=new BmpBitmapDecoder(stream,options,cache); break;
                case ".tif": case ".tiff": decoder=new TiffBitmapDecoder(stream,options,cache); break;
                default: return null;
            }
            var frame=decoder.Frames[0];
            int w=frame.PixelWidth,h=frame.PixelHeight;
            if (!PreviewDimensions(w,h)) return null;
            stream.Position=0;
            var bitmap=new BitmapImage();
            bitmap.BeginInit();
            bitmap.CacheOption=BitmapCacheOption.OnLoad;
            bitmap.CreateOptions=BitmapCreateOptions.IgnoreColorProfile;
            bitmap.StreamSource=stream;
            if (w>=h) bitmap.DecodePixelWidth=Math.Min(w,880);
            else bitmap.DecodePixelHeight=Math.Min(h,880);
            bitmap.EndInit();
            bitmap.Freeze();
            return bitmap;
        }

        // Keep the existing caption and open/drag button. Only visible history rows
        // acquire decoded pixels; retain the measured aspect ratio when evicting them.
        FrameworkElement HistoryImageCaption(string id,JournalItem item,FrameworkElement caption,
            ScrollViewer scroll,bool toast,Action<JournalItem> previewReady,bool urgent) {
            bool animated=IsGif(item);
            double maxWidth=animated ? 280 : toast ? 640 : 440;
            double maxHeight=toast ? Math.Min(animated ? 280 : 360,SystemParameters.WorkArea.Height/2.4) : animated ? 280 : 300;
            if(urgent) maxHeight=Math.Min(maxHeight,SystemParameters.WorkArea.Height*0.34);
            var panel=new StackPanel();
            caption.Visibility=Visibility.Collapsed;
            var image=JournalId(new Image {Stretch=Stretch.Uniform},"InlineImagePreview");
            AutomationProperties.SetName(image,item.Name);
            RenderOptions.SetBitmapScalingMode(image,BitmapScalingMode.HighQuality);
            var fit=new Viewbox {Child=image,MaxWidth=maxWidth,MaxHeight=maxHeight,Stretch=Stretch.Uniform,
                HorizontalAlignment=HorizontalAlignment.Left,Visibility=Visibility.Collapsed};
            if (toast) {
                // Reserve a small layout slot even while the caption is hidden.
                panel.MinHeight=30;
                // A notification shows the whole picture across the card, with the card's rounded corners.
                fit.HorizontalAlignment=HorizontalAlignment.Center;
                fit.SizeChanged+=delegate {
                    fit.Clip=new RectangleGeometry(new Rect(fit.RenderSize),12,12);
                };
            }
            panel.Children.Add(fit);
            panel.Children.Add(caption);
            CancellationTokenSource pending=null;
            bool failed=false;
            // A file that has just arrived can still be locked by the writer or an antivirus scan,
            // so a failed load is retried a few times before the row settles on the plain file name.
            int[] backoff={400,1200,3000};
            int attempts=0;
            DispatcherTimer retry=null;
            Action release=delegate {
                if (pending!=null) {pending.Cancel(); pending=null;}
                if (retry!=null) {retry.Stop(); retry=null;}
                var playback=image.Tag as DispatcherTimer;
                if (playback!=null) {playback.Stop(); image.Tag=null;}
                image.Source=null;
            };
            Action refresh=null;
            Action giveUp=delegate {
                fit.Visibility=Visibility.Collapsed;
                caption.Visibility=Visibility.Visible;
                if (attempts>=backoff.Length) {failed=true; return;}
                var timer=retry=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(backoff[attempts++])};
                timer.Tick+=delegate {
                    timer.Stop();
                    if (retry!=timer) return;
                    retry=null;
                    refresh();
                };
                timer.Start();
            };
            refresh=async delegate {
                if (!panel.IsLoaded || !panel.IsVisible) {release(); return;}
                if (scroll!=null && scroll.IsAncestorOf(panel)) {
                    double y=panel.TranslatePoint(new Point(),scroll).Y;
                    if (y>scroll.ViewportHeight+300 || y+panel.ActualHeight< -300) {
                        release();
                        // A transient lock must not permanently suppress this row.
                        // Retry on re-entry, without polling while it is off screen.
                        failed=false; attempts=0;
                        return;
                    }
                }
                if (failed || pending!=null || retry!=null || image.Source!=null) return;
                if (item.Size.HasValue && item.Size.Value>PreviewByteLimit) {
                    caption.Visibility=Visibility.Visible;
                    failed=true;
                    return;
                }
                var request=pending=new CancellationTokenSource();
                try {
                    GifFrames frames=null;
                    BitmapSource pixels;
                    if (animated) {
                        frames=await LoadHistoryImage(id,item,s=> {
                            var gif=DecodeHistoryGif(s);
                            if(gif!=null) return gif;
                            // Animation budgets may reject an otherwise valid long GIF.
                            // Decode only its first frame within the raster budget.
                            s.Position=0;
                            var still=DecodeHistoryRaster(s,item.Name);
                            if(still==null) return null;
                            var single=new GifFrames();
                            single.Frames.Add(still);
                            return single;
                        },request.Token);
                        pixels=frames!=null && frames.Frames.Count>0 ? frames.Frames[0] : null;
                    } else pixels=await LoadHistoryImage(id,item,s=>DecodeHistoryRaster(s,item.Name),request.Token);
                    if (pending!=request) return;
                    if (pixels==null) {giveUp(); return;}
                    double scale=Math.Min(maxWidth/pixels.PixelWidth,maxHeight/pixels.PixelHeight);
                    image.Width=pixels.PixelWidth*scale;
                    image.Height=pixels.PixelHeight*scale;
                    // Small pictures grow at most to twice their size so they stay sharp.
                    if (toast) fit.MaxWidth=Math.Min(maxWidth,pixels.PixelWidth*2);
                    image.Source=pixels;
                    if (frames!=null && frames.Frames.Count>1 && Motion.Enabled) PlayGif(image,frames);
                    fit.Visibility=Visibility.Visible;
                    if (toast && Motion.Enabled) {
                        // The card grows with the picture instead of jumping to its new height.
                        var span=TimeSpan.FromMilliseconds(260);
                        var ease=new System.Windows.Media.Animation.CubicEase {EasingMode=System.Windows.Media.Animation.EasingMode.EaseOut};
                        fit.BeginAnimation(FrameworkElement.MaxHeightProperty,new System.Windows.Media.Animation.DoubleAnimation(24,maxHeight,span) {
                            EasingFunction=ease,FillBehavior=System.Windows.Media.Animation.FillBehavior.Stop});
                        fit.BeginAnimation(UIElement.OpacityProperty,new System.Windows.Media.Animation.DoubleAnimation(0,1,span) {
                            EasingFunction=ease,FillBehavior=System.Windows.Media.Animation.FillBehavior.Stop});
                    }
                    caption.Visibility=Visibility.Collapsed;
                    if (previewReady!=null) previewReady(item);
                } catch (Exception) {
                    if (pending==request) {pending=null; giveUp();}
                } finally {
                    if (pending==request) pending=null;
                    request.Dispose();
                }
            };
            ScrollChangedEventHandler changed=delegate {refresh();};
            panel.Loaded+=delegate {
                if (scroll!=null) scroll.ScrollChanged+=changed;
                panel.Dispatcher.BeginInvoke(DispatcherPriority.Loaded,refresh);
            };
            panel.IsVisibleChanged+=delegate {refresh();};
            panel.Unloaded+=delegate {
                if (scroll!=null) scroll.ScrollChanged-=changed;
                release(); failed=false; attempts=0;
            };
            return panel;
        }
    }
}
