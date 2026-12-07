using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace OfficeChat {
    partial class ChatApp {
        Border CreateAttachmentChip(ComposerSource source) {
            var chip=new Border {CornerRadius=new CornerRadius(11),BorderBrush=ChromeEdge,BorderThickness=new Thickness(1),
                Background=Surface,Margin=new Thickness(3,5,3,2),Padding=new Thickness(3),ToolTip=source.Name};
            var row=new DockPanel();
            var content=new Grid();
            chip.Child=content;
            content.Children.Add(row);
            var remove=ComposerGlyph("Прибрати · "+source.Name,MaterialIcons.Close,delegate {
                composerSources.Remove(source);
                composerFiles.Children.Remove(chip);
                ComposerEdited();
                composerText.Focus();
            });
            remove.Width=24; remove.Height=24;
            remove.Margin=new Thickness(3,0,0,0);
            remove.Foreground=Muted;
            var closeIcon=(System.Windows.Shapes.Path)remove.Content;
            closeIcon.Width=10; closeIcon.Height=10; closeIcon.StrokeThickness=1.4;
            DockPanel.SetDock(remove,Dock.Right); row.Children.Add(remove);
            var glyph=new System.Windows.Shapes.Path {Data=MaterialIcons.Outline(source.Kind=="folder" ? MaterialIcons.Folder : MaterialIcons.File),
                Stroke=Accent,StrokeThickness=1.5,Stretch=Stretch.Uniform,Width=20,Height=20};
            var media=new Grid {Width=32,Height=32,Margin=new Thickness(1,0,5,0)};
            media.Children.Add(glyph);
            DockPanel.SetDock(media,Dock.Left); row.Children.Add(media);
            source.Label=ComposerLabel("",Muted);
            source.Label.VerticalAlignment=VerticalAlignment.Center;
            source.Label.MaxWidth=120;
            source.Label.TextTrimming=TextTrimming.CharacterEllipsis;
            source.Label.ToolTip=source.Name;
            UpdateSourceLabel(source);
            row.Children.Add(source.Label);
            if (source.Kind!="folder" && IsPreviewImage(source.Path))
                LoadAttachmentThumbnail(source,media,content,row,remove);
            return chip;
        }

        static bool IsPreviewImage(string path) {
            switch(Path.GetExtension(path).ToLowerInvariant()) {
                case ".png": case ".jpg": case ".jpeg": case ".gif": case ".bmp": case ".tif": case ".tiff": return true;
                default: return false;
            }
        }

        static readonly System.Threading.SemaphoreSlim ThumbnailWorkers=new System.Threading.SemaphoreSlim(2);
        async void LoadAttachmentThumbnail(ComposerSource source,Grid media,Grid content,DockPanel row,Button remove) {
            try {
                await ThumbnailWorkers.WaitAsync();
                BitmapSource thumb;
                try {
                    if (!composerSources.Contains(source)) return;
                    thumb=await Task.Run(delegate {
                        using(var stream=File.OpenRead(source.Path)) {
                            var image=new BitmapImage();
                            image.BeginInit(); image.CacheOption=BitmapCacheOption.OnLoad;
                            image.DecodePixelWidth=128; image.StreamSource=stream; image.EndInit();
                            image.Freeze(); return image;
                        }
                    });
                } finally { ThumbnailWorkers.Release(); }
                if(!composerSources.Contains(source))return;
                media.Height=48;
                media.Width=Math.Max(42,Math.Min(84,48.0*thumb.PixelWidth/thumb.PixelHeight));
                media.Margin=new Thickness(0);
                media.Clip=new RectangleGeometry(new Rect(0,0,media.Width,media.Height),8,8);
                media.Children.Clear();
                media.Children.Add(new Image {Source=thumb,Stretch=Stretch.UniformToFill});
                row.Children.Remove(remove);
                var chip=(Border)content.Parent;
                content.Children.Remove(row);
                var frame=new Border {Child=row,CornerRadius=chip.CornerRadius,Background=chip.Background,
                    BorderBrush=chip.BorderBrush,BorderThickness=chip.BorderThickness,Padding=chip.Padding,
                    Margin=new Thickness(0,7,7,0)};
                chip.Background=Brushes.Transparent;
                chip.BorderThickness=new Thickness(0);
                chip.Padding=new Thickness(0);
                content.Children.Add(frame);
                content.Children.Add(remove);
                remove.Width=16; remove.Height=16;
                var cross=(System.Windows.Shapes.Path)remove.Content;
                cross.Width=7; cross.Height=7; cross.StrokeThickness=1.2;
                remove.Background=Tone("#D3DEE6",SystemColors.ControlBrush);
                remove.BorderThickness=new Thickness(0);
                remove.HorizontalAlignment=HorizontalAlignment.Right;
                remove.VerticalAlignment=VerticalAlignment.Top;
                remove.Margin=new Thickness(0);
                source.HasThumbnail=true;
                UpdateSourceLabel(source);
            } catch(IOException) { }
              catch(UnauthorizedAccessException) { }
              catch(NotSupportedException) { }
              catch(System.Runtime.InteropServices.COMException) { }
              catch(ArgumentException) { }
        }
    }
}
