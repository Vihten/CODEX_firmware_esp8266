using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace OfficeChat {
    partial class ChatApp {
        sealed class EmojiEntry {
            public EmojiEntry(int index,string[] fields) {
                CatalogIndex=index;
                Group=Int32.Parse(fields[0],CultureInfo.InvariantCulture);
                Text=fields[1];
                Name=fields[2];
                Search=String.Join(" ",fields.Skip(1));
            }

            public readonly int CatalogIndex, Group;
            public readonly string Text, Name, Search;
        }

        static readonly string[] EmojiGroups={
            "Обличчя й емоції","Люди й жести","Відтінки шкіри й волосся",
            "Тварини й природа","Їжа й напої","Подорожі й місця","Заняття",
            "Предмети","Символи","Прапори"
        };
        static readonly Lazy<EmojiEntry[]> EmojiCatalog=new Lazy<EmojiEntry[]>(ReadEmojiCatalog);
        static readonly FontFamily EmojiFace=new FontFamily("Segoe UI Emoji, Segoe UI Symbol");

        static EmojiEntry[] ReadEmojiCatalog() {
            using(var compressed=typeof(ChatApp).Assembly.GetManifestResourceStream("OfficeChat.EmojiCatalog"))
            using(var gzip=new GZipStream(compressed,CompressionMode.Decompress))
            using(var text=new StreamReader(gzip)) {
                var entries=new List<EmojiEntry>();
                for(string line=text.ReadLine();line!=null;line=text.ReadLine()) {
                    if(line.Length==0 || line[0]=='#') continue;
                    entries.Add(new EmojiEntry(entries.Count,line.Split('\t')));
                }
                return entries.ToArray();
            }
        }

        static readonly Lazy<ZipArchive> EmojiArt=new Lazy<ZipArchive>(OpenEmojiArt);

        static ZipArchive OpenEmojiArt() {
            var stream=typeof(ChatApp).Assembly.GetManifestResourceStream("OfficeChat.EmojiArt");
            return stream==null ? null : new ZipArchive(stream,ZipArchiveMode.Read,false);
        }

        static string EmojiArtName(string text) {
            var points=new List<string>();
            for(int i=0;i<text.Length;i++) {
                int point=Char.ConvertToUtf32(text,i);
                if(point>0xFFFF) i++;
                points.Add(point.ToString("x",CultureInfo.InvariantCulture));
            }
            return String.Join("-",points)+".png";
        }

        static ImageSource EmojiArtImage(string text) {
            var archive=EmojiArt.Value;
            if(archive==null) return null;
            var entry=archive.GetEntry(EmojiArtName(text));
            if(entry==null) return null;
            try {
                using(var packed=entry.Open())
                using(var source=new MemoryStream()) {
                    packed.CopyTo(source);
                    source.Position=0;
                    var image=new BitmapImage();
                    image.BeginInit();
                    image.CacheOption=BitmapCacheOption.OnLoad;
                    image.DecodePixelWidth=64;
                    image.DecodePixelHeight=64;
                    image.StreamSource=source;
                    image.EndInit();
                    image.Freeze();
                    return image;
                }
            }
            catch(IOException) { return null; }
            catch(NotSupportedException) { return null; }
            catch(ArgumentException) { return null; }
            catch(InvalidOperationException) { return null; }
            catch(FileFormatException) { return null; }
        }

        static readonly Dictionary<string,ImageSource> emojiArtCache=new Dictionary<string,ImageSource>();
        static ImageSource CachedEmojiArt(string text) {
            ImageSource image;
            if(!emojiArtCache.TryGetValue(text,out image)) { image=EmojiArtImage(text); emojiArtCache[text]=image; }
            return image;
        }

        static Brush EmojiGlass() {
            var brush=new LinearGradientBrush {StartPoint=new Point(0,0),EndPoint=new Point(0,1)};
            brush.GradientStops.Add(new GradientStop(Color.FromArgb(235,214,240,255),0));
            brush.GradientStops.Add(new GradientStop(Color.FromArgb(225,160,210,245),0.55));
            brush.GradientStops.Add(new GradientStop(Color.FromArgb(235,96,168,228),1));
            brush.Freeze(); return brush;
        }

        // Telegram-like picker in Frutiger Aero glass: search, category tabs, one continuous scrolling grid.
        Popup BuildEmojiPicker(Button trigger) {
            const int columns=8; const double cell=40;
            bool hc=SystemParameters.HighContrast;
            var frame=new Grid();
            var surface=new Border {Child=frame,CornerRadius=new CornerRadius(22),Width=columns*cell+36,Padding=new Thickness(10,10,10,10),
                BorderThickness=new Thickness(1.2),Background=hc ? SystemColors.WindowBrush : EmojiGlass(),
                BorderBrush=hc ? SystemColors.WindowTextBrush : (Brush)new LinearGradientBrush(Color.FromArgb(245,255,255,255),Color.FromArgb(210,24,104,186),90)};
            if(!hc) surface.Effect=new System.Windows.Media.Effects.DropShadowEffect {Color=Color.FromRgb(3,40,96),BlurRadius=22,ShadowDepth=4,Direction=270,Opacity=.35};
            var host=new Grid {Margin=new Thickness(14,12,14,18)}; host.Children.Add(surface);
            KeyboardNavigation.SetTabNavigation(surface,KeyboardNavigationMode.Cycle);
            var popup=new Popup {Child=host,PlacementTarget=trigger,Placement=PlacementMode.Top,AllowsTransparency=true,StaysOpen=true,
                HorizontalOffset=-(columns*cell+36)+40};
            if(!hc) frame.Children.Add(new Border {Height=34,VerticalAlignment=VerticalAlignment.Top,Margin=new Thickness(-4,-6,-4,0),CornerRadius=new CornerRadius(18,18,12,12),
                IsHitTestVisible=false,Background=new LinearGradientBrush(Color.FromArgb(150,255,255,255),Color.FromArgb(0,255,255,255),90)});
            var panel=new DockPanel(); frame.Children.Add(panel);
            AddGreySurface(frame,composerWindow,3);

            // Search capsule with a lens glyph; the glyph, hint and caret share one centre line.
            var search=new TextBox {Padding=new Thickness(0),Background=Brushes.Transparent,BorderThickness=new Thickness(0),Foreground=Ink,
                FontSize=13.5,VerticalContentAlignment=VerticalAlignment.Center,VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(32,0,10,0)};
            AutomationProperties.SetName(search,"Пошук емодзі"); ComposerId(search,"EmojiSearch");
            var lens=new System.Windows.Shapes.Path {Data=Geometry.Parse("M 6.5,1 A 5.5,5.5 0 1 1 6.49,1 Z M 10.6,10.6 L 14.5,14.5"),Stroke=hc ? SystemColors.WindowTextBrush : Muted,
                StrokeThickness=1.6,StrokeEndLineCap=PenLineCap.Round,Width=16,Height=16,Stretch=Stretch.Uniform,Margin=new Thickness(11,0,0,0),
                HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Center,IsHitTestVisible=false};
            var hint=ComposerLabel("Пошук емодзі",Muted); hint.Margin=new Thickness(33,0,0,0); hint.VerticalAlignment=VerticalAlignment.Center; hint.IsHitTestVisible=false;
            var searchGrid=new Grid {Height=36}; searchGrid.Children.Add(search); searchGrid.Children.Add(lens); searchGrid.Children.Add(hint);
            var searchShell=new Border {Child=searchGrid,CornerRadius=new CornerRadius(18),Margin=new Thickness(0,0,0,8),BorderThickness=new Thickness(1),
                Background=hc ? SystemColors.WindowBrush : (Brush)new SolidColorBrush(Color.FromArgb(235,255,255,255)),BorderBrush=hc ? SystemColors.WindowTextBrush : opticalEdge};
            search.TextChanged+=delegate {hint.Visibility=search.Text.Length==0 ? Visibility.Visible : Visibility.Collapsed;};
            DockPanel.SetDock(searchShell,Dock.Top); panel.Children.Add(searchShell);

            // Category tabs: one representative emoji per group, the active one sits in a glass bubble.
            int category=0;
            var tabs=new UniformGrid {Rows=1,Columns=EmojiGroups.Length};
            AutomationProperties.SetName(tabs,"Категорії емодзі"); ComposerId(tabs,"EmojiCategory");
            var tabShell=new Border {Child=tabs,CornerRadius=new CornerRadius(18),Padding=new Thickness(3),Margin=new Thickness(0,0,0,6),BorderThickness=new Thickness(1),
                Background=hc ? SystemColors.ControlBrush : (Brush)new SolidColorBrush(Color.FromArgb(120,255,255,255)),BorderBrush=hc ? SystemColors.WindowTextBrush : (Brush)new SolidColorBrush(Color.FromArgb(170,255,255,255))};
            DockPanel.SetDock(tabShell,Dock.Top); panel.Children.Add(tabShell);
            var title=ComposerLabel(EmojiGroups[0],Muted); title.FontWeight=FontWeights.SemiBold; title.FontSize=12; title.Margin=new Thickness(6,2,0,4);
            DockPanel.SetDock(title,Dock.Top); panel.Children.Add(title);

            var cells=new WrapPanel {ItemWidth=cell,ItemHeight=cell,Width=columns*cell,HorizontalAlignment=HorizontalAlignment.Center};
            var scroller=new ScrollViewer {Content=cells,Height=cell*6,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,
                Background=Brushes.Transparent,Focusable=false};
            AeroTheme.ApplyScrollbars(scroller);
            Motion.SmoothScroll(scroller);
            var tray=new Border {Child=scroller,CornerRadius=new CornerRadius(16),Padding=new Thickness(2,4,2,4),BorderThickness=new Thickness(1),
                Background=hc ? SystemColors.WindowBrush : (Brush)new SolidColorBrush(Color.FromArgb(200,255,255,255)),BorderBrush=hc ? SystemColors.WindowTextBrush : (Brush)new SolidColorBrush(Color.FromArgb(200,255,255,255))};
            panel.Children.Add(tray);

            EmojiEntry[] matches=null; int shown=0;
            Func<string,FrameworkElement> face=delegate(string text) {
                var art=CachedEmojiArt(text);
                if(art!=null) return new Image {Source=art,Width=26,Height=26,Stretch=Stretch.Uniform,SnapsToDevicePixels=true,UseLayoutRounding=true,
                    HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center};
                return new TextBlock {Text=text,FontFamily=EmojiFace,FontSize=22,Foreground=Ink,TextAlignment=TextAlignment.Center,
                    HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center};
            };
            Action<int> more=delegate(int count) {
                int end=Math.Min(matches.Length,shown+count);
                for(;shown<end;shown++) {
                    var entry=matches[shown];
                    var button=ActionButton("",delegate {
                        composerText.SelectedText=entry.Text;
                        composerText.Select(composerText.SelectionStart+composerText.SelectionLength,0);
                    });
                    button.Template=ComposerTemplate(typeof(Button),12,false,false);
                    button.Content=face(entry.Text); button.Width=cell-4; button.Height=cell-4; button.Margin=new Thickness(2);
                    button.MinWidth=0; button.MinHeight=0; button.Padding=new Thickness(0);
                    button.HorizontalContentAlignment=HorizontalAlignment.Center; button.VerticalContentAlignment=VerticalAlignment.Center;
                    button.Background=Brushes.Transparent; button.BorderThickness=new Thickness(0);
                    button.ToolTip=entry.Name; AutomationProperties.SetName(button,entry.Name);
                    cells.Children.Add(button);
                }
            };
            var tabButtons=new List<Button>();
            Brush active=hc ? SystemColors.HighlightBrush : (Brush)new RadialGradientBrush(Color.FromArgb(255,255,255,255),Color.FromArgb(150,150,215,250));
            Action paintTabs=delegate {
                for(int i=0;i<tabButtons.Count;i++) tabButtons[i].Background=i==category && search.Text.Length==0 ? active : Brushes.Transparent;
            };
            Action filter=delegate {
                var query=search.Text.Split(new[] {' ','\t'},StringSplitOptions.RemoveEmptyEntries);
                matches=EmojiCatalog.Value.Where(entry=>query.Length==0 ? entry.Group==category :
                    query.All(term=>entry.Search.IndexOf(term,StringComparison.CurrentCultureIgnoreCase)>=0)).ToArray();
                title.Text=query.Length>0 ? (matches.Length==0 ? "Нічого не знайдено" : "Результати пошуку") : EmojiGroups[category];
                cells.Children.Clear(); shown=0; scroller.ScrollToTop(); more(columns*8);
                paintTabs();
                Motion.Settle(cells,6);
            };
            for(int g=0;g<EmojiGroups.Length;g++) {
                int index=g;
                var sample=EmojiCatalog.Value.FirstOrDefault(entry=>entry.Group==index);
                var tab=ActionButton("",delegate { category=index; if(search.Text.Length>0) search.Clear(); else filter(); });
                tab.Template=ComposerTemplate(typeof(Button),15,false,false);
                tab.Content=sample==null ? (FrameworkElement)new TextBlock {Text="•"} : face(sample.Text);
                var image=tab.Content as Image; if(image!=null) { image.Width=20; image.Height=20; }
                tab.Height=30; tab.MinWidth=0; tab.MinHeight=0; tab.Padding=new Thickness(0); tab.Margin=new Thickness(1,0,1,0);
                tab.HorizontalContentAlignment=HorizontalAlignment.Center; tab.VerticalContentAlignment=VerticalAlignment.Center;
                tab.BorderThickness=new Thickness(0); tab.ToolTip=EmojiGroups[g]; AutomationProperties.SetName(tab,EmojiGroups[g]);
                tabButtons.Add(tab); tabs.Children.Add(tab);
            }
            search.TextChanged+=delegate {filter();};
            scroller.ScrollChanged+=delegate {
                if(matches!=null && shown<matches.Length && scroller.VerticalOffset+scroller.ViewportHeight>scroller.ExtentHeight-cell*3) more(columns*6);
            };
            popup.Opened+=delegate {
                var k=Math.Min(AeroCaption.UiScale,1.35); host.LayoutTransform=new ScaleTransform(k,k);
                var screen=System.Windows.Forms.Screen.FromHandle(new System.Windows.Interop.WindowInteropHelper(Window.GetWindow(trigger)).Handle);
                var source=PresentationSource.FromVisual(trigger);
                if(source!=null && source.CompositionTarget!=null) {
                    var workArea=source.CompositionTarget.TransformFromDevice.Transform(new Vector(screen.WorkingArea.Width,screen.WorkingArea.Height));
                    scroller.Height=Math.Min(cell*6,Math.Max(cell*2,workArea.Y/k-190));
                }
                if(matches==null) filter();
                Motion.Reveal(surface);
                search.Focus();
            };
            surface.PreviewKeyDown+=delegate(object sender,KeyEventArgs args) {
                if(args.Key!=Key.Escape) return;
                args.Handled=true; popup.IsOpen=false; trigger.Focus();
            };
            return popup;
        }

        static string EmojiShortName(string name) {
            var words=name.Split(new[] {' ','_','-'},StringSplitOptions.RemoveEmptyEntries);
            if(words.Length<=2) return name;
            return words[0]+"\n"+words[1];
        }
    }
}
