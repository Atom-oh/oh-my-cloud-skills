"""A loopback web server for RemoteCheck: serves a folder and redirects /redirect to the deck.
Prints its base URL on the first line, then serves until it is stopped.

/slow answers with the deck page after two seconds. /slow?hold=<name> instead holds its answer
until /release?name=<name> (at most 30 seconds); /started?name=<name> answers with how many
held requests of that name have arrived, so a check waits for the request itself, not a time."""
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
