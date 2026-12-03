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
                if(shell.HadErrors) throw new InvalidOperationException(shell.Streams.Error[0].ToString());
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
. (Join-Path $InstallDirectory 'agent_chat_ui.ps1') -MailboxRoot $MailboxRoot
. $BridgePath",false));
                BuildTray();
                signals=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(80)};
                signals.Tick+=delegate {
                    if((stop!=null && stop.WaitOne(0)) || (parent!=null && parent.HasExited)) { ExitChat(); return; }
                    if(open.WaitOne(0)) Guard(OpenOfficeMap);
                };
                poll=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(1500)};
                poll.Tick+=delegate {RefreshTray();};
                application.SessionEnding+=delegate {ExitChat();};
                signals.Start(); poll.Start();
                if(show) Guard(OpenOfficeMap);
                RefreshTray();
                application.Run();
            } finally {
                if(signals!=null) signals.Stop();
                if(poll!=null) poll.Stop();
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
            try {SaveOnExit();} catch(Exception ex) {WriteFailure(Root,ex);}
            Application.Current.Shutdown();
        }
        void Guard(Action action) {
            try {action();} catch(Exception ex) {
                WriteFailure(Root,ex);
                if(tray!=null) tray.ShowBalloonTip(4000,"Офісний чат",ex.Message,Forms.ToolTipIcon.Warning);
            }
        }
        Forms.ToolStripMenuItem AddAction(Forms.ToolStripItemCollection items,string name,string label,Action action) {
            var item=new Forms.ToolStripMenuItem(label) {Name=name,Padding=new Forms.Padding(10,8,16,8)};
            item.Click+=delegate {Guard(action);};
            items.Add(item);
            return item;
        }
        void BuildTray() {
            // The signed wrapper loads the original glyph renderer into this AppDomain.
            var renderer=(Forms.ToolStripRenderer)Execute(s=>s.AddScript(
                "[OfficeChatTrayRenderer]::new($chatColors.Soft,$chatColors.Line,$chatColors.Accent)"));
            var applyCorners=(Action<IntPtr,bool>)Delegate.CreateDelegate(typeof(Action<IntPtr,bool>),
                renderer.GetType().GetMethod("ApplyCorners"));
            var canvas=(Color)Execute(s=>s.AddScript("$chatColors.Canvas"));
            var ink=(Color)Execute(s=>s.AddScript("$chatColors.Ink"));
            var menu=new Forms.ContextMenuStrip {
                AccessibleName="Офісний чат",ShowImageMargin=true,Padding=new Forms.Padding(6,8,6,8),
                Font=(Font)Execute(s=>s.AddScript("Get-ChatFont Body"))
            };
            AddAction(menu.Items,"Compose","Відкрити чат",OpenOfficeMap);
            var more=new Forms.ToolStripMenuItem("Додатково") {Name="More",Padding=new Forms.Padding(10,8,16,8)};
            menu.Items.Add(more);
            var extra=more.DropDown;
            extra.Padding=menu.Padding;
            AddAction(extra.Items,"Connection","Мережа і діагностика",ShowPeers);
            if(!String.IsNullOrEmpty(Environment.GetEnvironmentVariable("LED_FORGE_TRAY_UPDATE")))
                updateItem=AddAction(extra.Items,"UpdateCheck","Перевірити оновлення",delegate {CheckUpdate(true);});
            if(!String.IsNullOrEmpty(Environment.GetEnvironmentVariable("LED_FORGE_TRAY_RESTART")))
                restartItem=AddAction(extra.Items,"Restart","Перезапустити агента",delegate {
                    if(Convert.ToBoolean(Call("restart")["requested"])) restartItem.Enabled=false;
                    else throw new InvalidOperationException("Не вдалося передати запит агенту.");
                });
            extra.Items.Add(new Forms.ToolStripSeparator());
            AddAction(extra.Items,"Exit","Вийти",ExitChat);
            Action<Forms.ToolStripDropDown> style=delegate(Forms.ToolStripDropDown popup) {
                bool highContrast=Forms.SystemInformation.HighContrast;
                if(highContrast) {
                    popup.RenderMode=Forms.ToolStripRenderMode.System;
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
            badgeFill=(Color)Execute(s=>s.AddScript("$chatColors.Accent"));
            badgeInk=(Color)Execute(s=>s.AddScript("$chatColors.Surface"));
            tray=new Forms.NotifyIcon {Icon=appIcon,Text="Офісний чат",ContextMenuStrip=menu};
            tray.MouseClick+=delegate(object sender,Forms.MouseEventArgs e) {
                if(e.Button==Forms.MouseButtons.Left) Guard(OpenOfficeMap);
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
