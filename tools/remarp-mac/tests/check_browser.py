"""Run against a compiled deck with an installed Playwright Chromium."""
import argparse
from pathlib import Path
import sys
import threading
from urllib.parse import urlsplit
sys.path.insert(0,str(Path(__file__).resolve().parents[1] / "app"))
from local_host import make_server
from playwright.sync_api import sync_playwright

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("index", type=Path)
    args = parser.parse_args()
    gen = args.index.resolve().parent.parent
    local = make_server(gen.parent.parent)
    threading.Thread(target=local.serve_forever, daemon=True).start()
    origin = f"http://127.0.0.1:{local.server_port}"
    address = f"{origin}/{local.nonce}/{gen.parent.name}/{gen.name}/index.html"
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page()
        page.route("**/*", lambda route: route.continue_() if route.request.url.startswith(origin + "/") else route.abort())
        errors, missing = [], []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.on("requestfailed", lambda req: missing.append(req.url[:160]))
        page.on("response", lambda res: missing.append(res.url) if res.status >= 400 else None)
        page.goto(address)
        page.wait_for_function("typeof deck !== 'undefined' && deck.totalSlides > 1")
        for i in range(page.evaluate("deck.totalSlides")):
            page.wait_for_function("!deck.transitioning")
            page.evaluate("i => deck.goTo(i)", i)
            page.wait_for_function("i => deck.currentSlide === i", arg=i)
        assert not errors, errors
        assert not missing, missing
        print("offline slides:", page.evaluate("deck.totalSlides"))
        browser.close()
    local.shutdown()
    local.server_close()
