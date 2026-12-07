"""Unlock page for the ZFS pool (default.nix).

Unprivileged: it never touches ZFS, it passes the key to the root helper over its socket.
Environment (set by the unit): HELPER_SOCKET, PORT. Listens on 127.0.0.1 only, behind nginx.
"""

import html
import os
import re
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs

HELPER = os.environ["HELPER_SOCKET"]
PORT = int(os.environ["PORT"])

MESSAGES = {
    "locked": "The pool is locked.",
    "open": "The pool is unlocked.",
    "unlocked": "The pool is unlocked. Nextcloud is starting.",
    "already": "The pool was already unlocked.",
    "wrong": "Wrong key.",
    "invalid": "That is not a key: 64 hexadecimal characters expected.",
    "error": "The NAS did not answer. See the journal of tank-unlock-helper.",
}

PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>acelpb unlock</title>
<style>
body {{ font: 16px system-ui, sans-serif; max-width: 24rem; margin: 3rem auto; padding: 0 1rem; color: #222; background: #fff; }}
input, button {{ font: inherit; width: 100%; box-sizing: border-box; padding: .6rem; margin: .3rem 0 1rem; }}
.msg {{ padding: .6rem; background: #eef; }}
@media (prefers-color-scheme: dark) {{ body {{ color: #eee; background: #111; }} .msg {{ background: #224; }} }}
</style></head><body>
<h1>acelpb</h1>
<p class="msg">{message}</p>
{form}
</body></html>
"""

FORM = """<form method="post" action="/">
<label>User<input type="text" name="username" value="tank" autocomplete="username" readonly></label>
<label>Key<input type="password" name="password" autocomplete="current-password" required autofocus></label>
<button type="submit">Unlock</button>
</form>"""


def ask(command):
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(120)
            s.connect(HELPER)
            s.sendall(command.encode() + b"\n")
            answer = s.recv(64).decode().strip()
    except OSError:
        return "error"
    return answer if answer in MESSAGES else "error"


class Handler(BaseHTTPRequestHandler):
    # Seconds a client may stay idle on a socket read: a slow client cannot hold a thread.
    timeout = 15

    def respond(self, state):
        form = FORM if state in ("locked", "wrong", "invalid", "error") else ""
        body = PAGE.format(message=html.escape(MESSAGES[state]), form=form).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'")
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path != "/":
            self.send_error(404)
            return
        state = ask("status")
        self.respond("open" if state == "unlocked" else state)

    def do_POST(self):
        try:
            length = int(self.headers.get("Content-Length") or "")
        except ValueError:
            length = -1
        if self.path != "/" or not 0 <= length <= 1024:
            self.send_error(400)
            return
        fields = parse_qs(self.rfile.read(length).decode(errors="replace"))
        key = re.sub(r"\s", "", fields.get("password", [""])[0]).lower()
        if not re.fullmatch(r"[0-9a-f]{64}", key):
            self.respond("invalid")
            return
        self.respond(ask("unlock " + key))

    def log_message(self, format, *args):
        # nginx logs the requests; never log anything that could contain the key.
        pass


# One thread per request (daemon threads), so a slow client does not block the page for others.
ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
