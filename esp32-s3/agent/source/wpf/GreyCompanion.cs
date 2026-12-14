using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        sealed class GreySurface {
            public Canvas Layer;
            public Window Owner;
            public int Priority;
            public long Activation;
        }
        // A horizontal edge Grey can stand on. Ledges with a Source follow that element as it
        // scrolls or resizes; the floor has none.
        sealed class GreyLedge {
            public FrameworkElement Source;
            public double Left, Right, Y;
            // How far the usable span sits inside the element's own edges.
            public double InsetLeft=2, InsetRight=2;
            public bool Cramped; // a bubble right above covers his headroom: fine to land on, never picked for a stroll
        }
        sealed class GreyMove {
            public string Kind;
            public Point From, To;
            public double Length, Time, Carry;
            public int Face; // on a wall (the climb and the leap that grabs it): +1 faces right, -1 faces left
            public GreyLedge Onto;
            public Image MediaWall;
            public Rect MediaBounds;

        }

        readonly List<GreySurface> greySurfaces=new List<GreySurface>();
        readonly Stopwatch greyTime=new Stopwatch();
        readonly TranslateTransform greyPosition=new TranslateTransform();
        readonly ScaleTransform greyScale=new ScaleTransform();
        long greyActivation;
        GreySurface greyActive;
        GreyCompanionSprite greySprite;
        Image greyHomePortrait;
        DispatcherTimer greyTimer;
        bool greyMotion;

        readonly List<GreyLedge> greyLedges=new List<GreyLedge>();
        readonly GreyLedge greyFloor=new GreyLedge();
        readonly Queue<GreyMove> greyPath=new Queue<GreyMove>();
        Random greyRandom=new Random();
        GreyMove greyMove;
        GreyLedge greyOn;
        Rect greyStage;
        string greyAct="sit", greyNext;
        double greyX, greyFeet, greyClock, greyLast=-1, greyScanAt=-1, greyEnergy=.75;
        double greyActTime, greyActLength=2, greyLook, greyLookGoal, greyGlanceAt, greyHover, greyHearts;
        double greySwatReady, greyChaseReady, greyTurnReady, greyRelX=.78, greyTypingUntil=-1, greyFade=1;
        bool greyRight, greyPlaced, greyAtDesk, greyOnMap, greyDeskInView;
        Rect greyShelf=Rect.Empty;
        Point greyPointer, greyHome;
        double greyPointerSpeed;
        bool greyPointerIn;
        Point? greyPointerTest=null; // fixtures drive the pointer without moving the real cursor
        FrameworkElement greyNoticeCard;
        bool greyNoticePending, greyNoticeOwn;

        // Hands-on play: carrying Grey by the scruff and feeding him from the treat pouch.
        sealed class GreySnack {
            public GreyTreatLayer.Treat Art;
            public FrameworkElement Source; // the element it lies on; null for the floor
            public double Offset, Speed, TargetX, Age;
            public bool Hand, Landed, Eaten, Skip;
        }
        GreyTreatLayer greyTreats;
        readonly List<GreySnack> greySnacks=new List<GreySnack>();
        GreySnack greyHandSnack, greyGoal;
        Rect greyPouch=Rect.Empty;
        bool greyHeld, greyPressed, greyFloorOpen=true;
        FrameworkElement greyWall; // the bubble whose side he clings to after being set against it
        int greyWallSide;
        double greyWallOffset;
        Vector greyGripOffset;
        const double GreyGripTime=.16, GreyPullUpTime=.24;
        double greyClimbBias=.5; // how often a bubble within a leap is scaled by its side instead
        Point greyPress, greyCarry, greyCarryLast;
        // Weight: ground speed outlives a step, and body and tail trail behind whatever the feet do.
        double greySpeed, greyGait;          // px/s along the ledge; strides walked so far
        double greyTossX, greyTossY;         // flight speed after being thrown
        Vector greyHandSpeed;
        double greyLean, greyLeanSpeed, greySquash, greySquashSpeed;
        Vector greyTail, greyTailSpeed, greyWas;
        Point greySeen;
        double greySeenFor;
        // How he comes into view, and for walking in, how far he still has to come at the start.
        string greyEntry="";
        double greyEntryRun, greyHomeZoom=1;
        const double GreyStroll=66, GreyCrouch=.52;
        bool greySeenReady;
        readonly ScaleTransform greyGive=new ScaleTransform(1,1,34,GreyCompanionSprite.Floor);
        readonly SkewTransform greySkew=new SkewTransform(0,0,34,GreyCompanionSprite.Floor);
        double greySwing, greySwingSpeed, greyFull, greyFollowReady, greyPouchLift;

        FrameworkElement WithGreySurface(FrameworkElement content,Window owner,int priority) {
            var grid=new Grid();
            grid.Children.Add(content);
            AddGreySurface(grid,owner,priority);
            return grid;
        }

        void AddGreySurface(Grid host,Window owner,int priority) {
            var layer=new Canvas {IsHitTestVisible=false,Focusable=false,ClipToBounds=true};
            Grid.SetRowSpan(layer,Math.Max(1,host.RowDefinitions.Count));
            Grid.SetColumnSpan(layer,Math.Max(1,host.ColumnDefinitions.Count));
            Panel.SetZIndex(layer,50);
            var surface=new GreySurface {Layer=layer,Owner=owner,Priority=priority};
            EventHandler refresh=delegate { SelectGreySurface(); };
            EventHandler activate=delegate { surface.Activation=++greyActivation; SelectGreySurface(); };
            layer.Loaded+=delegate {
                if (greySurfaces.Contains(surface)) return;
                if (surface.Owner==null) surface.Owner=Window.GetWindow(host);
                if (surface.Owner==null) return;
                if (greySurfaces.Count==0) SystemParameters.StaticPropertyChanged+=GreyPreferencesChanged;
                greySurfaces.Add(surface);
                surface.Owner.Activated+=activate;
                surface.Owner.StateChanged+=refresh;
                activate(null,EventArgs.Empty);
            };
            layer.Unloaded+=delegate {
                if (!greySurfaces.Remove(surface)) return;
                surface.Owner.Activated-=activate;
                surface.Owner.StateChanged-=refresh;
                if (greySurfaces.Count==0) SystemParameters.StaticPropertyChanged-=GreyPreferencesChanged;
                SelectGreySurface();
            };
            layer.IsVisibleChanged+=delegate { SelectGreySurface(); };
            // The layer itself never takes clicks. Presses are only watched on their way down the
            // host: a plain click still reaches whatever lies under Grey, a drag picks him up.
            host.PreviewMouseLeftButtonDown+=(sender,e)=>{
                if (greyActive!=surface || !greyMotion) return;
                if (!GreyPress(e.GetPosition(layer))) return;
                host.CaptureMouse();
                e.Handled=true;
                RenderGreyPose(greyTime.Elapsed.TotalSeconds);
            };
            host.PreviewMouseMove+=(sender,e)=>{
                if (greyActive!=surface || !greyPressed && !greyHeld && greyHandSnack==null) return;
                var point=e.GetPosition(layer);
                if (e.LeftButton!=MouseButtonState.Pressed) {
                    GreyRelease(point);
                    if (host.IsMouseCaptured) host.ReleaseMouseCapture();
                    return;
                }
                if (!GreyDrag(point)) return;
                if (!host.IsMouseCaptured) host.CaptureMouse();
                RenderGreyPose(greyTime.Elapsed.TotalSeconds);
            };
            host.PreviewMouseLeftButtonUp+=(sender,e)=>{
                // He is let go at the release point first; giving capture back afterwards finds
                // nothing left to drop. A host that is no longer the stage still frees the mouse.
                bool mine=greyActive==surface && GreyRelease(e.GetPosition(layer));
                if (host.IsMouseCaptured) host.ReleaseMouseCapture();
                if (mine) e.Handled=true;
            };
            host.LostMouseCapture+=(sender,e)=>{
                // A child losing capture to the host bubbles here too; only a real loss drops him.
                if (greyActive!=surface || Mouse.Captured==host) return;
                if (greyHeld || greyHandSnack!=null) GreyRelease(greyCarry);
            };
            layer.SizeChanged+=delegate { if (greyActive==surface) { greyScanAt=-1; RenderGreyPose(greyTime.Elapsed.TotalSeconds); } };
            host.Children.Add(layer);
        }

        // Motion is drawn on the display's own frames: a timer asked for 16 ms delivers an uneven 16/31.
        // The hook keeps WPF rendering continuously, so it is only held while something travels.
        bool greyFast;
        void SetGreyFast(bool fast) {
            if (greyFast==fast) return;
            greyFast=fast;
            if (fast) CompositionTarget.Rendering+=GreyFrame; else CompositionTarget.Rendering-=GreyFrame;
        }
        void GreyFrame(object sender,EventArgs args) {
            if (greyTimer==null || !greyTimer.IsEnabled || greyActive==null) return;
            double seconds=greyTime.Elapsed.TotalSeconds;
            if (seconds-greyLast<.012) return; // one step per frame, also on faster displays
            RenderGreyPose(seconds);
        }

        void GreyPreferencesChanged(object sender,PropertyChangedEventArgs args) { SelectGreySurface(); }

        void SelectGreySurface() {
            GreySurface best=null;
            foreach (var item in greySurfaces) {
                if (!item.Layer.IsVisible || !item.Owner.IsVisible || item.Owner.WindowState==WindowState.Minimized) continue;
                if (best==null || (item.Owner.IsActive!=best.Owner.IsActive ? item.Owner.IsActive :
                    item.Priority!=best.Priority ? item.Priority>best.Priority : item.Activation>best.Activation)) best=item;
            }
            if (best!=greyActive) {
                GreyDropEverything();
                if (greyActive!=null) {
                    greyActive.Layer.Children.Remove(greySprite);
                    greyActive.Layer.Children.Remove(greyTreats);
                }
                greyActive=best;
                greyPlaced=false;
                if (best!=null) {
                    if (greySprite==null) {
                        var transform=new TransformGroup();
                        transform.Children.Add(greyGive);
                        transform.Children.Add(greySkew);
                        transform.Children.Add(greyScale);
                        transform.Children.Add(greyPosition);
                        greySprite=new GreyCompanionSprite {Width=68,Height=54,Focusable=false,IsHitTestVisible=false,RenderTransform=transform};
                        greyTimer=new DispatcherTimer(DispatcherPriority.Render);
                        greyTimer.Tick+=delegate {RenderGreyPose(greyTime.Elapsed.TotalSeconds);};
                        greyTreats=new GreyTreatLayer();
                    }
                    best.Layer.Children.Add(greySprite);
                    best.Layer.Children.Add(greyTreats);
                }
            }
            greyMotion=best!=null && Motion.Enabled;
            if (greyMotion) greyTime.Start(); else greyTime.Stop();
            if (best!=null) RenderGreyPose(greyTime.Elapsed.TotalSeconds);
            else if (greyHomePortrait!=null) greyHomePortrait.Visibility=Visibility.Visible;
            if (greyTimer!=null) greyTimer.IsEnabled=greyMotion;
            if (!greyMotion) SetGreyFast(false);
        }

        // Incoming messages wake Grey or send him over to sit on the new bubble.
        void GreyNoticeMessage(FrameworkElement card,bool outgoing) {
            if (!greyMotion || greyActive==null || greyActive.Priority!=1) return;
            greyNoticeCard=card; greyNoticeOwn=outgoing; greyNoticePending=true;
        }
        void GreyNoticeTyping() { greyTypingUntil=greyClock+2.5; }

        static double GreyTravel(double phase) {
            // Short acceleration and braking zones, with a steady pace between them.
            const double ramp=.12;
            if (phase<ramp) return phase*phase/(2*ramp*(1-ramp));
            if (phase>1-ramp) return 1-GreyTravel(1-phase);
            return (phase-ramp/2)/(1-ramp);
        }
        static double GreyClamp(double value,double low,double high) {
            if (Double.IsNaN(value)) return low;
            return high<low ? low : Math.Max(low,Math.Min(high,value));
        }
        double GreyWidth() { return 68*greyScale.ScaleX; }
        double GreyHeight() { return 54*greyScale.ScaleX; }
        double GreyFeetOffset() { return GreyCompanionSprite.Floor*greyScale.ScaleX; }
        double GreyRandom(double low,double high) { return low+(high-low)*greyRandom.NextDouble(); }

        void RenderGreyPose(double seconds) {
            if (greyActive==null || greySprite==null) return;
            var layer=greyActive.Layer;
            double scale=greyActive.Priority==1 ? .90 : .70;
            greyScale.ScaleX=greyScale.ScaleY=scale;
            double width=GreyWidth(), height=GreyHeight(), feet=GreyFeetOffset();
            bool wasMap=greyOnMap;
            greyOnMap=greyActive.Priority==1 && officeMap!=null && officeMap.IsVisible && greyHomePortrait!=null;
            if (wasMap!=greyOnMap) { greyPlaced=false; GreyDropEverything(); }
            // In a conversation the message pane is the stage. Its header, composer,
            // navigation rail and attachment controls all lie outside these bounds.
            Rect stage=new Rect(0,0,layer.ActualWidth,layer.ActualHeight);
            FrameworkElement viewport=greyOnMap ? (FrameworkElement)officeMap : threadLayers;
            if (greyActive.Priority==1 && viewport!=null && viewport.IsVisible && viewport.ActualWidth>width) {
                try {
                    var start=viewport.TranslatePoint(new Point(),layer);
                    stage.Intersect(new Rect(start,viewport.RenderSize));
                } catch (InvalidOperationException) {}
                if (stage.IsEmpty) stage=new Rect(layer.RenderSize);
            }
            // In a conversation the floor is the composer's top rim, not the bottom of the window.
            var shelf=Rect.Empty;
            if (greyActive.Priority==1 && !greyOnMap && composerShelf!=null && composerShelf.IsVisible && threadLayers!=null && threadLayers.IsVisible) {
                shelf=GreyBounds(composerShelf);
                if (!shelf.IsEmpty && shelf.Top>=stage.Top+feet && shelf.Width>width*2)
                    stage=new Rect(stage.Left,stage.Top,stage.Width,Math.Max(stage.Height,shelf.Top+2+(height-feet)-stage.Top));
                else shelf=Rect.Empty;
            }
            greyShelf=shelf;
            if (greyStage!=stage) {
                greyScanAt=-1;
                // A resize reflows every bubble; a half-finished route would stretch across the jump.
                if (greyMove!=null || greyPath.Count>0) greyPlaced=false;
            }
            greyStage=stage;
            greyFloor.Y=shelf.IsEmpty ? Math.Max(stage.Top+feet,stage.Bottom-(height-feet)-2) : shelf.Top+2;
            greyDeskInView=false;
            if (greyOnMap && greyHomePortrait.ActualWidth>0) {
                try {
                    // The portrait's own floor line, so he gets up exactly where he lay.
                    var area=GreyCompanionSprite.PortraitArea;
                    double paws=greyHomePortrait.ActualHeight*(GreyCompanionSprite.Floor-area.Top)/area.Height;
                    var center=greyHomePortrait.TranslatePoint(new Point(greyHomePortrait.ActualWidth/2,paws),layer);
                    greyHomeZoom=(greyHomePortrait.TranslatePoint(new Point(greyHomePortrait.ActualWidth,paws),layer).X-center.X)*2/area.Width/scale;
                    greyDeskInView=new Rect(officeMap.RenderSize).Contains(layer.TranslatePoint(center,officeMap));
                    greyHome=new Point(GreyClamp(center.X-width/2,stage.Left,stage.Right-width),GreyClamp(center.Y,stage.Top+feet,greyFloor.Y));
                } catch (InvalidOperationException) {}
            }
            if (!greyMotion) {
                // The still pose is a fixed function of the stage, so reduced motion never drifts.
                greyAtDesk=greyDeskInView;
                greyX=GreyClamp(stage.Right-width-8,stage.Left,stage.Right-width);
                greyFeet=greyFloor.Y;
                greyPlaced=false;
                greyFade=1;
                GreyDropEverything();
                greyPouch=Rect.Empty;
                greyTreats.PouchShown=false;
                greyTreats.Refresh();
                SettleGreyBody();
                ApplyGreyFrame("rest",.5,false,0,0,0);
                return;
            }
            double dt=greyLast<0 ? 0 : GreyClamp(seconds-greyLast,0,.15);
            greyLast=seconds;
            greyClock+=dt;
            if (!greyPlaced) { if (greyHeld) greyPlaced=true; else PlaceGrey(); }
            if (greyScanAt<0 || greyClock>=greyScanAt) ScanGreyLedges();
            ReadGreyPointer(dt);
            StepGrey(dt);
            StepGreySnacks(dt);
            UpdateGreyPouch(dt);
            greyX=GreyClamp(greyX,stage.Left,stage.Right-width);
            greyFeet=GreyClamp(greyFeet,stage.Top+feet,greyFloor.Y);
            greyRelX=stage.Width>width ? (greyX-stage.Left)/(stage.Width-width) : .5;
            StepGreyBody(dt);
            string pose; double phase;
            GreyPoseNow(out pose,out phase);
            ApplyGreyFrame(pose,phase,greyRight,greyLook,greyHearts,greyClock);
            bool busy=greyMove!=null || greyAct=="cling" && greyWall is Image && greyActTime<GreyGripTime ||
                greyAct=="swat" || greyAct=="stretch" || greyAct=="catch" || greyAct=="land" || greyHearts>0 || GreySwaying() ||
                greyPointerIn && (greyPointer-GreyHead()).Length<170 ||
                greyAct=="eat" || greyAct=="beg" || greyAct=="wiggle" || greyAct=="roll" || greyAct=="peek" || greyAct=="emerge";
            foreach (var snack in greySnacks) if (!snack.Landed) { busy=true; break; }
            // Anything that travels is drawn at display rate; a cat sitting still needs far less.
            double ms=greyHeld || greyHandSnack!=null ? 16 : greyAtDesk ? 250 : busy ? 16 : greyAct=="sleep" || greyAct=="loaf" ? 80 : 33;
            // A chat left in the background still lives, just at a calmer frame rate.
            if (!greyActive.Owner.IsActive && !greyPointerIn) ms=Math.Max(ms,greyMove!=null ? 66 : 125);
            // At display rate the timer only stands by in case frames stop coming.
            SetGreyFast(ms<=16);
            var interval=TimeSpan.FromMilliseconds(greyFast ? 100 : ms);
            if (greyTimer.Interval!=interval) greyTimer.Interval=interval;
        }

        void ApplyGreyFrame(string pose,double phase,bool right,double look,double hearts,double clock) {
            var feet=GreyFeetOffset();
            greyPosition.X=greyX;
            greyPosition.Y=greyFeet-feet;
            if (greyHomePortrait!=null)
                greyHomePortrait.Visibility=greyAtDesk || greyActive.Priority==1 && !greyOnMap ? Visibility.Visible : Visibility.Hidden;
            greySprite.Visibility=greyAtDesk ? Visibility.Hidden : Visibility.Visible;
            if (greyAtDesk) { greyRight=true; return; } // the portrait looks right
            greySprite.Trail=new Vector(right ? greyTail.X : -greyTail.X,greyTail.Y);
            greySprite.Pose(pose,phase,right,look,hearts,clock);
            greySprite.Opacity=greyFade;
            if (greyMotion && greyMove==null && greyAct=="emerge") {
                var shift=GreyEntryShift();
                greyPosition.X+=shift.X;
                greyPosition.Y+=shift.Y;
                if (greyEntry=="walk") {
                    // He comes round the edge of the pane: whatever is still beyond it stays hidden.
                    double left=(greyStage.Left-greyPosition.X)/greyScale.ScaleX, edge=(greyStage.Right-greyPosition.X)/greyScale.ScaleX;
                    greySprite.Clip=left>-25 || edge<93 ? new RectangleGeometry(new Rect(new Point(left,-80),new Point(Math.Max(left,edge),80))) : null;
                } else if (greyEntry=="pop" && shift.Y>0)
                    greySprite.Clip=new RectangleGeometry(new Rect(-40,-80,150,80+GreyCompanionSprite.Floor-shift.Y/(greyScale.ScaleX*greyGive.ScaleY)+1));
                else greySprite.Clip=null; // clambering hides his lower half by itself
            } else if (greyMotion && greyMove==null && greyAct=="peek") {
                // Duck down until only ears and eyes show over the ledge, then pop back up.
                double sink=.5*GreyHeight()*GreyClamp(Math.Min(greyActTime/.45,(greyActLength-greyActTime)/.3),0,1);
                greyPosition.Y+=sink;
                greySprite.Clip=new RectangleGeometry(new Rect(-40,-60,150,60+GreyCompanionSprite.Floor-sink/greyScale.ScaleX+1));
            } else if (greySprite.Clip!=null) greySprite.Clip=null;
        }

        void PlaceGrey() {
            greyPlaced=true;
            SettleGreyBody();
            greyPath.Clear();
            greyMove=null;
            greyAtDesk=false;
            ScanGreyLedges();
            double width=GreyWidth();
            if (greyOnMap && (greyDeskInView || greyHomePortrait.ActualWidth<=0)) {
                // Opening the office finds Grey at his own desk; he wanders off later.
                SettleGreyAtDesk();
                StartGreyAct("desk",GreyRandom(6,14));
                return;
            }
            // Grey climbs out from behind one of the messages (or cards) on screen,
            // preferring the newest ones near the bottom.
            var perches=new List<GreyLedge>();
            foreach (var ledge in greyLedges) if (ledge.Source!=null && !ledge.Cramped) perches.Add(ledge);
            perches.Sort((a,b)=>b.Y.CompareTo(a.Y));
            if (perches.Count>0) {
                var perch=perches[Math.Min(perches.Count-1,(int)Math.Floor(Math.Pow(greyRandom.NextDouble(),2)*Math.Min(4,perches.Count)))];
                greyOn=perch;
                greyFeet=perch.Y;
                greyX=GreyRandom(perch.Left,Math.Max(perch.Left,perch.Right-width));
                greyRight=greyX+width/2<(greyStage.Left+greyStage.Right)/2;
                StartGreyEntry(PickGreyEntry());
                return;
            }
            greyOn=greyFloor;
            greyFeet=greyFloor.Y;
            greyX=GreyClamp(greyStage.Left+GreyClamp(greyRelX,0,1)*Math.Max(0,greyStage.Width-width),greyFloor.Left,greyFloor.Right-width);
            StartGreyEntry(PickGreyEntry());
        }

        // Never the same entrance twice in a row; walking in needs a floor that reaches an edge.
        string PickGreyEntry() {
            var ways=new List<string>();
            foreach (var way in new[] {"clamber","pop","walk"})
                if (way!=greyEntry && (way!="walk" || GreyEntrySide()!=0)) ways.Add(way);
            return ways[greyRandom.Next(ways.Count)];
        }

        // The side of the pane he can walk in from along the floor: -1 left, 1 right, 0 neither.
        int GreyEntrySide() {
            if (!greyFloorOpen || greyFloor.Right-greyFloor.Left<GreyWidth()*2.2) return 0;
            bool left=greyFloor.Left<=greyStage.Left+30, right=greyFloor.Right>=greyStage.Right-30;
            if (left && right) return greyX+GreyWidth()/2<(greyStage.Left+greyStage.Right)/2 ? -1 : 1;
            return left ? -1 : right ? 1 : 0;
        }

        // Three ways into view: he hauls himself up over the edge of his ledge, springs out from
        // behind it, or strolls in round the side of the pane.
        void StartGreyEntry(string way) {
            int side=way=="walk" ? GreyEntrySide() : 0;
            if (way=="walk" && side==0) way="clamber";
            greyEntry=way;
            greyEntryRun=0;
            double width=GreyWidth();
            if (way=="walk") {
                greyOn=greyFloor;
                greyFeet=greyFloor.Y;
                double inside=GreyRandom(40,150);
                greyX=GreyClamp(side<0 ? greyFloor.Left+inside : greyFloor.Right-width-inside,greyFloor.Left,greyFloor.Right-width);
                greyRight=side<0;
                greyEntryRun=side<0 ? greyStage.Left-width-6-greyX : greyStage.Right+6-greyX;
                StartGreyAct("emerge",Math.Abs(greyEntryRun)/GreyStroll+.2);
            } else if (way=="pop") {
                // A little sideways flight, starting from behind the same ledge.
                var on=greyOn ?? greyFloor;
                greyEntryRun=GreyClamp(greyX+(greyRight ? -26 : 26),on.Left,Math.Max(on.Left,on.Right-width))-greyX;
                double rise=GreyLeapSpeed();
                StartGreyAct("emerge",GreyCrouch+rise/1500+Math.Sqrt(2*34.0/1500));
            } else StartGreyAct("emerge",2.5);
            greyNext="perk";
            SettleGreyBody();
            greySeen=new Point(greyX,greyFeet)+GreyEntryShift();
            greyWas=new Vector(way=="walk" ? -Math.Sign(greyEntryRun)*GreyStroll : 0,0);
            greySeenReady=true;
        }

        // Take-off speed that carries him from fully hidden to 34 px above the edge.
        double GreyLeapSpeed() { return Math.Sqrt(2*1500*(GreyHeight()+34)); }

        // Where he is drawn during an entrance, relative to the spot he is heading for.
        Vector GreyEntryShift() {
            double t=Math.Min(greyActTime,greyActLength), tall=GreyHeight();
            if (greyEntry=="walk") {
                // A steady stroll that brakes over the last .4 s.
                double rest=greyActLength-t, left=rest>=.4 ? GreyStroll*(rest-.2) : GreyStroll*rest*rest/.8;
                return new Vector(Math.Sign(greyEntryRun)*Math.Min(Math.Abs(greyEntryRun),left),0);
            }
            if (greyEntry!="pop") return new Vector();
            if (t<GreyCrouch) {
                // Ears and eyes come up, hold, and duck again to gather for the spring.
                double up=GreyClamp(t/.16,0,1), down=GreyClamp((t-.36)/.14,0,1);
                up=up*up*(3-2*up); down=down*down*(3-2*down);
                return new Vector(greyEntryRun,tall*(1-.46*(up-down)));
            }
            double air=t-GreyCrouch, flight=greyActLength-GreyCrouch;
            return new Vector(greyEntryRun*(1-air/flight),tall-GreyLeapSpeed()*air+750*air*air);
        }

        // A conversation switch: Grey reappears from one of the new conversation's messages.
        void GreyEnterThread() {
            if (greyActive==null || greyActive.Priority!=1) return;
            greyPlaced=false;
            GreyDropEverything();
        }

        IEnumerable<FrameworkElement> GreyCandidates() {
            if (greyActive.Priority==1 && !greyOnMap && threadFeed!=null && threadLayers!=null && threadLayers.IsVisible) {
                foreach (UIElement child in threadFeed.Children) {
                    var element=child as FrameworkElement;
                    if (element!=null) yield return element;
                }
                yield break;
            }
            DependencyObject root=greyOnMap ? (DependencyObject)officeMap : VisualTreeHelper.GetParent(greyActive.Layer);
            if (root==null) yield break;
            var pending=new Stack<DependencyObject>();
            pending.Push(root);
            int budget=1600;
            while (pending.Count>0 && budget-->0) {
                var node=pending.Pop();
                var element=node as FrameworkElement;
                if (element!=null && (!element.IsVisible || element==greyActive.Layer)) continue;
                if (node is Border) yield return (FrameworkElement)node;
                int count=VisualTreeHelper.GetChildrenCount(node);
                for (int i=count-1;i>=0;i--) pending.Push(VisualTreeHelper.GetChild(node,i));
            }
        }

        Rect GreyBounds(FrameworkElement element) {
            if (element==null || !element.IsVisible || element.ActualWidth<=0) return Rect.Empty;
            try { return element.TransformToVisual(greyActive.Layer).TransformBounds(new Rect(element.RenderSize)); }
            catch (InvalidOperationException) { return Rect.Empty; }
        }

        Rect GreyMediaBounds(Image image) {
            return image.Source==null ? Rect.Empty : GreyBounds(image);
        }

        // Both raster and GIF previews use this Image inside a Viewbox. Measure in stage DIPs
        // so the grip follows the visible preview through Viewbox scaling and chat reflow.
        IEnumerable<Image> GreyMediaPreviews(DependencyObject node) {
            var element=node as FrameworkElement;
            if (element!=null && !element.IsVisible) yield break;
            var image=node as Image;
            if (image!=null && image.Source!=null && AutomationProperties.GetAutomationId(image)=="InlineImagePreview")
                yield return image;
            int count=VisualTreeHelper.GetChildrenCount(node);
            for (int i=0;i<count;i++)
                foreach (var preview in GreyMediaPreviews(VisualTreeHelper.GetChild(node,i))) yield return preview;
        }

        static bool GreySolid(Brush brush) {
            if (brush==null) return false;
            var solid=brush as SolidColorBrush;
            return solid==null || solid.Color.A>24;
        }

        // Ledges are the tops of bubbles, cards and pills that Grey could plausibly perch on.
        void ScanGreyLedges() {
            greyScanAt=greyClock+.8;
            double width=GreyWidth(), feet=GreyFeetOffset();
            var stage=greyStage;
            var boxes=new List<KeyValuePair<FrameworkElement,Rect>>();
            foreach (var element in GreyCandidates()) {
                var border=element as Border;
                if (border==null || !GreySolid(border.Background) || border.CornerRadius.TopLeft+border.CornerRadius.TopRight<=0) continue;
                var box=GreyBounds(element);
                if (box.IsEmpty || box.Width<width*.6 || box.Height<14) continue;
                // Messages scrolled far out of view take no part; a long history must not crowd out the visible ones.
                if (box.Bottom<stage.Top-240 || box.Top>stage.Bottom+240) continue;
                if (box.Width*box.Height>stage.Width*stage.Height*.55) {
                    var message=border is ThreadCard ? border.Tag as ThreadMessage : null;
                    if (message==null || !Array.Exists(message.Entry.Items,HistoryImage)) continue;
                }
                boxes.Add(new KeyValuePair<FrameworkElement,Rect>(element,box));
                if (boxes.Count>160) break;
            }
            // The floor runs only where no bubble reaches down to it, so Grey never sits on the newest message.
            greyFloor.Left=greyShelf.IsEmpty ? stage.Left+2 : Math.Max(stage.Left+2,greyShelf.Left+12);
            greyFloor.Right=greyShelf.IsEmpty ? stage.Right-2 : Math.Min(stage.Right-2,greyShelf.Right-12);
            var clear=GreyClearSpan(boxes,null,greyFloor.Left,greyFloor.Right,greyFloor.Y-feet,greyFloor.Y+GreyHeight()-feet);
            greyFloorOpen=clear.Value-clear.Key>=width*1.2;
            if (greyFloorOpen) { greyFloor.Left=clear.Key; greyFloor.Right=clear.Value; }
            greyLedges.Clear();
            greyLedges.Add(greyFloor);
            foreach (var pair in boxes) {
                var box=pair.Value;
                double y=box.Top+1;
                if (y-feet<stage.Top+2 || y>greyFloor.Y-10) continue;
                double left=Math.Max(box.Left+2,stage.Left+2), right=Math.Min(box.Right-2,stage.Right-2);
                if (right-left<width*.6) continue;
                // Every message holds him. Where a bubble right above leaves his headroom clear he
                // keeps to that part; where it leaves none the whole top still counts, but only
                // for landing on, so he never falls through a message he was dropped onto.
                var span=GreyClearSpan(boxes,pair.Key,left,right,y-feet,y-1);
                bool cramped=span.Value-span.Key<width*.95;
                if (!cramped) { left=span.Key; right=span.Value; }
                GreyLedge twin=null;
                foreach (var known in greyLedges)
                    if (known!=greyFloor && Math.Abs(known.Y-y)<6 && known.Left<right && left<known.Right) { twin=known; break; }
                if (twin!=null) {
                    if (twin.Cramped && !cramped || twin.Cramped==cramped && right-left>twin.Right-twin.Left) { twin.Source=pair.Key; twin.Left=left; twin.Right=right; twin.Y=y; twin.InsetLeft=left-box.Left; twin.InsetRight=box.Right-right; twin.Cramped=cramped; }
                    continue;
                }
                greyLedges.Add(new GreyLedge {Source=pair.Key,Left=left,Right=right,Y=y,InsetLeft=left-box.Left,InsetRight=box.Right-right,Cramped=cramped});
                if (greyLedges.Count>40) break;
            }
            // Keep the ledge Grey stands on (and any he is heading for) tied to their elements.
            if (greyOn!=null && greyOn!=greyFloor && greyOn.Source!=null) {
                foreach (var ledge in greyLedges) if (ledge.Source==greyOn.Source) { greyOn=ledge; break; }
            }
        }

        // The widest part of [left,right] whose band [top,bottom] no other box overlaps.
        static KeyValuePair<double,double> GreyClearSpan(List<KeyValuePair<FrameworkElement,Rect>> boxes,FrameworkElement self,double left,double right,double top,double bottom) {
            var blocked=new List<KeyValuePair<double,double>>();
            foreach (var other in boxes)
                if (other.Key!=self && other.Value.Bottom>top && other.Value.Top<bottom && other.Value.Right>left && other.Value.Left<right)
                    blocked.Add(new KeyValuePair<double,double>(other.Value.Left-4,other.Value.Right+4));
            if (blocked.Count==0) return new KeyValuePair<double,double>(left,right);
            blocked.Sort((a,b)=>a.Key.CompareTo(b.Key));
            double from=left, bestLeft=left, bestRight=left;
            foreach (var span in blocked) {
                if (Math.Min(span.Key,right)-from>bestRight-bestLeft) { bestLeft=from; bestRight=Math.Min(span.Key,right); }
                from=Math.Max(from,span.Value);
            }
            if (right-from>bestRight-bestLeft) { bestLeft=from; bestRight=right; }
            return new KeyValuePair<double,double>(bestLeft,bestRight);
        }

        // Re-measure a ledge whose element may have scrolled; false when it is gone.
        bool TrackGreyLedge(GreyLedge ledge) {
            if (ledge==null) return false;
            if (ledge==greyFloor || ledge.Source==null) return true;
            var media=ledge.Source as Image;
            var box=media!=null ? GreyMediaBounds(media) : GreyBounds(ledge.Source);
            if (box.IsEmpty) return false;
            ledge.Y=box.Top+1;
            ledge.Left=Math.Max(box.Left+ledge.InsetLeft,greyStage.Left+2);
            ledge.Right=Math.Min(box.Right-ledge.InsetRight,greyStage.Right-2);
            return ledge.Y-GreyFeetOffset()>=greyStage.Top && ledge.Y<=greyFloor.Y && ledge.Right-ledge.Left>=GreyWidth()*.6;
        }

        void ReadGreyPointer(double dt) {
            bool was=greyPointerIn;
            greyPointerIn=false;
            try {
                // Only while the mouse is really over this surface; WPF gives DPI-correct coordinates.
                var host=VisualTreeHelper.GetParent(greyActive.Layer) as UIElement;
                if (greyPointerTest.HasValue || host!=null && host.IsMouseOver) {
                    Point point=greyPointerTest.HasValue ? greyPointerTest.Value : Mouse.GetPosition(greyActive.Layer);
                    greyPointerIn=greyStage.Contains(point);
                    if (dt>0 && was) {
                        double speed=(point-greyPointer).Length/dt;
                        greyPointerSpeed=greyPointerSpeed*.6+speed*.4;
                    } else greyPointerSpeed=0;
                    greyPointer=point;
                }
            } catch (InvalidOperationException) {}
            double width=GreyWidth(), height=GreyHeight(), feet=GreyFeetOffset();
            var body=new Rect(greyX+width*.1,greyFeet-feet+height*.1,width*.8,height*.8);
            bool over=greyPointerIn && !greyAtDesk && body.Contains(greyPointer);
            greyHover=over ? greyHover+dt : Math.Max(0,greyHover-dt*2);
            var near=new Rect(greyX-8,greyFeet-feet-8,width+16,height+16);
            // He stays solid under the pointer: that is where he gets stroked and picked up.
            if (greyHeld || greyHandSnack!=null || greyAct=="eat") greyHover=0;
            greyFade=1;
        }

        Rect GreyBody() {
            double width=GreyWidth(), height=GreyHeight(), feet=GreyFeetOffset();
            return new Rect(greyX+width*.1,greyFeet-feet+height*.1,width*.8,height*.8);
        }

        Point GreyHead() {
            double width=GreyWidth(), feet=GreyFeetOffset();
            return new Point(greyX+(greyRight ? width*.7 : width*.3),greyFeet-feet*.62);
        }

        bool GreyIdle() {
            return greyMove==null && (greyAct=="sit" || greyAct=="perk" || greyAct=="groom" || greyAct=="loaf");
        }

        void StartGreyAct(string act,double length) {
            if (act!="cling") greyWall=null;
            greyAct=act;
            greyActTime=0;
            greyActLength=Math.Max(.1,length);
        }

        void StepGrey(double dt) {
            double width=GreyWidth();
            bool asleep=greyAct=="sleep";
            greyEnergy=GreyClamp(greyEnergy+dt*(asleep ? .03 : greyAct=="loaf" ? .008 : greyMove!=null ? -.012 : -.004),0,1);
            greyFull=Math.Max(0,greyFull-dt/50);
            if (greyHeld) { StepGreyHeld(dt); return; }
            if (greyMove==null && greyPath.Count==0) {
                // The bubble may have scrolled away or shrunk under Grey's feet.
                if (greyAct=="cling") { if (!HoldGreyWall(greyActTime+dt)) { StartGreyAct("land",.3); FallGrey(); } }
                else if (!TrackGreyLedge(greyOn)) FallGrey();
                else {
                    greyFeet=greyOn.Y;
                    double middle=greyX+width/2;
                    if (middle<greyOn.Left || middle>greyOn.Right) {
                        // A new bubble landed on Grey's patch of floor: step aside instead of falling.
                        if (greyOn==greyFloor && !greyAtDesk) {
                            if (GoGrey(greyFloor,middle<greyFloor.Left ? greyFloor.Left : greyFloor.Right-width,"walk")) greyNext="sit";
                        } else if (greyOn!=greyFloor) FallGrey();
                    }
                }
            }
            if (greyMove==null && greyPath.Count==0) SlideGrey(dt);
            // News waits until he is all there.
            if (greyNoticePending && greyAct!="emerge" && !(greyAct=="cling" && greyWall is Image)) ReactGreyToMessage();
            // Order of interest: a treat beats petting, which beats pointer games.
            if (!ReactGreyToSnacks(dt)) ReactGreyToPointer(dt);
            if (greyMove!=null || greyPath.Count>0) { AdvanceGreyMove(dt); }
            else {
                greyActTime+=dt;
                if (greyActTime>=greyActLength) FinishGreyAct();
            }
            // The head follows the pointer when it is near, the composer while typing,
            // and otherwise glances around now and then.
            var head=GreyHead();
            if (greyHandSnack!=null && !asleep) greyLookGoal=GreyClamp((greyHandSnack.Art.At.Y-head.Y)/90,-1,1);
            else if (greyPointerIn && (greyPointer-head).Length<260 && !asleep) {
                greyLookGoal=GreyClamp((greyPointer.Y-head.Y)/90,-1,1);
                if (GreyIdle() && greyClock>=greyTurnReady && Math.Abs(greyPointer.X-head.X)>30 && (greyPointer.X>head.X)!=greyRight) {
                    greyRight=!greyRight; greyTurnReady=greyClock+.9;
                }
            } else if (greyClock<greyTypingUntil && !asleep) greyLookGoal=.8;
            else if (greyClock>=greyGlanceAt) {
                greyLookGoal=GreyRandom(-.6,.4);
                greyGlanceAt=greyClock+GreyRandom(1.8,5);
            }
            greyLook+=(greyLookGoal-greyLook)*Math.Min(1,dt*5);
            bool petted=greyHover>.6 && greyMove==null && !asleep;
            greyHearts=GreyClamp(greyHearts+(petted ? dt*2 : -dt*.8),0,1);
        }

        void ReactGreyToPointer(double dt) {
            if (!greyPointerIn || greyAtDesk) return;
            if (greyAct=="sleep" && greyHover>1.2) { greyHover=0; greyNext="sit"; StartGreyAct("stretch",1.6); return; }
            if (greyAct=="roll" || greyAct=="peek" || greyAct=="wiggle" || greyAct=="eat" || greyAct=="beg" || greyAct=="cling") return;
            // Parked under the pointer for a while: Grey politely moves out of the way.
            if (greyHover>3.4 && GreyIdle()) { greyHover=0; greyHearts=0; if (!WanderGrey(true)) StartGreyAct("sit",1); return; }
            if (!GreyIdle() || greyAct=="loaf") return;
            var head=GreyHead();
            double dx=greyPointer.X-head.X, dy=greyPointer.Y-head.Y, width=GreyWidth();
            bool ahead=greyRight ? dx>-6 : dx<6;
            if (ahead && Math.Abs(dx)<width*.9 && dy>-width*.75 && dy<width*.25 && greyHover<=0 && greyPointerSpeed>40 && greyClock>=greySwatReady) {
                greyRight=dx>=0;
                greySwatReady=greyClock+.8;
                greyNext=greyAct;
                StartGreyAct("swat",.5);
                return;
            }
            // A fast pointer skimming past on Grey's level is irresistible.
            double band=greyFeet-GreyFeetOffset()*.5;
            if (greyPointerSpeed>320 && Math.Abs(greyPointer.Y-band)<55 && Math.Abs(dx)>70 && Math.Abs(dx)<320 &&
                greyClock>=greyChaseReady && greyRandom.NextDouble()<dt*1.5) {
                greyChaseReady=greyClock+10;
                double target=greyPointer.X-(dx>0 ? width*.85 : width*.15);
                if (GoGrey(greyOn,target,"run")) greyNext="swat";
            }
        }

        void ReactGreyToMessage() {
            greyNoticePending=false;
            var card=greyNoticeCard;
            greyNoticeCard=null;
            if (greyAtDesk || card==null) return;
            if (greyAct=="sleep") {
                if (greyRandom.NextDouble()<.55) { greyNext="perk"; StartGreyAct("stretch",1.4); }
                return;
            }
            if (greyMove!=null) return;
            ScanGreyLedges();
            GreyLedge target=null;
            foreach (var ledge in greyLedges) if (ledge.Source==card) { target=ledge; break; }
            if (!greyNoticeOwn && target!=null && greyRandom.NextDouble()<.7) {
                double width=GreyWidth();
                double x=GreyRandom(target.Left,Math.Max(target.Left,target.Right-width));
                if (GoGrey(target,x,"run")) { greyNext="perk"; return; }
            }
            StartGreyAct("perk",GreyRandom(1.8,3));
        }

        void FinishGreyAct() {
            string next=greyNext;
            greyNext=null;
            if (greyAct=="desk") { SettleGreyAtDesk(); greyAtDesk=false; StartGreyAct("stretch",1.6); greyNext="sit"; return; }
            if (greyAct=="emerge" && greyEntry!="walk") {
                GreyThump(greyEntry=="pop" ? 420 : 150);
                if (greyEntry=="pop") { StartGreyAct("land",.3); greyNext=next ?? "perk"; return; }
            }
            if (greyAct=="eat") { FinishGreyMeal(); return; }
            if (greyAct=="cling") { LeaveGreyWall(); return; }
            if (greyAct=="wiggle") {
                // The pounce the wiggle was winding up for.
                var on=greyOn ?? greyFloor;
                double leap=GreyClamp(greyX+(greyRight ? 1 : -1)*GreyRandom(42,72),on.Left,on.Right-GreyWidth());
                greyPath.Clear();
                QueueGrey("jump",new Point(greyX,greyFeet),new Point(leap,on.Y),on);
                greyNext=greyRandom.NextDouble()<.5 ? "sit" : null;
                return;
            }
            if (greyAct=="beg" && next==null) next="sit";
            if ((greyAct=="sleep" || greyAct=="loaf") && greyRandom.NextDouble()<.7) { StartGreyAct("stretch",1.6); return; }
            if (next=="swat") { greySwatReady=greyClock+.8; StartGreyAct("swat",.5); greyNext="sit"; return; }
            if (next=="desk") { greyAtDesk=true; StartGreyAct("desk",GreyRandom(10,24)); return; }
            if (next=="ascend") { if (!AscendGrey()) StartGreyAct("sit",GreyRandom(2,4)); return; }
            if (next!=null) { StartGreyAct(next,next=="perk" ? GreyRandom(1.6,2.8) : GreyRandom(2.5,6)); return; }
            ChooseGreyAct();
        }

        void ChooseGreyAct() {
            var options=new List<KeyValuePair<string,double>>();
            options.Add(new KeyValuePair<string,double>("sit",12));
            options.Add(new KeyValuePair<string,double>("groom",9));
            options.Add(new KeyValuePair<string,double>("loaf",7+12*(1-greyEnergy)));
            options.Add(new KeyValuePair<string,double>("sleep",greyEnergy<.35 ? 40 : 5));
            options.Add(new KeyValuePair<string,double>("wander",5+16*greyEnergy));
            if (greyLedges.Count>1) {
                options.Add(new KeyValuePair<string,double>("explore",4+22*greyEnergy));
                options.Add(new KeyValuePair<string,double>("ascend",9+18*greyEnergy));
            }
            // Mischief: a pounce at nothing, a roll on his back, hide-and-peek behind his own ledge.
            options.Add(new KeyValuePair<string,double>("wiggle",4+8*greyEnergy));
            options.Add(new KeyValuePair<string,double>("roll",5+3*greyEnergy));
            if (!greyOnMap) options.Add(new KeyValuePair<string,double>("peek",6+3*greyEnergy));
            if (greyFeet-GreyFeetOffset()-greyStage.Top>40) options.Add(new KeyValuePair<string,double>("catch",3+8*greyEnergy));
            if (greyOnMap && greyDeskInView) options.Add(new KeyValuePair<string,double>("home",7));
            for (int attempt=0;attempt<4;attempt++) {
                double total=0;
                foreach (var option in options) total+=option.Value;
                double roll=greyRandom.NextDouble()*total;
                string pick=options[options.Count-1].Key;
                foreach (var option in options) { roll-=option.Value; if (roll<0) { pick=option.Key; break; } }
                if (pick==greyAct && attempt<3) continue;
                switch (pick) {
                    case "sit": StartGreyAct("sit",GreyRandom(3,8)); return;
                    case "groom": StartGreyAct("groom",GreyRandom(2.6,5)); return;
                    case "loaf": StartGreyAct("loaf",GreyRandom(7,16)); return;
                    case "sleep": StartGreyAct("sleep",GreyRandom(16,42)); return;
                    case "catch": StartGreyAct("catch",3.6); return;
                    case "roll": StartGreyAct("roll",GreyRandom(2.8,4.6)); return;
                    case "peek": StartGreyAct("peek",GreyRandom(2.6,4)); return;
                    case "wiggle": {
                        var on=greyOn ?? greyFloor;
                        double room=on.Right-on.Left-GreyWidth();
                        if (room<34) break;
                        greyRight=on.Right-GreyWidth()-greyX>greyX-on.Left;
                        StartGreyAct("wiggle",GreyRandom(.9,1.4));
                        return;
                    }
                    case "wander": if (WanderGrey(false)) return; break;
                    case "explore": if (ExploreGrey()) return; break;
                    case "ascend":
                        if (AscendGrey()) return;
                        // Nothing higher within reach from up here: back down to the rim for a fresh ascent.
                        if (greyOn!=null && greyOn!=greyFloor && GoGrey(greyFloor,GreyRandom(greyFloor.Left,Math.Max(greyFloor.Left,greyFloor.Right-GreyWidth())),"walk")) { greyNext="ascend"; return; }
                        break;
                    case "home": if (HomeGrey()) return; break;
                }
            }
            StartGreyAct("sit",GreyRandom(2,5));
        }

        bool WanderGrey(bool away) {
            var ledge=greyOn ?? greyFloor;
            double width=GreyWidth(), room=ledge.Right-ledge.Left-width;
            if (room<30) return away && ExploreGrey();
            double x=GreyRandom(ledge.Left,ledge.Left+room);
            if (away && Math.Abs(x-greyX)<width) x=greyX+(greyX-ledge.Left>room/2 ? -1.2 : 1.2)*width;
            if (Math.Abs(x-greyX)<14) return false;
            if (!GoGrey(ledge,x,"walk")) return false;
            greyNext=greyRandom.NextDouble()<.5 ? "sit" : null;
            return true;
        }

        bool ExploreGrey() {
            var options=new List<GreyLedge>();
            foreach (var ledge in greyLedges) if (ledge!=greyOn && !ledge.Cramped && Math.Abs(ledge.Y-greyFeet)<=135) options.Add(ledge);
            // Rarely, a long way up by several leaps or a drop down from a bubble.
            if (options.Count==0 || greyRandom.NextDouble()<.18) {
                foreach (var ledge in greyLedges) if (ledge!=greyOn && !ledge.Cramped && !options.Contains(ledge)) options.Add(ledge);
            }
            while (options.Count>0) {
                var target=options[greyRandom.Next(options.Count)];
                options.Remove(target);
                double width=GreyWidth();
                double x=GreyRandom(target.Left,Math.Max(target.Left,target.Right-width));
                if (GoGrey(target,x,"walk")) {
                    double roll=greyRandom.NextDouble();
                    greyNext=roll<.35 ? "sit" : roll<.55 ? "groom" : roll<.7 ? "loaf" : null;
                    return true;
                }
            }
            return false;
        }

        bool HomeGrey() {
            var desk=new GreyLedge {Left=greyHome.X,Right=greyHome.X+GreyWidth(),Y=greyHome.Y};
            if (!GoGrey(desk,greyHome.X,"walk")) return false;
            greyNext="desk";
            return true;
        }

        static double GreyMoveLength(string kind,Point from,Point to) {
            double distance=(to-from).Length, length;
            switch (kind) {
                case "run": length=distance/120; break;
                case "climb": length=distance/38; break;
                case "jump": length=.5+distance/520; break;
                case "fall": length=.2+Math.Sqrt(2*Math.Max(1,to.Y-from.Y)/1500); break;
                default: length=distance/44; break;
            }
            return Math.Max(.15,length);
        }

        void QueueGrey(string kind,Point from,Point to,GreyLedge onto) {
            if ((to-from).Length<1 && kind!="jump") return;
            greyPath.Enqueue(new GreyMove {Kind=kind,From=from,To=to,Length=GreyMoveLength(kind,from,to),Onto=onto});
        }

        // Plans a route to x on the target ledge; false when Grey cannot reach it from here.
        bool GoGrey(GreyLedge target,double x,string gait) {
            if (target==null) return false;
            var current=greyOn ?? greyFloor;
            double width=GreyWidth();
            x=GreyClamp(x,target.Left,target.Right-width);
            var here=new Point(greyX,greyFeet);
            greyPath.Clear();
            if (target==current || Math.Abs(target.Y-greyFeet)<4 && target.Left<=greyX+width/2 && greyX+width/2<=target.Right) {
                QueueGrey(gait,here,new Point(x,target.Y),target);
            } else {
                double rise=greyFeet-target.Y;
                if (rise<-135) {
                    // Far below: walk to the nearer end and drop down.
                    double middle=greyX+width/2;
                    bool leftEnd=x+width/2<middle ? true : x+width/2>middle ? false : greyRandom.NextDouble()<.5;
                    double edge=leftEnd ? current.Left-width*.45 : current.Right-width*.55;
                    edge=GreyClamp(edge,greyStage.Left,greyStage.Right-width);
                    double land=GreyClamp(edge+(leftEnd ? -width*.2 : width*.2),target.Left,target.Right-width);
                    QueueGrey(gait,here,new Point(edge,current.Y),current);
                    QueueGrey("fall",new Point(edge,current.Y),new Point(land,target.Y),target);
                    QueueGrey(gait,new Point(land,target.Y),new Point(x,target.Y),target);
                } else {
                    // Up and across he goes ledge by ledge: a leap, or a scramble up the side of
                    // the bubble he is heading onto. Never up thin air: a place no such chain
                    // reaches stays out of reach.
                    var route=GreyRoute(current,target,x);
                    if (route==null) return false;
                    var at=here;
                    for (int i=1;i<route.Count;i++) {
                        GreyLedge from=route[i-1], onto=route[i];
                        double take, land, foot, cling, top, over;
                        int face;
                        bool hop=GreyHop(from,onto,x,out take,out land);
                        bool wall=GreyWall(from,onto,at.X,out foot,out cling,out top,out over,out face);
                        if (wall && (!hop || from.Y-onto.Y>60 && greyRandom.NextDouble()<greyClimbBias)) {
                            QueueGrey(gait,at,new Point(foot,from.Y),from);
                            // Where the bubble hangs too high to reach, he first leaps up to grab its side.
                            if (from.Y-cling>1) {
                                var grab=new GreyMove {Kind="jump",From=new Point(foot,from.Y),To=new Point(foot,cling),Face=face};
                                grab.Length=GreyMoveLength("jump",grab.From,grab.To);
                                greyPath.Enqueue(grab);
                            }
                            var climb=new GreyMove {Kind="climb",From=new Point(foot,cling),To=new Point(foot,top),Face=face};
                            climb.Length=GreyMoveLength("climb",climb.From,climb.To);
                            greyPath.Enqueue(climb);
                            QueueGrey("jump",new Point(foot,top),new Point(over,onto.Y),onto);
                            at=new Point(over,onto.Y);
                        } else if (hop) {
                            QueueGrey(gait,at,new Point(take,from.Y),from);
                            QueueGrey("jump",new Point(take,from.Y),new Point(land,onto.Y),onto);
                            at=new Point(land,onto.Y);
                        } else { greyPath.Clear(); return false; }
                    }
                    QueueGrey(gait,at,new Point(x,target.Y),target);
                }
            }
            if (greyPath.Count==0) return false;
            greyMove=null;
            greyNext=null;
            return true;
        }

        void SettleGreyAtDesk() {
            greyAtDesk=true;
            greyX=greyHome.X;
            greyFeet=greyHome.Y;
            greyOn=new GreyLedge {Left=greyHome.X,Right=greyHome.X+GreyWidth(),Y=greyHome.Y};
        }

        // One ordinary leap between two ledges, heading for x: where he takes off and where he
        // lands. False when the gap is too tall or too wide for a cat.
        bool GreyHop(GreyLedge from,GreyLedge onto,double x,out double take,out double land) {
            double width=GreyWidth();
            take=land=0;
            if (from==onto || Math.Abs(from.Y-onto.Y)>135) return false;
            double fromEnd=Math.Max(from.Left,from.Right-width), ontoEnd=Math.Max(onto.Left,onto.Right-width);
            take=GreyClamp(x,from.Left,fromEnd);
            land=GreyClamp(take,onto.Left,ontoEnd);
            if (Math.Abs(land-take)>150) take=GreyClamp(land,from.Left,fromEnd);
            return Math.Abs(land-take)<=150;
        }

        // A scramble up the side of the bubble itself. The wall has to be there for the whole way:
        // Grey stands right beside the bubble, leaps to its side when its bottom edge is out of
        // reach (cling), goes up paw over paw until his forepaws are over the rim (top) and hops up (over).
        bool GreyWall(GreyLedge from,GreyLedge onto,double near,out double foot,out double cling,out double top,out double over,out int face) {
            foot=cling=top=over=0;
            face=0;
            double width=GreyWidth(), scale=greyScale.ScaleX, rise=from.Y-onto.Y;
            if (from==onto || rise<40 || onto.Source==null) return false;
            var box=GreyBounds(onto.Source);
            if (box.IsEmpty || box.Height<24) return false;
            // Upright, his body is a column (art x 22..46) that hugs the bubble's side; his
            // middle must still stand on his own ledge, which stops short of the bubble above.
            double low=Math.Max(from.Left-width/2,greyStage.Left), high=Math.Min(from.Right-width/2,greyStage.Right-width);
            double fromLeft=box.Left-46*scale, fromRight=box.Right-22*scale;
            bool leftOk=fromLeft>=low-2 && fromLeft<=high+2, rightOk=fromRight>=low-2 && fromRight<=high+2;
            if (!leftOk && !rightOk) return false;
            bool useLeft=leftOk && (!rightOk || Math.Abs(fromLeft-near)<=Math.Abs(fromRight-near));
            foot=GreyClamp(useLeft ? fromLeft : fromRight,low,high);
            // No more than his hind paws hang below the bubble's bottom edge.
            cling=Math.Min(from.Y,box.Bottom+14*scale);
            // The scramble ends with his forepaws over the rim and his hind paws still on the wall.
            top=onto.Y+20*scale;
            if (from.Y-cling>135 || cling-top<16) return false;
            over=GreyClamp(useLeft ? box.Left+4 : box.Right-width-4,onto.Left,Math.Max(onto.Left,onto.Right-width));
            face=useLeft ? 1 : -1;
            return true;
        }

        // The fewest leaps and scrambles that lead from one ledge to another over the ledges on screen.
        List<GreyLedge> GreyRoute(GreyLedge current,GreyLedge target,double x) {
            var came=new Dictionary<GreyLedge,GreyLedge>();
            var open=new Queue<GreyLedge>();
            came[current]=null;
            open.Enqueue(current);
            double take, land, cling, top;
            int face;
            while (open.Count>0 && !came.ContainsKey(target)) {
                var at=open.Dequeue();
                if (GreyHop(at,target,x,out take,out land) || GreyWall(at,target,x,out take,out cling,out top,out land,out face)) { came[target]=at; break; }
                foreach (var ledge in greyLedges)
                    if (!came.ContainsKey(ledge) && (GreyHop(at,ledge,x,out take,out land) || GreyWall(at,ledge,x,out take,out cling,out top,out land,out face))) { came[ledge]=at; open.Enqueue(ledge); }
            }
            if (!came.ContainsKey(target)) return null;
            var route=new List<GreyLedge>();
            for (var step=target; step!=null; step=came[step]) route.Insert(0,step);
            return route;
        }

        // Heads for a ledge well above him, leaping and scrambling from element to element on the way.
        bool AscendGrey() {
            var current=greyOn ?? greyFloor;
            var options=new List<GreyLedge>();
            foreach (var ledge in greyLedges) if (ledge!=current && !ledge.Cramped && current.Y-ledge.Y>60) options.Add(ledge);
            double width=GreyWidth();
            while (options.Count>0) {
                var target=options[greyRandom.Next(options.Count)];
                options.Remove(target);
                if (GoGrey(target,GreyRandom(target.Left,Math.Max(target.Left,target.Right-width)),"walk")) {
                    double roll=greyRandom.NextDouble();
                    greyNext=roll<.4 ? "sit" : roll<.6 ? "groom" : roll<.8 ? "loaf" : null;
                    return true;
                }
            }
            return false;
        }
        void FallGrey() {
            double width=GreyWidth(), middle=greyX+width/2;
            GreyLedge below=greyFloor;
            foreach (var ledge in greyLedges)
                if (ledge!=greyOn && ledge.Y>greyFeet+4 && ledge.Y<below.Y && ledge.Left<=middle && middle<=ledge.Right) below=ledge;
            greyPath.Clear();
            greyMove=null;
            greyOn=null;
            var here=new Point(greyX,greyFeet);
            // Momentum carries him on a little, as long as he still comes down on the same spot.
            double drift=GreyClamp(greyX+greySpeed*.35,greyStage.Left,greyStage.Right-width);
            if (drift+width/2<below.Left || drift+width/2>below.Right) drift=greyX;
            greySpeed=0;
            QueueGrey("fall",here,new Point(drift,below.Y),below);
            if (greyPath.Count==0) greyOn=below;
            greyNext="land";
            greyAtDesk=false;
        }

        void AdvanceGreyMove(double dt) {
            bool fresh=false;
            if (greyMove==null) {
                if (greyPath.Count==0) return;
                greyMove=greyPath.Dequeue();
                // Each leg starts from where Grey really is; the ledge may have moved.
                greyMove.From=new Point(greyX,greyFeet);
                greyOn=greyMove.Kind=="climb" || greyMove.Kind=="pullup" || greyMove.Kind=="jump" || greyMove.Kind=="fall" ? null : greyMove.Onto;
                fresh=true;
            }
            var move=greyMove;
            if (move.Kind=="toss") { FlyGrey(dt); return; }
            if (move.MediaWall!=null) {
                var box=GreyMediaBounds(move.MediaWall);
                if (box.IsEmpty) { StartGreyAct("land",.3); FallGrey(); return; }
                var shift=new Vector(GreyWallX(box,move.Face)-GreyWallX(move.MediaBounds,move.Face),box.Top-move.MediaBounds.Top);
                move.From+=shift;
                move.To+=shift;
                move.MediaBounds=box;
                var grip=move.Kind=="climb" ? move.To : move.From;
                if (!GreyWallFits(grip) || move.Kind=="climb" && move.From.Y>box.Bottom+14*greyScale.ScaleX) {
                    StartGreyAct("land",.3); FallGrey(); return;
                }
            }
            bool ground=move.Kind=="walk" || move.Kind=="run";
            if (move.Onto!=null && move.Onto!=greyFloor && move.Onto.Source!=null) {
                if (TrackGreyLedge(move.Onto)) move.To=new Point(GreyClamp(move.To.X,move.Onto.Left,move.Onto.Right-GreyWidth()),move.Onto.Y);
                else if (move.Kind!="fall") { FallGrey(); return; }
            } else if (move.Onto==greyFloor) move.To=new Point(move.To.X,greyFloor.Y);
            if (fresh) {
                move.Length=GreyMoveLength(move.Kind,move.From,move.To);
                if (move.Kind=="pullup") move.Length=GreyPullUpTime;
                else if (move.MediaWall!=null) move.Length=Math.Max(.15,(move.To-move.From).Length/95);
                // A run-up slides on into the crouch before the leap.
                if (move.Kind=="jump" && move.Face==0 && greySpeed*(move.To.X-move.From.X)>0) move.Carry=greySpeed*move.Length*.09;
                if (!ground) greySpeed=0;
            }
            move.Time+=dt;
            double a=Math.Min(1,move.Time/move.Length);
            bool done=a>=1;
            switch (move.Kind) {
                case "jump": {
                    double air=GreyClamp((a-.18)/.64,0,1);
                    // The leap that grabs a wall rises straight to the hold; an arc would overshoot it.
                    double arc=move.Face!=0 ? 0 : 16+Math.Max(0,move.From.Y-move.To.Y)*.45;
                    double off=move.From.X+move.Carry*Math.Min(1,a/.18);
                    greyX=off+(move.To.X-off)*air;
                    greyFeet=move.From.Y+(move.To.Y-move.From.Y)*air-arc*4*air*(1-air);
                    // Touchdown ends the leap; the landing crouch belongs to whatever comes next.
                    done=air>=1;
                    if (done && move.Face==0) {
                        double span=.64*move.Length;
                        greySpeed=GreyClamp((move.To.X-off)/span*.4,-130,130);
                        GreyThump((move.To.Y-move.From.Y+4*arc)/span);
                    }
                    break;
                }
                case "fall":
                    greyX=move.From.X+(move.To.X-move.From.X)*a;
                    greyFeet=move.From.Y+(move.To.Y-move.From.Y)*a*a;
                    if (done) {
                        greySpeed=GreyClamp((move.To.X-move.From.X)/move.Length*.4,-130,130);
                        GreyThump(2*(move.To.Y-move.From.Y)/move.Length);
                    }
                    break;
                case "walk":
                case "run":
                    done=TreadGrey(move,dt);
                    break;
                default: {
                    double eased=move.Kind=="pullup" ? a*a*(3-2*a) : GreyTravel(a);
                    greyX=move.From.X+(move.To.X-move.From.X)*eased;
                    greyFeet=move.From.Y+(move.To.Y-move.From.Y)*eased;
                    break;
                }
            }
            // While he still slides the old way he also faces it; he turns once the speed is gone.
            if (ground && Math.Abs(greySpeed)>8) greyRight=greySpeed>0;
            else if (Math.Abs(move.To.X-move.From.X)>2) greyRight=move.To.X>move.From.X;
            if (move.Face!=0) greyRight=move.Face>0;
            if (!done) return;
            greyX=move.To.X;
            greyFeet=move.To.Y;
            greyOn=move.Onto;
            greyMove=null;
            if (greyPath.Count>0) return;
            if (greyOn==null) greyOn=greyFloor;
            string next=greyNext;
            greyNext=null;
            if (move.Kind=="fall" || move.Kind=="jump") {
                greyNext=next=="land" ? null : next;
                if (next=="eat" && greyGoal!=null && greySnacks.Contains(greyGoal)) { GreyStartEating(greyGoal); return; }
                StartGreyAct("land",.3);
                return;
            }
            if (next=="desk") { greyAtDesk=true; StartGreyAct("desk",GreyRandom(10,24)); return; }
            if (next=="swat") { greySwatReady=greyClock+.8; StartGreyAct("swat",.5); greyNext="sit"; return; }
            if (next=="eat") { if (greyGoal!=null && greySnacks.Contains(greyGoal)) GreyStartEating(greyGoal); else StartGreyAct("perk",1.4); return; }
            if (next=="ascend") { if (!AscendGrey()) StartGreyAct("sit",GreyRandom(2,4)); return; }
            if (next!=null && next!="land") { StartGreyAct(next,next=="perk" ? GreyRandom(1.6,2.8) : next=="loaf" ? GreyRandom(6,14) : GreyRandom(2.5,6)); return; }
            ChooseGreyAct();
        }

        // ---- Weight ---------------------------------------------------------------------
        // One step along a ledge: he picks up speed, brakes ahead of the goal, and when he has to
        // turn round first runs out the speed he had. True on arrival.
        bool TreadGrey(GreyMove move,double dt) {
            bool run=move.Kind=="run";
            double top=run ? 135 : 48, push=run ? 270 : 95, brake=run ? 230 : 85;
            double low=Math.Min(move.From.X,move.To.X), high=Math.Max(move.From.X,move.To.X);
            if (move.Onto!=null) { low=Math.Min(low,move.Onto.Left); high=Math.Max(high,move.Onto.Right-GreyWidth()); }
            // Into a leap the same way he does not stop first.
            double exit=0;
            if (greyPath.Count>0) {
                var next=greyPath.Peek();
                double ahead=next.To.X-move.To.X;
                if (next.Kind=="jump" && next.Face==0 && Math.Abs(ahead)>24 && ahead*(move.To.X-move.From.X)>0) exit=top*.6;
            }
            int steps=Math.Max(1,(int)Math.Ceiling(dt/.0167));
            double h=dt/steps;
            bool there=false;
            for (int i=0;i<steps && !there;i++) {
                double left=move.To.X-greyX, way=left<0 ? -1 : 1;
                double want=way*Math.Min(top,Math.Sqrt(exit*exit+2*brake*.8*Math.Abs(left)));
                bool slowing=greySpeed*way<0 || Math.Abs(greySpeed)>Math.Abs(want);
                double limit=(slowing ? brake*1.5 : push)*h;
                greySpeed+=GreyClamp(want-greySpeed,-limit,limit);
                double x=GreyClamp(greyX+greySpeed*h,low,high);
                if (x==low && greySpeed<0 || x==high && greySpeed>0) { if (Math.Abs(move.To.X-x)>.5) greySpeed=0; }
                greyGait+=Math.Abs(x-greyX)/((run ? 34 : 25)*greyScale.ScaleX);
                there=Math.Abs(move.To.X-x)<.5 && Math.Abs(greySpeed)<60+exit || (move.To.X-x)*left<=0 && Math.Abs(greySpeed)<60+exit;
                greyX=x;
            }
            double whole=Math.Abs(move.To.X-move.From.X);
            greyFeet=move.To.Y+(move.From.Y-move.To.Y)*(whole<1 ? 0 : GreyClamp(Math.Abs(move.To.X-greyX)/whole,0,1));
            if (there && exit==0) greySpeed=0;
            return there;
        }

        // Speed left over from a landing or an interrupted step runs out against the ledge.
        void SlideGrey(double dt) {
            if (greySpeed==0) return;
            var on=greyOn;
            if (on==null || greyAtDesk || greyAct=="cling" || greyAct=="emerge" || greyAct=="eat") { greySpeed=0; return; }
            double after=Math.Max(0,Math.Abs(greySpeed)-420*dt)*Math.Sign(greySpeed);
            double x=greyX+(greySpeed+after)/2*dt;
            double end=greySpeed>0 ? Math.Max(greyX,on.Right-GreyWidth()) : Math.Min(greyX,on.Left);
            if (greySpeed>0 ? x>=end : x<=end) { x=end; after=0; }
            greyX=x;
            greySpeed=after;
        }

        // Thrown: he flies the way the hand was going, glances off the edges of the stage and comes
        // down on the first ledge under his feet, where he runs the rest of the speed out.
        void FlyGrey(double dt) {
            double width=GreyWidth(), roof=greyStage.Top+GreyFeetOffset();
            int steps=Math.Max(1,(int)Math.Ceiling(dt/.0167));
            double h=dt/steps;
            greyMove.Time+=dt;
            for (int i=0;i<steps;i++) {
                double was=greyFeet;
                greyTossY=Math.Min(1100,greyTossY+1500*h);
                greyX+=greyTossX*h;
                greyFeet+=greyTossY*h;
                if (greyX<greyStage.Left || greyX>greyStage.Right-width) {
                    greyX=GreyClamp(greyX,greyStage.Left,greyStage.Right-width);
                    greyTossX*=-.3;
                }
                if (greyFeet<roof) { greyFeet=roof; greyTossY=Math.Max(0,greyTossY); }
                if (Math.Abs(greyTossX)>30) greyRight=greyTossX>0;
                if (greyTossY<=0) continue;
                double middle=greyX+width/2;
                GreyLedge hit=null;
                foreach (var ledge in greyLedges) {
                    if (ledge==greyFloor || !TrackGreyLedge(ledge)) continue;
                    if (was<=ledge.Y+1 && greyFeet>=ledge.Y && ledge.Left<=middle && middle<=ledge.Right && (hit==null || ledge.Y<hit.Y)) hit=ledge;
                }
                if (hit==null && greyFeet>=greyFloor.Y) hit=greyFloor;
                if (hit==null) continue;
                greyFeet=hit.Y;
                greyOn=hit;
                greyMove=null;
                GreyThump(greyTossY);
                greySpeed=GreyClamp(greyTossX*.5,-230,230);
                greyTossX=greyTossY=0;
                double stop=GreyClamp(greyX+Math.Sign(greySpeed)*greySpeed*greySpeed/620,hit.Left,Math.Max(hit.Left,hit.Right-width));
                StartGreyAct("land",.3);
                QueueGrey(Math.Abs(greySpeed)>60 ? "run" : "walk",new Point(greyX,hit.Y),new Point(stop,hit.Y),hit);
                greyNext="groom";
                return;
            }
        }

        // The ground stops his feet at this speed; the rest of him still has to come down.
        void GreyThump(double speed) { greySquashSpeed+=GreyClamp(speed,0,900)*.011; }

        void SettleGreyBody() {
            greySpeed=greyLean=greyLeanSpeed=greySquash=greySquashSpeed=0;
            greyTail=greyTailSpeed=greyWas=new Vector();
            greySeenReady=false;
            greySeenFor=0;
            ShowGreyBody();
        }

        bool GreySwaying() {
            return Math.Abs(greySpeed)>1 || Math.Abs(greyLean)>.3 || Math.Abs(greyLeanSpeed)>3 || Math.Abs(greySquash)>.006 || Math.Abs(greySquashSpeed)>.08 ||
                greyTail.Length>.4 || greyTailSpeed.Length>4;
        }

        // Body and tail are loose weights on springs: every change of speed at the feet reaches
        // them late, so he leans back setting off, pitches forward stopping and sinks on landing.
        void StepGreyBody(double dt) {
            greySeenFor+=dt;
            if (greySeenFor<.004) return;
            dt=greySeenFor;
            greySeenFor=0;
            var now=new Point(greyX,greyFeet);
            bool entering=greyAct=="emerge" && greyMove==null;
            if (entering) now+=GreyEntryShift();
            var speed=greySeenReady ? (now-greySeen)/dt : new Vector();
            // A change of place is no movement.
            if (speed.Length>2500) speed=greyWas=new Vector();
            var kick=speed-greyWas;
            greySeen=now;
            greyWas=speed;
            greySeenReady=true;
            string kind=greyMove==null ? "" : greyMove.Kind;
            bool air=kind=="jump" || kind=="fall" || kind=="toss" || entering && greyEntry=="pop" && greyActTime>GreyCrouch, wall=kind=="climb" || greyAct=="cling";
            if (greyHeld || wall || greyAtDesk) kick.X=0;
            // Scrolling moves the ground under him; only his own flight counts as vertical motion.
            if (!air && !greyHeld) { kick.Y=0; speed.Y=0; }
            greyLeanSpeed-=GreyClamp(kick.X,-160,160)*(air ? .9 : 2.2);
            if (greyHeld) greySquashSpeed+=GreyClamp(kick.Y,-500,500)*.004;
            greyTailSpeed-=new Vector(GreyClamp(kick.X,-200,200)*.9,GreyClamp(kick.Y,-260,260)*.5);
            double rest=air ? -Math.Min(.07,Math.Abs(speed.Y)*.00016) : 0;
            int steps=Math.Max(1,(int)Math.Ceiling(dt/.0084));
            double h=dt/steps;
            for (int i=0;i<steps;i++) {
                greyLeanSpeed+=(-greyLean*90-greyLeanSpeed*8)*h;
                greyLean+=greyLeanSpeed*h;
                greySquashSpeed+=((rest-greySquash)*270-greySquashSpeed*14)*h;
                greySquash=GreyClamp(greySquash+greySquashSpeed*h,-.16,.24);
                greyTailSpeed+=(greyTail*-60-greyTailSpeed*5)*h;
                greyTail+=greyTailSpeed*h;
            }
            if (greyTail.Length>10) greyTail*=10/greyTail.Length;
            ShowGreyBody();
        }

        void ShowGreyBody() {
            // In the hand he stretches from the scruff; on his feet he gives above them.
            greyGive.CenterX=greyHeld ? (greyRight ? GreyCompanionSprite.Scruff.X : 68-GreyCompanionSprite.Scruff.X) : 34;
            greyGive.CenterY=greyHeld ? GreyCompanionSprite.Scruff.Y : GreyCompanionSprite.Floor;
            // Near his desk he grows into the size of his portrait there, so the two swap unnoticed.
            double zoom=1;
            if (greyOnMap && greyDeskInView && greyHomeZoom>1)
                zoom+=(greyHomeZoom-1)*GreyClamp(1.15-(new Point(greyX,greyFeet)-greyHome).Length/90,0,1);
            greyGive.ScaleY=(1-greySquash)*zoom;
            greyGive.ScaleX=(1+greySquash*.6)*zoom;
            // lean is the sideways lag of the body in px; a soft limit keeps him on his feet.
            greySkew.AngleX=-13*Math.Tanh(greyLean/11);
        }

        // ---- Carrying -------------------------------------------------------------------
        // Press, drag and release arrive in the layer's coordinates from the host's mouse events
        // (and straight from the fixtures). Press returns true only when it took the click itself.
        bool GreyPress(Point point) {
            greyPressed=false;
            if (!greyMotion || greyActive==null || greyHeld || greyHandSnack!=null) return false;
            greyCarry=greyCarryLast=point;
            if (!greyPouch.IsEmpty) {
                var grab=greyPouch;
                grab.Inflate(5,5);
                if (grab.Contains(point)) { GreyPullSnack(point); return true; }
            }
            if (greyAtDesk || greyAct=="emerge") return false;
            if (GreyBody().Contains(point)) { greyPressed=true; greyPress=point; }
            return false;
        }

        // True while Grey or a treat is in the user's hand.
        bool GreyDrag(Point point) {
            greyCarry=point;
            if (greyHandSnack!=null) { greyHandSnack.Art.At=GreyHandPoint(point); greyTreats.Refresh(); return true; }
            if (greyHeld) return true;
            if (!greyPressed || (point-greyPress).Length<=5) return false;
            // Picked up by the scruff.
            greyPressed=false;
            greyHeld=true;
            greyPath.Clear();
            greyMove=null;
            greyOn=null;
            greyGoal=null;
            greyNext=null;
            greyAtDesk=false;
            greyCarryLast=point;
            greySwing=greySwingSpeed=0;
            greySpeed=greyTossX=greyTossY=0;
            greyHandSpeed=new Vector();
            greyHearts=0;
            greyFade=1;
            StartGreyAct("held",1e9);
            return true;
        }

        bool GreyRelease(Point point) {
            bool mine=greyHeld || greyHandSnack!=null;
            greyPressed=false;
            if (greyHandSnack!=null) {
                var snack=greyHandSnack;
                greyHandSnack=null;
                snack.Art.At=GreyHandPoint(point);
                GreyDropSnack(snack);
            }
            if (greyHeld) {
                greyCarry=point;
                StepGreyHeld(0);
                greyHeld=false;
                double width=GreyWidth();
                greyX=GreyClamp(greyX,greyStage.Left,greyStage.Right-width);
                greyFeet=GreyClamp(greyFeet,greyStage.Top+GreyFeetOffset(),greyFloor.Y);
                // Set against the side of a bubble he digs his claws in and hangs there.
                greySpeed=0;
                if (GreyGrabWall(point)) return mine;
                // Let go in mid-swing he flies on; he is a heavy cat, so not far.
                if (greyHandSpeed.Length>170) {
                    greyTossX=GreyClamp(greyHandSpeed.X*.7,-620,620);
                    greyTossY=GreyClamp(greyHandSpeed.Y*.7,-560,500);
                    greyPath.Clear();
                    greyOn=null;
                    greyNext=null;
                    StartGreyAct("land",.3);
                    greyMove=new GreyMove {Kind="toss",From=new Point(greyX,greyFeet),To=new Point(greyX,greyFloor.Y),Length=1};
                    return mine;
                }
                StartGreyAct("land",.3);
                FallGrey();
                // He steps clear of whatever he was dropped against, then washes the indignity off.
                var onto=greyOn ?? greyFloor;
                foreach (var leg in greyPath) onto=leg.Onto;
                if (greyPath.Count==0) greyFeet=onto.Y;
                double clear=GreyClamp(greyX,onto.Left,Math.Max(onto.Left,onto.Right-width));
                QueueGrey("walk",new Point(greyX,onto.Y),new Point(clear,onto.Y),onto);
                greyNext="groom";
            }
            return mine;
        }

        // Prefer the picture itself when the hand lets go near its edge. The bubble still
        // catches him when released against its outer edge, including while a preview loads.
        bool GreyGrabWall(Point hand) {
            FrameworkElement wall=null;
            int side=0;
            var hold=Rect.Empty;
            Point grip=new Point();
            double reach=18;
            if (greyActive.Priority==1 && !greyOnMap && threadFeed!=null) {
                foreach (UIElement child in threadFeed.Children) {
                    var card=child as FrameworkElement;
                    var bounds=GreyBounds(card);
                    if (bounds.IsEmpty) continue;
                    bounds.Inflate(reach,16);
                    if (!bounds.Contains(hand)) continue;
                    foreach (var image in GreyMediaPreviews(card)) {
                        var box=GreyMediaBounds(image);
                        Point point;
                        int face;
                        if (TryGreyGrip(hand,box,ref reach,out point,out face)) { wall=image; hold=box; grip=point; side=face; }
                    }
                }
            }
            if (wall==null) {
                foreach (var ledge in greyLedges) {
                    if (ledge.Source==null) continue;
                    var box=GreyBounds(ledge.Source);
                    Point point;
                    int face;
                    if (TryGreyGrip(hand,box,ref reach,out point,out face)) { wall=ledge.Source; hold=box; grip=point; side=face; }
                }
            }
            if (wall==null) return false;
            greyWall=wall;
            greyWallSide=side;
            greyWallOffset=grip.Y-hold.Top;
            greyGripOffset=wall is Image ? new Point(greyX,greyFeet)-grip : new Vector();
            greyPath.Clear();
            greyMove=null;
            greyOn=null;
            greyNext=null;
            StartGreyAct("cling",wall is Image ? GreyGripTime+.26 : GreyRandom(1.4,2.6));
            return HoldGreyWall(0);
        }

        bool TryGreyGrip(Point hand,Rect box,ref double reach,out Point grip,out int side) {
            grip=new Point();
            side=0;
            if (box.IsEmpty || box.Height<24 || hand.Y<box.Top-10 || hand.Y>box.Bottom+16) return false;
            double scale=greyScale.ScaleX;
            double low=Math.Max(box.Top+20*scale,greyStage.Top+GreyFeetOffset());
            double high=Math.Min(box.Bottom+14*scale,greyFloor.Y);
            if (low>high) return false;
            double y=GreyClamp(greyFeet,low,high);
            for (int face=1;face>=-1;face-=2) {
                double distance=Math.Abs(hand.X-(face>0 ? box.Left : box.Right));
                var point=new Point(GreyWallX(box,face),y);
                if (distance>=reach || !GreyWallFits(point)) continue;
                reach=distance;
                grip=point;
                side=face;
            }
            return side!=0;
        }

        double GreyWallX(Rect box,int side) {
            return side>0 ? box.Left-46*greyScale.ScaleX : box.Right-22*greyScale.ScaleX;
        }

        bool GreyWallFits(Point point) {
            return point.X>=greyStage.Left && point.X+GreyWidth()<=greyStage.Right &&
                point.Y-GreyFeetOffset()>=greyStage.Top && point.Y<=greyFloor.Y;
        }

        // Keeps the grip on the same edge while the chat scrolls or the picture reflows.
        bool HoldGreyWall(double time) {
            var media=greyWall as Image;
            var box=media!=null ? GreyMediaBounds(media) : GreyBounds(greyWall);
            if (box.IsEmpty) return false;
            double scale=greyScale.ScaleX;
            var grip=new Point(GreyWallX(box,greyWallSide),box.Top+greyWallOffset);
            if (!GreyWallFits(grip) || grip.Y>box.Bottom+14*scale) return false;
            double remaining=1-GreyClamp(time/GreyGripTime,0,1);
            var pose=grip+greyGripOffset*(remaining*remaining*remaining);
            greyX=pose.X;
            greyFeet=pose.Y;
            greyRight=greyWallSide>0;
            return true;
        }

        // After hanging a moment he scrambles up and over the rim, or lets go where no top will hold him.
        void LeaveGreyWall() {
            var media=greyWall as Image;
            var box=media!=null ? GreyMediaBounds(media) : GreyBounds(greyWall);
            GreyLedge top=null;
            if (media!=null) {
                var ledge=new GreyLedge {Source=media};
                if (TrackGreyLedge(ledge)) top=ledge;
            } else {
                foreach (var ledge in greyLedges) if (ledge.Source==greyWall && TrackGreyLedge(ledge)) { top=ledge; break; }
            }
            if (top==null || box.IsEmpty) { StartGreyAct("land",.3); FallGrey(); return; }
            double scale=greyScale.ScaleX, width=GreyWidth(), rim=top.Y+20*scale;
            greyPath.Clear();
            var here=new Point(greyX,greyFeet);
            var edge=new Point(greyX,Math.Min(greyFeet,rim));
            if (greyFeet>rim+1) {
                var climb=new GreyMove {Kind="climb",From=here,To=edge,Face=greyWallSide,MediaWall=media,MediaBounds=box};
                climb.Length=GreyMoveLength("climb",climb.From,climb.To);
                greyPath.Enqueue(climb);
            }
            double over=GreyClamp(greyWallSide>0 ? box.Left+4 : box.Right-width-4,top.Left,Math.Max(top.Left,top.Right-width));
            var landing=new Point(over,top.Y);
            if (media!=null)
                greyPath.Enqueue(new GreyMove {Kind="pullup",From=edge,To=landing,Onto=top,Face=greyWallSide,MediaWall=media,MediaBounds=box});
            else QueueGrey("jump",edge,landing,top);
            greyNext=greyRandom.NextDouble()<.5 ? "sit" : "groom";
        }

        // The chat scrolled by this many pixels: everything Grey is doing on the messages moves
        // with them at once, so he neither lags behind his bubble nor jumps to catch up.
        void GreyFeedScrolled(double change) {
            if (greyActive==null || greyActive.Priority!=1 || greyOnMap || !greyMotion || greySprite==null || Math.Abs(change)<.01) return;
            if (greyMove!=null) ShiftGreyLeg(greyMove,change);
            foreach (var leg in greyPath) ShiftGreyLeg(leg,change);
            greyScanAt=Math.Min(greyScanAt,greyClock+.15);
            RenderGreyPose(greyTime.Elapsed.TotalSeconds);
        }

        void ShiftGreyLeg(GreyMove leg,double change) {
            if (leg.MediaWall!=null) return; // The current image bounds account for scroll already.
            // Ends that rest on the composer rim stay put; ends on a message or its side move.
            if (Math.Abs(leg.From.Y-greyFloor.Y)>1.5) leg.From=new Point(leg.From.X,leg.From.Y-change);
            if (leg.Onto==null ? Math.Abs(leg.To.Y-greyFloor.Y)>1.5 : leg.Onto.Source!=null) leg.To=new Point(leg.To.X,leg.To.Y-change);
        }

        Point GreyHandPoint(Point point) {
            return new Point(GreyClamp(point.X,greyStage.Left+4,greyStage.Right-4),GreyClamp(point.Y,greyStage.Top+4,greyFloor.Y-4));
        }

        void StepGreyHeld(double dt) {
            double scale=greyScale.ScaleX;
            double grab=greyRight ? GreyCompanionSprite.Scruff.X : 68-GreyCompanionSprite.Scruff.X;
            greyX=greyCarry.X-grab*scale;
            greyFeet=greyCarry.Y+(GreyCompanionSprite.Floor-GreyCompanionSprite.Scruff.Y)*scale;
            if (dt>0) {
                // He swings from the hand like a furry pendulum.
                // His weight lags behind every change of the hand's speed and swings on after it stops.
                var before=greyHandSpeed;
                greyHandSpeed+=((greyCarry-greyCarryLast)/dt-greyHandSpeed)*(1-Math.Exp(-dt*18));
                double side=greyRight ? 1 : -1;
                greySwingSpeed+=GreyClamp((greyHandSpeed.X-before.X)*side,-900,900)*.45;
                double want=GreyClamp(greyHandSpeed.X*side*.03,-20,20);
                int steps=Math.Max(1,(int)Math.Ceiling(dt/.0084));
                double h=dt/steps;
                for (int i=0;i<steps;i++) {
                    greySwingSpeed+=((want-greySwing)*62-greySwingSpeed*3.2)*h;
                    greySwing+=greySwingSpeed*h;
                    if (Math.Abs(greySwing)>44) { greySwing=44*Math.Sign(greySwing); greySwingSpeed*=-.2; }
                }
                greyCarryLast=greyCarry;
            }
            greyActTime+=dt;
            greyHearts=Math.Max(0,greyHearts-dt);
            greyLook+=(0-greyLook)*Math.Min(1,dt*5);
            greyHover=0;
            greyFade=1;
        }

        // Anything in hand or on the floor goes away: surface changes, still mode, a new conversation.
        void GreyDropEverything() {
            bool busy=greyHeld || greyAct=="held" || greyAct=="eat" || greyAct=="beg" || greyAct=="cling";
            greyHeld=greyPressed=false;
            greyHandSnack=greyGoal=null;
            greySnacks.Clear();
            if (greyTreats!=null && greyTreats.Treats.Count>0) { greyTreats.Treats.Clear(); greyTreats.Refresh(); }
            if (busy) { greyNext=null; StartGreyAct("sit",1); }
        }

        // ---- Treats ---------------------------------------------------------------------
        void GreyPullSnack(Point point) {
            var snack=new GreySnack {Hand=true,Art=new GreyTreatLayer.Treat {At=GreyHandPoint(point),Kind=greyRandom.Next(GreyTreatLayer.Kinds)}};
            // A handful at most lies around; the oldest crumbs are swept away.
            for (int i=0;i<greySnacks.Count && greySnacks.Count>=5;i++) {
                var old=greySnacks[i];
                if (old==greyGoal || old.Eaten) continue;
                greySnacks.RemoveAt(i);
                greyTreats.Treats.Remove(old.Art);
                i--;
            }
            greySnacks.Add(snack);
            greyTreats.Treats.Add(snack.Art);
            greyHandSnack=snack;
            greyTreats.Refresh();
        }

        void GreyRemoveSnack(GreySnack snack) {
            greySnacks.Remove(snack);
            greyTreats.Treats.Remove(snack.Art);
            if (greyGoal==snack) greyGoal=null;
            greyTreats.Refresh();
        }

        // Let go: back into the pouch, straight into his mouth, or down onto whatever lies below.
        void GreyDropSnack(GreySnack snack) {
            snack.Hand=false;
            var at=snack.Art.At;
            if (!greyPouch.IsEmpty && greyPouch.Contains(at)) { GreyRemoveSnack(snack); return; }
            if (GreyCanEat() && (at-GreyHead()).Length<GreyWidth()*.42) { GreyStartEating(snack); return; }
            GreyLedge under=null;
            foreach (var ledge in greyLedges)
                if (ledge.Source!=null && ledge.Y>at.Y+2 && ledge.Left-6<=at.X && at.X<=ledge.Right+6 && (under==null || ledge.Y<under.Y)) under=ledge;
            snack.Landed=false;
            snack.Speed=0;
            if (under!=null) {
                snack.Source=under.Source;
                snack.TargetX=GreyClamp(at.X,under.Left+5,under.Right-5);
            } else {
                snack.Source=null;
                snack.TargetX=GreyClamp(at.X,greyFloor.Left+5,greyFloor.Right-5);
            }
        }

        bool GreyCanEat() {
            return !greyHeld && !greyAtDesk && greyFull<4 && greyMove==null && greyPath.Count==0 &&
                (greyAct=="sit" || greyAct=="perk" || greyAct=="groom" || greyAct=="loaf" || greyAct=="beg" || greyAct=="catch" || greyAct=="roll" || greyAct=="land");
        }

        void GreyStartEating(GreySnack snack) {
            greyGoal=snack;
            snack.Hand=false;
            snack.Eaten=true;
            snack.Landed=true;
            double dx=snack.Art.At.X-(greyX+GreyWidth()/2);
            if (Math.Abs(dx)>4) greyRight=dx>0;
            greyNext=null;
            greyPath.Clear();
            greyMove=null;
            greySpeed=0;
            StartGreyAct("eat",1.8);
        }

        void FinishGreyMeal() {
            if (greyGoal!=null) GreyRemoveSnack(greyGoal);
            greyGoal=null;
            greyFull+=1;
            greyHearts=1;
            greyEnergy=GreyClamp(greyEnergy+.08,0,1);
            // A full belly calls for a nap in loaf form; otherwise he licks his chops.
            if (greyFull>=4) StartGreyAct("loaf",GreyRandom(10,18));
            else StartGreyAct("groom",GreyRandom(1.6,2.6));
        }

        void StepGreySnacks(double dt) {
            if (greySnacks.Count==0) return;
            bool changed=false;
            double scale=greyScale.ScaleX;
            for (int i=greySnacks.Count-1;i>=0;i--) {
                var snack=greySnacks[i];
                var at=snack.Art.At;
                if (snack.Hand) continue;
                if (snack.Eaten) {
                    // In his mouth: it follows the munching head and dwindles.
                    var lips=greySprite.Lips;
                    var mouth=new Point(greyX+lips.X*scale,greyFeet-GreyFeetOffset()+lips.Y*scale+2.5);
                    at.X+=(mouth.X-at.X)*Math.Min(1,dt*12);
                    at.Y+=(mouth.Y-at.Y)*Math.Min(1,dt*12);
                    snack.Art.At=at;
                    snack.Art.Fade=greyAct=="eat" ? GreyClamp(1.25-greyActTime/greyActLength,0,1) : 0;
                    changed=true;
                    continue;
                }
                var box=Rect.Empty;
                double land=greyFloor.Y;
                if (snack.Source!=null) {
                    box=GreyBounds(snack.Source);
                    if (box.IsEmpty || box.Top+1>greyFloor.Y || box.Top<greyStage.Top) {
                        // Its bubble scrolled away: it tumbles to the floor.
                        snack.Source=null;
                        snack.Landed=false;
                        snack.TargetX=GreyClamp(at.X,greyFloor.Left+5,greyFloor.Right-5);
                    } else land=box.Top+1;
                }
                double rest=land-4.5;
                if (!snack.Landed) {
                    snack.Speed+=1500*dt;
                    at.Y+=snack.Speed*dt;
                    at.X+=(snack.TargetX-at.X)*Math.Min(1,dt*8);
                    snack.Art.Turn+=dt*260;
                    if (at.Y>=rest) {
                        at.Y=rest;
                        at.X=snack.TargetX;
                        snack.Landed=true;
                        snack.Art.Turn=0;
                        if (snack.Source!=null) snack.Offset=at.X-box.Left;
                    }
                    snack.Art.At=at;
                    changed=true;
                    continue;
                }
                var settled=new Point(snack.Source!=null ? box.Left+snack.Offset : GreyClamp(at.X,greyFloor.Left+5,greyFloor.Right-5),rest);
                if (settled!=at) { snack.Art.At=settled; changed=true; }
                snack.Age+=dt;
                if (snack.Age>45 && snack!=greyGoal) {
                    snack.Art.Fade-=dt;
                    changed=true;
                    if (snack.Art.Fade<=0) GreyRemoveSnack(snack);
                }
            }
            if (changed) greyTreats.Refresh();
        }

        // True while a treat has Grey's attention, so pointer games stay out of the way.
        bool ReactGreyToSnacks(double dt) {
            if (greySnacks.Count==0 || greyAtDesk) return false;
            if (greyAct=="eat") return true;
            if (greyGoal!=null) {
                if (greySnacks.Contains(greyGoal) && (greyMove!=null || greyPath.Count>0)) return true;
                greyGoal=null;
            }
            double width=GreyWidth(), scale=greyScale.ScaleX;
            bool calm=GreyCanEat();
            var hand=greyHandSnack;
            if (hand!=null) {
                if (greyAct=="sleep" && greyFull<4) { greyNext="perk"; StartGreyAct("stretch",1.2); return true; }
                if (!calm) return greyFull<4;
                var head=GreyHead();
                var at=hand.Art.At;
                double dx=at.X-head.X, dy=at.Y-head.Y;
                if (Math.Abs(dx)>12 && greyClock>=greyTurnReady && (dx>0)!=greyRight) { greyRight=dx>0; greyTurnReady=greyClock+.5; }
                if (Math.Sqrt(dx*dx+dy*dy)<width*.4) {
                    // Close enough: he takes it straight from the hand.
                    greyHandSnack=null;
                    GreyStartEating(hand);
                    return true;
                }
                if (Math.Abs(dx)<width*.9 && dy<-8 && dy>-170) {
                    if (greyAct!="beg") StartGreyAct("beg",1.2);
                    else greyActLength=Math.Max(greyActLength,greyActTime+.5);
                } else if (greyClock>=greyFollowReady && Math.Abs(dy)<190 && Math.Abs(dx)>width*.6) {
                    // He trots along his ledge to stay under the treat.
                    greyFollowReady=greyClock+.7;
                    var on=greyOn ?? greyFloor;
                    double x=GreyClamp(at.X-width/2,on.Left,on.Right-width);
                    if (Math.Abs(x-greyX)>12 && GoGrey(on,x,"walk")) greyNext="sit";
                }
                return true;
            }
            if (greyFull>=4) return false;
            GreySnack best=null;
            double nearest=Double.MaxValue;
            foreach (var snack in greySnacks) {
                if (!snack.Landed || snack.Skip || snack.Eaten || snack.Art.Fade<1) continue;
                double distance=Math.Abs(snack.Art.At.X-(greyX+width/2))+Math.Abs(snack.Art.At.Y-greyFeet);
                if (distance<nearest) { nearest=distance; best=snack; }
            }
            if (best==null) return false;
            if (greyAct=="sleep") { greyNext="perk"; StartGreyAct("stretch",1.2); return true; }
            if (!calm) return false;
            GreyLedge ledge=greyFloor;
            if (best.Source!=null) {
                ledge=null;
                foreach (var known in greyLedges) if (known.Source==best.Source) { ledge=known; break; }
            }
            if (ledge!=null) {
                bool fromLeft=greyX+width/2<=best.Art.At.X;
                // In the eating pose his mouth is about 52 art units from the sprite's back edge.
                double x=GreyClamp(best.Art.At.X-(fromLeft ? 52 : 16)*scale,ledge.Left,ledge.Right-width);
                var on=greyOn ?? greyFloor;
                if ((on==ledge || on.Source!=null && on.Source==ledge.Source) && Math.Abs(x-greyX)<2) { GreyStartEating(best); return true; }
                if (GoGrey(ledge,x,"run")) { greyGoal=best; greyNext="eat"; return true; }
            }
            // Out of reach up there: it gets nudged off and falls to the floor.
            if (best.Source!=null) {
                best.Source=null;
                best.Landed=false;
                best.Speed=0;
                best.TargetX=GreyClamp(best.Art.At.X,greyFloor.Left+5,greyFloor.Right-5);
                return true;
            }
            best.Skip=true;
            return false;
        }

        // The pouch stands on the composer's rim at a free end of the floor, never over a message.
        void UpdateGreyPouch(double dt) {
            bool show=greyActive.Priority==1 && !greyOnMap && !greyShelf.IsEmpty && greyFloorOpen &&
                greyFloor.Right-greyFloor.Left>GreyWidth()*1.5;
            var pouch=Rect.Empty;
            if (show) {
                double edge=Math.Min(greyStage.Right-2,greyShelf.Right-12);
                bool rightFree=greyFloor.Right>=edge-1, leftFree=greyFloor.Left<=Math.Max(greyStage.Left+2,greyShelf.Left+12)+1;
                double x=rightFree || !leftFree ? greyFloor.Right-15 : greyFloor.Left+15;
                pouch=new Rect(x-GreyTreatLayer.PouchSize.Width/2,greyFloor.Y+1-GreyTreatLayer.PouchSize.Height,GreyTreatLayer.PouchSize.Width,GreyTreatLayer.PouchSize.Height);
            }
            double lift=0;
            if (show && greyHandSnack==null && !greyHeld) {
                var near=pouch;
                near.Inflate(5,5);
                if (greyPointerIn && near.Contains(greyPointer)) lift=1;
            }
            double eased=greyPouchLift+(lift-greyPouchLift)*Math.Min(1,dt*10);
            if (Math.Abs(eased-lift)<.02) eased=lift;
            var at=show ? new Point(pouch.Left+pouch.Width/2,pouch.Bottom) : new Point();
            if (pouch!=greyPouch || eased!=greyPouchLift || greyTreats.PouchShown!=show) {
                greyPouch=pouch;
                greyPouchLift=eased;
                greyTreats.PouchShown=show;
                greyTreats.PouchAt=at;
                greyTreats.PouchLift=eased;
                greyTreats.Refresh();
            }
        }
        void GreyPoseNow(out string pose,out double phase) {
            var move=greyMove;
            if (move!=null) {
                double a=Math.Min(1,move.Time/move.Length);
                double distance=Math.Abs(move.To.X-move.From.X)+Math.Abs(move.To.Y-move.From.Y);
                switch (move.Kind) {
                    case "jump":
                        // The leap that grabs a bubble's side goes up paws first, already upright.
                        if (move.Face!=0) { pose="climb"; phase=.5; return; }
                        pose="jump"; phase=a; return;
                    case "toss":
                    case "fall": pose="fall"; phase=(move.Time*2.2)%1; return;
                    case "climb": pose="climb"; phase=(GreyTravel(a)*distance/(18*greyScale.ScaleX))%1; return;
                    case "pullup": pose="pullup"; phase=a*a*(3-2*a); return;
                    default:
                        pose=move.Kind;
                        phase=greyGait%1;
                        return;
                }
            }
            double t=greyActTime, length=greyActLength;
            switch (greyAct) {
                case "land": pose="jump"; phase=.82+.18*Math.Min(1,t/length); return;
                case "stretch": pose="stretch"; phase=Math.Min(1,t/length); return;
                case "swat": pose="swat"; phase=Math.Min(1,t/length); return;
                case "catch": pose="catch"; phase=(t/1.8)%1; return;
                case "groom": pose="groom"; phase=(t/1.7)%1; return;
                case "sleep": pose="sleep"; phase=(t/4.2)%1; return;
                case "loaf": pose="rest"; phase=(t/3.4)%1; return;
                case "perk": pose="perk"; phase=Math.Min(1,t/length); return;
                case "emerge":
                    if (greyEntry=="clamber") { pose="clamber"; phase=Math.Min(1,t/length); }
                    else if (greyEntry=="walk") { pose="walk"; phase=(Math.Abs(greyEntryRun-GreyEntryShift().X)/(25*greyScale.ScaleX))%1; }
                    else if (t<GreyCrouch) { pose="perk"; phase=0; }
                    else { pose="jump"; phase=.2+.6*GreyClamp((t-GreyCrouch)/(length-GreyCrouch),0,1); }
                    return;
                case "peek": pose="perk"; phase=0; return;
                case "eat": pose="eat"; phase=(t/1.3)%1; return;
                case "beg": pose="beg"; phase=(t/.7)%1; return;
                case "wiggle": pose="wiggle"; phase=(t/1.1)%1; return;
                case "roll": pose="roll"; phase=(t/1.7)%1; return;
                case "cling":
                    pose=greyWall is Image && t<GreyGripTime ? "grip" : "climb";
                    phase=pose=="grip" ? 1-Math.Pow(1-t/GreyGripTime,3) : .5;
                    return;
                case "held": pose="held"; phase=GreyClamp(.5+greySwing/96,0,1); return;
                case "desk": pose="rest"; phase=.5; return;
                default: pose="sit"; phase=(t/3)%1; return;
            }
        }
    }
}
