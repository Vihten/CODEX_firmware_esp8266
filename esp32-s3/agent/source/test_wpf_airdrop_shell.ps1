#requires -Version 5.1
# No tray, real registry, installed agent, mailboxes or network. Compile just
# the production shell partial against a minimal host in a disposable folder.
$ErrorActionPreference='Stop'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('office-shell-'+[guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($fixture)
try {
    $plain=[IO.Directory]::CreateDirectory((Join-Path $fixture 'plain')).FullName
    [IO.File]::WriteAllText((Join-Path $plain 'child.txt'),'test')
    $junction=Join-Path $fixture 'redirect'
    $null=New-Item -ItemType Junction -Path $junction -Target $plain
    $source=Join-Path $PSScriptRoot 'wpf\AirDropShell.cs'
    $probe=Join-Path $fixture 'Probe.cs'
    $exe=Join-Path $fixture 'Probe.exe'
    $code=@'
using System;
using System.Diagnostics;
using System.IO;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;
using Forms=System.Windows.Forms;

namespace OfficeChat {
    static class MaterialIcons { public const string FolderOpen=""; }
    partial class ChatApp {
        string Root,ConversationId="original",mapReturnConversation;
        bool composerBusy=false,composerLoaded=false,composerExit=false,stopping=false,showingMap=false,deskPublishing=false;
        object deskDrop=null;
        int opened;
        string[] selection;
        static void WriteFailure(string root,Exception ex) { throw ex; }
        static void Guard(Action a) { a(); }
        static Forms.ToolStripMenuItem AddAction(Forms.ToolStripItemCollection items,string id,string label,string icon,Action a) {
            throw new Exception("A temporary mailbox must not register a real tray action");
        }
        void OpenOfficeMap() { showingMap=true; opened++; }
        void PrepareDeskDrop(object recipient,string[] paths) {
            Check(showingMap && recipient==null,"Shell preselected a recipient or skipped the picker");
            selection=paths;
        }

        sealed class MockStore : AirDropVerb.IStore {
            public string Value,Icon;
            public int Writes,Removals;
            public string Read() { return Value; }
            public void Write(string command,string icon) { Value=command; Icon=icon; Writes++; }
            public void Remove() { Removals++; Value=Icon=null; }
        }

        static void Check(bool ok,string why) {
            if(!ok) throw new Exception(why);
        }

        static void Registration() {
            var store=new MockStore();
            string old=@"C:\Apps & Tools\old\OfficeChat.exe";
            string next=@"C:\Apps & Tools\new\OfficeChat.exe";
            Check(!AirDropVerb.Configure(store,old,null) && store.Writes==0,"Registered on first launch");
            Check(AirDropVerb.Configure(store,old,true),"Opt-in failed");
            Check(store.Value=="\""+old+"\" --airdrop-shell \"%1\"","Unsafe or unquoted command");
            Check(AirDropVerb.Configure(store,old,null) && store.Writes==1,"Unchanged verb rewritten");
            Check(AirDropVerb.Configure(store,next,null) && store.Writes==2 &&
                store.Icon=="\""+next+"\",0" && store.Value==AirDropVerb.Command(next),"Stale upgrade path");
            Check(!AirDropVerb.Configure(store,next,false) && store.Removals==1 &&
                !AirDropVerb.Configure(store,next,null) && store.Value==null,"Opt-out did not persist");
        }

        static void ParsePaths(string file,string folder,string mailbox) {
            string parsed;
            int code;
            Check(!TryRunAirDropShell(new[]{"--root",mailbox},out code),"Captured normal startup");
            foreach(string path in new[]{file,folder}) {
                Check(AirDropShellPipe.Parse(new[]{AirDropVerb.Switch,path},mailbox,out parsed) && parsed==path,
                    "Local path did not round-trip");
            }
            Check(!AirDropShellPipe.Parse(new[]{AirDropVerb.Switch,file,"--root",folder},mailbox,out parsed),"Accepted extra options");
            foreach(string bad in new[]{null,"","relative.txt",@"\\server\share\file.txt",@"\\?\C:\secret",
                @"\\.\pipe\inject",@"C:\",@"C:relative",@"C:\CON.txt",file+"\" --show-composer",
                file+":stream",file+"\r\n",file+" ",file+".",mailbox,Path.GetDirectoryName(mailbox),
                Path.Combine(mailbox,"internal.txt"),Path.Combine(folder,"..",Path.GetFileName(file)),
                Path.Combine(Path.GetDirectoryName(mailbox),@"redirect\child.txt")}) {
                Check(!AirDropShellPipe.Parse(new[]{AirDropVerb.Switch,bad},mailbox,out parsed),"Unsafe path "+bad);
            }
        }

        static void RoundTrip(string file,string folder,string mailbox) {
            string pipe="OfficeShellTest."+Guid.NewGuid().ToString("N");
            var result=new List<string>();
            Check(!AirDropShellPipe.Offer(pipe,file,25),"Connected before startup");
            using(var server=new AirDropShellPipe(pipe,mailbox,p=>{lock(result) result.Add(p);})) {
                string other=Path.Combine(Path.GetDirectoryName(mailbox),"Other.exe");
                File.Copy(AirDropShellPipe.Executable,other);
                using(var stranger=Process.Start(new ProcessStartInfo {
                    FileName=other,UseShellExecute=false,CreateNoWindow=true,
                    Arguments="--probe "+pipe+" \""+file+"\""
                })) Check(stranger.WaitForExit(5000) && stranger.ExitCode==3,"Accepted another executable");
                foreach(string bad in new[]{@"\\server\share\file",file+":stream",mailbox}) {
                    bool accepted=false;
                    try { accepted=AirDropShellPipe.Offer(pipe,bad,2000); }
                    catch(IOException) {} catch(AggregateException) {}
                    Check(!accepted,"Receiver accepted invalid path");
                }
                // Exercise Windows argv parsing and process identity with a
                // second copy of this isolated probe, never OfficeChat.exe.
                var processes=new List<Process>();
                for(int i=0;i<6;i++) {
                    string input=i%2==0 ? file : folder;
                    processes.Add(Process.Start(new ProcessStartInfo {
                        FileName=AirDropShellPipe.Executable,UseShellExecute=false,CreateNoWindow=true,
                        Arguments="--probe "+pipe+" \""+input+"\""
                    }));
                }
                foreach(var process in processes) using(process)
                    Check(process.WaitForExit(8000) && process.ExitCode==0,"Child IPC failed");
                lock(result) Check(result.Count==6 && result.FindAll(p=>p==file).Count==3 &&
                    result.FindAll(p=>p==folder).Count==3,"Changed selection");
            }
            using(var again=new AirDropShellPipe(pipe,mailbox,p=>{})) {
                Check(AirDropShellPipe.Offer(pipe,file,2000),"Could not re-enable");
            }
        }

        static void Picker(string file,string folder,string mailbox) {
            var host=new ChatApp {Root=mailbox,shellEnabled=true,composerBusy=true};
            host.AddAirDropShellMenu(null);
            host.InitAirDropShell();
            host.QueueShellPath(file);
            host.QueueShellPath(file);
            host.QueueShellPath(folder);
            var frame=new DispatcherFrame();
            var timer=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(700)};
            timer.Tick+=delegate {
                if(host.composerBusy) {
                    Check(host.opened==0,"Interrupted draft loading");
                    host.composerLoaded=true;
                    host.composerBusy=false;
                } else { timer.Stop(); frame.Continue=false; }
            };
            timer.Start();
            Dispatcher.PushFrame(frame);
            Check(host.opened==1 && host.selection.Length==2 && host.selection[0]==file &&
                host.selection[1]==folder && host.mapReturnConversation=="original","Batch or return conversation lost");
            host.deskDrop=new object();
            bool busy=false;
            try { host.OpenShellSelection(new[]{file}); } catch(IOException) {busy=true;}
            Check(busy && host.opened==1 && host.selection.Length==2,"Replaced existing preview");
            host.CloseAirDropShell();
        }

        [STAThread] static int Main(string[] args) {
            try {
                if(args.Length==3 && args[0]=="--probe") {
                    try { return AirDropShellPipe.Offer(args[1],args[2],3000) ? 0 : 2; }
                    catch(IOException) { return 3; }
                    catch(AggregateException) { return 3; }
                }
                string mailbox=Directory.CreateDirectory(Path.Combine(args[0],"mailbox")).FullName;
                File.WriteAllText(Path.Combine(mailbox,"internal.txt"),"test");
                string folder=Directory.CreateDirectory(Path.Combine(args[0],"Папка 1 & (2)")).FullName;
                string file=Path.Combine(args[0],"Звіт %TEMP% ' & ! $ (1) ^ [a].txt");
                File.WriteAllText(file,"test");
                Registration();
                ParsePaths(file,folder,mailbox);
                RoundTrip(file,folder,mailbox);
                Picker(file,folder,mailbox);
                Console.WriteLine("PASS mock opt-in/upgrade/removal, local paths, isolated multi-process IPC, foreign client rejection and draft-safe picker");
                return 0;
            } catch(Exception ex) {
                Console.Error.WriteLine(ex);
                return 1;
            }
        }
    }
}
'@
    [IO.File]::WriteAllText($probe,$code,[Text.UTF8Encoding]::new($true))
    $fx=[Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
    $csc=Join-Path $fx 'csc.exe'
    $refs=@('System','System.Core','System.Security','System.Drawing','System.Windows.Forms','WPF/WindowsBase') |
        ForEach-Object { "/reference:$fx/$_" + '.dll' }
    & $csc /nologo /langversion:5 /target:exe /codepage:65001 "/out:$exe" @refs $source $probe
    if($LASTEXITCODE) { throw 'Shell fixture compilation failed' }
    & $exe $fixture
    if($LASTEXITCODE) { throw 'Shell fixture failed' }
} finally {
    $full=(Resolve-Path -LiteralPath $fixture).ProviderPath
    if([IO.Path]::GetDirectoryName($full) -ieq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($full) -cmatch '^office-shell-[a-f0-9]{32}$') {
        $link=Join-Path $full 'redirect'
        if([IO.Directory]::Exists($link)) { [IO.Directory]::Delete($link) }
        Remove-Item -LiteralPath $full -Force -Recurse
    }
}
