using System;
using System.Drawing;

namespace OfficeChat {
    // Screen.Bounds and Cursor.Position use the same desktop coordinate space.
    // The office plan is independent of monitor numbering and the primary screen.
    sealed class AirDropZone {
        public Rectangle Bounds, Rail;
        public int X,Y;
        public bool Shelf;

        // A narrow gap can be crossed by pointer snapping. Do not block
        // genuinely exposed edges across a missing screen in a U-shaped setup.
        const int BridgeGap=16;

        // Return just the continuous exposed part containing the cursor. A second
        // display may cover only half the edge. Also protect gaps that Windows
        // can bridge when moving a pointer between misaligned displays.
        static bool Exposed(Rectangle[] screens,Rectangle current,Point p,int dx,int dy,ref Rectangle span) {
            bool side=dx!=0;
            int at=side ? p.Y : p.X;
            int start=side ? current.Top : current.Left;
            int end=side ? current.Bottom : current.Right;
            foreach(var other in screens) {
                if(other.Width<=0 || other.Height<=0) continue;
                int distance=dx<0 ? current.Left-other.Right : dx>0 ? other.Left-current.Right :
                    dy<0 ? current.Top-other.Bottom : other.Top-current.Bottom;
                if(distance<0 || distance>BridgeGap) continue;
                int a=side ? other.Top : other.Left;
                int b=side ? other.Bottom : other.Right;
                if(at<a) end=Math.Min(end,a);
                else if(at>=b) start=Math.Max(start,b);
                else return false;
            }
            span=side ? Rectangle.FromLTRB(span.Left,start,span.Right,end) :
                        Rectangle.FromLTRB(start,span.Top,end,span.Bottom);
            return true;
        }

        // Project the actual edge or corner onto the sender direction. At a
        // diagonal both adjoining sides must be exposed at that same pixel.
        public static int ArrivalScreen(Rectangle[] screens,Point pointer,int dx,int dy) {
            if(screens==null || (dx==0 && dy==0)) return -1;
            dx=Math.Sign(dx);
            dy=Math.Sign(dy);
            int best=-1;
            long farthest=long.MinValue;
            for(int i=0;i<screens.Length;i++) {
                var screen=screens[i];
                if(screen.Width<=0 || screen.Height<=0) continue;
                int x=dx<0 ? screen.Left : dx>0 ? screen.Right-1 : screen.Left+screen.Width/2;
                int y=dy<0 ? screen.Top : dy>0 ? screen.Bottom-1 : screen.Top+screen.Height/2;
                long distance=(long)dx*x+(long)dy*y;
                if(distance<farthest || (distance==farthest && !screen.Contains(pointer))) continue;
                var anchor=new Point(x,y);
                var span=screen;
                if(dx!=0 && !Exposed(screens,screen,anchor,dx,0,ref span)) continue;
                if(dy!=0 && !Exposed(screens,screen,anchor,0,dy,ref span)) continue;
                best=i;
                farthest=distance;
            }
            return best;
        }

        public static bool OneRow(Rectangle span,double scale) {
            return span.Width>=536*scale && span.Height>=186*scale;
        }
        public static bool TwoRows(Rectangle span,double scale) {
            return span.Width>=300*scale && span.Width<536*scale && span.Height>=248*scale;
        }
        public static int PickerWidth(Rectangle span,double scale,int peers) {
            return OneRow(span,scale) || TwoRows(span,scale) ? 656 : 14+Math.Max(2,peers)*100;
        }

        public static AirDropZone Find(Rectangle[] screens,Rectangle screen,Point p,double scale,int peers) {
            if(!screen.Contains(p) || peers<=0) return null;
            int x=p.X-screen.Left,y=p.Y-screen.Top;
            // Only the outermost pixel may arm a target. Do not scale this
            // distance with DPI: even a transparent OLE window intercepts files.
            int end=y==0 ? -1 : y==screen.Height-1 ? 1 : 0;
            if(end==0 && x!=0 && x!=screen.Width-1) return null;
            // Equal arms on both adjoining edges. Keep both inside the 116 x 94
            // target, independent of the monitor aspect ratio or orientation.
            int corner=Math.Min((int)(94*scale),Math.Min(screen.Width,screen.Height)/4);
            int side=x<corner ? -1 : x>=screen.Width-corner ? 1 : 0;
            Rectangle span=screen;
            if(side!=0 && !Exposed(screens,screen,p,side,0,ref span)) return null;
            int picker=0;
            // The opposing desk owns the entire straight top edge.
            if(side==0 && end>0) {
                if(!Exposed(screens,screen,p,0,1,ref span)) return null;
                int band=Math.Min((int)(PickerWidth(span,scale,peers)*.5*scale),span.Width/2);
                if(OneRow(span,scale) || TwoRows(span,scale) ||
                   (span.Width>=(14+peers*80)*scale && span.Height>=100*scale)) {
                    picker=band;
                    if(Math.Abs(p.X-(span.Left+span.Width/2))<band)
                        return new AirDropZone {Bounds=span,Y=1,Shelf=true};
                }
            }
            int vertical=side==0 ? end : (y<corner ? -1 : y>=screen.Height-corner ? 1 : 0);
            if(vertical!=0 && !Exposed(screens,screen,p,0,vertical,ref span)) return null;
            // Both edges must reach the real corner, not an opening partway along a seam.
            if(side!=0 && vertical!=0 &&
               ((side<0 ? span.Left!=screen.Left : span.Right!=screen.Right) ||
                (vertical<0 ? span.Top!=screen.Top : span.Bottom!=screen.Bottom))) return null;
            // Do not squeeze a neighbor tile into a tiny notch between monitors.
            if(span.Width<116*scale || span.Height<94*scale) return null;
            // Keep a drag on the same native target all along this edge. Exclude
            // the corner arms and the bottom picker even before the next timer tick.
            Rectangle rail=Rectangle.Empty;
            if(vertical==0) {
                int first=Math.Max(span.Top,screen.Top+corner),last=Math.Min(span.Bottom,screen.Bottom-corner);
                rail=Rectangle.FromLTRB(p.X,first,p.X+1,last);
            } else if(side==0) {
                int first=Math.Max(span.Left,screen.Left+corner),last=Math.Min(span.Right,screen.Right-corner);
                if(picker>0) {
                    int mid=span.Left+span.Width/2;
                    if(p.X<mid) last=Math.Min(last,mid-picker+1);
                    else first=Math.Max(first,mid+picker);
                }
                rail=Rectangle.FromLTRB(first,p.Y,last,p.Y+1);
            }
            return new AirDropZone {Bounds=span,Rail=rail,X=side,Y=vertical};
        }
    }
}
