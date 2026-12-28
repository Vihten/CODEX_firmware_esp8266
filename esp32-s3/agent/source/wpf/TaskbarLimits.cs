using System;
using System.IO;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;

namespace OfficeChat {
    partial class ChatApp {
        // A separate non-activating surface. Never reparent into Explorer or resize its controls.
        static class TaskShell {
            [StructLayout(LayoutKind.Sequential)]
            public struct Box { public int Left,Top,Right,Bottom; }
            [DllImport("user32.dll")] public static extern IntPtr FindWindow(string cls,string name);
            [DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr parent,IntPtr after,string cls,string name);
            [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Box b);
            [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
            [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
            [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
            [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hwnd,int index);
            [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hwnd,int index,int value);
            [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int w,int h,uint flags);

            public delegate void ForegroundEvent(IntPtr hook,uint evt,IntPtr hwnd,int obj,int child,uint thread,uint time);
            [DllImport("user32.dll")] public static extern IntPtr SetWinEventHook(uint first,uint last,IntPtr module,ForegroundEvent callback,uint process,uint thread,uint flags);
            [DllImport("user32.dll")] public static extern bool UnhookWinEvent(IntPtr hook);
            [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr window,uint command);
            [DllImport("user32.dll")] public static extern IntPtr GetShellWindow();
            [DllImport("user32.dll")] public static extern IntPtr GetDesktopWindow();
            public static bool Covered(IntPtr panel,IntPtr bar) {
                var above=panel;
                for(int n=0;n<64;n++) {
                    above=GetWindow(above,3); // GW_HWNDPREV
                    if(above==IntPtr.Zero) break;
                    if(above==bar) return true;
                }
                return false;
            }
            public static void Place(Window window,int x,int y,int w,int h,IntPtr bar) {
                var handle=new WindowInteropHelper(window).Handle;
                Box b;
                bool changed=!GetWindowRect(handle,out b) || b.Left!=x || b.Top!=y || b.Right!=x+w || b.Bottom!=y+h;
                if(changed || Covered(handle,bar))
                    SetWindowPos(handle,new IntPtr(-1),x,y,w,h,changed ? 0x0010u : 0x0013u);
            }

            // Query Explorer off the UI thread. Task buttons can extend beyond ReBarWindow32.
            public static int LastButton(IntPtr bar,int trayLeft) {
                // Classic Explorer exposes MSAA buttons under MSTaskListWClass.
                var rebar=FindWindowEx(bar,IntPtr.Zero,"ReBarWindow32",null);
                var band=rebar==IntPtr.Zero ? IntPtr.Zero : FindWindowEx(rebar,IntPtr.Zero,"MSTaskSwWClass",null);
                var list=band==IntPtr.Zero ? IntPtr.Zero : FindWindowEx(band,IntPtr.Zero,"MSTaskListWClass",null);
                var root=AutomationElement.FromHandle(bar);
                System.Windows.Automation.Condition types=new OrCondition(
                    new PropertyCondition(AutomationElement.ClassNameProperty,"Taskbar.TaskListButtonAutomationPeer"),
                    new PropertyCondition(AutomationElement.ClassNameProperty,"ToggleButton"),
                    new PropertyCondition(AutomationElement.ClassNameProperty,"NamedContainerAutomationPeer"));
                // Windows 11 can keep an empty classic task list alongside its XAML buttons.
                int modern=ButtonEdge(root,types,trayLeft);
                if(modern>0 || list==IntPtr.Zero) return modern;
                return ButtonEdge(AutomationElement.FromHandle(list),new OrCondition(
                    new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Button),
                    new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.ListItem)),trayLeft);
            }
            static int ButtonEdge(AutomationElement root,System.Windows.Automation.Condition types,int trayLeft) {
                int edge=0;
                foreach(AutomationElement button in root.FindAll(TreeScope.Descendants,types)) {
                    var bounds=button.Current.BoundingRectangle;
                    if(!bounds.IsEmpty && bounds.Left<trayLeft && bounds.Width>0)
                        edge=Math.Max(edge,(int)Math.Ceiling(bounds.Right));
                }
                return edge;
            }
        }
        Window limitPanel;
        IntPtr focusHook,orderHook;
        TaskShell.ForegroundEvent focusCallback;
        void OnTaskFocus(IntPtr hook,uint evt,IntPtr hwnd,int obj,int child,uint thread,uint time) {
            // Out-of-context callbacks run on the registering dispatcher thread.
            if(evt==0x8004 && hwnd!=IntPtr.Zero && hwnd!=measuredBar && hwnd!=TaskShell.GetDesktopWindow()) return;
            if(stopping || !limitEnabled || limitPanel==null || !limitPanel.IsVisible) return;
            var panel=new WindowInteropHelper(limitPanel).Handle;
            if(TaskShell.Covered(panel,measuredBar))
                TaskShell.SetWindowPos(panel,new IntPtr(-1),0,0,0,0,0x0013);
        }
        long cachedClaudeStamp;
        int cachedClaude=-1;
        bool showingSavedClaude;
        TextBlock cachedNote;
        DispatcherTimer limitTimer;
        System.Windows.Forms.ToolStripMenuItem limitMenu;
        bool limitEnabled,limitBusy;
        IntPtr measuredBar;
        int occupiedRight;
        DateTime nextMeasurement,validUntil,nextLimitRead;
        readonly TextBlock[] limitNumbers=new TextBlock[2];
        const int PanelWidth=142, PanelHeight=42;
        readonly System.Windows.Shapes.Path[] limitRings=new System.Windows.Shapes.Path[2];
        string LimitFlag { get { return Path.Combine(Root,"hide-taskbar-limits"); } }
        void ToggleLimitPanel() {
            if(limitEnabled) File.WriteAllText(LimitFlag,"1"); else File.Delete(LimitFlag);
            limitEnabled=!limitEnabled;
            UpdateLimitMenu();
            PlaceLimits();
        }
        void UpdateLimitMenu() {
            limitMenu.Text=limitEnabled ? "Сховати ліміти ШІ" : "Показати ліміти ШІ";
        }
        static Geometry LimitArc(int index,int value) {
            if(value<=0) return Geometry.Empty;
            var center=new Point(19,19);
            double radius=index==0 ? 17 : 11;
            if(value>=100) return new EllipseGeometry(center,radius,radius);
            var angle=value*Math.PI/50;
            var end=new Point(center.X+radius*Math.Sin(angle),center.Y-radius*Math.Cos(angle));
            var arc=new StreamGeometry();
            using(var pen=arc.Open()) {
                pen.BeginFigure(new Point(center.X,center.Y-radius),false,false);
                pen.ArcTo(end,new Size(radius,radius),0,value>50,SweepDirection.Clockwise,true,false);
            }
            arc.Freeze();
            return arc;
        }
        FrameworkElement LimitCell(Grid dial,int index,string name,string color,bool light) {
            var tint=Tone(color,SystemColors.HighlightBrush);
            dial.Children.Add(new System.Windows.Shapes.Path {Data=LimitArc(index,100),StrokeThickness=4,
                Stroke=Tone(light ? "#35305572" : "#424F61",SystemColors.ControlDarkBrush)});
            limitRings[index]=new System.Windows.Shapes.Path {StrokeThickness=4,Stroke=tint,
                StrokeStartLineCap=PenLineCap.Round,StrokeEndLineCap=PenLineCap.Round};
            dial.Children.Add(limitRings[index]);

            var ink=Tone(light ? "#083957" : "#F3F8FF",SystemColors.WindowTextBrush);
            var row=new DockPanel {Width=89,Height=18};
            row.Children.Add(new System.Windows.Shapes.Ellipse {Width=6,Height=6,Fill=tint,
                VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,5,0)});
            row.Children.Add(new TextBlock {Text=name,FontSize=12,Foreground=ink,
                VerticalAlignment=VerticalAlignment.Center});
            limitNumbers[index]=new TextBlock {FontWeight=FontWeights.SemiBold,FontSize=12,Foreground=ink,
                TextAlignment=TextAlignment.Right,VerticalAlignment=VerticalAlignment.Center};
            row.Children.Add(limitNumbers[index]);
            return row;
        }
        void StartLimitPanel() {
            limitEnabled=!File.Exists(LimitFlag);
            UpdateLimitMenu();
            var line=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Center};
            var dial=new Grid {Width=38,Height=38,UseLayoutRounding=false};
            var legend=new StackPanel {VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(5,0,0,0)};
            bool light=Equals(Microsoft.Win32.Registry.GetValue(
                @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                "SystemUsesLightTheme",0),1);
            legend.Children.Add(LimitCell(dial,0,"Codex",light ? "#167EBD" : "#5AC2FF",light));
            legend.Children.Add(LimitCell(dial,1,"Claude",light ? "#B95118" : "#FFAC64",light));
            line.Children.Add(dial);
            line.Children.Add(legend);
            var compact=new StackPanel {Orientation=Orientation.Horizontal};
            for(int n=0;n<2;n++) {
                var number=new TextBlock {FontWeight=FontWeights.SemiBold,FontSize=12,
                    Foreground=limitRings[n].Stroke,Margin=new Thickness(4,0,4,0)};
                number.SetBinding(TextBlock.TextProperty,new System.Windows.Data.Binding("Text"){Source=limitNumbers[n]});
                compact.Children.Add(number);
            }
            fullLimits=line;
            smallLimits=compact;
            limitView=new Viewbox {Child=line,Stretch=Stretch.Uniform,StretchDirection=StretchDirection.DownOnly};
            limitPanel=new Window {Title="Ліміти ШІ",Width=PanelWidth,Height=PanelHeight,WindowStyle=WindowStyle.None,
                ResizeMode=ResizeMode.NoResize,ShowInTaskbar=false,ShowActivated=false,Focusable=false,Topmost=true,
                Background=Brushes.Transparent,AllowsTransparency=true,UseLayoutRounding=true,FontFamily=new FontFamily("Segoe UI"),
                Content=limitView};
            MakePassive(limitPanel);
            focusCallback=OnTaskFocus;
            focusHook=TaskShell.SetWinEventHook(3,3,IntPtr.Zero,focusCallback,0,0,0); // EVENT_SYSTEM_FOREGROUND
            // Explorer can raise the tray after the foreground callback.
            orderHook=TaskShell.SetWinEventHook(0x8004,0x8004,IntPtr.Zero,focusCallback,0,0,2); // REORDER, skip own process
            hoverTimer=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(160)};
            hoverTimer.Tick+=delegate {UpdateResetTip();};
            hoverTimer.Start();
            limitTimer=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(650)};
            limitTimer.Tick+=delegate { PlaceLimits(); };
            limitTimer.Start();
            PlaceLimits();
        }
        // Claude has a single shared weekly window. Its reset is independent of
        // usage changes from peers. Never reuse Codex dates across limiting windows.
        long weeklyReset;
        long ClaudeReset(Dictionary<string,object> snapshot,int remaining,long now) {
            int local;
            if(int.TryParse(Detail(snapshot,"claude"),out local) && local>=0) {
                long observed=ReadReset(snapshot,"claude",local,now);
                if(observed>now) weeklyReset=observed;
                else if(Detail(snapshot,"claudeAt")=="0") weeklyReset=0;
            }
            if(weeklyReset<=now || weeklyReset>now+7*86400+60) weeklyReset=0;
            return remaining>=0 ? weeklyReset : 0;
        }
        Window resetTip;
        readonly TextBlock[] resetLabels=new TextBlock[2];
        readonly long[] resetTimes=new long[2];
        DispatcherTimer hoverTimer;
        static long ReadReset(Dictionary<string,object> snapshot,string key,int remaining,long now) {
            long stamp,reset;
            int value;
            if(remaining<0 || !long.TryParse(Detail(snapshot,"stamp"),out stamp) ||
                stamp>now+5 || stamp<now-180 ||
                !int.TryParse(Detail(snapshot,key),out value) || value!=remaining ||
                !long.TryParse(Detail(snapshot,key+"At"),out reset) || reset<=stamp ||
                reset>stamp+8*86400) return 0;
            return reset;
        }
        static string ResetCountdown(long reset,long now) {
            if(reset==0) return "Немає часу скидання";
            long seconds=reset-now;
            if(seconds<=0) return "Очікуємо оновлення";
            if(seconds<60) return seconds+" с";
            long minutes=seconds/60;
            return (minutes>=1440 ? minutes/1440+" д " : "")+
                (minutes>=60 ? minutes/60%24+" год " : "")+minutes%60+" хв";
        }
        static void MakePassive(Window window) {
            window.SourceInitialized+=delegate {
                var h=new WindowInteropHelper(window).Handle;
                // NOACTIVATE | TOOLWINDOW | TRANSPARENT: clicks still reach the taskbar.
                TaskShell.SetWindowLong(h,-20,TaskShell.GetWindowLong(h,-20)|0x080000A0);
            };
        }
        Window BuildResetTip() {
            var rows=new StackPanel();
            var ink=Tone("#083957",SystemColors.WindowTextBrush);
            rows.Children.Add(new TextBlock {Text="До скидання лімітів",FontSize=13,
                FontWeight=FontWeights.SemiBold,Foreground=ink,Margin=new Thickness(0,0,0,4)});
            for(int i=0;i<2;i++) {
                var row=new DockPanel {Height=21};
                row.Children.Add(new System.Windows.Shapes.Ellipse {Width=7,Height=7,
                    Margin=new Thickness(0,0,6,0),Fill=Tone(i==0 ? "#167EBD" : "#CD652A",ink)});
                row.Children.Add(new TextBlock {Text=i==0 ? "Codex" : "Claude",FontSize=12,
                    VerticalAlignment=VerticalAlignment.Center,Foreground=ink});
                resetLabels[i]=new TextBlock {TextAlignment=TextAlignment.Right,FontSize=12,
                    VerticalAlignment=VerticalAlignment.Center,Foreground=ink,FontWeight=FontWeights.SemiBold};
                row.Children.Add(resetLabels[i]);
                rows.Children.Add(row);
            }
            cachedNote=new TextBlock {FontSize=11,Foreground=ink,Margin=new Thickness(0,3,0,0)};
            rows.Children.Add(cachedNote);
            var tip=new Window {Title="До скидання лімітів",Width=228,Height=84,WindowStyle=WindowStyle.None,
                ResizeMode=ResizeMode.NoResize,ShowInTaskbar=false,ShowActivated=false,Focusable=false,Topmost=true,
                Background=Brushes.Transparent,AllowsTransparency=true,UseLayoutRounding=true,FontFamily=new FontFamily("Segoe UI"),
                Content=new Border {CornerRadius=new CornerRadius(12),Padding=new Thickness(12,8,12,8),
                    Background=AeroTheme.Pearl,BorderBrush=Brushes.White,BorderThickness=new Thickness(1),Child=rows}};
            MakePassive(tip);
            return tip;
        }
        void UpdateResetTip() {
            if(stopping) return;
            // The panel is click-through, so WPF MouseEnter/Leave cannot be used.
            var cursor=System.Windows.Forms.Cursor.Position;
            TaskShell.Box box;
            if(!limitPanel.IsVisible || !TaskShell.GetWindowRect(new WindowInteropHelper(limitPanel).Handle,out box) ||
                cursor.X<box.Left || cursor.X>=box.Right || cursor.Y<box.Top || cursor.Y>=box.Bottom) {
                if(resetTip!=null && resetTip.IsVisible) resetTip.Hide();
                return;
            }
            if(resetTip==null) resetTip=BuildResetTip();
            long now=DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            for(int i=0;i<2;i++) {
                var label=ResetCountdown(resetTimes[i],now);
                if(resetLabels[i].Text!=label) resetLabels[i].Text=label;
            }
            bool saved=showingSavedClaude;
            cachedNote.Visibility=saved ? Visibility.Visible : Visibility.Collapsed;
            if(saved) cachedNote.Text="Claude · останні дані о "+DateTimeOffset.FromUnixTimeSeconds(cachedClaudeStamp).LocalDateTime.ToString("HH:mm");
            resetTip.Height=saved ? 104 : 84;
            double scale=TaskShell.GetDpiForWindow(new WindowInteropHelper(limitPanel).Handle)/96.0;
            if(scale<=0) return;
            var screen=System.Windows.Forms.Screen.FromPoint(cursor).Bounds;
            int w=(int)Math.Round(resetTip.Width*scale),h=(int)Math.Round(resetTip.Height*scale);
            int gap=(int)Math.Round(10*scale);
            int x=Math.Max(screen.Left,box.Right-w);
            int y=box.Top-gap-h;
            if(y<screen.Top) y=box.Bottom+gap;
            if(!resetTip.IsVisible) {
                resetTip.Left=x/scale; resetTip.Top=y/scale;
                resetTip.Show();
            }
            TaskShell.Place(resetTip,x,y,w,h,measuredBar);
        }
        // Roster writers atomically replace the snapshot. A reader should not
        // prevent the replacement or mistake a brief sharing violation for no data.
        static string ReadLimitSnapshot(string path,int maximum) {
            for(int attempt=0;;attempt++) {
                try {
                    using(var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete)) {
                        if(stream.Length>maximum) throw new InvalidDataException();
                        using(var reader=new StreamReader(stream)) return reader.ReadToEnd();
                    }
                } catch(IOException) {
                    if(attempt>=2) throw;
                    Thread.Sleep(15);
                }
            }
        }
        void ReadLimits(IntPtr bar,int trayLeft,bool measure) {
            limitBusy=true;
            var dispatcher=limitPanel.Dispatcher;
            ThreadPool.QueueUserWorkItem(delegate {
                int edge=0,codex=-1,claude=-1;
                long codexAt=0,claudeAt=0,observed=0,storedAt=0;
                int stored=-1;
                if(measure) try { edge=TaskShell.LastButton(bar,trayLeft); } catch(Exception) { /* Explorer can restart mid-query. */ }
                try {
                    var file=new FileInfo(Path.Combine(Root,"roster.json"));
                    if(file.Length<=1024*1024) {
                        var data=new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(ReadLimitSnapshot(file.FullName,1024*1024));
                        var users=AiUsers(DetailRows(data,"agents"));
                        var a=LatestQuota(users,1);
                        var b=LatestQuota(users,2);
                        if(a!=null) codex=a.LimitCodex;
                        if(b!=null) { claude=b.LimitClaude; observed=b.Stamp; }
                    }
                } catch(Exception) { /* Unavailable snapshots must not appear as zero. */ }
                try {
                    var file=new FileInfo(Path.Combine(Root,"quota-resets.json"));
                    if(file.Exists && file.Length<=1024) {
                        var snapshot=new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(ReadLimitSnapshot(file.FullName,1024));
                        long now=DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                        codexAt=ReadReset(snapshot,"codex",codex,now);
                        long until;
                        // A roster heartbeat is not a new measurement during idle periods.
                        if(claude>=0 && Detail(snapshot,"claude")==claude.ToString() &&
                           long.TryParse(Detail(snapshot,"savedStamp"),out storedAt) && storedAt>0 && storedAt<=now) {
                            observed=storedAt;
                            if(now-observed>=900) claude=-1;
                        }
                        if(claude<0 && long.TryParse(Detail(snapshot,"savedStamp"),out storedAt) &&
                           storedAt<=now && storedAt>now-900 && long.TryParse(Detail(snapshot,"savedReset"),out until) &&
                           until>now && until<=storedAt+7*86400+60) {
                            int v;
                            if(int.TryParse(Detail(snapshot,"savedClaude"),out v) && v>=0 && v<=100) {
                                stored=v;
                                weeklyReset=until;
                            }
                        }
                        claudeAt=ClaudeReset(snapshot,claude>=0 ? claude : Math.Max(stored,cachedClaude),now);
                    }
                } catch(Exception) { /* Older agents have no local reset snapshot. */ }
                if(dispatcher.HasShutdownStarted) return;
                dispatcher.BeginInvoke(new Action(delegate {
                    limitBusy=false;
                    if(stopping) return;
                    if(edge>0) {
                        measuredBar=bar;
                        occupiedRight=edge;
                        validUntil=DateTime.UtcNow.AddSeconds(30);
                    }
                    var current=DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                    if(stored>=0 && storedAt>cachedClaudeStamp) {
                        cachedClaude=stored;
                        cachedClaudeStamp=storedAt;
                    }
                    bool saved=false;
                    if(claude>=0) {
                        cachedClaude=claude;
                        cachedClaudeStamp=observed;
                        saved=current-observed>=90;
                    } else if(cachedClaude>=0 && current>=cachedClaudeStamp && current-cachedClaudeStamp<900 &&
                              claudeAt>current) {
                        // Presentation only. Never feed a saved reading into the agent or board.
                        claude=cachedClaude;
                        saved=true;
                    } else cachedClaude=-1;
                    showingSavedClaude=saved;
                    resetTimes[0]=codexAt; resetTimes[1]=claudeAt;
                    if(measure) nextMeasurement=DateTime.UtcNow.AddSeconds(5);
                    nextLimitRead=DateTime.UtcNow.AddMilliseconds(500);

                    for(int i=0;i<2;i++) {
                        int value=i==0 ? codex : claude;
                        var label=value<0 ? "—" : value+"%";
                        if(limitNumbers[i].Text==label) continue;
                        limitNumbers[i].Text=label;
                        limitRings[i].Data=LimitArc(i,value);
                    }
                    PlaceLimits();
                }));
            });
        }
        Viewbox limitView;
        StackPanel fullLimits,smallLimits;
        string panelState;
        DateTime nextHeartbeat;
        void ReportPanel(string state) {
            if(panelState==state && DateTime.UtcNow<nextHeartbeat) return;
            panelState=state;
            nextHeartbeat=DateTime.UtcNow.AddSeconds(20);
            try { File.WriteAllText(Path.Combine(Root,"taskbar-state.txt"),state); }
            catch(IOException) {} catch(UnauthorizedAccessException) {}
        }
        void HideLimits(string reason) {
            if(limitPanel.IsVisible) limitPanel.Hide();
            ReportPanel(reason);
        }
        void PlaceLimits() {
            if(stopping || limitPanel==null) return;
            if(!limitEnabled) { HideLimits("off"); return; }
            var bar=TaskShell.FindWindow("Shell_TrayWnd",null);
            TaskShell.Box task,notify,front;
            if(bar==IntPtr.Zero || !TaskShell.IsWindowVisible(bar) || !TaskShell.GetWindowRect(bar,out task) ||
                !TaskShell.GetWindowRect(TaskShell.FindWindowEx(bar,IntPtr.Zero,"TrayNotifyWnd",null),out notify)) {
                HideLimits("shell"); return;
            }
            // Data reads use the existing timer. Explorer measurement remains infrequent.
            if(!limitBusy && DateTime.UtcNow>=nextLimitRead)
                ReadLimits(bar,notify.Left,DateTime.UtcNow>=nextMeasurement);
            double scale=TaskShell.GetDpiForWindow(bar)/96.0;
            if(scale<=0 || measuredBar!=bar || DateTime.UtcNow>=validUntil || occupiedRight<=0) {
                HideLimits("measure"); return;
            }
            int right=notify.Left-(int)Math.Round(6*scale);
            int room=right-occupiedRight-4;
            int height=task.Bottom-task.Top;
            bool compact=height<36*scale || room<136*scale;
            int w=Math.Min(room,(int)Math.Round((compact ? 100 : PanelWidth)*scale));
            int h=Math.Min(height,(int)Math.Round(PanelHeight*scale));
            int x=right-w,y=task.Top+(height-h)/2;
            var screen=System.Windows.Forms.Screen.FromHandle(bar).Bounds;
            var active=TaskShell.GetForegroundWindow();
            if(task.Right-task.Left<height || y<screen.Top || y+h>screen.Bottom) {
                HideLimits("hidden"); return;
            }
            if(w<84*scale || h<18*scale) { HideLimits("space"); return; }
            if(active!=bar && active!=TaskShell.GetShellWindow() && active!=TaskShell.GetDesktopWindow() &&
                TaskShell.GetWindowRect(active,out front) && front.Left<=screen.Left && front.Top<=screen.Top &&
                front.Right>=screen.Right && front.Bottom>=screen.Bottom) {
                HideLimits("fullscreen"); return;
            }
            var layout=compact ? smallLimits : fullLimits;
            if(limitView.Child!=layout) limitView.Child=layout;
            if(!limitPanel.IsVisible) {
                limitPanel.Left=x/scale; limitPanel.Top=y/scale;
                limitPanel.Show();
            }
            TaskShell.Place(limitPanel,x,y,w,h,bar);
            TaskShell.Box actual;
            var handle=new WindowInteropHelper(limitPanel).Handle;
            ReportPanel(TaskShell.IsWindowVisible(handle) && TaskShell.GetWindowRect(handle,out actual) &&
                actual.Left==x && actual.Top==y && actual.Right==right && actual.Bottom==y+h &&
                !TaskShell.Covered(handle,bar) ? (compact ? "compact" : "shown") : "covered");
        }
    }
}
