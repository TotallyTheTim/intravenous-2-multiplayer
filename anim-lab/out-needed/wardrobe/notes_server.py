"""Local server for wardrobe.html so that verdicts and notes are saved to notes.json.

Standard library only. Binds 127.0.0.1 only. Serves wardrobe.html, wardrobe.json, notes.json and img/*.png from
this folder; the only thing it writes is notes.json (through notes.json.tmp, so a crash cannot leave half a file).
    python notes_server.py [--no-open]
"""
import datetime, json, os, pathlib, re, sys, threading, webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import notes_io

NOTES = HERE / "notes.json"
PORTS = range(8765, 8775)
MAX_BODY = 32 * 1024
LOCK = threading.Lock()
IMAGE = re.compile(r"/img/([a-z0-9_-]+\.png)")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, body, ctype="application/json"):
        if isinstance(body, dict):
            body = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def local(self):
        """Refuse other host names (DNS rebinding) and requests made by other web pages."""
        port = self.server.server_address[1]
        hosts = {f"127.0.0.1:{port}", f"localhost:{port}"}
        origin = self.headers.get("Origin")
        return self.headers.get("Host") in hosts and (origin is None or origin in {"http://" + h for h in hosts})

    def do_GET(self):
        if not self.local():
            return self.reply(403, {"error": "forbidden"})
        path = self.path.split("?", 1)[0]
        if path == "/notes.json":
            try:
                with LOCK:
                    return self.reply(200, {"version": 1, "entries": notes_io.load(NOTES)})
            except (ValueError, OSError) as e:
                return self.reply(500, {"error": f"notes.json cannot be read: {e}"})
        image = IMAGE.fullmatch(path)
        if path in ("/", "/wardrobe.html"):
            file, ctype = HERE / "wardrobe.html", "text/html; charset=utf-8"
        elif path == "/wardrobe.json":
            file, ctype = HERE / "wardrobe.json", "application/json"
        elif image:
            file, ctype = HERE / "img" / image.group(1), "image/png"
        else:
            return self.reply(404, {"error": "not found"})
        try:
            body = file.read_bytes()
        except OSError:
            return self.reply(404, {"error": "not found"})
        self.reply(200, body, ctype)

    def do_POST(self):
        if not self.local():
            return self.reply(403, {"error": "forbidden"})
        if self.path != "/save":
            return self.reply(404, {"error": "not found"})
        if self.headers.get_content_type() != "application/json":
            return self.reply(415, {"error": "send application/json"})
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            return self.reply(411, {"error": "length required"})
        if not 0 < length <= MAX_BODY:
            return self.reply(413, {"error": "too large"})
        try:
            data = json.loads(self.rfile.read(length).decode("utf-8"))
            if not isinstance(data, dict) or set(data) != {"key", "verdict", "note"}:
                raise ValueError("expected key, verdict, note")
            notes_io.check_entry(data["key"], data["verdict"], data["note"])
        except (ValueError, RecursionError) as e:
            return self.reply(400, {"error": str(e)})
        try:
            with LOCK:
                entries = notes_io.load(NOTES)   # one entry at a time: an old tab cannot wipe the others
                if data["verdict"] or data["note"]:
                    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")
                    entries[data["key"]] = {"verdict": data["verdict"], "note": data["note"], "updated": now}
                else:
                    entries.pop(data["key"], None)
                if len(entries) > notes_io.MAX_ENTRIES:
                    return self.reply(413, {"error": "too many entries"})
                tmp = NOTES.with_name("notes.json.tmp")
                tmp.write_text(json.dumps({"version": 1, "entries": entries}, indent=1, ensure_ascii=False), encoding="utf-8")
                os.replace(tmp, NOTES)
        except (ValueError, OSError) as e:
            return self.reply(500, {"error": f"not saved: {e}"})
        self.reply(200, {"ok": True})


class Server(ThreadingHTTPServer):
    allow_reuse_address = False   # on Windows "reuse" would let two servers share one port


def main():
    for port in PORTS:
        try:
            server = Server(("127.0.0.1", port), Handler)
            break
        except OSError:
            continue
    else:
        sys.exit(f"No free port in {PORTS.start}-{PORTS.stop - 1}.")
    url = f"http://127.0.0.1:{server.server_address[1]}/wardrobe.html"
    print(f"Wardrobe notes: {url}\nSaving to {NOTES}\nClose this window (or press Ctrl+C) to stop.", flush=True)
    if "--no-open" not in sys.argv:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
