using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;

namespace OfficeChat {
    partial class ChatApp {
        sealed class PreviewItem {
            public string Path;
            public BitmapSource Bitmap;
            public override string ToString() { return Path==null ? "Зображення з буфера" : System.IO.Path.GetFileName(Path.TrimEnd('\\','/')); }
        }

        static BitmapSource PreviewPicture(PreviewItem item) {
            if (item.Bitmap!=null) return item.Bitmap;
            string ext=Path.GetExtension(item.Path).ToLowerInvariant();
            if (!new[]{".png",".jpg",".jpeg",".gif",".bmp",".tif",".tiff"}.Contains(ext)) return null;
            try {
                using(var stream=File.OpenRead(item.Path)) {
                    var image=new BitmapImage();
                    image.BeginInit(); image.CacheOption=BitmapCacheOption.OnLoad;
                    image.DecodePixelWidth=720; image.StreamSource=stream; image.EndInit();
                    image.Freeze(); return image;
                }
            } catch (IOException) { return null; }
              catch (UnauthorizedAccessException) { return null; }
              catch (NotSupportedException) { return null; }
        }

        bool ConfirmClipboardItems(List<PreviewItem> items,ref string message,out bool sendNow) {
            var dialog=MakeWindow("Вкладення",490,490);
            if(composerWindow.IsVisible) {dialog.Owner=composerWindow; dialog.WindowStartupLocation=WindowStartupLocation.CenterOwner;}
            dialog.ShowInTaskbar=false;
            dialog.MinWidth=Math.Min(438,dialog.Width); dialog.MinHeight=Math.Min(350,dialog.Height);
            var grid=new Grid {Margin=new Thickness(18,12,18,14)};
            dialog.Content=new Border {Child=grid,Background=Surface,CornerRadius=new CornerRadius(10),Margin=new Thickness(8)};
            foreach(var height in new[]{GridLength.Auto,new GridLength(1,GridUnitType.Star),GridLength.Auto,GridLength.Auto,GridLength.Auto,GridLength.Auto})
                grid.RowDefinitions.Add(new RowDefinition {Height=height});
            var tools=new DockPanel {Margin=new Thickness(0,0,0,8)};
            grid.Children.Add(tools);
            var pick=new ComboBox {MinHeight=32,VerticalContentAlignment=VerticalAlignment.Center};
            AutomationProperties.SetName(pick,"Обрати вкладення");
            var preview=new Image {Stretch=Stretch.Uniform};
            var filename=new TextBlock {Foreground=Ink,TextWrapping=TextWrapping.Wrap,TextAlignment=TextAlignment.Center,
                VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(16),FontSize=17};
            var stage=new Grid();
            stage.Children.Add(preview);stage.Children.Add(filename);
            var frame=new Border {Background=ActionFace,CornerRadius=new CornerRadius(8),Padding=new Thickness(8),Child=stage};
            Grid.SetRow(frame,1);grid.Children.Add(frame);
            var caption=new TextBox {Text=message,AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,MinLines=1,MaxLines=4,
                Padding=new Thickness(8,6,8,6),VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
            AutomationProperties.SetAutomationId(caption,"AttachmentCaption");
            AutomationProperties.SetName(caption,"Підпис");
            var title=new TextBlock {Text="Підпис",Foreground=Muted,Margin=new Thickness(0,10,0,4)};
            Grid.SetRow(title,2);grid.Children.Add(title);Grid.SetRow(caption,3);grid.Children.Add(caption);
            var hint=new TextBlock {Foreground=Muted,Margin=new Thickness(0,4,0,0),TextWrapping=TextWrapping.Wrap};
            Grid.SetRow(hint,4);grid.Children.Add(hint);
            var actions=new WrapPanel {HorizontalAlignment=HorizontalAlignment.Right,Margin=new Thickness(0,8,0,0)};
            Grid.SetRow(actions,5);grid.Children.Add(actions);
            bool submit=false;
            var cancel=ActionButton("Скасувати",delegate {dialog.DialogResult=false;});
            cancel.IsCancel=true;actions.Children.Add(cancel);
            var draft=ActionButton("До чернетки",delegate {dialog.DialogResult=true;});actions.Children.Add(draft);
            var send=ActionButton("Надіслати",delegate {submit=true;dialog.DialogResult=true;});
            send.Background=Accent;send.Foreground=SystemColors.HighlightTextBrush;actions.Children.Add(send);
            Action update=delegate {
                bool tooLong=System.Text.Encoding.UTF8.GetByteCount(FlagPrefix()+caption.Text.Replace("\r\n","\n"))>512;
                draft.IsEnabled=items.Count>0;
                send.IsEnabled=items.Count>0 && composerSelection.Count>0 && !tooLong;
                hint.Text=tooLong ? "Скоротіть підпис до 512 байтів." : composerSources.Count>0 ?
                    "Також буде додано вкладення з чернетки: "+composerSources.Count : "";
                hint.Visibility=hint.Text=="" ? Visibility.Collapsed : Visibility.Visible;
            };
            Action<int> refresh=index=>{
                pick.ItemsSource=null;pick.ItemsSource=items;
                pick.SelectedIndex=items.Count==0 ? -1 : Math.Min(items.Count-1,Math.Max(0,index));update();
            };
            var remove=ActionButton("×",delegate {
                int index=pick.SelectedIndex;if(index<0)return;items.RemoveAt(index);refresh(index);
            });
            remove.ToolTip="Прибрати вкладення";
            AutomationProperties.SetName(remove,"Прибрати вкладення");
            DockPanel.SetDock(remove,Dock.Right);tools.Children.Add(remove);
            var add=ActionButton("Додати",delegate {
                var chooser=new OpenFileDialog {Multiselect=true,Title="Додати вкладення"};
                if(chooser.ShowDialog(dialog)!=true)return;
                foreach(string path in chooser.FileNames)
                    if(!items.Any(i=>String.Equals(i.Path,path,StringComparison.OrdinalIgnoreCase))) items.Add(new PreviewItem {Path=path});
                refresh(items.Count-1);
            });
            DockPanel.SetDock(add,Dock.Right);tools.Children.Add(add);tools.Children.Add(pick);
            pick.SelectionChanged+=delegate {
                var item=pick.SelectedItem as PreviewItem;
                preview.Source=item==null ? null : PreviewPicture(item);
                filename.Text=item==null ? "Додайте вкладення" : preview.Source==null ? item.ToString() : "";
                remove.IsEnabled=item!=null;
            };
            caption.TextChanged+=delegate {update();};
            refresh(0);
            bool accepted=dialog.ShowDialog()==true;
            sendNow=accepted && submit;
            if(accepted) message=caption.Text;
            return accepted;
        }
    }
}
