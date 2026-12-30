using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace OfficeChat {
    partial class ChatApp {
        sealed partial class EdgeWave {
            // The lens follows the drag. Only the artwork moves, never the OLE target.
            public sealed class Shelf : DropLight {
                sealed class Item {
                    public Border Tile,Disc,Check;
                    public TextBlock Label;
                    public readonly MatrixTransform Face=new MatrixTransform();
                    public readonly MatrixTransform Caption=new MatrixTransform();
                    public double From,Weight,Goal;
                    public bool Self;
                }
                static readonly Brush glass=Freeze(new LinearGradientBrush(Rgba(0xf80e547e),Rgba(0xfa03223f),90));
                static readonly Brush idle=Freeze(new LinearGradientBrush(Rgba(0xff37759a),Rgba(0xff0a3354),90) {
                    GradientStops={new GradientStop(Rgba(0xff113e60),.59),new GradientStop(Rgba(0xff246086),.97)}});
                static readonly Brush lit=Freeze(new LinearGradientBrush(Rgba(0xffa3faff),Rgba(0xff0088c9),90) {
                    GradientStops={new GradientStop(Rgba(0xff39d5ff),.52)}});
                static readonly Brush accent=Freeze(new SolidColorBrush(Rgba(0xff85f2ff)));
                static readonly Brush border=Freeze(new SolidColorBrush(Rgba(0x99aedcf8)));
                static readonly Brush deep=Freeze(new SolidColorBrush(Rgba(0xff034970)));
                static readonly Brush gloss=Freeze(new LinearGradientBrush(Rgba(0x55ffffff),Rgba(0x00ffffff),90));
                static readonly Pen seam=Freeze(new Pen(accent,1));
                static readonly Brush hit=Freeze(new SolidColorBrush(Rgba(0x01000000)));
                static readonly Brush pool=Halo(0x90014272);
                static readonly Brush aura=Halo(0xb326dfff);
                static readonly Pen trace=Freeze(new Pen(new SolidColorBrush(Rgba(0x8866e7ff)),.85));
                readonly List<Item> items=new List<Item>();
                readonly Stopwatch transition=new Stopwatch();
                Item focus;
                int index=-1;
                bool narrow,compact,expanded,contrast,shapeDirty;
                bool hasLight;
                ShelfBackdrop sky;
                Brush ends;
                double[] centers;
                Point light,fromLight;
                StreamGeometry outline;
                Size measured;

                public void Reset(bool twoRows,bool shortScreen) {
                    Stop();
                    transition.Reset();
                    items.Clear();
                    focus=null;index=-1;hasLight=false;sky=null;
                    narrow=twoRows;compact=shortScreen;expanded=false;
                    contrast=SystemParameters.HighContrast;
                    outline=null;
                    InvalidateVisual();
                }

                protected override double MinimumFrame {get {return transition.IsRunning ? 0 : base.MinimumFrame;}}
                double Top {get{return compact ? 6 : narrow ? 9 : 72;}}
                double Diameter {get{return compact ? 40 : 48;}}
                double Lift {get{return compact ? 1 : narrow ? 2 : 37;}}
                double Growth {get{return compact ? .14 : narrow ? .22 : .38;}}
                Brush Ink {get{return contrast ? SystemColors.WindowTextBrush : Brushes.White;}}

                public void Add(Border tile,FrameworkElement avatar,string name,bool self) {
                    var item=new Item {Tile=tile,Self=self};
                    items.Add(item);
                    bool offline=!tile.IsEnabled && !self;
                    var stack=new StackPanel {IsHitTestVisible=false,VerticalAlignment=VerticalAlignment.Top,
                        Margin=new Thickness(0,Top,0,0)};
                    tile.Child=stack;
                    var face=new Grid {Width=Diameter,Height=Diameter,RenderTransformOrigin=new Point(.5,.5),
                        RenderTransform=item.Face,Opacity=offline && !contrast ? .45 : 1};
                    stack.Children.Add(face);
                    face.Children.Add(item.Disc=new Border {CornerRadius=new CornerRadius(Diameter/2),
                        Background=contrast ? SystemColors.WindowBrush : idle,BorderThickness=new Thickness(1),
                        BorderBrush=contrast ? Ink : self ? accent : border});
                    if(!contrast) face.Children.Add(new Border {Background=gloss,Margin=new Thickness(5,3,5,Diameter*.49),
                        CornerRadius=new CornerRadius(20)});
                    face.Children.Add(avatar);
                    var check=ComposerIcon(MaterialIcons.Check,10);
                    check.Stroke=contrast ? SystemColors.HighlightTextBrush : Brushes.White;
                    face.Children.Add(item.Check=new Border {Width=15,Height=15,Child=check,Visibility=Visibility.Hidden,
                        BorderBrush=Ink,BorderThickness=new Thickness(.8),Background=contrast ? SystemColors.HighlightBrush : deep,
                        CornerRadius=new CornerRadius(8),HorizontalAlignment=HorizontalAlignment.Right,
                        VerticalAlignment=VerticalAlignment.Top,Margin=new Thickness(0,-1,-2,0)});
                    var caption=new StackPanel {RenderTransform=item.Caption,Margin=new Thickness(0,compact ? 4 : 7,0,0)};
                    caption.RenderTransformOrigin=new Point(.5,.5);
                    stack.Children.Add(caption);
                    caption.Children.Add(item.Label=new TextBlock {Text=name,TextAlignment=TextAlignment.Center,
                        FontSize=13,FontWeight=FontWeights.SemiBold,Foreground=Ink});
                    if(self || offline) caption.Children.Add(new TextBlock {Text=self ? "Ви" : narrow ? "Офлайн" : "Недоступно",
                        FontSize=11,TextAlignment=TextAlignment.Center,Foreground=self && !contrast ? accent : Ink});
                }

                public void Expand(ShelfBackdrop backdrop) {
                    centers=new double[items.Count];
                    sky=backdrop;
                    expanded=true;
                    outline=null;
                    InvalidateVisual();
                }

                public void Select(int slot,Border tile) {
                    if(index==slot) return;
                    index=slot;
                    focus=items.Find(x=>x.Tile==tile);
                    int position=items.IndexOf(focus);
                    if(focus!=null && !hasLight) light=Center(focus);
                    fromLight=light;
                    hasLight=hasLight || focus!=null;
                    for(int i=0;i<items.Count;i++) {
                        var it=items[i];
                        bool active=it==focus;
                        bool neighbor=focus!=null && !compact && !narrow && Math.Abs(i-position)==1;
                        it.From=it.Weight;
                        it.Goal=active ? 1 : neighbor ? .17 : 0;
                        it.Check.Visibility=active ? Visibility.Visible : Visibility.Hidden;
                        it.Label.Foreground=contrast && active ? SystemColors.HighlightTextBrush : active ? accent : Ink;
                        it.Label.Background=contrast && active ? SystemColors.HighlightBrush : null;
                        if(!contrast) {
                            it.Disc.Background=active ? lit : idle;
                            it.Disc.BorderBrush=active ? Brushes.White : it.Self ? accent : border;
                        }
                    }
                    if(!IsVisible || !Motion.Enabled) {
                        Stop();
                        SetWeights(1);
                    } else {
                        transition.Restart();
                        Start();
                    }
                    InvalidateVisual();
                }

                protected override void Frame() {
                    if(!transition.IsRunning) return;
                    double left=Motion.Enabled ? Math.Max(0,1-transition.Elapsed.TotalMilliseconds/230) : 0;
                    SetWeights(1-left*left);
                    if(left==0 && focus==null) Stop();
                }

                void SetWeights(double fraction) {
                    if(fraction>=1) transition.Stop();
                    foreach(var it in items) {
                        it.Weight=it.From+(it.Goal-it.From)*fraction;
                        double scale=1+Growth*it.Weight;
                        it.Face.Matrix=new Matrix(scale,0,0,scale,0,-Lift*it.Weight);
                        double label=narrow || compact ? 1 : 1+.2*it.Weight;
                        it.Caption.Matrix=new Matrix(label,0,0,label,0,(compact ? 3 : narrow ? 5 : -19)*it.Weight);
                    }
                    if(focus!=null) light=fromLight+(Center(focus)-fromLight)*fraction;
                    else if(fraction>=1) hasLight=false;
                    shapeDirty=true;
                }

                Point Center(Item it) {
                    var p=it.Tile.TranslatePoint(new Point(it.Tile.ActualWidth*.5,Top+Diameter*.5-Lift*it.Weight),this);
                    return new Point(p.X,ActualHeight-p.Y);
                }

                public double Baseline {get{return compact ? 80 : narrow ? 215 : 110;}}

                // Only the selected contact extends up into the lens. Mirror the light,
                // never the actual grid, avatars, labels or recipient ordering.
                public bool Contains(Point p,Border tile) {
                    if(!expanded || outline==null || p.Y<0 || p.Y>=ActualHeight || p.X<.5 || p.X>=ActualWidth-.5) return false;
                    p.Y=ActualHeight-p.Y;
                    if(p.Y>Baseline && (focus==null || focus.Tile!=tile)) return false;
                    return p.Y<Baseline-10 || outline.FillContains(p);
                }

                // The passive light and the actual hit region share one profile.
                double HeightAt(double x) {
                    double y=Baseline;
                    if(compact) return y;
                    for(int i=0;i<items.Count;i++) {
                        double weight=items[i].Weight;
                        if(weight<=.17) continue;
                        double distance=(x-centers[i])/(narrow ? 73 : 72);
                        y+=(narrow ? 10 : 56)*(weight-.17)/.83*Math.Exp(-distance*distance);
                    }
                    return y;
                }

                // Cache the scalloped edge after settling. Particle frames reuse the curve.
                void Shape(double width,double height) {
                    if(measured!=RenderSize || ends==null) {
                        double stop=Math.Min(.1,29/width);
                        ends=Freeze(new LinearGradientBrush(Colors.Transparent,Colors.Transparent,0) {
                            MappingMode=BrushMappingMode.Absolute,EndPoint=new Point(width,0),
                            GradientStops={new GradientStop(Colors.White,stop),new GradientStop(Colors.White,1-stop)}});
                    }
                    var path=new StreamGeometry();
                    using(var g=path.Open()) {
                        g.BeginFigure(new Point(.5,-1),true,true);
                        g.LineTo(new Point(width-.5,-1),true,false);
                        double right=width-.5;
                        for(int i=0;i<items.Count;i++) centers[i]=Center(items[i]).X;
                        int segments=(int)Math.Ceiling((width-21)/3);
                        for(int k=0;k<=segments;k++) {
                            double x=right-10-(width-21)*k/segments;
                            double y=HeightAt(x);
                            if(k==0) {
                                g.LineTo(new Point(right,y-10),true,false);
                                g.QuadraticBezierTo(new Point(right,y),new Point(x,y),true,true);
                            } else if(k==segments) {
                                g.LineTo(new Point(x,y),true,true);
                                g.QuadraticBezierTo(new Point(.5,y),new Point(.5,y-10),true,true);
                            } else g.LineTo(new Point(x,y),true,true);
                        }
                    }
                    if(sky!=null) sky.SetContour(HeightAt);
                    shapeDirty=false;
                    outline=Freeze(path);
                    measured=new Size(width,height);
                }

                protected override void OnRender(DrawingContext dc) {
                    double w=ActualWidth,h=ActualHeight;
                    if(w<40 || h<40) return;
                    dc.PushTransform(new MatrixTransform(1,0,0,-1,0,h));
                    DrawLens(dc,w,h);
                    dc.Pop();
                }
                void DrawLens(DrawingContext dc,double w,double h) {
                    var surface=contrast ? SystemColors.WindowBrush : glass;
                    var edge=contrast ? new Pen(Ink,1) : seam;
                    if(!expanded) {
                        dc.DrawRoundedRectangle(surface,edge,new Rect(.5,-10,w-1,h+9),12,12);
                        return;
                    }
                    if(shapeDirty || outline==null || measured!=RenderSize) Shape(w,h);
                    dc.DrawGeometry(sky!=null ? hit : surface,sky!=null ? null : edge,outline);
                    if(contrast || !hasLight) return;
                    dc.PushClip(outline);
                    bool nearEdge=light.X<100 || w-light.X<100;
                    if(nearEdge) dc.PushOpacityMask(ends);
                    double strength=0;
                    foreach(var it in items) strength=Math.Max(strength,it.Weight);
                    if(strength>0) {
                        double reach=compact ? 58 : narrow ? 68 : 91;
                        double turn=phase*Tau;
                        dc.PushOpacity(Math.Min(1,strength*1.5));
                        // Soft currents travel up to the selected desk. Their light
                        // glides across cells; the check always marks the real target.
                        dc.DrawEllipse(pool,null,new Point(light.X,light.Y+62),reach,82);
                        dc.DrawEllipse(aura,null,light,reach,reach*.84);
                        for(int sign=-1;sign<=1;sign+=2) {
                            for(int k=0;k<3;k++) {
                                double end=light.X+sign*(Diameter*.5+6+k*3);
                                double swing=4*Math.Sin(turn+sign+.63*k);
                                double bottom=light.Y+reach*.87;
                                var curve=new StreamGeometry();
                                using(var g=curve.Open()) {
                                    g.BeginFigure(new Point(light.X+sign*(reach*.92+6*k),-3),false,false);
                                    g.BezierTo(new Point(end+sign*(swing-23),light.Y-13),
                                        new Point(end+sign*(12+swing),light.Y+4),
                                        new Point(end+sign*(31+5*k),bottom),true,true);
                                }
                                curve.Freeze();
                                dc.DrawGeometry(null,k==0 ? trace : fiber,curve);
                            }
                        }
                        for(int i=0;i<32;i++) {
                            var seed=sparks[i];
                            double u=(phase*(seed.Speed+2)+seed.Offset)%1;
                            double x=Diameter*.5+7+seed.Height*21;
                            double y=(light.Y+reach*.89)*(1-u*u);
                            double bow=Math.Min(1,Math.Abs(y-light.Y)/reach);
                            var p=new Point(light.X+seed.Sign*(x+bow*bow*36+5*Math.Sin(turn+seed.Bend)),y);
                            int a=(int)(15*seed.Alpha*Math.Sin(Math.PI*u));
                            if(a<=0) continue;
                            dc.DrawLine(tails[a,1],p,new Point(p.X+seed.Sign*1.3,p.Y+7*u));
                            dc.DrawEllipse(heads[a],null,p,seed.Radius,seed.Radius);
                        }
                        dc.Pop();
                    }
                    if(focus!=null) {
                        var center=Center(focus);
                        double radius=Diameter*(1+Growth*focus.Weight)*.5+5;
                        dc.DrawEllipse(null,seam,center,radius,radius);
                        double a=phase*Tau;
                        Glint(dc,new Point(center.X+radius*Math.Cos(a),center.Y+radius*Math.Sin(a)),4,Brushes.White);
                    }
                    if(nearEdge) dc.Pop();
                    dc.Pop();
                }
            }
        }
    }
}
