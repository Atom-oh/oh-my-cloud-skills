"""Serve immutable audience directories on loopback so ES modules have a real origin."""
import re
import secrets
import sys
import threading
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlsplit

class LocalHandler(SimpleHTTPRequestHandler):
    def translate_path(self, url):
        parts = unquote(urlsplit(url).path).strip("/").split("/")
        missing = str(self.server.library / ".missing-resource")
        if (len(parts) < 4 or parts[0] != self.server.nonce or
            any(not re.fullmatch("[0-9a-f]{32}", value) for value in parts[1:3]) or
            any(not part or part.startswith(".") or "\\" in part for part in parts[3:])):
            return missing
        folder = self.server.library / parts[1] / parts[2] / "public"
        path = folder.joinpath(*parts[3:]).resolve()
        return str(path) if path.is_relative_to(folder.resolve()) and path.is_file() else missing

    def end_headers(self):
        self.send_header("Content-Security-Policy",
                         "default-src 'self' data: blob:; script-src 'self' 'unsafe-inline' 'unsafe-eval'; "
                         "style-src 'self' 'unsafe-inline'; connect-src 'self'; object-src 'none'; "
                         "form-action 'none'; base-uri 'none'")
        super().end_headers()

    def send_head(self):
        if self.headers.get("Host") != "127.0.0.1:%d" % self.server.server_port:
            self.send_error(403)
            return None
        return super().send_head()

    def log_message(self, *args):
        pass

def make_server(library):
    server = ThreadingHTTPServer(("127.0.0.1",0), LocalHandler)
    server.library = library
    server.nonce = secrets.token_hex(24)
    return server

if __name__ == "__main__":
    from workspace import ROOT
    with make_server(ROOT) as server:
        def watch_parent():
            sys.stdin.buffer.read()
            server.shutdown()
        threading.Thread(target=watch_parent, daemon=True).start()
        print(f"http://127.0.0.1:{server.server_port}/{server.nonce}", flush=True)
        server.serve_forever()
