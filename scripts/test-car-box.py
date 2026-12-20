#!/usr/bin/env python3
"""A stub of the car box's HTTP contract v1 (openspec/changes/car-sync/design.md) for CarSync tests.

Prints the chosen port on stdout. Everything lives in memory. Pairing code is 123456.
Test controls (no token): POST /local/set with a JSON object of any of
  freeBytes, reserveBytes, foreground, playing (list of paths), want (list of item ids),
  events (list of played events), fullAtEnd (bool: answer 507 after reading a PUT's body),
  slowPut (seconds to wait after each 1 MB of a PUT's body, to watch Sending in the app),
  dropAt (bytes: the next large PUT is cut off there, as a lost connection, its .part kept),
  token (set the paired token directly)
and GET /local/state → {catalog, files: {path: size}, ackedSeq, putCount}.
CAR_BOX_LOG=<file> logs each PUT; CAR_BOX_SAVE=<dir> keeps the bytes received, at their offsets.
"""
import http.server
import json
import os
import re
import socketserver
import sys
import threading
import time

PATH_RE = re.compile(r"^[0-9a-f]{32}/[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
CODE = "123456"

lock = threading.Lock()
state = {
    "boxId": "b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0",
    "freeBytes": 100_000_000_000,
    "reserveBytes": 5_368_709_120,
    "foreground": True,
    "token": None,
    "pairing": False,
    "wrongCodes": 0,
    "catalog": None,
    "files": {},
    "playing": [],
    "want": [],
    "events": [],
    "ackedSeq": 0,
    "fullAtEnd": False,
    "putCount": 0,
    "slowPut": 0,
    "dropAt": None,
    "partial": {},
}
LARGE = 16 << 20
RANGE_RE = re.compile(r"^bytes (\d+)-(\d+)/(\d+)$")


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Connection", "close")
        self.send_header("Content-Length", str(len(data)))
        if data:
            self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(data)
        self.wfile.flush()
        self.close_connection = True

    def error(self, status, code, **extra):
        self.reply(status, dict({"error": code, "message": code}, **extra))

    def length(self):
        value = self.headers.get("Content-Length")
        return int(value) if value is not None and value.isdigit() else None

    def body(self):
        n = self.length() or 0
        return self.rfile.read(n) if n else b""

    def drain(self, n):
        while n > 0:
            chunk = self.rfile.read(min(n, 1 << 16))
            if not chunk:
                return
            n -= len(chunk)

    def json_body(self):
        raw = self.body()
        return json.loads(raw) if raw else {}

    def authorized(self):
        token = state["token"]
        return token is not None and self.headers.get("Authorization") == "Bearer " + token

    def do_GET(self):
        path = self.path.split("?")[0]
        with lock:
            if path == "/v1/info":
                return self.reply(200, {"name": "Tbox", "boxId": state["boxId"], "apiVersion": 1,
                                        "freeBytes": state["freeBytes"], "reserveBytes": state["reserveBytes"],
                                        "paired": state["token"] is not None})
            if path == "/local/state":
                return self.reply(200, {"catalog": state["catalog"], "files": state["files"],
                                        "ackedSeq": state["ackedSeq"], "putCount": state["putCount"],
                                        "partial": state["partial"]})
            if not self.authorized():
                return self.error(401, "unauthorized")
            if path == "/v1/files":
                return self.reply(200, {"files": [{"path": p, "size": s, "playing": p in state["playing"]}
                                                  for p, s in sorted(state["files"].items())],
                                        "partial": [{"path": p, "received": r, "total": t}
                                                    for p, (r, t) in sorted(state["partial"].items())]})
            if path == "/v1/want":
                listed = {i["itemId"] for i in (state["catalog"] or {}).get("items", [])}
                return self.reply(200, {"itemIds": [i for i in state["want"] if i in listed]})
            if path == "/v1/played":
                return self.reply(200, {"events": [e for e in state["events"] if e["seq"] > state["ackedSeq"]]})
        self.error(404, "not_found")

    def do_POST(self):
        path = self.path.split("?")[0]
        if path == "/local/set":
            with lock:
                state.update(self.json_body())
            return self.reply(204)
        if path == "/v1/pair/start":
            self.body()
            with lock:
                if not state["foreground"]:
                    return self.error(409, "open_app")
                state["pairing"] = True
            return self.reply(202, {"expiresInMs": 120000})
        if path == "/v1/pair":
            if (self.length() or 0) > 1024:
                self.drain(self.length())
                return self.error(400, "too_large")
            request = self.json_body()
            with lock:
                if state["wrongCodes"] >= 3:
                    return self.error(423, "locked")
                if not state["pairing"]:
                    return self.error(410, "code_expired")
                if request.get("code") != CODE:
                    state["wrongCodes"] += 1
                    return self.error(423 if state["wrongCodes"] >= 3 else 403,
                                      "locked" if state["wrongCodes"] >= 3 else "bad_code")
                state["token"] = "ab" * 32
                state["pairing"] = False
                state["catalog"] = None
                return self.reply(200, {"token": state["token"]})
        if path == "/v1/played/ack":
            request = self.json_body()
            with lock:
                if not self.authorized():
                    return self.error(401, "unauthorized")
                top = max([e["seq"] for e in state["events"]] + [0])
                state["ackedSeq"] = max(state["ackedSeq"], min(int(request.get("upToSeq", 0)), top))
            return self.reply(204)
        self.body()
        self.error(404, "not_found")

    def do_PUT(self):
        path = self.path.split("?")[0]
        if path == "/v1/catalog":
            catalog = self.json_body()
            with lock:
                if not self.authorized():
                    return self.error(401, "unauthorized")
                state["catalog"] = catalog
            return self.reply(204)
        if not path.startswith("/v1/files/"):
            self.body()
            return self.error(404, "not_found")
        file = path[len("/v1/files/"):]
        n = self.length()
        if os.environ.get("CAR_BOX_LOG"):
            with open(os.environ["CAR_BOX_LOG"], "a") as log:
                log.write(f"{time.time():.3f} PUT {file} len={n} range={self.headers.get('Content-Range')}\n")
        start, total = 0, n
        match = RANGE_RE.match(self.headers.get("Content-Range") or "")
        if match:
            start, total = int(match.group(1)), int(match.group(3))
        early = None
        with lock:
            expected = None
            for item in (state["catalog"] or {}).get("items", []):
                if file == item.get("itemId", "") + "/" + item.get("video", {}).get("name", ""):
                    expected = item["video"].get("size")
            held = state["partial"].get(file)
            if not self.authorized():
                early = (401, "unauthorized", {})
            elif not PATH_RE.match(file) or file.endswith(".part"):
                early = (400, "bad_path", {})
            elif n is None:
                early = (411, "length_required", {})
            elif expected is not None and total != expected:
                early = (409, "size", {"expected": expected})
            elif match and (held is None or held[1] != total or held[0] != start):
                early = (409, "offset", {"received": held[0] if held and held[1] == total else 0})
            elif state["freeBytes"] - n < state["reserveBytes"]:
                early = (507, "full", {"freeBytes": state["freeBytes"]})
            elif state["files"].get(file) == total:
                early = (200, None, {})
            elif file in state["playing"]:
                early = (409, "playing", {})
        if early:
            status, code, extra = early
            # Answer first, then keep reading the body to its end, as the box does.
            if code is None:
                self.reply(200)
            else:
                self.error(status, code, **extra)
            self.drain(n or 0)
            return
        drop = None
        with lock:
            if total >= LARGE and state["dropAt"] is not None:
                drop, state["dropAt"] = state["dropAt"], None
        received = 0
        while received < n:
            if drop is not None and start + received >= drop:
                break
            chunk = self.rfile.read(min(n - received, 1 << 20, (drop - start - received) if drop is not None else 1 << 20))
            if not chunk:
                break
            if os.environ.get("CAR_BOX_SAVE"):
                # Keeps the bytes (at their offset in the file), to check a resumed upload sent the right ones.
                target = os.path.join(os.environ["CAR_BOX_SAVE"], file.replace("/", "_"))
                with open(target, "r+b" if os.path.exists(target) else "wb") as out:
                    out.seek(start + received)
                    out.write(chunk)
            received += len(chunk)
            if state["slowPut"]:
                time.sleep(state["slowPut"])
        with lock:
            state["putCount"] += 1
            if received != n:
                if total >= LARGE:
                    state["partial"][file] = (start + received, total)
                else:
                    state["partial"].pop(file, None)
                if drop is not None:
                    self.close_connection = True
                    self.connection.close()   # as a lost connection: no answer
                    return
                return self.error(400, "incomplete")
            if state["fullAtEnd"]:
                return self.error(507, "full", freeBytes=0)
            state["partial"].pop(file, None)
            old = state["files"].get(file, 0)
            state["files"][file] = total
            state["freeBytes"] -= total - old
        self.reply(201)

    def do_DELETE(self):
        file = self.path.split("?")[0][len("/v1/files/"):]
        with lock:
            if not self.authorized():
                return self.error(401, "unauthorized")
            if file in state["playing"]:
                return self.error(409, "playing")
            had_part = state["partial"].pop(file, None) is not None
            if file not in state["files"]:
                return self.reply(204) if had_part else self.error(404, "not_found")
            state["freeBytes"] += state["files"].pop(file)
        self.reply(204)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def server_bind(self):
        # HTTPServer.server_bind looks up the host's full name, which can take half a minute.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


def exit_with_parent():
    # A test that never stops this stub (Linux XCTest doesn't always release it) mustn't leave it
    # running: an orphan holding the test run's output keeps `swift test` waiting forever.
    parent = os.getppid()
    while os.getppid() == parent:
        time.sleep(0.5)
    os._exit(0)


threading.Thread(target=exit_with_parent, daemon=True).start()
server = Server(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
