using System;
using System.Drawing;

namespace OfficeChat {
    // Screen.Bounds and Cursor.Position use the same desktop coordinate space.
    // The office plan is independent of monitor numbering and the primary screen.
    sealed class AirDropZone {
        public Rectangle Bounds;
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
            if(side==0 && end<0) {
                if(!Exposed(screens,screen,p,0,-1,ref span)) return null;
                int band=Math.Min((int)((7+Math.Max(2,peers)*50)*scale),span.Width/2);
                if(Math.Abs(p.X-(span.Left+span.Width/2))<band && span.Width>=(14+peers*80)*scale && span.Height>=100*scale)
                    return new AirDropZone {Bounds=span,Y=-1,Shelf=true};
            }
            int vertical=side==0 ? end : (y<corner ? -1 : y>=screen.Height-corner ? 1 : 0);
            if(vertical!=0 && !Exposed(screens,screen,p,0,vertical,ref span)) return null;
            // Both edges must reach the real corner, not an opening partway along a seam.
            if(side!=0 && vertical!=0 &&
               ((side<0 ? span.Left!=screen.Left : span.Right!=screen.Right) ||
                (vertical<0 ? span.Top!=screen.Top : span.Bottom!=screen.Bottom))) return null;
            // Do not squeeze a neighbor tile into a tiny notch between monitors.
            if(span.Width<116*scale || span.Height<94*scale) return null;
            return new AirDropZone {Bounds=span,X=side,Y=vertical};
        }
    }
}
