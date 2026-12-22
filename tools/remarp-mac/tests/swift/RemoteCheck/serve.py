"""A loopback web server for RemoteCheck: serves a folder and redirects /redirect to the deck.
Prints its base URL on the first line, then serves until it is stopped.

/slow answers with the deck page after two seconds. /slow?hold=<name> instead holds its answer
until /release?name=<name> (at most 30 seconds); /started?name=<name> answers with how many
held requests of that name have arrived, so a check waits for the request itself, not a time.

/fetched/away.gif redirects to another origin (this server as "localhost"), whose requests are
counted under the name "away"."""
import http.server
import sys
import threading
import time
from urllib.parse import parse_qs, urlsplit

lock = threading.Lock()
started = {}
released = {}


def gate(name):
    with lock:
        return released.setdefault(name, threading.Event())


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        parts = urlsplit(self.path)
        query = parse_qs(parts.query)
        if parts.path.startswith(("/acme/", "/globex/", "/collection/")):
            if self.headers.get("X-Remarp-Token") or self.headers.get("Authorization"):
                return self.send_error(400)
            if parts.path == "/collection/outside":
                self.send_response(302)
                self.send_header("Location", "/deck/default.html")
                self.end_headers()
                return
            if parts.path == "/collection/denied":
                return self.send_error(403)
            if parts.path == "/collection/failure":
                return self.send_error(503)
            if parts.path == "/collection/index.html":
                return self.page('<meta name="author" content="Index author"><a class="block-card" href="first.html">First</a><div class="block-card"><a class="block-link" href="second.html">Second</a></div>')
            if parts.path.startswith(("/acme/", "/globex/")) and "fixture=yes" not in self.headers.get("Cookie", ""):
                return self.page("""<form id="gate-form"><button type="button" id="allow"
                    onclick="document.cookie='fixture=yes; Path=/'; location.reload()">Continue</button></form>
                    <main class="slide-deck"><div class="slide">Gate only</div></main>""")
            if parts.path == "/collection/second.html":
                return self.page('<html data-rp-web-slides="1"><body><section>Last block<aside class="notes">Last note</aside></section></body></html>')
            if parts.path == "/collection/bad.html":
                return self.page('<a class="block-card" href="../deck/default.html">Outside</a>')
            return self.page("""<meta name="author" content="Fixture author">
                <style>body{margin:0}.slide{height:100vh;background:#2454d6;color:white;font:70px system-ui}</style>
                <main class="slide-deck"><div class="slide">First slide<aside class="notes">Private fixture</aside></div><div class="slide">Second slide</div></main>""")
        if parts.path == "/fetched/away.gif":
            self.send_response(302)
            self.send_header("Location", f"http://localhost:{self.server.server_port}/away-target.gif")
            self.end_headers()
            return
        if parts.path == "/away-target.gif":
            with lock:
                started["away"] = started.get("away", 0) + 1
            return self.answer("elsewhere")
        if parts.path == "/started":
            name = query.get("name", [""])[0]
            with lock:
                count = started.get(name, 0)
            return self.answer(str(count))
        if parts.path == "/release":
            gate(query.get("name", [""])[0]).set()
            return self.answer("released")
        if parts.path.startswith("/slow"):
            hold = query.get("hold", [None])[0]
            if hold is None:
                time.sleep(2)
            else:
                with lock:
                    started[hold] = started.get(hold, 0) + 1
                gate(hold).wait(30)
            self.path = "/deck/default.html"
            return super().do_GET()
        if self.path.startswith("/redirect"):
            self.send_response(302)
            self.send_header("Location", "/deck/default.html?theme=dark")
            self.end_headers()
            return
        super().do_GET()

    def page(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(("<!doctype html>" + body).encode())

    def answer(self, text):
        body = text.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    root = sys.argv[1]
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0),
                                             lambda *a, **k: Handler(*a, directory=root, **k))
    print(f"http://127.0.0.1:{server.server_port}", flush=True)
    server.serve_forever()
