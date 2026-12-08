"""Loopback-only fixture for test_agent_chat_ipc.ps1."""
import hashlib
import hmac
import json
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import sys

root = Path(sys.argv[1])
key = bytes.fromhex((root / "fixture.key").read_text())
client = "01020304"
boot = "0123456789abcdef"
incoming = "12345678-1234-4123-8123-123456789abc"
sequence = 0


def mac(value):
    return hmac.new(key, value.encode(), hashlib.sha256).hexdigest()


class Relay(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        global sequence
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        op = self.path.removeprefix("/chat/")
        with (root / "calls").open("a") as output:
            print(op, file=output)
        mode = (root / "mode").read_text().strip()
        current_boot = "aaaaaaaaaaaaaaaa" if mode == "reboot" else boot
        seq = self.headers.get("X-Chat-Seq", "")
        mid = self.headers.get("X-Chat-Id", "")
        to = self.headers.get("X-Chat-To", "")
        if op == "auto-enroll":
            self.auto_enroll(body, current_boot, mode)
            return
        if op != "state":
            value = "\n".join(["LFCHAT1", current_boot, client, seq, self.path, mid, to, body])
            if (self.headers.get("X-Chat-Mac") != mac(value) or
                    self.headers.get("X-Chat-Client") != client or int(seq) <= sequence):
                self.send_error(403)
                return
            sequence = int(seq)
        if mode == "redirect":
            self.send_response(302)
            self.send_header("Location", "/unexpected")
            self.end_headers()
            return
        result = {"ok": True}
        if op == "state":
            result = {"boot": current_boot}
        elif op == "roster":
            result = {"self_id": client, "agents": [
                {"id": "board", "name": "Board", "online": True},
                {"id": "AABBCCDD", "name": "Fixture", "online": True}]}
            if mode.startswith("speed-"):
                result["board_scroll_speed"] = True
        elif op == "inbox":
            result = {"messages": []}
            if mode in ("delivery", "ackfail"):
                result["messages"].append({"id": incoming, "sender_id": "AABBCCDD",
                                          "sender_name": "Fixture", "text": "hello\nworld"})
        elif op == "ack":
            if mid != incoming or not any((root / sub / (mid + ".json")).exists()
                                          for sub in ("inbox", "seen")):
                self.send_error(400)
                return
            if mode == "ackfail":
                self.send_error(503)
                return
        elif op == "send":
            expected_to = {"speed-400": "board@400", "speed-lost": "board@400",
                           "speed-50": "board@50"}.get(mode, "board")
            if body != "test\n\u2603\ufe0f\U0001f602\U0001f642\U0001f44d\u2705\U0001f44b\u2764\ufe0f\U0001f389" or to != expected_to:
                self.send_error(400)
                return
            if mode in ("uncertain", "speed-lost"):
                self.send_error(503)
                return
        else:
            self.send_error(404)
            return
        data = json.dumps(result, separators=(",", ":"))
        if mode == "oversize":
            data = "x" * 8193
        self.send_response(200)
        self.send_header("Content-Length", str(len(data.encode())))
        if op != "state" and mode != "unsigned" and not (mode == "speed-unsigned" and op == "roster"):
            self.send_header("X-Chat-Reply", mac("\n".join(["LFCHAT1-REPLY", current_boot, client, seq, data])))
        self.end_headers()
        self.wfile.write(data.encode())

    def auto_enroll(self, body, current_boot, mode):
        # Mirrors firmware chatAutoEnroll: key = HMAC(update secret, "LFCHAT1-KEY\n<ID>\n").
        global key, sequence
        fields = dict(part.split("=", 1) for part in body.split("&") if "=" in part)
        secret = bytes.fromhex((root / "fixture.secret").read_text().strip())
        derived = hmac.new(secret, ("LFCHAT1-KEY\n" + client + "\n").encode(), hashlib.sha256).digest()
        proof = hmac.new(derived, "\n".join(["LFCHAT1-AUTO", current_boot, client]).encode(), hashlib.sha256).hexdigest()
        if fields.get("client") != client or fields.get("mac") != proof:
            self.send_error(403)
            return
        if mode == "autoconflict":
            self.send_error(409)
            return
        status = 202 if mode == "autopending" else 200
        data = '{"state":"%s"}' % ("pending" if status == 202 else "enrolled")
        if status == 200:
            key = derived
            sequence = 0
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        signature = hmac.new(derived, "\n".join(["LFCHAT1-AUTO-REPLY", current_boot, client, data]).encode(),
                             hashlib.sha256).hexdigest()
        self.send_header("X-Chat-Reply", "0" * 64 if mode == "autoforged" else signature)
        self.end_headers()
        self.wfile.write(data.encode())


with HTTPServer(("127.0.0.1", 0), Relay) as server:
    (root / "port").write_text(str(server.server_port))
    server.serve_forever()
