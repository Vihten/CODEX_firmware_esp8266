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
            var chip=new Border {CornerRadius=new CornerRadius(8),BorderBrush=Outline,BorderThickness=new Thickness(1),
                Background=Surface,Margin=new Thickness(0,4,5,2),Padding=new Thickness(4),ToolTip=source.Name};
            var row=new DockPanel();
            chip.Child=row;
            var remove=ComposerGlyph("Прибрати · "+source.Name,MaterialIcons.Close,delegate {
                composerSources.Remove(source);
                composerFiles.Children.Remove(chip);
                ComposerEdited();
                composerText.Focus();
            });
            remove.Width=26; remove.Height=26; remove.MinWidth=0; remove.MinHeight=0;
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
                LoadAttachmentThumbnail(source,media);
            return chip;
        }

        static bool IsPreviewImage(string path) {
            switch(Path.GetExtension(path).ToLowerInvariant()) {
                case ".png": case ".jpg": case ".jpeg": case ".gif": case ".bmp": case ".tif": case ".tiff": return true;
                default: return false;
            }
        }

        static readonly System.Threading.SemaphoreSlim ThumbnailWorkers=new System.Threading.SemaphoreSlim(2);
        async void LoadAttachmentThumbnail(ComposerSource source,Grid media) {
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
                media.Width=64; media.Height=48;
                media.Children.Clear();
                media.Children.Add(new Image {Source=thumb,Stretch=Stretch.Uniform});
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
