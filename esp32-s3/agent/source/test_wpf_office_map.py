"""Drive the packed office map on loopback and verify every selected and excluded recipient."""
import argparse
import base64
from contextlib import ExitStack
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import tempfile
import threading

from test_peer_chat_processes import Board, HERE, Request, put, queue, read, until


def verify(package, screenshot, narrow_screenshot=None):
    ps = ["powershell.exe", "-NoProfile", "-STA", "-ExecutionPolicy", "RemoteSigned"]
    env = {k: v for k, v in os.environ.items() if k.upper() != "PSMODULEPATH"}
    options = dict(env=env, creationflags=subprocess.CREATE_NO_WINDOW)
    subprocess.run(ps + ["-File", str(HERE / "test_wpf_office_map_cell.ps1"),
                         "-PackageDirectory", str(package)], check=True, **options)
    with tempfile.TemporaryDirectory(prefix="wpf-map-") as temp, ExitStack() as cleanup:
        base = Path(temp)
        install = base / "package"
        install.mkdir()
        for name in ("agent_chat_ui.ps1", "agent_chat_ipc.ps1", "agent_update.ps1",
                     "agent_update_download.ps1", "agent_update_restart.ps1", "agent-version.txt"):
            shutil.copyfile(package / name, install / name)
        board = cleanup.enter_context(Board(("127.0.0.1", 0), Request))
        board.connections, board.paths, board.accepted, board.keys = 0, [], [], {}
        board.available, board.hold_next = True, False
        threading.Thread(target=board.serve_forever, daemon=True).start()
        cleanup.callback(board.shutdown)
        endpoint = dict(Host="127.0.0.1", HttpPort=board.server_port, Account="53197668", Device="123456")
        put(install / "controller-endpoint.json", endpoint)
        names = ["Олексій", "Влад", "Нестор", "Саша"]
        ids = [secrets.token_hex(4).upper() for _ in names]
        roots = [base / ident for ident in ids]
        pins, workers = {}, []
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.bind(("127.0.0.2", 0))
            port = probe.getsockname()[1]
        def stop_workers():
            for root in roots:
                if root.exists():
                    (root / "stop").touch()
            for worker in workers:
                try:
                    worker.wait(timeout=20)
                except subprocess.TimeoutExpired:
                    worker.kill()
                    worker.wait()
        cleanup.callback(stop_workers)
        for index, (root, ident, name) in enumerate(zip(roots, ids, names)):
            root.mkdir()
            put(root / "endpoint.json", endpoint)
            worker = subprocess.Popen(ps + ["-File", str(HERE / "test_peer_chat_process_host.ps1"),
                "-Root", str(root), "-Client", ident, "-Name", name,
                "-BindAddress", f"127.0.0.{index+2}", "-DiscoveryAddress", "127.0.0.2" if index else "127.0.0.3",
                "-DiscoveryPort", str(port), "-HeadlessDirectory", str(install)], **options)
            workers.append(worker)
            ready = until("loopback worker startup", lambda: read(root / "ready.json"), workers, seconds=45)
            pins[ident] = ready["pin"]
            board.keys[ident] = base64.b64decode(ready["key"])
        def paired():
            for i, root in enumerate(roots):
                peers = {p["id"] for p in read(root / "roster.json").get("agents", [])
                         if p.get("online") and p.get("trusted")}
                if not (set(ids[1:]) if i == 0 else {ids[0]}).issubset(peers):
                    return False
            return True
        until("three paired map recipients", paired, workers, seconds=55)
        wrapper = subprocess.Popen(ps + ["-File", str(install / "agent_chat_ui.ps1"),
                                         "-MailboxRoot", str(roots[0]), "-ShowComposer"], **options)
        def close_ui():
            if wrapper.poll() is None:
                subprocess.run(["taskkill", "/PID", str(wrapper.pid), "/T", "/F"], stdout=subprocess.DEVNULL, **options)
                wrapper.wait(timeout=10)
        cleanup.callback(close_ui)
        def find_ui():
            command = (f"Get-CimInstance Win32_Process -Filter 'ParentProcessId={wrapper.pid}' | "
                       "Where-Object Name -eq OfficeChat.exe | Select-Object -ExpandProperty ProcessId")
            return subprocess.check_output(ps + ["-Command", command], text=True, **options).strip()
        ui = until("packed map window", find_ui, [*workers, wrapper], seconds=45)
        cases = [
            ("MapSubset", "Повідомлення для двох колег і табло.", {ids[1], ids[2], "board"}),
            ("MapGroup", "Повідомлення для групи.", set(ids[1:])),
            ("MapAll", "Повідомлення для всіх і табло.", {*ids[1:], "board"}),
            ("MapBoard", "Повідомлення лише для табло.", {"board"}),
        ]
        def act(action, text):
            args = ["-UiPid", ui, "-Action", action, "-PeerId", ids[1], "-SecondPeer", ids[2],
                    "-ExcludedPeer", ids[3], "-Text", text]
            if screenshot and action == "MapSubset":
                args.extend(["-Screenshot", str(screenshot)])
            if narrow_screenshot and action == "MapSubset":
                args.extend(["-NarrowScreenshot", str(narrow_screenshot)])
            result = subprocess.run(ps + ["-File", str(HERE / "test_wpf_legacy_actions.ps1"), *args],
                                    capture_output=True, timeout=90, **options)
            if result.returncode:
                raise AssertionError((result.stdout + result.stderr).decode("utf-8", "replace"))
        for action, text, expected in cases:
            act(action, text)
            def delivered():
                matches = [row for file in (roots[0] / "deliveries").glob("*.json")
                           if (row := read(file)).get("text") == text]
                if not matches:
                    return False
                assert len(matches) == 1, matches
                journal = matches[0]
                targets = journal["targets"]
                assert len(targets) == len(expected) and {t["id"] for t in targets} == expected, targets
                for t in targets:
                    if t["id"] in pins:
                        assert t["pin"] == pins[t["id"]], t
                return journal["id"] if all(t["state"] == "delivered" for t in targets) else False
            mid = until(action + " authenticated receipts", delivered, workers, seconds=45)
            assert (mid.split("-")[2] == "8a11") == (action in ("MapGroup", "MapAll")), (action, mid)
            for ident, root in zip(ids[1:], roots[1:]):
                message = read(root / "inbox" / (mid + ".json"))
                if ident in expected:
                    assert message["text"] == text and message["sender_id"] == ids[0], message
                else:
                    assert not message, message
            assert board.accepted.count((mid, text)) == int("board" in expected), board.accepted
            if action == "MapBoard":
                act("BoardReceipt", text)
            print(f"PASS {action}: {len(expected)} exact targets, receipts and mailbox contents")
        recent_text="Оновлення від Саші."
        queue(roots[3], [ids[0]], recent_text)
        act("RecentThread", recent_text)
        print("PASS incoming direct message moved its conversation to the top and opened from the broadcast rail")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    parser.add_argument("--screenshot", type=Path)
    parser.add_argument("--narrow-screenshot", type=Path)
    args = parser.parse_args()
    verify(args.package.resolve(), args.screenshot, args.narrow_screenshot)
