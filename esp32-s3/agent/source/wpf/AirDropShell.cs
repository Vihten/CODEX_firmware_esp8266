using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;
using Forms=System.Windows.Forms;

namespace OfficeChat {
    // This single per-user verb covers both files and directories. The verb
    // itself is the opt-in, so deleting it also opts out across upgrades.
    internal static class AirDropVerb {
        internal const string Title="Надіслати через Офісний чат";
        internal const string Switch="--airdrop-shell";
        internal const string Key=@"Software\Classes\AllFileSystemObjects\shell\LEDForge.OfficeChat.AirDrop";
        const string Owner="LEDForge.OfficeChat.AirDrop.v1";

        internal static string Command(string exe) {
            // REG_SZ, no cmd / PowerShell / script interpreter. Only Explorer
            // substitutes the one quoted argument. Never expand environment data.
            if(exe.IndexOfAny(new[]{'"','%','\r','\n'})>=0 || !Path.IsPathRooted(exe))
                throw new InvalidDataException("Перевірте шлях до Офісного чату.");
            return "\""+exe+"\" "+Switch+" \"%1\"";
        }

        internal interface IStore {
            // null means absent. Refuse keys owned by another application.
            string Read();
            void Write(string command,string icon);
            void Remove();
        }

        internal static bool Configure(IStore store,string exe,bool? enable) {
            string old=store.Read();
            if(enable==false) {
                if(old!=null) store.Remove();
                return false;
            }
            if(old==null && enable!=true) return false;
            string command=Command(exe);
            if(command!=old) store.Write(command,"\""+exe+"\",0");
            return true;
        }

        internal sealed class Explorer : IStore {
            [DllImport("shell32.dll")]
            static extern void SHChangeNotify(int eventId,uint flags,IntPtr first,IntPtr second);

            static void CheckOwner(RegistryKey key) {
                if(!Object.Equals(key.GetValue("OfficeChatOwner"),Owner))
                    throw new IOException("Цей пункт меню Провідника належить іншій програмі.");
            }

            public string Read() {
                using(var key=Registry.CurrentUser.OpenSubKey(Key)) {
                    if(key==null) return null;
                    CheckOwner(key);
                    using(var cmd=key.OpenSubKey("command")) {
                        if(cmd==null) return "";
                        return cmd.GetValue("",null,RegistryValueOptions.DoNotExpandEnvironmentNames) as string ?? "";
                    }
                }
            }

            public void Write(string command,string icon) {
                bool created=false;
                try {
                    using(var key=Registry.CurrentUser.CreateSubKey(Key)) {
                        if(key.ValueCount==0 && key.SubKeyCount==0) {
                            key.SetValue("OfficeChatOwner",Owner,RegistryValueKind.String);
                            created=true;
                        } else CheckOwner(key);
                        key.SetValue("",Title,RegistryValueKind.String);
                        key.SetValue("Icon",icon,RegistryValueKind.String);
                        // Explorer invokes once per item. Coalesce the calls
                        // locally so every path gets its own quoted argument.
                        key.SetValue("MultiSelectModel","Document",RegistryValueKind.String);
                        using(var cmd=key.CreateSubKey("command"))
                            cmd.SetValue("",command,RegistryValueKind.String);
                    }
                } catch {
                    if(created) Remove();
                    throw;
                }
                SHChangeNotify(0x08000000,0,IntPtr.Zero,IntPtr.Zero);
            }

            public void Remove() {
                using(var key=Registry.CurrentUser.OpenSubKey(Key,true)) {
                    if(key==null) return;
                    CheckOwner(key);
                    key.DeleteSubKey("command",false);
                }
                Registry.CurrentUser.DeleteSubKey(Key,false);
                SHChangeNotify(0x08000000,0,IntPtr.Zero,IntPtr.Zero);
            }
        }
    }

    // There is no durable queue of shell requests and no send operation in
    // this protocol. Each client offers a single local path for the picker.
    internal sealed class AirDropShellPipe : IDisposable {
        const int MaxBytes=4096;
        static readonly UTF8Encoding StrictUtf8=new UTF8Encoding(false,true);
        static readonly Regex DeviceName=new Regex(
            @"\A(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[0-9\u00b9\u00b2\u00b3]) *(?:\.|\z)",
            RegexOptions.CultureInvariant|RegexOptions.IgnoreCase);
        readonly object gate=new object();
        readonly string name,root;
        readonly Action<string> receive;
        readonly PipeSecurity acl;
        NamedPipeServerStream listener;
        bool closed;

        [DllImport("kernel32.dll",SetLastError=true)]
        static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe,out int pid);
        [DllImport("kernel32.dll",SetLastError=true)]
        static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe,out int pid);

        internal static string Executable {
            get { using(var p=Process.GetCurrentProcess()) return p.MainModule.FileName; }
        }
        internal static string Mailbox {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),@"CodexLanAgent\chat"); }
        }
        internal static string PipeName {
            get {
                using(var identity=WindowsIdentity.GetCurrent())
                using(var p=Process.GetCurrentProcess())
                    return "LEDForge.OfficeChat.AirDrop.v1."+identity.User.Value+"."+p.SessionId;
            }
        }

        static bool SameApplication(int pid) {
            using(var self=Process.GetCurrentProcess())
            using(var other=Process.GetProcessById(pid))
                return self.SessionId==other.SessionId &&
                    String.Equals(self.MainModule.FileName,other.MainModule.FileName,StringComparison.OrdinalIgnoreCase);
        }

        internal static bool LocalItem(string path,string mailbox) {
            // Reject UNC, device paths, drive-relative names and alternate streams
            // before issuing any filesystem query, including existence checks.
            if(String.IsNullOrEmpty(path) || path.Length<4 || path.Length>1024 ||
                !((path[0]>='A' && path[0]<='Z') || (path[0]>='a' && path[0]<='z')) ||
                path[1]!=':' || path[2]!='\\' || path.IndexOf('/',3)>=0) return false;
            try {
                var parts=path.Substring(3).Split('\\');
                foreach(string part in parts) {
                    if(part.Length==0 || part.EndsWith(".",StringComparison.Ordinal) ||
                        part.EndsWith(" ",StringComparison.Ordinal) || part.IndexOfAny(Path.GetInvalidFileNameChars())>=0 ||
                        DeviceName.IsMatch(part)) return false;
                }
                if(parts[parts.Length-1].Length>120) return false;
                string drive=path.Substring(0,3);
                var type=new DriveInfo(drive).DriveType;
                if(type!=DriveType.Fixed && type!=DriveType.Removable && type!=DriveType.CDRom && type!=DriveType.Ram) return false;
                string current=drive;
                foreach(string part in parts) {
                    current=Path.Combine(current,part);
                    if((File.GetAttributes(current)&FileAttributes.ReparsePoint)!=0) return false;
                }
                string box=Path.GetFullPath(mailbox).TrimEnd('\\')+"\\";
                string item=Path.GetFullPath(path)+"\\";
                return !item.StartsWith(box,StringComparison.OrdinalIgnoreCase) &&
                       !box.StartsWith(item,StringComparison.OrdinalIgnoreCase);
            } catch(IOException) { return false; }
              catch(UnauthorizedAccessException) { return false; }
              catch(ArgumentException) { return false; }
              catch(NotSupportedException) { return false; }
              catch(System.Security.SecurityException) { return false; }
        }

        internal static bool Parse(string[] args,string mailbox,out string path) {
            path=null;
            if(args==null || args.Length!=2 || args[0]!=AirDropVerb.Switch || !LocalItem(args[1],mailbox)) return false;
            path=args[1];
            return true;
        }

        internal AirDropShellPipe(string pipeName,string mailbox,Action<string> onPath) {
            name=pipeName;
            root=mailbox;
            receive=onPath;
            acl=new PipeSecurity();
            acl.SetAccessRuleProtection(true,false);
            acl.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid,null),
                PipeAccessRights.FullControl,AccessControlType.Deny));
            using(var identity=WindowsIdentity.GetCurrent()) {
                acl.SetOwner(identity.User);
                acl.AddAccessRule(new PipeAccessRule(identity.User,PipeAccessRights.FullControl,AccessControlType.Allow));
            }
            listener=Create();
            Listen(listener);
        }

        NamedPipeServerStream Create() {
            return new NamedPipeServerStream(name,PipeDirection.InOut,1,PipeTransmissionMode.Message,
                PipeOptions.Asynchronous,MaxBytes,64,acl);
        }

        async Task ReadRequest(NamedPipeServerStream pipe) {
            int pid;
            if(!GetNamedPipeClientProcessId(pipe.SafePipeHandle,out pid) || !SameApplication(pid)) return;
            var data=new byte[MaxBytes];
            int count=await pipe.ReadAsync(data,0,data.Length).ConfigureAwait(false);
            if(count==0 || !pipe.IsMessageComplete) return;
            string path=StrictUtf8.GetString(data,0,count);
            if(!LocalItem(path,root)) return;
            lock(gate) {
                if(closed) return;
                receive(path);
            }
            await pipe.WriteAsync(new byte[]{1},0,1).ConfigureAwait(false);
        }

        async void Listen(NamedPipeServerStream pipe) {
            for(;;) {
                try {
                    using(pipe) {
                        await Task.Factory.FromAsync(pipe.BeginWaitForConnection,pipe.EndWaitForConnection,null).ConfigureAwait(false);
                        // The timeout owns only this connection. A late callback
                        // cannot disconnect the next file in a multi-selection.
                        using(var timeout=new Timer(p=>((NamedPipeServerStream)p).Dispose(),pipe,3500,Timeout.Infinite))
                            await ReadRequest(pipe).ConfigureAwait(false);
                    }
                } catch(Exception) { /* Disconnected, expired or malformed request. */ }
                for(;;) {
                    lock(gate) {
                        if(closed) return;
                        try { listener=pipe=Create(); break; }
                        catch(IOException) { }
                        catch(UnauthorizedAccessException) { }
                    }
                    await Task.Delay(100).ConfigureAwait(false);
                }
            }
        }

        internal static bool Offer(string pipeName,string path,int waitMs) {
            using(var pipe=new NamedPipeClientStream(".",pipeName,PipeDirection.InOut,
                PipeOptions.Asynchronous,TokenImpersonationLevel.Identification)) {
                try { pipe.Connect(waitMs); } catch(TimeoutException) { return false; }
                int pid;
                if(!GetNamedPipeServerProcessId(pipe.SafePipeHandle,out pid) || !SameApplication(pid))
                    throw new IOException();
                byte[] data=StrictUtf8.GetBytes(path);
                if(data.Length==0 || data.Length>MaxBytes) throw new InvalidDataException();
                pipe.Write(data,0,data.Length);
                var ack=new byte[1];
                var read=pipe.ReadAsync(ack,0,1);
                if(!read.Wait(4500) || read.Result!=1 || ack[0]!=1) throw new IOException();
                return true;
            }
        }

        public void Dispose() {
            lock(gate) {
                closed=true;
                if(listener!=null) listener.Dispose();
            }
        }
    }

    partial class ChatApp {
        AirDropShellPipe shellListener;
        Forms.ToolStripMenuItem shellMenu;
        DispatcherTimer shellBatch;
        DateTime shellLoadDeadline;
        readonly List<string> shellPaths=new List<string>();
        readonly AirDropVerb.IStore shellStore=new AirDropVerb.Explorer();
        // The tray controls the owned verb even when its listener could not start.
        bool shellRegistered, shellEnabled;
        int shellGeneration;

        // Called from Main before normal options and singleton handling.
        static bool TryRunAirDropShell(string[] args,out int exitCode) {
            exitCode=1;
            if(args==null || args.Length==0 || args[0]!=AirDropVerb.Switch) return false;
            string path;
            if(!AirDropShellPipe.Parse(args,AirDropShellPipe.Mailbox,out path)) {
                Forms.MessageBox.Show("Виберіть доступний файл або папку на локальному диску. Мережеві шляхи та посилання не підтримуються.",
                    AirDropVerb.Title,Forms.MessageBoxButtons.OK,Forms.MessageBoxIcon.Information);
                return true;
            }
            try {
                string name=AirDropShellPipe.PipeName;
                if(!AirDropShellPipe.Offer(name,path,900)) {
                    // Explorer may have launched several clients. Start the
                    // existing agent route once while all clients wait for IPC.
                    bool first;
                    using(var startup=new EventWaitHandle(false,EventResetMode.ManualReset,@"Local\"+name+".Start",out first)) {
                        if(first) LaunchInstalledChat();
                        if(!AirDropShellPipe.Offer(name,path,30000)) throw new TimeoutException();
                    }
                }
                exitCode=0;
            } catch(Exception) {
                Forms.MessageBox.Show("Не вдалося передати вибір в Офісний чат. Відкрийте чат і повторіть спробу.",
                    AirDropVerb.Title,Forms.MessageBoxButtons.OK,Forms.MessageBoxIcon.Warning);
            }
            return true;
        }

        // Only the fixed installer-owned launcher is eligible for cold start.
        // The selected file is never passed to a script or shell interpreter.
        static void LaunchInstalledChat() {
            string install=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                @"LED Forge\Codex LAN Agent");
            string launcher=Path.Combine(install,"open_office_chat.vbs");
            if(new AirDropVerb.Explorer().Read()!=AirDropVerb.Command(AirDropShellPipe.Executable) ||
                !AirDropShellPipe.LocalItem(launcher,AirDropShellPipe.Mailbox)) throw new IOException();
            var start=new ProcessStartInfo {
                FileName=Path.Combine(Environment.SystemDirectory,"wscript.exe"),
                Arguments="//B //Nologo \""+launcher+"\"",
                WorkingDirectory=install,UseShellExecute=false,CreateNoWindow=true
            };
            using(Process.Start(start)) { }
        }

        // Explorer belongs to the installed user's mailbox. Development and
        // isolated mailboxes must never take over that user's context menu.
        bool InstalledShellMailbox {
            get { return String.Equals(Root,AirDropShellPipe.Mailbox,StringComparison.OrdinalIgnoreCase); }
        }

        void AddAirDropShellMenu(Forms.ToolStripItemCollection items) {
            if(!InstalledShellMailbox) return;
            shellMenu=AddAction(items,"AirDropShell","",MaterialIcons.FolderOpen,delegate {
                SetAirDropShell(!shellRegistered);
            });
            UpdateAirDropShellMenu();
        }

        void UpdateAirDropShellMenu() {
            if(shellMenu!=null)
                shellMenu.Text=shellRegistered ? "Прибрати AirDrop з меню Провідника" : "Додати AirDrop до меню Провідника";
        }

        void InitAirDropShell() {
            if(!InstalledShellMailbox) return;
            SetAirDropShell(null);
        }

        void SetAirDropShell(bool? enabled) {
            try {
                if(enabled==false) {
                    shellRegistered=AirDropVerb.Configure(shellStore,"",false);
                    CloseAirDropShell();
                    return;
                }
                if(!enabled.HasValue) {
                    shellRegistered=shellStore.Read()!=null;
                    if(!shellRegistered) return;
                }
                if(shellListener!=null) return;
                var ui=Dispatcher.CurrentDispatcher;
                int generation=++shellGeneration;
                var pipe=new AirDropShellPipe(AirDropShellPipe.PipeName,Root,delegate(string path) {
                    if(!ui.HasShutdownStarted) ui.BeginInvoke(new Action(delegate {
                        if(!stopping && shellEnabled && generation==shellGeneration) QueueShellPath(path);
                    }));
                });
                try {
                    shellRegistered=AirDropVerb.Configure(shellStore,AirDropShellPipe.Executable,enabled);
                    shellEnabled=shellRegistered;
                    if(shellEnabled) shellListener=pipe;
                } finally {
                    if(shellListener!=pipe) pipe.Dispose();
                }
            } catch(Exception ex) {
                // A failed update may still leave an older registration in place.
                try { shellRegistered=shellStore.Read()!=null; } catch(Exception) { /* Keep last known ownership. */ }
                WriteFailure(Root,ex);
                throw new IOException("Не вдалося змінити меню Провідника. Перевірте доступ до налаштувань Windows.",ex);
            } finally { UpdateAirDropShellMenu(); }
        }

        void CloseAirDropShell() {
            shellEnabled=false;
            ++shellGeneration;
            if(shellListener!=null) { shellListener.Dispose(); shellListener=null; }
            if(shellBatch!=null) { shellBatch.Stop(); shellBatch=null; }
            shellPaths.Clear();
        }

        void QueueShellPath(string path) {
            if(shellBatch==null) {
                shellBatch=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(500)};
                shellBatch.Tick+=delegate {
                    // The installed launcher can already be restoring a saved
                    // draft. Let that load finish before switching to the map.
                    if(composerBusy && !composerLoaded && DateTime.UtcNow<shellLoadDeadline) return;
                    shellBatch.Stop();
                    string[] paths=shellPaths.ToArray();
                    shellPaths.Clear();
                    if(!stopping && shellEnabled && paths.Length>0)
                        Guard(delegate { OpenShellSelection(paths); });
                };
            }
            if(shellPaths.Count==0) shellLoadDeadline=DateTime.UtcNow.AddSeconds(10);
            if(!shellPaths.Exists(p=>String.Equals(p,path,StringComparison.OrdinalIgnoreCase)) && shellPaths.Count<=512)
                shellPaths.Add(path);
            shellBatch.Stop();
            shellBatch.Start();
        }

        void OpenShellSelection(string[] paths) {
            if(composerExit) return;
            if(paths.Length>512) throw new IOException("Оберіть до 512 вкладень за раз.");
            if(deskDrop!=null || deskPublishing || composerBusy)
                throw new IOException("Завершіть поточну дію в чаті й повторіть вибір у Провіднику.");
            if(!showingMap) mapReturnConversation=ConversationId ?? "";
            OpenOfficeMap();
            PrepareDeskDrop(null,paths);
        }
    }
}
