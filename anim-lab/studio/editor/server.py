"""The clothing editor: one warm process, stdlib HTTP on 127.0.0.1 only.
    python -B studio/editor/server.py [port]        then open http://127.0.0.1:8777/"""
import sys, os, json, pathlib, threading, subprocess, traceback
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlsplit, parse_qs

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import backend as B

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8777
SHIP = B.STUDIO / "ship.py"
FILES = {"/": (HERE / "static" / "index.html", "text/html; charset=utf-8"),
         "/app.js": (HERE / "static" / "app.js", "text/javascript; charset=utf-8"),
         "/style.css": (HERE / "static" / "style.css", "text/css; charset=utf-8"),
         "/ref/hood_photo.webp": (B.STUDIO / "ref" / "hood_photo.webp", "image/webp")}
job = dict(running=False, log="", code=None, cmd="")

def ship_state(name):
    """why each ship button is off (None: it can be pressed). Building and testing installs nothing, so only installing
    needs the approval."""
    if not SHIP.exists(): return dict(build="studio/ship.py does not exist yet", install="studio/ship.py does not exist yet")
    rec = B.approval(name)
    saved = {k: v["value"] for k, v in B.load(name)["params"].items()}
    why = None
    if rec is None: why = "the shape is not approved yet"
    elif rec["params"] != saved: why = "the saved spec differs from the approved shape: approve and save it first"
    return dict(build=None, install=why)

def run_ship(name, install):
    cmd = [sys.executable, "-B", "-u", str(SHIP), name] + (["--install"] if install else [])
    job.update(running=True, log="", code=None, cmd=" ".join(["python", "studio/ship.py", name] + (["--install"] if install else [])))
    try:
        p = subprocess.Popen(cmd, cwd=B.LAB, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                             text=True, errors="replace")
        for line in p.stdout: job["log"] = (job["log"] + line)[-20000:]
        job["code"] = p.wait()
        if install: B.forget()
    except Exception as e:
        job["log"] += f"\n{e!r}"; job["code"] = -1
    job["running"] = False

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args): pass

    def send(self, code, body, kind="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", kind); self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store"); self.end_headers(); self.wfile.write(data)

    def local(self):
        hosts = (f"127.0.0.1:{PORT}", f"localhost:{PORT}")
        origin = self.headers.get("Origin")
        return self.headers.get("Host") in hosts and (origin is None or urlsplit(origin).netloc in hosts)

    def handle_one(self, fn):
        try:
            if not self.local(): return self.send(403, dict(error="local requests only"))
            fn()
        except (BrokenPipeError, ConnectionError):
            pass
        except Exception as e:
            traceback.print_exc()
            self.send(400 if isinstance(e, (ValueError, KeyError)) else 500, dict(error=f"{type(e).__name__}: {e}"))

    def do_GET(self):
        def go():
            url = urlsplit(self.path); q = {k: v[0] for k, v in parse_qs(url.query).items()}
            if url.path in FILES:
                path, kind = FILES[url.path]
                return self.send(200, path.read_bytes(), kind)
            if url.path == "/api/status":
                return self.send(200, dict(pid=os.getpid(), garments=B.garments(), warm=B.warm))
            if url.path == "/api/garment":
                got = B.describe(q["name"]); got["ship_blocked"] = ship_state(q["name"])
                return self.send(200, got)
            if url.path == "/api/ship": return self.send(200, job)
            self.send(404, dict(error="not found"))
        self.handle_one(go)

    def do_POST(self):
        def go():
            data = self.rfile.read(min(int(self.headers.get("Content-Length", 0)), 1 << 20))
            if self.headers.get("Content-Type", "").split(";")[0] != "application/json": return self.send(415, dict(error="json only"))
            d = json.loads(data); path = urlsplit(self.path).path
            if path == "/api/render":
                return self.send(200, B.render(d["name"], d["wearer"], d.get("params"), d.get("colors"), d.get("kind", "pixel"), d.get("clay", True)))
            if path == "/api/save":
                got = B.save(d["name"], d.get("params"), d.get("colors"), d.get("rev")); got["ship_blocked"] = ship_state(d["name"])
                return self.send(200, got)
            if path == "/api/approve":
                rec = B.approve(d["name"], d.get("params"))
                return self.send(200, dict(approved=rec, ship_blocked=ship_state(d["name"])))
            if path == "/api/ship":
                name = B.check(d["name"]); why = ship_state(name)["install" if d.get("install") else "build"]
                if why: return self.send(409, dict(error=why))
                if job["running"]: return self.send(409, dict(error="a ship run is already going"))
                job["running"] = True
                threading.Thread(target=run_ship, args=(name, bool(d.get("install"))), daemon=True).start()
                return self.send(202, dict(ok=True))
            self.send(404, dict(error="not found"))
        self.handle_one(go)

class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = False          # on Windows reuse would let a second server share the port

if __name__ == "__main__":
    server = Server(("127.0.0.1", PORT), Handler)
    B.cache.attach()
    print(f"editor: http://127.0.0.1:{PORT}/  pid {os.getpid()}", flush=True)
    threading.Thread(target=B.preload, daemon=True).start()
    server.serve_forever()
