"""Exercise the installed WPF controls against a previous, unpacked Windows agent on loopback."""
import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile

from test_peer_chat_processes import HERE, put, queue, read, states, until


def verify(current, previous):
    if int((previous / "agent-version.txt").read_text()) >= int((current / "agent-version.txt").read_text()):
        raise ValueError("Expected an older peer package")
    env = {k: v for k, v in os.environ.items() if k.upper() != "PSMODULEPATH"}
    options = dict(env=env, creationflags=subprocess.CREATE_NO_WINDOW)
    ps = ["powershell.exe", "-NoProfile", "-STA", "-ExecutionPolicy", "RemoteSigned"]
    with tempfile.TemporaryDirectory(prefix="wpf-old-peer-") as temp, ExitStack() as logs:
        base = Path(temp)
        roots = [base / "new", base / "old"]
        ids = [secrets.token_hex(4).upper(), secrets.token_hex(4).upper()]
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind(("127.0.0.2", 0))
            port = sock.getsockname()[1]
        workers = []
        wrapper = None
        try:
            for i, (root, release, name) in enumerate(zip(roots, (current, previous), ("Олексій", "Влад"))):
                root.mkdir()
                put(root / "endpoint.json", dict(Host="127.0.0.1", HttpPort=1, Account="53197668", Device="123456"))
                log = logs.enter_context((base / (root.name+".log")).open("wb"))
                workers.append(subprocess.Popen(ps + ["-File", str(HERE/"test_peer_chat_process_host.ps1"),
                    "-Root", str(root), "-Client", ids[i], "-Name", name, "-BindAddress", f"127.0.0.{2+i}",
                    "-DiscoveryAddress", f"127.0.0.{3-i}", "-DiscoveryPort", str(port),
                    "-HeadlessDirectory", str(release)], stdout=log, stderr=log, **options))
            a,b=roots
            until("old and new peer pairing",lambda: all(any(row["id"]==ids[1-i] and row.get("online")
                for row in read(root/"roster.json").get("agents",[])) for i,root in enumerate(roots)),workers)
            env["LF_TEST_UI"] = str(current/"agent_chat_ui.ps1")
            env["LF_TEST_ROOT"] = str(a)
            # The parent holds its normal stop event until the disposable fixture closes.
            script = """$stop=[Threading.ManualResetEvent]::new($false)
$ErrorActionPreference='Stop'
& $env:LF_TEST_UI -MailboxRoot $env:LF_TEST_ROOT -ChatStopEvent $stop -ShowComposer"""
            wrapper = subprocess.Popen(ps+["-Command",script], **options)
            def ui_pid():
                result=subprocess.check_output(ps+["-Command",
                    "Get-CimInstance Win32_Process -Filter \"ParentProcessId="+str(wrapper.pid)+
                    "\" | Where-Object Name -Match 'chat.*exe' | Select-Object -First 1 -ExpandProperty ProcessId"],
                    **options,text=True).strip()
                return int(result) if result else None
            ui=until("WPF child process",ui_pid,[*workers,wrapper],seconds=45)
            def act(action,text,attachment=None):
                result=subprocess.run(ps+["-File",str(HERE/"test_wpf_legacy_actions.ps1"),"-UiPid",str(ui),
                    "-PeerId",ids[1],"-Action",action,"-Text",text]+(["-FilePath",str(attachment)] if attachment else []),
                    stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=60,**options)
                if result.returncode:
                    raise AssertionError(result.stdout.decode("utf-8","replace"))
            def delivered(text):
                for f in (b/"inbox").glob("*.json"):
                    message=read(f)
                    if message.get("text")==text and message.get("sender_id")==ids[0]:
                        return states(a,f.stem).get(ids[1])=="delivered"
                return False
            text="Перевірка WPF → попередній агент"
            sample=base/"Office chat sample.bin"
            sample.write_bytes(os.urandom(96*1024))
            act("Send",text,sample)
            until("old peer accepted composed message",lambda: delivered(text),workers)
            assert (b/"Downloads"/sample.name).read_bytes()==sample.read_bytes()
            incoming=queue(b,[ids[0]],"Відповідь зі старого агента")
            until("new worker accepted old message",lambda: states(b,incoming).get(ids[0])=="delivered",workers)
            response="Відповідь зі сповіщення WPF"
            act("Reply",response)
            until("old peer received WPF inline reply",lambda: delivered(response),workers)
            print("PASS WPF composer and attachment picker, legacy peer Downloads, reverse message, toast reply and authenticated receipts.")
        except Exception:
            error_log=roots[0]/"office-chat-error.log"
            if error_log.is_file(): print(error_log.read_text(encoding="utf-8-sig",errors="replace")[-1600:])
            raise
        finally:
            if wrapper and wrapper.poll() is None:
                subprocess.run(["taskkill","/PID",str(wrapper.pid),"/T","/F"],stdout=subprocess.DEVNULL,**options)
            for root in roots:
                if root.exists(): (root/"stop").touch()
            for child in workers:
                try: child.wait(timeout=15)
                except subprocess.TimeoutExpired: child.kill();child.wait()


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("current",type=Path)
    parser.add_argument("previous",type=Path)
    args=parser.parse_args()
    verify(args.current.resolve(),args.previous.resolve())
