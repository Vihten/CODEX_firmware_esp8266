using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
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
        }
        sealed class GreyMove {
            public string Kind;
            public Point From, To;
            public double Length, Time;
            public GreyLedge Onto;
            public int Face; // climbing: +1 faces right, -1 faces left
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
            layer.SizeChanged+=delegate { if (greyActive==surface) { greyScanAt=-1; RenderGreyPose(greyTime.Elapsed.TotalSeconds); } };
            host.Children.Add(layer);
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
                if (greyActive!=null) greyActive.Layer.Children.Remove(greySprite);
                greyActive=best;
                greyPlaced=false;
                if (best!=null) {
                    if (greySprite==null) {
                        var transform=new TransformGroup();
                        transform.Children.Add(greyScale);
                        transform.Children.Add(greyPosition);
                        greySprite=new GreyCompanionSprite {Width=68,Height=54,Focusable=false,IsHitTestVisible=false,RenderTransform=transform};
                        greyTimer=new DispatcherTimer(DispatcherPriority.Background);
                        greyTimer.Tick+=delegate {RenderGreyPose(greyTime.Elapsed.TotalSeconds);};
                    }
                    best.Layer.Children.Add(greySprite);
                }
            }
            greyMotion=best!=null && Motion.Enabled;
            if (greyMotion) greyTime.Start(); else greyTime.Stop();
            if (best!=null) RenderGreyPose(greyTime.Elapsed.TotalSeconds);
            else if (greyHomePortrait!=null) greyHomePortrait.Visibility=Visibility.Visible;
            if (greyTimer!=null) greyTimer.IsEnabled=greyMotion;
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
            if (wasMap!=greyOnMap) greyPlaced=false;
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
                    var center=greyHomePortrait.TranslatePoint(new Point(greyHomePortrait.ActualWidth/2,greyHomePortrait.ActualHeight*.62),layer);
                    greyDeskInView=new Rect(officeMap.RenderSize).Contains(layer.TranslatePoint(center,officeMap));
                    greyHome=new Point(GreyClamp(center.X-width/2,stage.Left,stage.Right-width),GreyClamp(center.Y+feet*.35,stage.Top+feet,greyFloor.Y));
                } catch (InvalidOperationException) {}
            }
            if (!greyMotion) {
                // The still pose is a fixed function of the stage, so reduced motion never drifts.
                greyAtDesk=greyDeskInView;
                greyX=GreyClamp(stage.Right-width-8,stage.Left,stage.Right-width);
                greyFeet=greyFloor.Y;
                greyPlaced=false;
                greyFade=1;
                ApplyGreyFrame("rest",.5,false,0,0,0);
                return;
            }
            double dt=greyLast<0 ? 0 : GreyClamp(seconds-greyLast,0,.1);
            greyLast=seconds;
            greyClock+=dt;
            if (!greyPlaced) PlaceGrey();
            if (greyScanAt<0 || greyClock>=greyScanAt) ScanGreyLedges();
            ReadGreyPointer(dt);
            StepGrey(dt);
            greyX=GreyClamp(greyX,stage.Left,stage.Right-width);
            greyFeet=GreyClamp(greyFeet,stage.Top+feet,greyFloor.Y);
            greyRelX=stage.Width>width ? (greyX-stage.Left)/(stage.Width-width) : .5;
            string pose; double phase;
            GreyPoseNow(out pose,out phase);
            ApplyGreyFrame(pose,phase,greyRight,greyLook,greyHearts,greyClock);
            bool busy=greyMove!=null || greyAct=="swat" || greyAct=="stretch" || greyAct=="catch" || greyAct=="land" || greyHearts>0 || greyPointerIn;
            double ms=greyAtDesk ? 250 : busy ? 40 : greyAct=="sleep" || greyAct=="loaf" ? 110 : 66;
            // A chat left in the background still lives, just at a calmer frame rate.
            if (!greyActive.Owner.IsActive && !greyPointerIn) ms=Math.Max(ms,greyMove!=null ? 66 : 125);
            var interval=TimeSpan.FromMilliseconds(ms);
            if (greyTimer.Interval!=interval) greyTimer.Interval=interval;
        }

        void ApplyGreyFrame(string pose,double phase,bool right,double look,double hearts,double clock) {
            var feet=GreyFeetOffset();
            greyPosition.X=greyX;
            greyPosition.Y=greyFeet-feet;
            if (greyHomePortrait!=null)
                greyHomePortrait.Visibility=greyAtDesk || greyActive.Priority==1 && !greyOnMap ? Visibility.Visible : Visibility.Hidden;
            greySprite.Visibility=greyAtDesk ? Visibility.Hidden : Visibility.Visible;
            if (greyAtDesk) return;
            greySprite.Pose(pose,phase,right,look,hearts,clock);
            greySprite.Opacity=greyFade;
            if (greyMotion && greyMove==null && greyAct=="emerge") {
                // Rising from behind the element: everything below its top edge stays hidden.
                double a=Math.Min(1,greyActTime/greyActLength), eased=1-(1-a)*(1-a)*(1-a);
                double sink=(1-eased)*GreyHeight();
                greyPosition.Y+=sink;
                greySprite.Clip=new RectangleGeometry(new Rect(-40,-60,150,60+GreyCompanionSprite.Floor-sink/greyScale.ScaleX+1));
            } else if (greySprite.Clip!=null) greySprite.Clip=null;
        }

        void PlaceGrey() {
            greyPlaced=true;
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
            foreach (var ledge in greyLedges) if (ledge.Source!=null) perches.Add(ledge);
            perches.Sort((a,b)=>b.Y.CompareTo(a.Y));
            if (perches.Count>0) {
                var perch=perches[Math.Min(perches.Count-1,(int)Math.Floor(Math.Pow(greyRandom.NextDouble(),2)*Math.Min(4,perches.Count)))];
                greyOn=perch;
                greyFeet=perch.Y;
                greyX=GreyRandom(perch.Left,Math.Max(perch.Left,perch.Right-width));
                greyRight=greyX+width/2<(greyStage.Left+greyStage.Right)/2;
                StartGreyAct("emerge",.9);
                greyNext="perk";
                return;
            }
            greyOn=greyFloor;
            greyFeet=greyFloor.Y;
            greyX=GreyClamp(greyStage.Left+GreyClamp(greyRelX,0,1)*Math.Max(0,greyStage.Width-width),greyFloor.Left,greyFloor.Right-width);
            StartGreyAct("emerge",.9);
            greyNext="perk";
        }

        // A conversation switch: Grey reappears from one of the new conversation's messages.
        void GreyEnterThread() {
            if (greyActive==null || greyActive.Priority!=1) return;
            greyPlaced=false;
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
                if (box.IsEmpty || box.Width<width*.9 || box.Height<14) continue;
                if (box.Width*box.Height>stage.Width*stage.Height*.55) continue;
                boxes.Add(new KeyValuePair<FrameworkElement,Rect>(element,box));
                if (boxes.Count>160) break;
            }
            // The floor runs only where no bubble reaches down to it, so Grey never sits on the newest message.
            greyFloor.Left=greyShelf.IsEmpty ? stage.Left+2 : Math.Max(stage.Left+2,greyShelf.Left+12);
            greyFloor.Right=greyShelf.IsEmpty ? stage.Right-2 : Math.Min(stage.Right-2,greyShelf.Right-12);
            var clear=GreyClearSpan(boxes,null,greyFloor.Left,greyFloor.Right,greyFloor.Y-feet,greyFloor.Y+GreyHeight()-feet);
            if (clear.Value-clear.Key>=width*1.2) { greyFloor.Left=clear.Key; greyFloor.Right=clear.Value; }
            greyLedges.Clear();
            greyLedges.Add(greyFloor);
            foreach (var pair in boxes) {
                var box=pair.Value;
                double y=box.Top+1;
                if (y-feet<stage.Top+2 || y>greyFloor.Y-10) continue;
                double left=Math.Max(box.Left+2,stage.Left+2), right=Math.Min(box.Right-2,stage.Right-2);
                if (right-left<width*.8) continue;
                // Grey's headroom must be clear: a bubble right above on the same side would be covered.
                var span=GreyClearSpan(boxes,pair.Key,left,right,y-feet,y-1);
                if (span.Value-span.Key<width*.95) continue;
                left=span.Key; right=span.Value;
                GreyLedge twin=null;
                foreach (var known in greyLedges)
                    if (known!=greyFloor && Math.Abs(known.Y-y)<6 && known.Left<right && left<known.Right) { twin=known; break; }
                if (twin!=null) {
                    if (right-left>twin.Right-twin.Left) { twin.Source=pair.Key; twin.Left=left; twin.Right=right; twin.Y=y; twin.InsetLeft=left-box.Left; twin.InsetRight=box.Right-right; }
                    continue;
                }
                greyLedges.Add(new GreyLedge {Source=pair.Key,Left=left,Right=right,Y=y,InsetLeft=left-box.Left,InsetRight=box.Right-right});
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
            var box=GreyBounds(ledge.Source);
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
            // Under the pointer Grey turns see-through so text stays readable, unless he is being petted.
            double fade=greyPointerIn && near.Contains(greyPointer) ? (greyHearts>.3 ? .8 : .35) : 1;
            greyFade+=(fade-greyFade)*Math.Min(1,dt*9);
        }

        Point GreyHead() {
            double width=GreyWidth(), feet=GreyFeetOffset();
            return new Point(greyX+(greyRight ? width*.7 : width*.3),greyFeet-feet*.62);
        }

        bool GreyIdle() {
            return greyMove==null && (greyAct=="sit" || greyAct=="perk" || greyAct=="groom" || greyAct=="loaf");
        }

        void StartGreyAct(string act,double length) {
            greyAct=act;
            greyActTime=0;
            greyActLength=Math.Max(.1,length);
        }

        void StepGrey(double dt) {
            double width=GreyWidth();
            bool asleep=greyAct=="sleep";
            greyEnergy=GreyClamp(greyEnergy+dt*(asleep ? .03 : greyAct=="loaf" ? .008 : greyMove!=null ? -.012 : -.004),0,1);
            if (greyMove==null && greyPath.Count==0) {
                // The bubble may have scrolled away or shrunk under Grey's feet.
                if (!TrackGreyLedge(greyOn)) FallGrey();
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
            if (greyNoticePending) ReactGreyToMessage();
            ReactGreyToPointer(dt);
            if (greyMove!=null || greyPath.Count>0) { AdvanceGreyMove(dt); }
            else {
                greyActTime+=dt;
                if (greyActTime>=greyActLength) FinishGreyAct();
            }
            // The head follows the pointer when it is near, the composer while typing,
            // and otherwise glances around now and then.
            var head=GreyHead();
            if (greyPointerIn && (greyPointer-head).Length<260 && !asleep) {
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
            if ((greyAct=="sleep" || greyAct=="loaf") && greyRandom.NextDouble()<.7) { StartGreyAct("stretch",1.6); return; }
            if (next=="swat") { greySwatReady=greyClock+.8; StartGreyAct("swat",.5); greyNext="sit"; return; }
            if (next=="desk") { greyAtDesk=true; StartGreyAct("desk",GreyRandom(10,24)); return; }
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
                options.Add(new KeyValuePair<string,double>("climb",6+14*greyEnergy));
            }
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
                    case "wander": if (WanderGrey(false)) return; break;
                    case "explore": if (ExploreGrey()) return; break;
                    case "climb": if (ClimbGrey()) return; break;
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
            foreach (var ledge in greyLedges) if (ledge!=greyOn && Math.Abs(ledge.Y-greyFeet)<=135) options.Add(ledge);
            // Rarely, a long climb up the wall from the floor or a drop down from a bubble.
            if (options.Count==0 || greyRandom.NextDouble()<.18) {
                foreach (var ledge in greyLedges) if (ledge!=greyOn && !options.Contains(ledge)) options.Add(ledge);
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
                case "jump": length=.5+distance/520; break;
                case "fall": length=.2+Math.Sqrt(2*Math.Max(1,to.Y-from.Y)/1500); break;
                case "climb": length=distance/38; break;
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
                // A tall bubble right beside him is often climbed up its side instead of leapt onto.
                if (rise>70 && rise<=135 && greyRandom.NextDouble()<.45 && PlanGreyClimb(current,target,x,gait)) {
                } else if (Math.Abs(rise)<=135) {
                    double take=GreyClamp(x,current.Left,current.Right-width);
                    double land=GreyClamp(take,target.Left,target.Right-width);
                    if (Math.Abs(land-take)>150) take=GreyClamp(land,current.Left,current.Right-width);
                    if (Math.Abs(land-take)>150) return false;
                    QueueGrey(gait,here,new Point(take,current.Y),current);
                    QueueGrey("jump",new Point(take,current.Y),new Point(land,target.Y),target);
                    QueueGrey(gait,new Point(land,target.Y),new Point(x,target.Y),target);
                } else if (rise<0) {
                    // Far below: walk to the nearer end and drop down.
                    double middle=greyX+width/2;
                    bool leftEnd=x+width/2<middle ? true : x+width/2>middle ? false : greyRandom.NextDouble()<.5;
                    double edge=leftEnd ? current.Left-width*.45 : current.Right-width*.55;
                    edge=GreyClamp(edge,greyStage.Left,greyStage.Right-width);
                    double land=GreyClamp(edge+(leftEnd ? -width*.2 : width*.2),target.Left,target.Right-width);
                    QueueGrey(gait,here,new Point(edge,current.Y),current);
                    QueueGrey("fall",new Point(edge,current.Y),new Point(land,target.Y),target);
                    QueueGrey(gait,new Point(land,target.Y),new Point(x,target.Y),target);
                } else if (!PlanGreyClimb(current,target,x,gait)) return false;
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

        // Up the side of the target bubble itself, from a spot on Grey's ledge right beside it,
        // then over the rim onto its top. There is no climbing on thin air or the window frame.
        bool PlanGreyClimb(GreyLedge current,GreyLedge target,double x,string gait) {
            double width=GreyWidth(), rise=current.Y-target.Y;
            if (rise<40 || target.Source==null) return false;
            var box=GreyBounds(target.Source);
            if (box.IsEmpty) return false;
            // Upright, Grey's body is a narrow column (art x 24..44) that should hug the bubble's side;
            // his middle must still stand on the current ledge, which stops short of the bubble above.
            double scale=greyScale.ScaleX;
            double low=Math.Max(current.Left-width/2,greyStage.Left), high=Math.Min(current.Right-width/2,greyStage.Right-width);
            double fromLeft=box.Left-44*scale, fromRight=box.Right-24*scale;
            bool leftOk=fromLeft>=low-2 && fromLeft<=high+2, rightOk=fromRight>=low-2 && fromRight<=high+2;
            if (!leftOk && !rightOk) return false;
            bool useLeft=leftOk && (!rightOk || Math.Abs(fromLeft-greyX)<=Math.Abs(fromRight-greyX));
            double foot=GreyClamp(useLeft ? fromLeft : fromRight,low,high);
            double land=GreyClamp(useLeft ? box.Left+4 : box.Right-width-4,target.Left,target.Right-width);
            double top=target.Y-Math.Min(14,rise*.2);
            greyPath.Clear();
            QueueGrey(gait,new Point(greyX,greyFeet),new Point(foot,current.Y),current);
            QueueGrey("climb",new Point(foot,current.Y),new Point(foot,top),null);
            if (greyPath.Count>0) {
                foreach (var leg in greyPath) if (leg.Kind=="climb") leg.Face=useLeft ? 1 : -1;
            }
            QueueGrey("jump",new Point(foot,top),new Point(land,target.Y),target);
            QueueGrey(gait,new Point(land,target.Y),new Point(x,target.Y),target);
            return greyPath.Count>0;
        }

        bool ClimbGrey() {
            var current=greyOn ?? greyFloor;
            var options=new List<GreyLedge>();
            foreach (var ledge in greyLedges) if (ledge!=current && current.Y-ledge.Y>60) options.Add(ledge);
            double width=GreyWidth();
            while (options.Count>0) {
                var target=options[greyRandom.Next(options.Count)];
                options.Remove(target);
                if (PlanGreyClimb(current,target,GreyRandom(target.Left,Math.Max(target.Left,target.Right-width)),"walk")) {
                    greyMove=null;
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
            QueueGrey("fall",here,new Point(greyX,below.Y),below);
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
                greyOn=greyMove.Kind=="climb" || greyMove.Kind=="jump" || greyMove.Kind=="fall" ? null : greyMove.Onto;
                fresh=true;
            }
            var move=greyMove;
            if (move.Onto!=null && move.Onto!=greyFloor && move.Onto.Source!=null) {
                if (TrackGreyLedge(move.Onto)) move.To=new Point(GreyClamp(move.To.X,move.Onto.Left,move.Onto.Right-GreyWidth()),move.Onto.Y);
                else if (move.Kind!="fall") { FallGrey(); return; }
            } else if (move.Onto==greyFloor) move.To=new Point(move.To.X,greyFloor.Y);
            if (fresh) move.Length=GreyMoveLength(move.Kind,move.From,move.To);
            move.Time+=dt;
            double a=Math.Min(1,move.Time/move.Length);
            switch (move.Kind) {
                case "jump": {
                    double air=GreyClamp((a-.18)/.64,0,1);
                    double arc=16+Math.Max(0,move.From.Y-move.To.Y)*.45;
                    greyX=move.From.X+(move.To.X-move.From.X)*air;
                    greyFeet=move.From.Y+(move.To.Y-move.From.Y)*air-arc*4*air*(1-air);
                    break;
                }
                case "fall":
                    greyX=move.From.X+(move.To.X-move.From.X)*a;
                    greyFeet=move.From.Y+(move.To.Y-move.From.Y)*a*a;
                    break;
                default: {
                    double eased=GreyTravel(a);
                    greyX=move.From.X+(move.To.X-move.From.X)*eased;
                    greyFeet=move.From.Y+(move.To.Y-move.From.Y)*eased;
                    break;
                }
            }
            if (Math.Abs(move.To.X-move.From.X)>2) greyRight=move.To.X>move.From.X;
            if (move.Kind=="climb") greyRight=move.Face!=0 ? move.Face>0 : greyX+GreyWidth()/2>(greyStage.Left+greyStage.Right)/2;
            if (a<1) return;
            greyX=move.To.X;
            greyFeet=move.To.Y;
            greyOn=move.Onto;
            greyMove=null;
            if (greyPath.Count>0) return;
            if (greyOn==null) greyOn=greyFloor;
            string next=greyNext;
            greyNext=null;
            if (move.Kind=="fall" || move.Kind=="jump") { greyNext=next=="land" ? null : next; StartGreyAct("land",.3); return; }
            if (next=="desk") { greyAtDesk=true; StartGreyAct("desk",GreyRandom(10,24)); return; }
            if (next=="swat") { greySwatReady=greyClock+.8; StartGreyAct("swat",.5); greyNext="sit"; return; }
            if (next!=null && next!="land") { StartGreyAct(next,next=="perk" ? GreyRandom(1.6,2.8) : next=="loaf" ? GreyRandom(6,14) : GreyRandom(2.5,6)); return; }
            ChooseGreyAct();
        }

        void GreyPoseNow(out string pose,out double phase) {
            var move=greyMove;
            if (move!=null) {
                double a=Math.Min(1,move.Time/move.Length);
                double distance=Math.Abs(move.To.X-move.From.X)+Math.Abs(move.To.Y-move.From.Y);
                switch (move.Kind) {
                    case "jump": pose="jump"; phase=a; return;
                    case "fall": pose="fall"; phase=(move.Time*2.2)%1; return;
                    case "climb": pose="climb"; phase=(GreyTravel(a)*distance/(18*greyScale.ScaleX))%1; return;
                    default:
                        pose=move.Kind;
                        phase=(GreyTravel(a)*distance/((move.Kind=="run" ? 34 : 25)*greyScale.ScaleX))%1;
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
                case "emerge": pose="sit"; phase=0; return;
                case "desk": pose="rest"; phase=.5; return;
                default: pose="sit"; phase=(t/3)%1; return;
            }
        }
    }
}
