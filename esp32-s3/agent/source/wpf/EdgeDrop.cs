using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Forms=System.Windows.Forms;
using PixelRect=System.Drawing.Rectangle;
using PixelPoint=System.Drawing.Point;

namespace OfficeChat {
    partial class ChatApp {
        // Columns 2 and 5 are aisles. The centre of the tall desk is between rows.
        sealed class OfficePlace {
            public readonly string Name;
            public readonly int Column,Row,Height;
            // From a desk looking away from the board both screen axes reverse.
            public readonly bool FacingDown;
            public OfficePlace(string name,int column,int row,int height=1,bool facingDown=false) {
                Name=name; Column=column; Row=row; Height=height; FacingDown=facingDown;
            }
            public int Centre {get{return 2*Row+Height-1;}}
        }
        static readonly OfficePlace[] OfficeLayout={
            new OfficePlace("Влад",0,2),new OfficePlace("Олексій",1,2),
            new OfficePlace("Нестор",3,1,facingDown:true),new OfficePlace("Дімасік",4,1,facingDown:true),
            new OfficePlace("Саша",3,2),new OfficePlace("Микола",4,2),new OfficePlace("Олег",6,1,2)
        };
        sealed class EdgePeer {
            public OfficePlace Place;
            public ComposerSeat Seat;
            public string Color,Style,Palette,TransferStatus;
        }
        sealed class EdgeRoster {
            public long Until;
            public OfficePlace Self;
            public EdgePeer OwnProfile;
            public readonly List<EdgePeer> Trusted=new List<EdgePeer>();
            public readonly List<EdgePeer> Peers=new List<EdgePeer>();
            public OfficePlace DeskAt(int x,int y) {
                if(Self==null) return null;
                if(Self.FacingDown) {x=-x;y=-y;}
                // Pick the physical seat before filtering availability. Never skip a missing neighbor.
                // A diagonal can cross an aisle, e.g. Влад to Нестор.
                bool diagonal=x!=0 && y!=0;
                return OfficeLayout.Where(p=>p!=Self && (diagonal || Math.Abs(p.Column-Self.Column)<=2) &&
                    Math.Sign(p.Column-Self.Column)==x && Math.Sign(p.Centre-Self.Centre)==y)
                    .OrderBy(p=>Math.Abs(p.Column-Self.Column)+Math.Abs(p.Centre-Self.Centre)).FirstOrDefault();
            }
            public EdgePeer Neighbor(int x,int y) {
                var seat=DeskAt(x,y);
                return seat==null ? null : Peers.FirstOrDefault(p=>p.Place==seat);
            }
        }
        EdgeRoster edgeRoster,dragRoster;
        bool edgeEnabled,edgeReading,edgeHeld;
        PixelPoint? edgePress;
        PixelRect[] edgeScreens;
        double[] edgeScales;
        bool waitForEdgeRelease;
        DateTime edgeReadAfter;
        EdgeSurface edgeShelf,edgeSide;
        string EdgeFlag {get{return Path.Combine(Root,"hide-edge-airdrop");}}
        void BuildEdgeMenu(Forms.ToolStripItemCollection items) {
            edgeEnabled=!File.Exists(EdgeFlag);
            Forms.ToolStripMenuItem item=null;
            Func<string> label=()=>edgeEnabled ? "Вимкнути AirDrop на краях екрана" : "Увімкнути AirDrop на краях екрана";
            item=AddAction(items,"EdgeDrop",label(),MaterialIcons.Attach,delegate {
                if(edgeEnabled) File.WriteAllText(EdgeFlag,"1"); else File.Delete(EdgeFlag);
                edgeEnabled=!edgeEnabled;
                item.Text=label();
                if(!edgeEnabled) {HideDropEdges();CloseReceipts();} else RefreshEdgeRoster();
            });
        }

        // Reuse live chat snapshots. With the chat hidden only the light roster
        // is needed, never unread counts, conversation history or a new network poll.
        async void RefreshEdgeRoster() {
            if(!edgeEnabled || edgeReading || stopping || DateTime.UtcNow<edgeReadAfter ||
               !(System.Threading.SynchronizationContext.Current is DispatcherSynchronizationContext)) return;
            edgeReading=true;
            var prior=edgeRoster;
            edgeReadAfter=DateTime.UtcNow.AddSeconds(prior==null || prior.Peers.Count==0 ? 1 : 5);
            try {
                var snapshot=await Task.Run(delegate {return Call("edge-roster");});
                if(!stopping && prior==edgeRoster && edgeEnabled) CacheEdgeRoster(snapshot);
            } catch(Exception) { /* the last valid snapshot has its own hard expiry */ }
            finally {edgeReading=false;}
        }

        void CacheEdgeRoster(Dictionary<string,object> data) {
            long until;
            string self=Detail(data,"self_id");
            if(!IsPeerId(self) || !Int64.TryParse(Detail(data,"activity_expires_ms"),out until)) {
                if(deskDrop!=null && deskDrop.Quick) StopDeskGrace();
                edgeRoster=null;
                edgeReadAfter=DateTime.MinValue;
                return;
            }
            var rows=DetailRows(data,"map_seats").ToArray();
            var roster=new EdgeRoster {Until=until};
            bool uniqueSelf=rows.Count(r=>Detail(r,"id")==self)==1;
            foreach(var place in OfficeLayout) {
                var row=rows.FirstOrDefault(r=>Detail(r,"name")==place.Name);
                if(row==null) continue;
                string id=Detail(row,"id"),pin=Detail(row,"fingerprint");
                if(id==self) {
                    if(uniqueSelf) {
                        roster.Self=place;
                        roster.OwnProfile=new EdgePeer {Color=Detail(row,"color"),Style=Detail(row,"avatar_style"),
                            Palette=Detail(row,"avatar_palette")};
                    }
                    continue;
                }
                if(!IsPeerId(id) || !ValidComposerIdentity(id,pin) || !ComposerFlag(row,"enabled")) continue;
                string status=Detail(row,"transfer_status");
                if(status!="ready" && status!="unknown" && status!="offline" && status!="blocked") continue;
                var peer=new EdgePeer {Place=place,Color=Detail(row,"color"),Style=Detail(row,"avatar_style"),
                    Palette=Detail(row,"avatar_palette"),TransferStatus=status,
                    Seat=new ComposerSeat {Id=id,Pin=pin,Name=place.Name}};
                roster.Trusted.Add(peer);
                if(status=="ready" || status=="unknown") roster.Peers.Add(peer);
            }
            if(deskDrop!=null && deskDrop.Quick && edgeRoster!=null && edgeRoster.Self!=roster.Self)
                StopDeskGrace();
            edgeRoster=roster;
            // The worker publishes an empty roster before discovery. Let the next
            // tray poll pick up the first neighbors without waiting out the cache.
            edgeReadAfter=roster.Peers.Count==0 ? DateTime.MinValue :
                DateTime.UtcNow.AddSeconds(until>DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()+10000 ? 8 : 2);
        }

        [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
        void CheckDropEdges() {
            if(!edgeEnabled || stopping) return;
            try {
                // No global hooks. A mouse press merely arms small OLE drop targets.
                // Only Windows drag events carrying FileDrop can open the picker.
                bool down=GetAsyncKeyState(Forms.SystemInformation.MouseButtonsSwapped ? 2 : 1)<0;
                if(!down) waitForEdgeRelease=false;
                if(!down || waitForEdgeRelease || journalDragging || edgePrompt!=null || deskDrop!=null || deskPublishing) {
                    if(edgeHeld || edgePress.HasValue) HideDropEdges();
                    return;
                }
                PixelPoint point=Forms.Cursor.Position;
                if(!edgeHeld) {
                    if(!edgePress.HasValue) {edgePress=point;return;}
                    if(Math.Abs(point.X-edgePress.Value.X)<4 && Math.Abs(point.Y-edgePress.Value.Y)<4) return;
                }
                if(dragRoster==null) dragRoster=edgeRoster;
                if(dragRoster==null) return;
                if(!edgeHeld) {
                    edgeScreens=Forms.Screen.AllScreens.Select(s=>s.Bounds).ToArray();
                    edgeScales=edgeScreens.Select(s=>EdgeScale(s.Location)).ToArray();
                    edgeHeld=true;
                }
                if(!SameDesktop()) {
                    waitForEdgeRelease=true;
                    HideDropEdges();
                    return;
                }
                if(dragRoster.Until<=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() || dragRoster.Peers.Count==0) {
                    HideDropEdges(); return;
                }
                var bounds=edgeScreens.FirstOrDefault(s=>s.Contains(point));
                PlaceDropEdges(bounds,point);
            } catch(Exception ex) {
                // A transient display reconfiguration should not disable AirDrop for this session.
                waitForEdgeRelease=true;
                HideDropEdges();
                WriteFailure(Root,ex);
            }
        }

        void HideDropEdges() {
            edgeHeld=false;
            edgePress=null;
            dragRoster=null;
            if(edgeSide!=null) edgeSide.Hide();
            if(edgeShelf!=null) edgeShelf.Hide();
        }

        // WinForms invalidates its Screen cache on WM_DISPLAYCHANGE. Consult it
        // only during a drag, including immediately before accepting the files.
        bool SameDesktop() {
            if(!edgeHeld) return true;
            var current=Forms.Screen.AllScreens;
            if(current.Length!=edgeScreens.Length) return false;
            for(int i=0;i<current.Length;i++) {
                if(current[i].Bounds!=edgeScreens[i] || EdgeScale(current[i].Bounds.Location)!=edgeScales[i]) return false;
            }
            return true;
        }

        [DllImport("shcore.dll")]
        static extern int GetDpiForMonitor(IntPtr monitor,int type,out uint x,out uint y);
        static double EdgeScale(PixelPoint point) {
            // Query the destination, not the previous position of a hidden window.
            IntPtr handle=MonitorFromPoint(new ToastPoint {X=point.X,Y=point.Y},2);
            uint x,y;
            return handle!=IntPtr.Zero && GetDpiForMonitor(handle,0,out x,out y)==0 ? Math.Max(1,x/96.0) : 1;
        }

        void PlaceDropEdges(PixelRect screen,PixelPoint p) {
            double scale=EdgeScale(p);
            // Keep the active drop area when moving inwards, but re-evaluate
            // perimeter pixels even if a compact picker overlaps a corner.
            if(p.X>screen.Left && p.X<screen.Right-1 && p.Y>screen.Top && p.Y<screen.Bottom-1) {
                if(edgeShelf!=null && edgeShelf.Expanded && edgeShelf.Area.Contains(p) && edgeShelf.Scale==scale) return;
                if(edgeSide!=null && edgeSide.Expanded && edgeSide.Area.Contains(p) && edgeSide.Scale==scale) return;
            }
            var zone=AirDropZone.Find(edgeScreens ?? new[]{screen},screen,p,scale,dragRoster.Peers.Count);
            if(zone!=null && zone.Shelf) {
                if(edgeSide!=null) edgeSide.Hide();
                if(edgeShelf==null) edgeShelf=new EdgeSurface(this,true);
                edgeShelf.Place(zone.Bounds,p,0,zone.Y,null,scale);
                return;
            }
            if(edgeShelf!=null) edgeShelf.Hide();
            EdgePeer peer=zone==null ? null : dragRoster.Neighbor(zone.X,zone.Y);
            if(peer==null) {
                if(edgeSide!=null) edgeSide.Hide();
                return;
            }
            if(edgeSide==null) edgeSide=new EdgeSurface(this,false);
            edgeSide.Place(zone.Bounds,p,zone.X,zone.Y,peer,scale,zone.Rail);
        }

        // Freeze tile positions during a drag, never the recipient's eligibility.
        bool CurrentEdgePeer(EdgePeer peer) {
            return edgeRoster!=null && edgeRoster.Until>DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() &&
                edgeRoster.Peers.Any(p=>p.Place==peer.Place && p.Seat.Id==peer.Seat.Id && p.Seat.Pin==peer.Seat.Pin);
        }

        void ReceiveEdgeDrop(EdgePeer peer,string[] paths,OfficePlace origin) {
            if(stopping || composerExit || edgePrompt!=null || deskDrop!=null || deskPublishing || !edgeEnabled) return;
            if(!CurrentEdgePeer(peer) || (origin!=null && edgeRoster.Self!=origin)) {
                tray.ShowBalloonTip(3500,"AirDrop","Стіл недоступний. Перевірте отримувача в кабінеті.",Forms.ToolTipIcon.Warning);
                return;
            }
            edgePrompt=new EdgePrompt(this,peer,origin);
            edgePrompt.Open(paths);
        }

        // Only the one-pixel rail and the small moving patch have nonzero alpha.
        sealed class EdgeSurface {
            readonly ChatApp app;
            readonly bool shelf;
            readonly Window window;
            readonly Grid root;
            readonly Border panel,rail;
            readonly TranslateTransform patch=new TranslateTransform();
            PixelRect track;
            PixelPoint pointer;
            readonly Grid slots;
            bool narrow,compact;
            readonly ShelfExit retreat=new ShelfExit();
            readonly EdgeWave.Shelf band;
            EdgeWave.ShelfBackdrop backdrop;
            readonly Border grip;
            readonly TranslateTransform slide=new TranslateTransform();
            readonly List<Border> tiles=new List<Border>();
            readonly IntPtr handle;
            EdgePeer target;
            EdgeWave wave;
            int directionX,directionY;
            EdgeRoster frozen;
            Border selected;
            PixelRect screen;
            public PixelRect Area;
            public bool Expanded;
            public double Scale {get;private set;}

            public EdgeSurface(ChatApp owner,bool picker) {
                app=owner; shelf=picker;
                root=new Grid {ClipToBounds=true,AllowDrop=true};
                if(picker) {
                    slots=new Grid {Margin=new Thickness(6,0,6,0),VerticalAlignment=VerticalAlignment.Bottom};
                    var content=new Grid();
                    content.Children.Add(band=new EdgeWave.Shelf());
                    content.Children.Add(slots);
                    content.Children.Add(grip=new Border {HorizontalAlignment=HorizontalAlignment.Center,
                        VerticalAlignment=VerticalAlignment.Top,Height=4,Width=48,CornerRadius=new CornerRadius(2),
                        Background=SystemParameters.HighContrast ? SystemColors.WindowTextBrush : Brushes.White,
                        Margin=new Thickness(0,5,0,0),IsHitTestVisible=false});
                    panel=new Border {Background=Brushes.Transparent,
                        Child=content,RenderTransform=slide};
                } else {
                    // One WPF drop target. Crossing between these two shapes
                    // must not generate a synthetic DragLeave/DragEnter pair.
                    var hit=new SolidColorBrush(Color.FromArgb(1,0,0,0));
                    root.Background=Brushes.Transparent;
                    rail=new Border {Background=hit,IsHitTestVisible=false,
                        HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Top};
                    root.Children.Add(rail);
                    panel=new Border {Background=hit,IsHitTestVisible=false,RenderTransform=patch,
                        HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Top};
                }
                root.Children.Add(panel);
                window=new Window {Title=picker ? "AirDrop · Лінза" : "AirDrop · Сусід",Content=root,
                    WindowStyle=WindowStyle.None,ResizeMode=ResizeMode.NoResize,WindowStartupLocation=WindowStartupLocation.Manual,
                    ShowInTaskbar=false,ShowActivated=false,Focusable=false,Topmost=true,AllowsTransparency=true,
                    Background=Brushes.Transparent,UseLayoutRounding=true,AllowDrop=true,
                    FontFamily=BodyFont,Width=1,Height=1,Left=-32000,Top=-32000};
                window.PreviewDragEnter+=Over;
                window.PreviewDragOver+=Over;
                window.PreviewDrop+=Drop;
                window.PreviewDragLeave+=delegate {Highlight(null);};
                handle=new WindowInteropHelper(window).EnsureHandle();
                // TOOLWINDOW | NOACTIVATE. WPF registers the OLE drop target itself.
                TaskShell.SetWindowLong(handle,-20,TaskShell.GetWindowLong(handle,-20)|0x08000080);
            }

            void Fill() {
                selected=null;
                band.Reset(narrow,compact);
                tiles.Clear();slots.Children.Clear();
                slots.ColumnDefinitions.Clear();slots.RowDefinitions.Clear();
                slots.Height=compact ? 80 : narrow ? 216 : 166;
                int columns=compact ? frozen.Peers.Count : narrow ? 12 : OfficeLayout.Length;
                for(int i=0;i<columns;i++) slots.ColumnDefinitions.Add(new ColumnDefinition());
                slots.RowDefinitions.Add(new RowDefinition());
                if(narrow) slots.RowDefinitions.Add(new RowDefinition());
                for(int i=0;i<OfficeLayout.Length;i++) {
                    var place=OfficeLayout[i];
                    var peer=frozen.Peers.FirstOrDefault(p=>p.Place==place);
                    if(compact && peer==null) continue;
                    bool self=place==frozen.Self;
                    var tile=new Border {Tag=peer,Background=Brushes.Transparent,
                        IsEnabled=peer!=null,IsHitTestVisible=peer!=null};
                    AutomationProperties.SetName(tile,place.Name);
                    // Stagger two rows on a short exposed span, preserving the office order.
                    if(narrow) {
                        int span=i%2==1 ? 4 : 3;
                        Grid.SetRow(tile,i%2==1 ? 0 : 1);
                        Grid.SetColumn(tile,(i/2)*span);
                        Grid.SetColumnSpan(tile,span);
                    } else Grid.SetColumn(tile,compact ? tiles.Count : i);
                    var profile=peer ?? (self ? frozen.OwnProfile : frozen.Trusted.FirstOrDefault(p=>p.Place==place));
                    var view=app.MakeBareFigure(compact ? 29 : 36);
                    app.PaintAvatar(view,place.Name,profile==null ? "#70ACD2" : profile.Color,
                        profile==null ? "" : profile.Style,profile==null ? "" : profile.Palette);
                    band.Add(tile,view.Root,place.Name,self);
                    slots.Children.Add(tile);
                    if(peer!=null) tiles.Add(tile);
                }
            }

            void Track(PixelPoint p) {
                pointer=p;
                if(track.IsEmpty) return;
                // Input tracks the physical cursor immediately. Only light has inertia.
                if(directionX!=0) {
                    Area.Y=Math.Max(track.Top,Math.Min(track.Bottom-Area.Height,p.Y-Area.Height/2));
                    patch.Y=(Area.Top-screen.Top)/Scale;
                } else {
                    Area.X=Math.Max(track.Left,Math.Min(track.Right-Area.Width,p.X-Area.Width/2));
                    patch.X=(Area.Left-screen.Left)/Scale;
                }
                if(selected!=null && wave!=null) wave.Follow(p);
            }

            public void Place(PixelRect bounds,PixelPoint point,int dx,int dy,EdgePeer peer,double scale,
                PixelRect strip=default(PixelRect)) {
                if(window.IsVisible && screen==bounds && target==peer && frozen==app.dragRoster && Scale==scale &&
                   directionX==dx && directionY==dy && track==strip) {
                    if(!shelf) Track(point);
                    return;
                }
                if(window.IsVisible) Hide();
                screen=bounds;target=peer;frozen=app.dragRoster;
                directionX=dx;directionY=dy;
                narrow=shelf && AirDropZone.TwoRows(bounds,scale);
                compact=shelf && !narrow && !AirDropZone.OneRow(bounds,scale);
                if(shelf) {retreat.Clear();Fill();grip.Visibility=Visibility.Visible;}
                else {
                    panel.Tag=peer;
                    AutomationProperties.SetName(panel,peer.Seat.Name);
                }
                Scale=scale;
                int width=Math.Min(bounds.Width,(int)((shelf ? AirDropZone.PickerWidth(bounds,scale,frozen.Peers.Count) : 116)*scale));
                int height=Math.Min(bounds.Height,(int)((shelf ? compact ? 100 : narrow ? 248 : 186 : 94)*scale));
                int left=shelf ? bounds.Left+(bounds.Width-width)/2 :
                    dx<0 ? bounds.Left : dx>0 ? bounds.Right-width :
                    Math.Max(bounds.Left,Math.Min(bounds.Right-width,point.X-width/2));
                int top=dy<0 ? bounds.Top : dy>0 ? bounds.Bottom-height :
                    Math.Max(bounds.Top,Math.Min(bounds.Bottom-height,point.Y-height/2));
                if(!strip.IsEmpty) {
                    if(dx!=0) height=Math.Min(height,strip.Height);
                    else width=Math.Min(width,strip.Width);
                }
                Area=new PixelRect(left,top,width,height);
                // The handle peeks out; the rest of the transparent area passes through.
                slide.BeginAnimation(TranslateTransform.YProperty,null);
                slide.Y=shelf ? height/scale-13 : 0;
                track=strip;
                if(shelf) root.Background=null;
                else {
                    panel.Opacity=strip.IsEmpty ? 1 : 0;
                    panel.Width=width/scale;panel.Height=height/scale;
                    patch.X=patch.Y=0;
                    rail.Visibility=strip.IsEmpty ? Visibility.Collapsed : Visibility.Visible;
                    if(!strip.IsEmpty) {
                        if(dx!=0) {top=bounds.Top;height=bounds.Height;}
                        else {left=bounds.Left;width=bounds.Width;}
                        rail.Width=strip.Width/scale;rail.Height=strip.Height/scale;
                        rail.Margin=new Thickness((strip.X-left)/scale,(strip.Y-top)/scale,0,0);
                    }
                    Track(point);
                }
                window.Show();
                TaskShell.SetWindowPos(handle,new IntPtr(-1),left,top,width,height,0x0010);
                window.UpdateLayout();
                if(shelf) slide.Y=Math.Max(0,panel.ActualHeight-13);
            }

            void Expand() {
                if(Expanded) return;
                Expanded=true;
                if(!shelf) return;
                root.Background=Brushes.Transparent;
                grip.Visibility=Visibility.Hidden;
                if(!SystemParameters.HighContrast && backdrop==null) backdrop=new EdgeWave.ShelfBackdrop();
                band.Expand(!SystemParameters.HighContrast && backdrop.Open(handle,screen,Area,Scale,band.Baseline) ? backdrop : null);
                double from=slide.Y;
                slide.Y=0;
                if(Motion.Enabled) slide.BeginAnimation(TranslateTransform.YProperty,
                    EdgeMotion.Ease(from,0,260));
            }

            void Highlight(Border tile) {
                if(tile==selected) return;
                if(!shelf) {
                    if(tile==null) {
                        if(!track.IsEmpty) panel.Opacity=0;
                        if(wave!=null) wave.Dismiss();
                    } else {
                        var peer=target;
                        if(wave==null) wave=new EdgeWave();
                        if(peer==null || peer!=target) return;
                        var anchor=Area;
                        if(!track.IsEmpty) {
                            if(directionX!=0) anchor.Y=pointer.Y-anchor.Height/2;
                            else anchor.X=pointer.X-anchor.Width/2;
                        }
                        bool shown=wave.Show(handle,screen,anchor,directionX,directionY,Scale,peer.Seat.Name);
                        if(!shown || !window.IsVisible || target!=peer || !app.CurrentEdgePeer(peer)) {
                            // Never leave an invisible expanded target over Explorer.
                            wave.Dismiss();
                            Hide();
                            return;
                        }
                    }
                    if(tile!=null) panel.Opacity=1;
                    selected=tile;
                    return;
                }
                band.Select(tiles.IndexOf(tile),tile);
                selected=tile;
            }

            bool InsideTarget(Point local) {
                if(!new Rect(root.RenderSize).Contains(local)) return false;
                // A drop can arrive sooner than the next edge timer tick.
                var at=root.PointToScreen(local);
                var p=new PixelPoint((int)Math.Round(at.X),(int)Math.Round(at.Y));
                var screens=app.edgeScreens ?? new[]{screen};
                var bounds=screens.FirstOrDefault(b=>b.Contains(p));
                if(bounds.IsEmpty) return false;
                if(p.X>bounds.Left && p.X<bounds.Right-1 && p.Y>bounds.Top && p.Y<bounds.Bottom-1) {
                    if(!Area.Contains(p)) return false;
                    if(!track.IsEmpty && selected!=null) wave.Follow(p);
                    return true;
                }
                if(!track.IsEmpty) {
                    if(!track.Contains(p)) return false;
                    Track(p);
                    return true;
                }
                var zone=AirDropZone.Find(screens,bounds,p,Scale,frozen.Peers.Count);
                return zone!=null && zone.Shelf==shelf && zone.X==directionX && zone.Y==directionY && zone.Bounds==screen;
            }

            Border Hit(DragEventArgs e) {
                var roster=frozen;
                var peer=target;
                if(frozen==null || !app.SameDesktop() || frozen.Until<=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() ||
                   (!shelf && (app.edgeRoster==null || app.edgeRoster.Self!=frozen.Self)) ||
                   (e.AllowedEffects&DragDropEffects.Copy)==0 || !e.Data.GetDataPresent(DataFormats.FileDrop) ||
                   frozen!=roster || target!=peer) return null;
                Expand();
                // The glow outside the input patch never accepts a drop.
                if(shelf) {
                    // A moving row cannot become a drop target before it reaches its slot.
                    if(slide.Y>.01 || !InsideTarget(e.GetPosition(root))) return null;
                    var at=e.GetPosition(band);
                    foreach(var cell in tiles) {
                        var p=e.GetPosition(cell);
                        if(p.X<0 || p.X>=cell.ActualWidth || p.Y>=cell.ActualHeight) continue;
                        if(p.Y<0 && !(selected==cell && Grid.GetRow(cell)==0)) continue;
                        return band.Contains(at,cell) && app.CurrentEdgePeer((EdgePeer)cell.Tag) ? cell : null;
                    }
                    return null;
                }
                var tile=InsideTarget(e.GetPosition(root)) ? panel : null;
                return tile!=null && app.CurrentEdgePeer((EdgePeer)tile.Tag) ? tile : null;
            }
            void Over(object sender,DragEventArgs e) {
                e.Handled=true;
                try {Highlight(Hit(e));}
                catch(COMException) {Highlight(null);}
                e.Effects=selected==null ? DragDropEffects.None : DragDropEffects.Copy;
            }
            void Drop(object sender,DragEventArgs e) {
                e.Handled=true;e.Effects=DragDropEffects.None;
                try {
                    var tile=Hit(e);
                    if(tile==null || tile!=selected) return;
                    var peer=(EdgePeer)tile.Tag;
                    OfficePlace origin=shelf ? null : frozen.Self;
                    var paths=e.Data.GetData(DataFormats.FileDrop) as string[];
                    // OLE data retrieval can pump messages and change the active surface or roster.
                    if(paths==null || paths.Length==0 || paths.Length>512 || paths.Any(String.IsNullOrWhiteSpace) ||
                       tile!=selected || tile.Tag!=peer || !app.SameDesktop() || !app.CurrentEdgePeer(peer) ||
                       (!shelf && (target!=peer || frozen==null || app.edgeRoster.Self!=origin))) return;
                    // Copy the OLE data synchronously. Open the confirmation after Explorer returns.
                    e.Effects=DragDropEffects.Copy;
                    window.Dispatcher.BeginInvoke(new Action(delegate {
                        app.Guard(delegate {app.ReceiveEdgeDrop(peer,paths,origin);});
                    }));
                } catch(COMException) {e.Effects=DragDropEffects.None;}
                finally {app.HideDropEdges();}
            }
            public void Hide() {
                if(shelf && Expanded && window.IsVisible && !app.stopping) retreat.Play(root,Area,Scale);
                if(backdrop!=null && Expanded) backdrop.Dismiss(app.stopping);
                if(window.IsVisible) window.Hide();
                Expanded=false;frozen=null;target=null;
                Highlight(null);
                if(!shelf) panel.Tag=null;
                slide.BeginAnimation(TranslateTransform.YProperty,null);
            }
        }
    }
}
