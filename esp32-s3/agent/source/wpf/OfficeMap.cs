using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        sealed class MapDesk {
            public string Name;
            public ToggleButton Button;
            public TextBlock Label, Detail;
            public ComposerSeat Binding;
            public AvatarView Avatar;
        }

        readonly List<MapDesk> mapDesks=new List<MapDesk>();
        readonly Dictionary<string,System.Windows.Shapes.Ellipse> deskDots=new Dictionary<string,System.Windows.Shapes.Ellipse>();
        readonly Dictionary<string,string> pinnedDesks=new Dictionary<string,string>(StringComparer.Ordinal);
        bool showingMap, mapExpanded, mapSubset;
        StackPanel mapGroups;
        ScrollViewer officeMap;
        Button mapWrite, mapPeers, mapEveryone;

        void AddMapDesk(Grid grid,string name,int col,int row,int width,int height) {
            bool board=name=="Табло";
            var button=new ToggleButton {Margin=new Thickness(6),Background=AeroTheme.Pearl,
                BorderBrush=opticalEdge,BorderThickness=new Thickness(1),
                Padding=new Thickness(9,4,3,4),Template=ComposerTemplate(typeof(ToggleButton),board ? 10 : 16,true,false)};
            if (board) {button.Width=240; button.Height=46; button.HorizontalAlignment=HorizontalAlignment.Center; button.VerticalAlignment=VerticalAlignment.Top; button.Margin=new Thickness(6,2,6,8);}
            var alignment=HorizontalAlignment.Center;
            var face=new StackPanel {HorizontalAlignment=alignment};
            var title=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=alignment};
            var mark=ComposerIcon(MaterialIcons.Check,11);
            mark.Stroke=Ink;
            mark.Margin=new Thickness(0,0,4,0);
            mark.VerticalAlignment=VerticalAlignment.Center;
            mark.SetBinding(UIElement.VisibilityProperty,new System.Windows.Data.Binding("IsChecked") {
                Source=button,Converter=new BooleanToVisibilityConverter()});
            title.Children.Add(mark);
            var label=ComposerLabel(name,Ink);
            label.FontWeight=FontWeights.SemiBold;
            title.Children.Add(label);
            face.Children.Add(title);
            var detail=ComposerLabel("Не підключено",Muted);
            detail.FontSize=14;
            label.FontSize=board ? 16 : 17;
            detail.TextAlignment=TextAlignment.Center;
            detail.HorizontalAlignment=HorizontalAlignment.Center;
            detail.Margin=new Thickness(0,2,0,0);
            if (!board) face.Children.Add(detail);
            AvatarView avatar=null;
            if (board) button.Content=face;
            else {
                // Each desk carries its owner's mini glass avatar; the own desk also shows the AI halo.
                avatar=MakeBareFigure(64);
                detail.TextWrapping=TextWrapping.NoWrap;
                detail.TextTrimming=TextTrimming.CharacterEllipsis;
                label.TextTrimming=TextTrimming.CharacterEllipsis;
                // A workplace seen from the front: the person sits behind a glass desk with a monitor,
                // the name plate and a status dot sit underneath.
                avatar.Root.HorizontalAlignment=HorizontalAlignment.Center;
                PaintAvatar(avatar,name,null,"","");
                avatar.Root.Margin=new Thickness(0,0,0,2);
                face.Children.Insert(0,avatar.Root);
                label.Margin=new Thickness(0,6,0,0);
                var statusLine=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Center};
                var dot=new System.Windows.Shapes.Ellipse {Width=8,Height=8,Margin=new Thickness(0,1,5,0),VerticalAlignment=VerticalAlignment.Center};
                face.Children.Remove(detail);
                detail.FontSize=13;
                detail.Margin=new Thickness(0);
                statusLine.Children.Add(dot);
                statusLine.Children.Add(detail);
                face.Children.Add(statusLine);
                deskDots[name]=dot;
                face.VerticalAlignment=VerticalAlignment.Center;
                button.Content=face;
                button.HorizontalContentAlignment=HorizontalAlignment.Center;
                button.Padding=new Thickness(6);
            }
            var desk=new MapDesk {Name=name,Button=button,Label=label,Detail=detail,Avatar=avatar};
            if (!board) AttachAiStatsTip(desk);
            mapDesks.Add(desk);
            Grid.SetColumn(button,col); Grid.SetRow(button,row);
            Grid.SetColumnSpan(button,width); Grid.SetRowSpan(button,height);
            grid.Children.Add(button);
            RoutedEventHandler changed=delegate {
                if (composerSyncingSelection || !showingMap) return;
                if (deskDrop!=null) {
                    if (!deskDrop.Sending && CanDropOn(desk)) {
                        deskDrop.To=button.IsChecked==true ? desk.Binding : null;
                        UpdateComposerControls();
                    }
                    return;
                }
                if (!MapAvailable(desk)) return;
                if (button.IsChecked==true) PinDesk(desk);
                else {composerSelection.Remove(desk.Binding.Id); pinnedDesks.Remove(desk.Binding.Id);}
                MapSelectionChanged(false);
            };
            button.Checked+=changed;
            button.Unchecked+=changed;
            Motion.BubbleToggle(button);
        }

        Border AddEmptyDesk(Grid grid,int col,int row) {
            var block=new Border {Margin=new Thickness(6),CornerRadius=new CornerRadius(16),
                Background=new SolidColorBrush(Color.FromArgb(70,255,255,255)),
                BorderBrush=new SolidColorBrush(Color.FromArgb(120,255,255,255)),BorderThickness=new Thickness(1),
                IsHitTestVisible=false};
            AutomationProperties.SetName(block,"Вільний стіл");
            Grid.SetColumn(block,col); Grid.SetRow(block,row);
            grid.Children.Add(block);
            return block;
        }

        static DoubleAnimationUsingKeyFrames GreyIdleMotion(params double[] keys) {
            var motion=new DoubleAnimationUsingKeyFrames {Duration=TimeSpan.FromSeconds(keys[keys.Length-2]),RepeatBehavior=RepeatBehavior.Forever};
            for (int i=0;i<keys.Length;i+=2)
                motion.KeyFrames.Add(new SplineDoubleKeyFrame(keys[i+1],KeyTime.FromTimeSpan(TimeSpan.FromSeconds(keys[i])),new KeySpline(.42,0,.58,1)));
            Timeline.SetDesiredFrameRate(motion,24);
            motion.Freeze();
            return motion;
        }

        void AddGreyCatDesk(Grid grid,int col,int row) {
            var desk=AddEmptyDesk(grid,col,row);
            desk.IsEnabled=false;
            ComposerId(desk,"GreyCatDesk");
            AutomationProperties.SetName(desk,"Грей");

            // The same Grey as in the chat, lying at his desk.
            var back=new ScaleTransform(1,1,33,GreyCompanionSprite.Floor);
            var tail=new RotateTransform(0,12,41);
            var nod=new RotateTransform(0,0,6);
            var sleepyEyes=new ScaleTransform(1,1,0,-.6);
            var eyes=new ScaleTransform(1,1,0,-.6);
            var mouth=new ScaleTransform(1,0,0,5);
            var picture=GreyCompanionSprite.Portrait(back,tail,nod,sleepyEyes,eyes,mouth);
            var portrait=new Image {Source=new DrawingImage(picture),Width=77,Height=68,Stretch=Stretch.Uniform};
            greyHomePortrait=portrait;
            var breath=GreyIdleMotion(0,1,1.4,1.03,3,1,4.9,1.045,7.2,1,8,1);
            var blink=GreyIdleMotion(0,1,2.1,1,2.27,.12,2.38,.12,2.65,1,6.5,1,6.65,.12,6.87,1,8,1);
            // A quick meow, a pause, then a longer yawn. The rest of the cycle is quiet.
            var jaw=GreyIdleMotion(0,0,1.2,0,1.38,.48,1.53,.40,1.76,0,
                5,0,5.42,.28,6.08,1,6.42,1,6.93,.24,7.18,0,24,0);
            var squint=GreyIdleMotion(0,1,5,1,5.72,.32,6.05,.09,6.5,.09,7.24,1,24,1);
            var wag=GreyIdleMotion(0,0,1.6,2.2,3.1,-1,3.5,3,4,0,6.2,1.6,8,0);
            // Now and then he tips his head; it goes back for the yawn.
            var tip=GreyIdleMotion(0,0,2.6,0,3.2,5,4.4,5,5,0,5.6,-7,6.4,-7,7.1,0,12,0,12.8,-5,14.6,-5,15.4,0,24,0);
            bool running=false;
            Action<bool> setMotion=enabled=>{
                if (running==enabled) return;
                running=enabled;
                back.BeginAnimation(ScaleTransform.ScaleYProperty,enabled ? breath : null);
                mouth.BeginAnimation(ScaleTransform.ScaleYProperty,enabled ? jaw : null);
                sleepyEyes.BeginAnimation(ScaleTransform.ScaleYProperty,enabled ? squint : null);
                eyes.BeginAnimation(ScaleTransform.ScaleYProperty,enabled ? blink : null);
                tail.BeginAnimation(RotateTransform.AngleProperty,enabled ? wag : null);
                nod.BeginAnimation(RotateTransform.AngleProperty,enabled ? tip : null);
            };
            EventHandler sync=delegate {setMotion(portrait.IsLoaded && portrait.IsVisible && composerWindow.WindowState!=WindowState.Minimized && Motion.Enabled);};
            System.ComponentModel.PropertyChangedEventHandler preferences=delegate {sync(null,EventArgs.Empty);};
            portrait.Loaded+=delegate {
                composerWindow.StateChanged+=sync;
                SystemParameters.StaticPropertyChanged+=preferences;
                sync(null,EventArgs.Empty);
            };
            portrait.Unloaded+=delegate {
                composerWindow.StateChanged-=sync;
                SystemParameters.StaticPropertyChanged-=preferences;
                setMotion(false);
            };
            portrait.IsVisibleChanged+=delegate {sync(null,EventArgs.Empty);};
            var name=ComposerLabel("Грей",Ink);
            name.FontSize=17; name.FontWeight=FontWeights.SemiBold;
            name.TextAlignment=TextAlignment.Center; name.Margin=new Thickness(0,6,0,0);
            var face=new StackPanel {HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center};
            face.Children.Add(portrait); face.Children.Add(name);
            desk.Child=face;
        }

        void BuildOfficeMap(DockPanel footer) {
            var mapPage=new StackPanel {Margin=new Thickness(8,10,8,8)};
            officeMap=new ScrollViewer {Content=mapPage,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
            ComposerId(officeMap,"OfficeMap");
            officeMap.FocusVisualStyle=null;
            var header=new DockPanel {MinHeight=46,Margin=new Thickness(3,0,0,4)};
            mapPage.Children.Add(new Border {Child=header,Background=AeroTheme.Ice,BorderBrush=opticalEdge,
                BorderThickness=new Thickness(1),CornerRadius=new CornerRadius(14),Padding=new Thickness(10,0,8,0),
                Margin=new Thickness(0,0,0,7)});
            BuildDeskHeader(header);
            var grid=new Grid();
            // A real floor plan: fixed desk cells with walkways between the desk islands.
            for (int i=0;i<7;i++) grid.ColumnDefinitions.Add(new ColumnDefinition {
                Width=new GridLength(i==2 || i==5 ? 34 : 148)});
            grid.RowDefinitions.Add(new RowDefinition {Height=new GridLength(62)});
            grid.RowDefinitions.Add(new RowDefinition {Height=new GridLength(150)});
            grid.RowDefinitions.Add(new RowDefinition {Height=new GridLength(150)});
            // The board hangs on the front wall, centred above the whole room.
            AddMapDesk(grid,"Табло",0,0,7,1);
            AddEmptyDesk(grid,0,1);
            AddGreyCatDesk(grid,1,1);
            foreach(var seat in OfficeLayout)
                AddMapDesk(grid,seat.Name,seat.Column,seat.Row,1,seat.Height);
            // Floor: pale glass with a faint tile grid, so the plan reads as a room seen from above.
            var tile=new DrawingBrush(new GeometryDrawing(null,new Pen(new SolidColorBrush(Color.FromArgb(28,0x2A,0x7F,0xB8)),1),
                new RectangleGeometry(new Rect(0,0,28,28)))) {TileMode=TileMode.Tile,Viewport=new Rect(0,0,28,28),ViewportUnits=BrushMappingMode.Absolute};
            tile.Freeze();
            var floor=new Grid();
            floor.Children.Add(new Border {Background=AeroTheme.Glass,CornerRadius=new CornerRadius(22)});
            floor.Children.Add(new Border {Background=tile,CornerRadius=new CornerRadius(22),Margin=new Thickness(1)});
            floor.Children.Add(new Border {Child=grid,Padding=new Thickness(18,16,18,16)});
            var deskFrame=new Border {Child=floor,CornerRadius=new CornerRadius(22),BorderBrush=opticalEdge,BorderThickness=new Thickness(1)};
            // The whole plan scales evenly with the window, like a map, instead of stretching the desks.
            var plan=new Viewbox {Child=deskFrame,Stretch=Stretch.Uniform,StretchDirection=StretchDirection.Both,
                HorizontalAlignment=HorizontalAlignment.Center,MaxHeight=330};
            officeMap.SizeChanged+=delegate {
                plan.MaxHeight=Math.Max(300,Math.Min(620,officeMap.ActualHeight-150));
            };
            mapPage.Children.Add(plan);
            WireMapCatch();
            mapGroups=new StackPanel {Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center};
            mapGroups.Margin=new Thickness(0,12,0,0);
            mapGroups.HorizontalAlignment=HorizontalAlignment.Center;
            mapPage.Children.Add(mapGroups);
            mapPeers=ActionButton("Усім",delegate {SelectMappedGroup(false);});
            mapEveryone=ActionButton("Усім і на табло",delegate {SelectMappedGroup(true);});
            ComposerId(mapPeers,"MapAllPeers");
            ComposerId(mapEveryone,"MapAllWithBoard");
            foreach (var chip in new[] {mapPeers,mapEveryone}) {
                // Rounded glass pills under the plan; they light up while their group is chosen.
                chip.Template=ComposerTemplate(typeof(Button),20,false,false);
                chip.Height=40;
                chip.MinWidth=chip==mapPeers ? 120 : 190;
                chip.Padding=new Thickness(20,3,20,3);
                chip.FontWeight=FontWeights.SemiBold;
                chip.Foreground=SystemParameters.HighContrast ? Ink : Accent;
                chip.Background=AeroTheme.Pearl;
                chip.BorderBrush=opticalEdge;
                chip.BorderThickness=new Thickness(1);
                chip.Margin=new Thickness(5,0,5,0);
                mapGroups.Children.Add(chip);
            }
            mapWrite=ActionButton("Написати",delegate {ExpandMapEditor();});
            mapWrite.Template=ComposerTemplate(typeof(Button),13,false,true);
            mapWrite.ContentTemplate=ComposerActionFace(MaterialIcons.Chat);
            mapWrite.Background=AeroTheme.Lagoon;
            mapWrite.Foreground=OnAccent;
            mapWrite.Width=132; mapWrite.Height=46;
            mapWrite.BorderThickness=new Thickness(0);
            ComposerId(mapWrite,"WriteMessage");
            DockPanel.SetDock(mapWrite,Dock.Right);
            footer.Children.Insert(0,mapWrite);
        }

        MapDesk glowDesk; DateTime catchLastOver;
        readonly HashSet<MapDesk> catchDesks=new HashSet<MapDesk>();
        DispatcherTimer catchLeave;

        // Dragging a file over the office: the closest colleague turns to it and lifts the near arm; over a
        // desk both arms go up and the desk lights up; dropping there addresses the file to that person.
        void WireMapCatch() {
            catchLeave=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(350)};
            catchLeave.Tick+=delegate {
                catchLeave.Stop();
                // DragLeave also fires when the cursor merely crosses into a child element; only let go when
                // the cursor has really left the office plan.
                CatchCursor.P pt;
                if (CatchCursor.GetCursorPos(out pt) && officeMap.IsVisible) {
                    Point local=officeMap.PointFromScreen(new Point(pt.X,pt.Y));
                    bool inside=local.X>=0 && local.Y>=0 && local.X<=officeMap.ActualWidth && local.Y<=officeMap.ActualHeight;
                    if (inside && (DateTime.Now-catchLastOver).TotalMilliseconds<900) { catchLeave.Start(); return; }
                }
                ReleaseCatch();
            };
            DragEventHandler over=delegate(object sender,DragEventArgs e) {
                catchLeave.Stop(); catchLastOver=DateTime.Now;
                if (!showingMap || e.Effects!=DragDropEffects.Copy || !e.Data.GetDataPresent(DataFormats.FileDrop)) { ReleaseCatch(); return; }
                Point at=e.GetPosition(officeMap);
                MapDesk hit=null;
                foreach (var desk in mapDesks) {
                    if (!CanDropOn(desk) || deskDrop!=null) continue;
                    var root=desk.Avatar.Root;
                    Point center=root.TranslatePoint(new Point(root.ActualWidth/2,root.ActualHeight*0.35),officeMap);
                    double dx=at.X-center.X, dy=at.Y-center.Y;
                    Point corner=desk.Button.TranslatePoint(new Point(0,0),officeMap);
                    Point far=desk.Button.TranslatePoint(new Point(desk.Button.ActualWidth,desk.Button.ActualHeight),officeMap);
                    if (at.X>=corner.X && at.X<=far.X && at.Y>=corner.Y && at.Y<=far.Y) hit=desk;
                    var figure=FigureOf(desk.Avatar);
                    var arms=figure==null ? null : figure.Tag as FigureArms;
                    if (arms==null) continue;
                    // Everyone close to the file reaches for it with the arm on its side (kept while the file is
                    // nearly straight above, so the arm does not flip back and forth).
                    // Enter close, leave further out: no on/off flicker when the cursor sits near the edge.
                    double reach=(far.X-corner.X)*(arms.CatchSide!=0 ? 1.1 : 0.85);
                    if (Math.Sqrt(dx*dx+dy*dy)<reach) {
                        int side=dx<0 ? -1 : 1;
                        if (arms.CatchSide!=0 && Math.Abs(dx)<24) side=arms.CatchSide;
                        SetCatch(figure,side,dx/160,false);
                        catchDesks.Add(desk);
                    } else if (arms.CatchSide!=0) SetCatch(figure,0,0,false);
                }
                GlowDesk(hit);
            };
            officeMap.AddHandler(UIElement.PreviewDragEnterEvent,over,true);
            officeMap.AddHandler(UIElement.PreviewDragOverEvent,over,true);
            officeMap.AddHandler(UIElement.PreviewDragLeaveEvent,new DragEventHandler(delegate { catchLeave.Stop(); catchLeave.Start(); }),true);
        }

        void GlowDesk(MapDesk desk) {
            if (glowDesk==desk) return;
            if (glowDesk!=null) {
                var old=glowDesk.Button.Effect as System.Windows.Media.Effects.DropShadowEffect;
                var fading=glowDesk.Button;
                if (old!=null) {
                    var fade=new DoubleAnimation(0,TimeSpan.FromMilliseconds(220));
                    fade.Completed+=delegate { if (glowDesk==null || glowDesk.Button!=fading) fading.Effect=null; };
                    old.BeginAnimation(System.Windows.Media.Effects.DropShadowEffect.OpacityProperty,fade);
                }
            }
            glowDesk=desk;
            if (desk==null) return;
            var glow=new System.Windows.Media.Effects.DropShadowEffect {Color=Color.FromRgb(0x38,0xB6,0xFF),BlurRadius=28,ShadowDepth=0,Opacity=0};
            desk.Button.Effect=glow;
            glow.BeginAnimation(System.Windows.Media.Effects.DropShadowEffect.OpacityProperty,
                new DoubleAnimation(0,0.9,TimeSpan.FromMilliseconds(220)) {EasingFunction=new CubicEase {EasingMode=EasingMode.EaseOut}});
        }

        void ReleaseCatch() {
            foreach (var desk in catchDesks) SetCatch(FigureOf(desk.Avatar),0,0,false);
            catchDesks.Clear();
            GlowDesk(null);
        }

        bool MapAvailable(MapDesk desk) {
            return desk.Binding!=null && CanSelectSeat(desk.Binding);
        }

        void AppendDeskDirections(StackPanel body,string name) {
            int count=System.Windows.Forms.Screen.AllScreens.Length;
            int last=count%10;
            string noun=count%100>=11 && count%100<=14 ? "екранів" :
                last==1 ? "екран" : last>=2 && last<=4 ? "екрани" : "екранів";
            var self=edgeRoster==null ? null : edgeRoster.Self;
            string facing=self==null || self.Name!=name ? "" : self.FacingDown ? "  ·  Спиною до табло" : "  ·  Обличчям до табло";
            var info=AiText(count+" "+noun+facing,13,Muted);
            info.Margin=new Thickness(0,4,0,0);
            ComposerId(info,"OwnDeskDisplays");
            body.Children.Add(info);
            if(!edgeEnabled || facing=="") return;
            // Directions describe the physical seats, independent of presence.
            var neighbors=new List<string>();
            string[] arrows={"↖","↑","↗","←","","→","↙","↓","↘"};
            for(int i=0;i<arrows.Length;i++) {
                var desk=edgeRoster.DeskAt(i%3-1,i/3-1);
                if(desk!=null) neighbors.Add(arrows[i]+" "+desk.Name);
            }
            if(neighbors.Count==0) return;
            var routes=AiText(String.Join("    ",neighbors),13,Accent,true);
            routes.TextWrapping=TextWrapping.Wrap;
            routes.Margin=new Thickness(0,4,0,2);
            ComposerId(routes,"OwnDeskDirections");
            body.Children.Add(routes);
        }

        void ApplyMapRoster(Dictionary<string,object> roster) {
            var rows=DetailRows(roster,"map_seats").ToList();
            foreach (var desk in mapDesks) {
                var row=rows.FirstOrDefault(r=>Detail(r,"name")==desk.Name);
                string id=Detail(row,"id"),pin=Detail(row,"fingerprint");
                desk.Binding=new ComposerSeat {Id=id,Pin=pin,Name=desk.Name,
                    Eligible=ComposerFlag(row,"enabled") && ValidComposerIdentity(id,pin)};
                string status=Detail(row,"status");
                bool self=id.Length>0 && id==Detail(roster,"self_id");
                if (self) desk.Binding.Eligible=false;
                desk.Binding.Status=self ? "Ваш стіл" : status.Length>0 ? status : "Не підключено";
                System.Windows.Shapes.Ellipse deskDot;
                if (deskDots.TryGetValue(desk.Name,out deskDot)) {
                    bool live=self || status=="У мережі";
                    deskDot.Fill=live ? (Brush)new SolidColorBrush(Color.FromRgb(0x3C,0xC8,0x6E)) : Brushes.Transparent;
                    deskDot.Stroke=live ? Brushes.White : Muted;
                    deskDot.StrokeThickness=live ? 1 : 1.2;
                }
                if (desk.Avatar!=null) {
                    bool registered=selfViews.Contains(desk.Avatar);
                    if (self && !registered) {selfViews.Add(desk.Avatar); selfHalos.Add(desk.Avatar.Halo); desk.Avatar.Halo.Working=aiShownWorking;}
                    if (!self && registered) {selfViews.Remove(desk.Avatar); selfHalos.Remove(desk.Avatar.Halo); desk.Avatar.Halo.Working=false;}
                    if (self) PaintAvatar(desk.Avatar,selfName.Length>0 ? selfName : desk.Name,selfColor.Length>0 ? selfColor : Detail(row,"color"),selfEmoji,selfPalette);
                    else PaintAvatar(desk.Avatar,desk.Name,Detail(row,"color"),Detail(row,"avatar_style"),Detail(row,"avatar_palette"));
                    // Offline colleagues stay visible but recede, so the reachable ones read first.
                    desk.Avatar.Bubble.Opacity=self || status=="У мережі" ? 1 : 0.55;
                    // A colleague whose AI is spending tokens right now types at the desk, like the own figure does.
                    desk.Binding.AiWorking=!self && desk.Binding.Eligible && status=="У мережі" && ComposerFlag(row,"ai_working");
                }
                desk.Button.Tag=self ? "OwnDesk" : null;
                desk.Button.BorderBrush=self ? Accent : opticalEdge;
                // The left marker is intentionally 2px: UIA/tests use it to identify the own desk.
                desk.Button.BorderThickness=self ? new Thickness(2,0,0,0) : new Thickness(1);
                ComposerId(desk.Button,id.Length>0 ? "MapSeat"+id : "MapDesk"+desk.Name);
            }
        }

        void PinDesk(MapDesk desk) {
            composerSelection[desk.Binding.Id]=desk.Binding.Pin;
            if (desk.Binding.Id!="board") pinnedDesks[desk.Binding.Id]=desk.Name;
        }

        void SelectMappedGroup(bool withBoard) {
            // Pressing the same group again clears it.
            if (MapAllPeersSelected() && composerSelection.ContainsKey("board")==withBoard) {ClearMapSelection(); return;}
            composerSelection.Clear();
            pinnedDesks.Clear();
            foreach (var desk in mapDesks) {
                if (MapAvailable(desk) && (withBoard || desk.Binding.Id!="board")) PinDesk(desk);
            }
            MapSelectionChanged(true);
        }

        void ClearMapSelection() {
            composerSelection.Clear();
            pinnedDesks.Clear();
            MapSelectionChanged(false);
        }

        bool MapAllPeersSelected() {
            var peers=mapDesks.Where(d=>MapAvailable(d) && d.Binding.Id!="board").ToList();
            return peers.Count>0 && peers.All(d=>composerSelection.ContainsKey(d.Binding.Id));
        }

        // Ctrl+A picks every colleague on the layout (text selection still wins inside a non-empty field).
        internal void HandleSelectAllKey(KeyEventArgs e) {
            if (deskDrop!=null) return;
            if (e.Key!=Key.A || (Keyboard.Modifiers&ModifierKeys.Control)==0 || composerBusy || !composerLoaded) return;
            var box=Keyboard.FocusedElement as TextBox;
            if (box!=null && box.Text.Length>0) return;
            e.Handled=true;
            if (!showingMap) SetOfficeView(true);
            if (MapAllPeersSelected()) ClearMapSelection(); else SelectMappedGroup(false);
        }

        void MapSelectionChanged(bool everyone) {
            var peers=composerSelection.Keys.Where(id=>id!="board").ToArray();
            mapSubset=!everyone && peers.Length>1;
            draftConversation=everyone && peers.Length>0 ? "all" : peers.Length==1 ? peers[0] : "";
            ConversationId=draftConversation;
            ComposerEdited();
            ExpandMapEditor();
        }

        void ExpandMapEditor() {
            mapExpanded=true;
            UpdateComposerControls();
        }

        void UpdateMapControls() {
            if (officeMap==null) return;
            UpdateDeskHeader();
            if (showingMap && deskDrop!=null) {
                composerSend.IsEnabled=false;
                composerShelf.Visibility=mapGroups.Visibility=Visibility.Collapsed;
                foreach (var desk in mapDesks) {
                    desk.Button.IsEnabled=!deskDrop.Sending && CanDropOn(desk);
                    SetComposerChecked(desk.Button,MatchesDrop(desk));
                }
                return;
            }
            int selected=0, mappedPins=0;
            bool anyPeer=false,anyDesk=false;
            foreach (var desk in mapDesks) {
                bool available=MapAvailable(desk);
                desk.Button.IsEnabled=available;
                desk.Label.Foreground=available ? Ink : Muted;
                desk.Detail.Foreground=SystemParameters.HighContrast && !available ? SystemColors.GrayTextBrush : Muted;
                anyDesk|=available;
                anyPeer|=available && desk.Binding.Id!="board";
                string pin,slot;
                bool chosen=desk.Binding!=null && composerSelection.TryGetValue(desk.Binding.Id,out pin) &&
                    pin==desk.Binding.Pin && (!pinnedDesks.TryGetValue(desk.Binding.Id,out slot) || slot==desk.Name);
                SetComposerChecked(desk.Button,chosen);
                if (chosen && available) {
                    selected++;
                    if (pinnedDesks.ContainsKey(desk.Binding.Id)) mappedPins++;
                }
            }
            mapGroups.Visibility=showingMap ? Visibility.Visible : Visibility.Collapsed;
            mapWrite.Visibility=Visibility.Collapsed; // the field is always there; no extra "Написати" step
            if (!showingMap) {
                if (mappedPins!=composerSelection.Keys.Count(pinnedDesks.ContainsKey)) {
                    composerSend.IsEnabled=false;
                    if (CanEditConversation()) {
                        composerBindingHint.Text="Прив’язка робочого місця змінилася. Перевірте схему.";
                        composerBindingHint.Visibility=Visibility.Visible;
                    }
                }
                return;
            }
            composerBoard.Visibility=Visibility.Collapsed;
            composerEditor.Visibility=composerSend.Visibility=Visibility.Visible; // never pop the field in and out while picking people
            mapWrite.IsEnabled=composerLoaded;
            mapPeers.IsEnabled=anyPeer;
            bool allPeers=MapAllPeersSelected(), withBoard=composerSelection.ContainsKey("board");
            foreach (var pair in new[] {new {Chip=mapPeers,On=allPeers && !withBoard},new {Chip=mapEveryone,On=allPeers && withBoard}}) {
                pair.Chip.Background=pair.On ? PickBrush : AeroTheme.Pearl;
                pair.Chip.BorderBrush=pair.On ? PickEdge : opticalEdge;
                AutomationProperties.SetItemStatus(pair.Chip,pair.On ? "Вибрано" : "");
            }
            mapEveryone.IsEnabled=anyDesk && composerSources.Count==0;
            if (selected!=composerSelection.Count) composerSend.IsEnabled=false;
        }

        public void OpenOfficeMap() {
            if (composerExit) return;
            if (composerWindow==null) BuildComposer();
            requestedConversation=null;
            SetOfficeView(true);
            ShowComposerWindow();
        }

        // «Кабінет» toggles: a second press returns to the conversation that was open before the layout.
        string mapReturnConversation="";
        void ToggleOfficeMap() {
            if (!showingMap) {mapReturnConversation=ConversationId ?? ""; OpenOfficeMap(); return;}
            string back=mapReturnConversation;
            if (String.IsNullOrEmpty(back)) return;
            SetOfficeView(false);
            SelectConversation(back);
        }

        void UpdateBroadcastNavigation() {
            // Selected «Кабінет» wears the same light glass as a selected chat in the list, not a dark fill.
            broadcast.Template=ComposerTemplate(typeof(Button),18,false,false);
            broadcast.Background=showingMap ? PickBrush : AeroTheme.Pearl;
            broadcast.BorderBrush=showingMap ? PickEdge : opticalEdge;
            broadcast.Foreground=showingMap || SystemParameters.HighContrast ? Ink : Accent;
            broadcast.BorderThickness=new Thickness(1);
            AutomationProperties.SetItemStatus(broadcast,showingMap ? "Відкрито" : "");
        }

        void SetOfficeView(bool map) {
            if (map==showingMap) return;
            if (!map) { ReleaseCatch(); deskDrop=null; }
            showingMap=map;
            UpdateBroadcastNavigation();
            officeMap.Visibility=map ? Visibility.Visible : Visibility.Collapsed;
            conversationSurface.Visibility=map ? Visibility.Collapsed : Visibility.Visible;
            if (composerWindow.IsVisible) Motion.Reveal(map ? (FrameworkElement)officeMap : conversationSurface);
            if (map) {
                RestoreParkedDraft(MapDraftKey);
                ConversationId=draftConversation;
                mapExpanded=HasComposerDraft() || composerSelection.Count>0;
            }
            UpdateComposerControls();
        }
    }

    static class CatchCursor {
        public struct P { public int X, Y; }
        [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool GetCursorPos(out P point);
    }
}
