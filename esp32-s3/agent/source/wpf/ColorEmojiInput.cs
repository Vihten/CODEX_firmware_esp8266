using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace OfficeChat {
    partial class ChatApp {
        // A WPF TextBox can only draw emoji as outline glyphs. The box keeps editing (caret, selection, IME), but its
        // own ink is made transparent and a mirror layer redraws the same text at the box's own character positions,
        // swapping each emoji for the colour picture the picker uses.
        void ColorEmojiMirror(TextBox box,Grid host,Brush ink) {
            ConfigureClipboardPaste(host);
            var layer=new System.Windows.Controls.Canvas {IsHitTestVisible=false,ClipToBounds=true};
            host.Children.Add(layer);
            box.Foreground=Brushes.Transparent; box.CaretBrush=ink;
            bool queued=false;
            Action redraw=null;
            redraw=delegate {
                queued=false; layer.Children.Clear();
                string text=box.Text; if (text.Length==0) return;
                var origin=box.TranslatePoint(new Point(0,0),host);
                var run=new System.Text.StringBuilder(); Rect runAt=Rect.Empty;
                Action flush=delegate {
                    if (run.Length==0) return;
                    var piece=new TextBlock {Text=run.ToString(),FontFamily=box.FontFamily,FontSize=box.FontSize,FontWeight=box.FontWeight,Foreground=ink};
                    System.Windows.Controls.Canvas.SetLeft(piece,origin.X+runAt.Left); System.Windows.Controls.Canvas.SetTop(piece,origin.Y+runAt.Top);
                    layer.Children.Add(piece); run.Clear();
                };
                var walk=StringInfo.GetTextElementEnumerator(text);
                while (walk.MoveNext()) {
                    string element=walk.GetTextElement(); int at=walk.ElementIndex;
                    Rect start=box.GetRectFromCharacterIndex(at);
                    if (element=="\r\n" || element=="\n" || element=="\r") { flush(); continue; }
                    ImageSource art=Char.IsSurrogate(element[0]) || element.IndexOf('️')>=0 || (element.Length>0 && element[0]>=0x2000) ? (CachedEmojiArt(element) ?? CachedEmojiArt(element.Replace("️",""))) : null;
                    if (art==null) {
                        if (run.Length>0 && Math.Abs(start.Top-runAt.Top)>0.5) flush();
                        if (run.Length==0) runAt=start;
                        run.Append(element); continue;
                    }
                    flush();
                    Rect end=box.GetRectFromCharacterIndex(at+element.Length-1,true);
                    double width=Math.Abs(end.Top-start.Top)<0.5 ? Math.Max(8,end.Left-start.Left) : box.FontSize*1.25;
                    double size=Math.Min(width,start.Height)*1.0;
                    var picture=new System.Windows.Controls.Image {Source=art,Width=size,Height=size};
                    RenderOptions.SetBitmapScalingMode(picture,BitmapScalingMode.HighQuality);
                    System.Windows.Controls.Canvas.SetLeft(picture,origin.X+start.Left+(width-size)/2);
                    System.Windows.Controls.Canvas.SetTop(picture,origin.Y+start.Top+(start.Height-size)/2);
                    layer.Children.Add(picture);
                }
                flush();
            };
            Action later=delegate {
                if (queued) return; queued=true;
                box.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Render,redraw);
            };
            box.TextChanged+=delegate { later(); };
            box.SizeChanged+=delegate { later(); };
            box.LayoutUpdated+=delegate { if (!queued && layer.Children.Count==0 && box.Text.Length>0) later(); };
            box.AddHandler(ScrollViewer.ScrollChangedEvent,new ScrollChangedEventHandler(delegate { later(); }));
        }
    }
}
