"""A loopback web server for RemoteCheck: serves a folder and redirects /redirect to the deck.
Prints its base URL on the first line, then serves until it is stopped."""
import http.server
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/slow"):
            import time
            time.sleep(2)
            self.path = "/deck/default.html"
            return super().do_GET()
        if self.path.startswith("/redirect"):
            self.send_response(302)
            self.send_header("Location", "/deck/default.html?theme=dark")
            self.end_headers()
            return
        super().do_GET()

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    root = sys.argv[1]
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0),
                                             lambda *a, **k: Handler(*a, directory=root, **k))
    print(f"http://127.0.0.1:{server.server_port}", flush=True)
    server.serve_forever()
