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
            layer.SizeChanged+=delegate { if (greyActive==surface) RenderGreyPose(greyTime.Elapsed.TotalSeconds); };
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

        static double GreyTravel(double phase) {
            // Short acceleration and braking zones, with a steady pace between them.
            const double ramp=.12;
            if (phase<ramp) return phase*phase/(2*ramp*(1-ramp));
            if (phase>1-ramp) return 1-GreyTravel(1-phase);
            return (phase-ramp/2)/(1-ramp);
        }

        void RenderGreyPose(double seconds) {
            if (greyActive==null) return;
            var layer=greyActive.Layer;
            double scale=greyActive.Priority==1 ? .90 : .70;
            greyScale.ScaleX=greyScale.ScaleY=scale;
            double width=68*scale,height=54*scale;
            double maxX=Math.Max(0,layer.ActualWidth-width-3),maxY=Math.Max(0,layer.ActualHeight-height-3);
            bool onMap=greyActive.Priority==1 && officeMap!=null && officeMap.IsVisible && greyHomePortrait!=null;
            // In a conversation the message pane is the stage. Its header, composer,
            // navigation rail and attachment controls all lie outside these bounds.
            Rect stage=new Rect(0,0,layer.ActualWidth,layer.ActualHeight);
            FrameworkElement viewport=onMap ? (FrameworkElement)officeMap : threadLayers;
            if (greyActive.Priority==1 && viewport!=null && viewport.IsVisible && viewport.ActualWidth>width) {
                var start=viewport.TranslatePoint(new Point(),layer);
                stage.Intersect(new Rect(start,viewport.RenderSize));
                if (stage.IsEmpty) stage=new Rect(layer.RenderSize);
            }
            double top=Math.Max(0,Math.Min(maxY,stage.Top+3));
            double side=Math.Max(0,Math.Min(maxX,stage.Right-width-5));
            double span=Math.Max(0,Math.Min(175,(stage.Width-width)*.55));
            var upper=new Point(side,top);
            var perch=new Point(Math.Max(0,side-span),top);
            var edge=new Point(side,Math.Min(maxY,top+Math.Min(135,Math.Max(0,stage.Height-height-6))));
            var home=new Point(Math.Max(0,side-span*.8),edge.Y);
            bool deskInView=false;
            if (onMap && greyHomePortrait.ActualWidth>0) {
                var center=greyHomePortrait.TranslatePoint(new Point(greyHomePortrait.ActualWidth/2,greyHomePortrait.ActualHeight/2),layer);
                var inMap=layer.TranslatePoint(center,officeMap);
                deskInView=new Rect(officeMap.RenderSize).Contains(inMap);
                if (deskInView) {
                    home=new Point(Math.Max(0,Math.Min(maxX,center.X-width/2)),Math.Max(0,Math.Min(maxY,center.Y-height/2)));
                    edge.Y=home.Y;
                }
            }
            double t=greyMotion ? seconds%60 : 0;
            bool atDesk=deskInView && t<8;
            if (greyHomePortrait!=null) greyHomePortrait.Visibility=atDesk || greyActive.Priority==1 && !onMap ? Visibility.Visible : Visibility.Hidden;
            greySprite.Visibility=atDesk ? Visibility.Hidden : Visibility.Visible;
            Point from=home,to=home;
            string action;
            double phase;
            bool right=true;
            if (t<8) { action="rest"; phase=t/8; }
            else if (t<15) {action="walk"; to=edge; right=edge.X>=home.X; phase=(t-8)/7;}
            else if (t<19) {action="climb"; from=edge; to=upper; phase=(t-15)/4;}
            else if (t<22) {action="catch"; from=to=upper; right=false; phase=(t-19)/3;}
            else if (t<27) {action="walk"; from=upper; to=perch; right=false; phase=(t-22)/5;}
            else if (t<30) {action="rest"; from=to=perch; right=false; phase=(t-27)/3;}
            else if (t<44) {action="sleep"; from=to=perch; right=false; phase=(t-30)/14;}
            else if (t<49) {action="walk"; from=perch; to=upper; phase=(t-44)/5;}
            else if (t<53) {action="climb"; from=upper; to=edge; phase=(t-49)/4;}
            else {action="walk"; from=edge; to=home; right=home.X>=edge.X; phase=(t-53)/7;}
            double amount=GreyTravel(phase);
            greyPosition.X=from.X+(to.X-from.X)*amount;
            greyPosition.Y=from.Y+(to.Y-from.Y)*amount;
            if (!atDesk) {
                // The feet cycle with distance travelled, including during acceleration.
                double posePhase=phase;
                if (action=="walk" || action=="climb") {
                    double stride=scale*(action=="walk" ? 25 : 18);
                    posePhase=(amount*(to-from).Length/stride)%1;
                }
                greySprite.Pose(action,posePhase,right);
                var pointer=Mouse.GetPosition(layer);
                var nearby=new Rect(greyPosition.X-8,greyPosition.Y-8,width+16,height+16);
                greySprite.Opacity=nearby.Contains(pointer) ? .3 : 1;
            }
            var interval=TimeSpan.FromMilliseconds(atDesk || action=="sleep" || action=="rest" ? 120 : 40);
            if (greyTimer.Interval!=interval) greyTimer.Interval=interval;
        }
    }
}
