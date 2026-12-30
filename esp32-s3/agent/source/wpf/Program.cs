using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Drawing.Drawing2D;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace OfficeChat {
    partial class ChatApp {
        public string Root;
        string installDirectory;
        Runspace backend;
        readonly object backendLock=new object();
        Forms.NotifyIcon tray;
        Forms.ToolStripMenuItem updateItem, restartItem;
        Icon appIcon, unreadIcon;
        DispatcherTimer signals, poll;
        DateTime updateStarted;
        bool stopping, polling;
        int unread;
        Color badgeFill, badgeInk;
        [DllImport("user32.dll")]
        static extern bool DestroyIcon(IntPtr handle);
        [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
        static extern int SetCurrentProcessExplicitAppUserModelID(string id);

        [STAThread]
        static int Main(string[] args) {
            int shellExit;
            if(TryRunAirDropShell(args,out shellExit)) return shellExit;
            // No hover tooltips and no dotted focus rectangles anywhere; names stay available to screen readers.
            System.Windows.Controls.ToolTipService.IsEnabledProperty.OverrideMetadata(typeof(System.Windows.FrameworkElement),
                new System.Windows.FrameworkPropertyMetadata(false));
            System.Windows.FrameworkElement.FocusVisualStyleProperty.OverrideMetadata(typeof(System.Windows.Controls.Control),
                new System.Windows.FrameworkPropertyMetadata(null));
            // Theme styles set their own FocusVisualStyle, which beats the metadata default above; clear it on
            // every element the moment it takes keyboard focus, so no dashed rectangle is ever drawn.
            System.Windows.EventManager.RegisterClassHandler(typeof(System.Windows.FrameworkElement),
                System.Windows.UIElement.GotKeyboardFocusEvent,
                new System.Windows.Input.KeyboardFocusChangedEventHandler(delegate(object sender,System.Windows.Input.KeyboardFocusChangedEventArgs e) {
                    var element=sender as System.Windows.FrameworkElement;
                    if (element!=null && element.FocusVisualStyle!=null) element.FocusVisualStyle=null;
                }),true);
            string root = null;
            try {
                var options = new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
                for (int i=0;i<args.Length;i++) {
                    var key = args[i];
                    if (key=="--show-composer") options.Add(key,"true");
                    else if ((key=="--install" || key=="--root" || key=="--stop-event" || key=="--parent") && i+1<args.Length)
                        options.Add(key,args[++i]);
                    else throw new ArgumentException("Invalid Office Chat argument: " + key);
                }
                root = Path.GetFullPath(options["--root"]).TrimEnd('\\');
                var install = Path.GetFullPath(options["--install"]);
                var sid = WindowsIdentity.GetCurrent().User;
                string scope;
                using (var sha=SHA256.Create())
                    scope = BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(root.ToUpperInvariant())),0,8);
                var openName = @"Local\LedForgeChatOpen-" + sid.Value;
                var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (!String.Equals(root,Path.Combine(local,@"CodexLanAgent\chat"),StringComparison.OrdinalIgnoreCase)) openName += "-" + scope;
                var acl = new EventWaitHandleSecurity();
                acl.SetOwner(sid);
                acl.SetAccessRuleProtection(true,false);
                acl.AddAccessRule(new EventWaitHandleAccessRule(sid,EventWaitHandleRights.FullControl,AccessControlType.Allow));
                bool created;
                using (var open = new EventWaitHandle(false,EventResetMode.AutoReset,openName,out created,acl))
                using (var mutex = new Mutex(false,@"Local\CodexOfficeChat-" + sid.Value + "-" + scope)) {
                    bool owner;
                    try {owner=mutex.WaitOne(0);} catch(AbandonedMutexException) {owner=true;}
                    if (!owner) {open.Set(); return 0;}
                    try {
                        using(var stop=options.ContainsKey("--stop-event") ? EventWaitHandle.OpenExisting(options["--stop-event"]) : null)
                        using(var parent=options.ContainsKey("--parent") ? Process.GetProcessById(Int32.Parse(options["--parent"])) : null) {
                            SetCurrentProcessExplicitAppUserModelID("LEDForge.OfficeChat");
                            var app = new ChatApp {Root=root,installDirectory=install};
                            app.Run(open,stop,parent,options.ContainsKey("--show-composer"));
                        }
                    } finally {mutex.ReleaseMutex();}
                }
                return 0;
            } catch(Exception ex) {
                if(root!=null) WriteFailure(root,ex);
                return 1;
            }
        }
        static void WriteFailure(string root,Exception ex) {
            try {File.WriteAllText(Path.Combine(root,"office-chat-error.log"),DateTime.Now.ToString("s")+" "+ex.ToString());} catch(IOException) {} catch(UnauthorizedAccessException) {}
        }
        object Execute(Action<PowerShell> configure) {
            lock(backendLock) using(var shell=PowerShell.Create()) {
                shell.Runspace=backend;
                configure(shell);
                var result=shell.Invoke();
                // A handled or suppressed PowerShell error can set HadErrors without
                // emitting an ErrorRecord. In that case Call must inspect the bridge reply.
                if(shell.Streams.Error.Count!=0) throw new InvalidOperationException(shell.Streams.Error[0].ToString());
                return result.Count==0 ? null : result[result.Count-1].BaseObject;
            }
        }
        public Dictionary<string,object> Call(string action,params object[] args) {
            var raw=Execute(shell=>shell.AddCommand("Invoke-WpfChatAction").AddParameter("Action",action).AddParameter("Arguments",args));
            var data=new JavaScriptSerializer {MaxJsonLength=4*1024*1024}.Deserialize<Dictionary<string,object>>(Convert.ToString(raw));
            if(data==null) throw new InvalidDataException("No bridge response for "+action);
            object ok,error;
            if(data.TryGetValue("ok",out ok) && Object.Equals(ok,false))
                throw new InvalidOperationException(data.TryGetValue("error",out error) ? Convert.ToString(error) : action);
            object payload;
            if(!Object.Equals(ok,true) || !data.TryGetValue("data",out payload) || !(payload is Dictionary<string,object>))
                throw new InvalidDataException("Invalid bridge response for "+action);
            return (Dictionary<string,object>)payload;
        }
        static EventWaitHandle OpenHealthEvent() {
            var name=Environment.GetEnvironmentVariable("LED_FORGE_TRAY_HEALTH");
            Guid token;
            const string prefix=@"Local\LEDForgeTrayHealth-";
            if (name==null || !name.StartsWith(prefix,StringComparison.Ordinal) ||
                !Guid.TryParseExact(name.Substring(prefix.Length),"N",out token)) return null;
            EventWaitHandle handle;
            return EventWaitHandle.TryOpenExisting(name,EventWaitHandleRights.Modify,out handle) ? handle : null;
        }
        void Run(EventWaitHandle open,EventWaitHandle stop,Process parent,bool show) {
            var application = new Application {ShutdownMode=ShutdownMode.OnExplicitShutdown};
            backend=RunspaceFactory.CreateRunspace();
            backend.ApartmentState=ApartmentState.STA;
            backend.ThreadOptions=PSThreadOptions.ReuseThread;
            try {
                backend.Open();
                backend.SessionStateProxy.SetVariable("InstallDirectory",installDirectory);
                backend.SessionStateProxy.SetVariable("MailboxRoot",Root);
                backend.SessionStateProxy.SetVariable("BridgePath",Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"Bridge.ps1"));
                Execute(s=>s.AddScript(@"$ErrorActionPreference='Stop'
. (Join-Path $InstallDirectory 'agent_chat_ipc.ps1')
. (Get-OfficeChatScript $InstallDirectory) -MailboxRoot $MailboxRoot
. $BridgePath",false));
                BuildTray();
                Guard(StartLimitPanel);
                Guard(InitAirDropShell);
                signals=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(80)};
                signals.Tick+=delegate {
                    if((stop!=null && stop.WaitOne(0)) || (parent!=null && parent.HasExited)) { ExitChat(); return; }
                    if(open.WaitOne(0)) Guard(OpenComposer);
                    CheckDropEdges();
                };
                poll=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(1500)};
                using (var health=OpenHealthEvent()) {
                    poll.Tick+=delegate {
                        RefreshTray();
                        if (health!=null && !stopping && tray!=null && tray.Visible) health.Set();
                    };
                    application.SessionEnding+=delegate {ExitChat();};
                    signals.Start(); poll.Start();
                    if(show) Guard(OpenComposer);
                    RefreshTray();
                    application.Run();
                }
            } finally {
                if(orderHook!=IntPtr.Zero) TaskShell.UnhookWinEvent(orderHook);
                if(focusHook!=IntPtr.Zero) TaskShell.UnhookWinEvent(focusHook);
                if(hoverTimer!=null) hoverTimer.Stop();
                if(limitTimer!=null) limitTimer.Stop();
                if(signals!=null) signals.Stop();
                if(poll!=null) poll.Stop();
                Guard(CloseAirDropShell);
                if(tray!=null) {
                    tray.Visible=false;
                    var menu=tray.ContextMenuStrip;
                    tray.Dispose();
                    if(menu!=null) menu.Dispose();
                }
                if(appIcon!=null) appIcon.Dispose();
                if(unreadIcon!=null) unreadIcon.Dispose();
                backend.Dispose();
            }
        }
        void ExitChat() {
            if(stopping) return;
            stopping=true;
            CloseReceipts();
            HideDropEdges();
            try {SaveOnExit();} catch(Exception ex) {WriteFailure(Root,ex);}
            Application.Current.Shutdown();
        }
        void Guard(Action action) {
            try {action();} catch(Exception ex) {
                WriteFailure(Root,ex);
                if(tray!=null) tray.ShowBalloonTip(4000,"Офісний чат",ex.Message,Forms.ToolTipIcon.Warning);
            }
        }
        static Forms.ToolStripMenuItem TrayItem(string name,string label,string geometry) {
            // Reserve the native image slot so WinForms positions it for DPI and text direction.
            var slot=new Bitmap(20,20);
            var path=MaterialIcons.Outline(geometry).GetFlattenedPathGeometry();
            var glyph=new GraphicsPath();
            foreach(var figure in path.Figures) {
                glyph.StartFigure();
                var points=new List<PointF> {new PointF((float)figure.StartPoint.X,(float)figure.StartPoint.Y)};
                foreach(var segment in figure.Segments) {
                    var line=segment as System.Windows.Media.LineSegment;
                    if(line!=null) points.Add(new PointF((float)line.Point.X,(float)line.Point.Y));
                    else foreach(var point in ((System.Windows.Media.PolyLineSegment)segment).Points)
                        points.Add(new PointF((float)point.X,(float)point.Y));
                }
                if(points.Count>1) glyph.AddLines(points.ToArray());
                if(figure.IsClosed) glyph.CloseFigure();
            }
            var item=new Forms.ToolStripMenuItem(label) {
                Name=name,Image=slot,Tag=glyph,Padding=new Forms.Padding(10,8,16,8)
            };
            item.Disposed+=delegate {glyph.Dispose();slot.Dispose();};
            return item;
        }
        static void DrawTrayGlyph(object sender,Forms.ToolStripItemImageRenderEventArgs e) {
            var path=e.Item.Tag as GraphicsPath;
            if(path==null) return;
            var bounds=e.ImageRectangle;
            float scale=Math.Min(bounds.Width,bounds.Height)/24f;
            if(scale<=0) return;
            var color=!e.Item.Enabled ? System.Drawing.SystemColors.GrayText :
                Forms.SystemInformation.HighContrast && e.Item.Selected ? System.Drawing.SystemColors.HighlightText : e.Item.ForeColor;
            var state=e.Graphics.Save();
            try {
                e.Graphics.TranslateTransform(bounds.Left,bounds.Top);
                e.Graphics.ScaleTransform(scale,scale);
                e.Graphics.SmoothingMode=SmoothingMode.AntiAlias;
                using(var pen=new Pen(color,1.8f) {StartCap=LineCap.Round,EndCap=LineCap.Round,LineJoin=LineJoin.Round})
                    e.Graphics.DrawPath(pen,path);
            } finally {e.Graphics.Restore(state);}
        }
        Forms.ToolStripMenuItem AddAction(Forms.ToolStripItemCollection items,string name,string label,string geometry,Action action) {
            var item=TrayItem(name,label,geometry);
            item.Click+=delegate {Guard(action);};
            items.Add(item);
            return item;
        }
        sealed class TrayColors : Forms.ProfessionalColorTable {
            public override Color ToolStripDropDownBackground {get{return Color.FromArgb(244,251,255);}}
            public override Color MenuItemSelected {get{return Color.FromArgb(211,242,238);}}
            public override Color MenuItemBorder {get{return MenuItemSelected;}}
            public override Color MenuBorder {get{return Color.FromArgb(121,174,187);}}
            public override Color SeparatorDark {get{return MenuBorder;}}
            public override Color SeparatorLight {get{return ToolStripDropDownBackground;}}
        }
        sealed class TrayRenderer : Forms.ToolStripProfessionalRenderer {
            public TrayRenderer(TrayColors colors) : base(colors) {RoundedEdges=false;}

            protected override void OnRenderToolStripBackground(Forms.ToolStripRenderEventArgs e) {
                var bounds=e.ToolStrip.ClientRectangle;
                if(bounds.Width<=0 || bounds.Height<=0) return;
                using(var light=new LinearGradientBrush(bounds,Color.White,Color.White,26f)) {
                    light.InterpolationColors=new ColorBlend {
                        Colors=new[] {Color.FromArgb(228,247,245),Color.White,Color.FromArgb(234,244,255)},
                        Positions=new[] {0f,0.55f,1f}
                    };
                    e.Graphics.FillRectangle(light,bounds);
                }
            }
            protected override void OnRenderImageMargin(Forms.ToolStripRenderEventArgs e) {
                // The icon column shares the same continuous light as the menu labels.
            }
        }
        void BuildTray() {
            var colors=new TrayColors();
            var renderer=new TrayRenderer(colors);
            var corners=(Type)Execute(s=>s.AddScript("[OfficeChatTrayRenderer]"));
            var applyCorners=(Action<IntPtr,bool>)Delegate.CreateDelegate(typeof(Action<IntPtr,bool>),
                corners.GetMethod("ApplyCorners"));
            var systemRenderer=new Forms.ToolStripSystemRenderer();
            renderer.RenderItemImage+=DrawTrayGlyph;
            systemRenderer.RenderItemImage+=DrawTrayGlyph;
            var canvas=colors.ToolStripDropDownBackground;
            var ink=Color.FromArgb(28,53,69);
            var menu=new Forms.ContextMenuStrip {
                AccessibleName="Офісний чат",ShowImageMargin=true,Padding=new Forms.Padding(8,10,8,10),
                Font=(Font)Execute(s=>s.AddScript("Get-ChatFont Body"))
            };
            AddAction(menu.Items,"Compose","Відкрити чат",MaterialIcons.Chat,OpenComposer);
            var more=TrayItem("More","Додатково",MaterialIcons.More);
            menu.Items.Add(more);
            var extra=more.DropDown;
            extra.Padding=menu.Padding;
            limitMenu=AddAction(extra.Items,"LimitPanel","Ліміти ШІ",MaterialIcons.Office,ToggleLimitPanel);
            AddAirDropSettings(extra.Items);
            var dropSettings=((Forms.ToolStripMenuItem)extra.Items["AirDropSettings"]).DropDownItems;
            dropSettings.Add(new Forms.ToolStripSeparator());
            BuildEdgeMenu(dropSettings);
            AddAirDropShellMenu(dropSettings);
            AddAction(extra.Items,"Connection","Мережа і діагностика",MaterialIcons.Network,ShowPeers);
            if(!String.IsNullOrEmpty(Environment.GetEnvironmentVariable("LED_FORGE_TRAY_UPDATE")))
                updateItem=AddAction(extra.Items,"UpdateCheck","Перевірити оновлення",MaterialIcons.Update,delegate {CheckUpdate(true);});
            if(!String.IsNullOrEmpty(Environment.GetEnvironmentVariable("LED_FORGE_TRAY_RESTART")))
                restartItem=AddAction(extra.Items,"Restart","Перезапустити агента",MaterialIcons.Restart,delegate {
                    if(Convert.ToBoolean(Call("restart")["requested"])) restartItem.Enabled=false;
                    else throw new InvalidOperationException("Не вдалося передати запит агенту.");
                });
            extra.Items.Add(new Forms.ToolStripSeparator());
            AddAction(extra.Items,"Exit","Вийти",MaterialIcons.Exit,ExitChat);
            Action<Forms.ToolStripDropDown> style=delegate(Forms.ToolStripDropDown popup) {
                bool highContrast=Forms.SystemInformation.HighContrast;
                if(highContrast) {
                    popup.Renderer=systemRenderer;
                    popup.ResetBackColor();
                    popup.ResetForeColor();
                } else {
                    popup.Renderer=renderer;
                    popup.BackColor=canvas;
                    popup.ForeColor=ink;
                }
                applyCorners(popup.Handle,highContrast);
            };
            menu.Opening+=delegate {style(menu);};
            extra.Opening+=delegate {style(extra);};
            appIcon=Icon.ExtractAssociatedIcon(System.Reflection.Assembly.GetExecutingAssembly().Location);
            badgeFill=Color.FromArgb(169,66,64);
            badgeInk=Color.White;
            tray=new Forms.NotifyIcon {Icon=appIcon,Text="Офісний чат",ContextMenuStrip=menu};
            tray.MouseClick+=delegate(object sender,Forms.MouseEventArgs e) {
                if(e.Button==Forms.MouseButtons.Left) Guard(OpenComposer);
            };
            tray.Visible=true;
        }
        Icon CreateBadge(string label) {
            const int size=32;
            using(var bitmap=new Bitmap(size,size))
            using(var graphics=Graphics.FromImage(bitmap))
            using(var fill=new SolidBrush(Forms.SystemInformation.HighContrast ? System.Drawing.SystemColors.Highlight : badgeFill))
            using(var ink=new SolidBrush(Forms.SystemInformation.HighContrast ? System.Drawing.SystemColors.HighlightText : badgeInk))
            using(var font=new Font("Segoe UI",label.Length>1 ? 14 : 18, System.Drawing.FontStyle.Bold,GraphicsUnit.Pixel))
            using(var format=new StringFormat {Alignment=StringAlignment.Center,LineAlignment=StringAlignment.Center}) {
                graphics.SmoothingMode=SmoothingMode.AntiAlias;
                graphics.TextRenderingHint=System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
                graphics.DrawIcon(appIcon,new Rectangle(0,0,size,size));
                var bounds=new RectangleF(label.Length>1 ? 3 : 9,8,label.Length>1 ? 29 : 23,24);
                graphics.FillEllipse(fill,bounds);
                graphics.DrawString(label,font,ink,bounds,format);
                IntPtr handle=bitmap.GetHicon();
                try {using(var borrowed=Icon.FromHandle(handle)) return (Icon)borrowed.Clone();}
                finally {DestroyIcon(handle);}
            }
        }
        void SetTrayUnread(int count) {
            count=Math.Max(0,count);
            if(tray==null || count==unread) return;
            string label=count>99 ? "99+" : count.ToString(System.Globalization.CultureInfo.InvariantCulture);
            if(count<=99 || unread<=99) {
                var next=count>0 ? CreateBadge(label) : null;
                tray.Icon=next ?? appIcon;
                if(unreadIcon!=null) unreadIcon.Dispose();
                unreadIcon=next;
            }
            tray.Text=count>0 ? "Офісний чат · Непрочитані ("+count+")" : "Офісний чат";
            unread=count;
        }
        void RefreshTray() {
            if(polling || stopping) return;
            polling=true;
            try {
                PollComposer();
                RefreshEdgeRoster();
                // Composer attachment work shares this runspace. Skip a poll while it is busy.
                if(!Monitor.TryEnter(backendLock)) return;
                try {
                    PollInbox();
                    SetTrayUnread(UnreadCount());
                } finally {Monitor.Exit(backendLock);}
                if(updateStarted!=default(DateTime)) CheckUpdate(false);
            } catch(Exception ex) {WriteFailure(Root,ex);}
            finally {polling=false;}
        }
        void CheckUpdate(bool request) {
            int code=Convert.ToInt32(Call(request ? "update-check" : "update-status")["code"]);
            if(request) updateStarted=DateTime.UtcNow;
            if((code==1 || code==2) && DateTime.UtcNow-updateStarted<TimeSpan.FromSeconds(90)) {
                updateItem.Enabled=false;
                updateItem.Text="Перевіряємо оновлення…";
                return;
            }
            string[] messages={"Доступних оновлень немає.","Перевірка не вдалася.","Оновлення підготовлено до встановлення.",
                "Оновленнями керує Windows-хаб.","Повторіть перевірку за хвилину.","Перевірку відкладено."};
            updateStarted=default(DateTime);
            updateItem.Enabled=true;
            updateItem.Text="Перевірити оновлення";
            tray.ShowBalloonTip(4000,"Оновлення агента",code>=3 && code<=8 ? messages[code-3] : "Агент не відповів.",Forms.ToolTipIcon.Info);
        }
    }
}
