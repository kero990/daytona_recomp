#!/usr/bin/env python3
"""Browser front end for an interactive Daytona USA recompilation session.

The recompiled port reads input through win32hle's key table, so XTEST (and
therefore VNC, xdotool, `xdotool key`) cannot drive it: the key events reach
the X server but never the game. This server avoids that whole stack.

  pictures : ImageMagick `import` grabs the private Xvfb root window and the
             frames are streamed to the page as multipart JPEG.
  keys     : the page posts Windows virtual-key codes back here and they are
             forwarded over a plain socket to the game, which turns them into
             hle_input_key() calls -- the same path the scripted input tests
             use, which is known to work.

Run it from tools/run_rc.sh, which starts Xvfb and the game first.

  python3 rc_server.py --display :99 --input-port 7080 --web-port 8080
"""

import argparse
import io
import os
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAGE = """<!doctype html>
<html><head><meta charset="utf-8">
<title>Daytona USA - recomp (interactive)</title>
<style>
  :root { color-scheme: dark; }
  body { margin:0; background:#111; color:#ddd;
         font:14px/1.4 system-ui,-apple-system,Segoe UI,sans-serif;
         display:flex; flex-direction:column; align-items:center; gap:10px; padding:14px; }
  #wrap { position:relative; }
  #screen { display:block; width:min(96vw, 960px); height:auto;
            image-rendering:pixelated; background:#000; outline:none;
            border:1px solid #333; border-radius:6px; }
  #hint { position:absolute; inset:0; display:flex; align-items:center;
          justify-content:center; background:rgba(0,0,0,.72); border-radius:6px;
          font-size:17px; cursor:pointer; text-align:center; padding:20px; }
  #hint.hidden { display:none; }
  .row { display:flex; gap:18px; flex-wrap:wrap; justify-content:center;
         font-size:13px; color:#9aa; }
  kbd { background:#222; border:1px solid #444; border-bottom-width:2px;
        border-radius:4px; padding:1px 6px; font:12px monospace; color:#eee; }
  #status { font:12px monospace; color:#6a6; }
  #status.bad { color:#e66; }
</style></head>
<body>
<div id="wrap">
  <img id="screen" src="/stream" alt="game screen" tabindex="0">
  <div id="hint">点击画面开始<br><small style="color:#9aa">Click to enable keyboard</small></div>
</div>
<div class="row">
  <span><kbd>X</kbd> 加速</span><span><kbd>Z</kbd> 刹车/倒车</span>
  <span><kbd>←</kbd><kbd>→</kbd> 转向</span><span><kbd>Enter</kbd> Start</span>
  <span><kbd>F5</kbd>–<kbd>F8</kbd> 视角</span><span><kbd>Esc</kbd> 返回</span>
</div>
<div id="status">connecting…</div>
<script>
const screenEl = document.getElementById('screen');
const hint = document.getElementById('hint');
const statusEl = document.getElementById('status');
const held = new Set();

// keyCode is deprecated but still the only field that maps 1:1 onto Windows
// virtual-key codes, which is what the game wants.
function vkOf(e) {
  const c = e.keyCode;
  if (!c) return 0;
  return c;
}
function send(vk, down) {
  fetch('/key?vk=' + vk + '&down=' + (down ? 1 : 0), {method:'POST', keepalive:true})
    .catch(() => {});
}
function focusGame() {
  screenEl.focus();
  hint.classList.add('hidden');
}
hint.addEventListener('click', focusGame);
screenEl.addEventListener('click', focusGame);

window.addEventListener('keydown', (e) => {
  if (document.activeElement !== screenEl) return;
  const vk = vkOf(e);
  if (!vk) return;
  e.preventDefault();
  if (held.has(vk)) return;   // ignore auto-repeat: the game tracks level
  held.add(vk);
  send(vk, true);
});
window.addEventListener('keyup', (e) => {
  const vk = vkOf(e);
  if (!held.has(vk)) return;
  e.preventDefault();
  held.delete(vk);
  send(vk, false);
});
window.addEventListener('blur', () => {
  for (const vk of held) send(vk, false);
  held.clear();
});
setInterval(() => {
  fetch('/health').then(r => r.json()).then(j => {
    statusEl.textContent = 'linked · ' + j.fps.toFixed(1) + ' fps · ' + j.keys + ' keys';
    statusEl.className = '';
  }).catch(() => {
    statusEl.textContent = 'server lost';
    statusEl.className = 'bad';
  });
}, 2000);
</script>
</body></html>
"""

BOUNDARY = b"--frame\r\n"


class Grabber:
    """Grabs the game window as JPEG, keeping only the newest frame."""

    def __init__(self, display):
        self.display = display
        self.frames = 0
        self.started = time.time()
        self.lock = threading.Lock()
        self.latest = None
        self.seq = 0
        self.wid = None
        self.env = dict(os.environ, DISPLAY=display)

    @property
    def fps(self):
        span = max(time.time() - self.started, 0.001)
        return self.frames / span

    def find_window(self):
        """run_rc.sh shrinks the SDL window to the native 640x480; grabbing it
        instead of the 1280x960 root is four times fewer pixels per frame."""
        try:
            out = subprocess.run(
                ["xdotool", "search", "--name", "Daytona USA"],
                capture_output=True, timeout=5, env=self.env)
        except (subprocess.TimeoutExpired, OSError):
            return None
        ids = [x for x in out.stdout.decode().split() if x.strip()]
        return ids[-1] if ids else None

    def grab(self):
        if not self.wid:
            self.wid = self.find_window()
        target = self.wid or "root"
        try:
            out = subprocess.run(
                ["import", "-window", target, "-quality", "62", "jpg:-"],
                capture_output=True, timeout=5, env=self.env)
        except (subprocess.TimeoutExpired, OSError):
            return None
        if out.returncode != 0 or not out.stdout:
            # A stale window id (the game restarted) would fail forever.
            self.wid = None
            return None
        with self.lock:
            self.frames += 1
            self.latest = out.stdout
            self.seq += 1
        return out.stdout


class KeyBridge:
    """Forwards key events to the game's input socket."""

    def __init__(self, port):
        self.port = port
        self.sock = None
        self.lock = threading.Lock()
        self.count = 0

    def send(self, vk, down):
        line = f"{vk} {1 if down else 0}\n".encode()
        with self.lock:
            for _ in range(2):          # one retry after a dropped connection
                if self.sock is None:
                    try:
                        self.sock = socket.create_connection(
                            ("127.0.0.1", self.port), timeout=2)
                    except OSError:
                        self.sock = None
                        return False
                try:
                    self.sock.sendall(line)
                    self.count += 1
                    return True
                except OSError:
                    try:
                        self.sock.close()
                    except OSError:
                        pass
                    self.sock = None
            return False


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    grabber = None
    keys = None

    def log_message(self, fmt, *args):        # keep stdout for status lines
        pass

    def do_GET(self):
        if self.path in ("/", "/index.html"):
            body = PAGE.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)
            return

        if self.path == "/health":
            import json
            body = json.dumps({
                "fps": round(self.grabber.fps, 1),
                "keys": self.keys.count,
                "frames": self.grabber.frames,
            }).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)
            return

        if self.path.startswith("/stream"):
            self.send_response(200)
            self.send_header("Content-Type",
                             "multipart/x-mixed-replace; boundary=frame")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            last = -1
            try:
                while True:
                    if self.grabber.seq == last:
                        time.sleep(0.01)
                        continue
                    last = self.grabber.seq
                    jpg = self.grabber.latest
                    if not jpg:
                        time.sleep(0.02)
                        continue
                    self.wfile.write(BOUNDARY)
                    self.wfile.write(b"Content-Type: image/jpeg\r\n")
                    self.wfile.write(b"Content-Length: %d\r\n\r\n" % len(jpg))
                    self.wfile.write(jpg)
                    self.wfile.write(b"\r\n")
            except (BrokenPipeError, ConnectionResetError):
                pass
            return

        self.send_error(404)

    def do_POST(self):
        from urllib.parse import parse_qs, urlparse
        q = parse_qs(urlparse(self.path).query)
        if urlparse(self.path).path == "/key":
            try:
                vk = int(q.get("vk", ["0"])[0])
                down = int(q.get("down", ["0"])[0])
            except ValueError:
                self.send_error(400)
                return
            ok = self.keys.send(vk, down)
            body = b"ok" if ok else b"no-link"
            self.send_response(200 if ok else 503)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_error(404)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--display", default=":99")
    ap.add_argument("--web-port", type=int, default=8080)
    ap.add_argument("--input-port", type=int, default=7080)
    ap.add_argument("--bind", default="0.0.0.0")
    args = ap.parse_args()

    grabber = Grabber(args.display)
    keys = KeyBridge(args.input_port)

    first = grabber.grab()
    if not first:
        print("warning: no frame from the X display yet", file=sys.stderr)

    def pump():
        while True:
            grabber.grab()

    threading.Thread(target=pump, daemon=True).start()

    Handler.grabber = grabber
    Handler.keys = keys
    server = ThreadingHTTPServer((args.bind, args.web_port), Handler)
    server.daemon_threads = True
    print(f"rc server on http://127.0.0.1:{args.web_port}/ "
          f"(display {args.display}, game input port {args.input_port})")
    sys.stdout.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
