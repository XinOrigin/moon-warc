#!/usr/bin/env python3
"""Verify that moon-warc WACZ files replay in ReplayWeb.page.

Starts a local static server for the repository and drives the
``examples/replayweb/`` embed page and ``docs/replayweb.html`` with Playwright.

Requires (not needed for the library/CLI itself):

    python3 -m pip install playwright
    python3 -m playwright install chromium firefox webkit

Usage:

    python3 scripts/verify_replayweb.py
    python3 scripts/verify_replayweb.py --browsers chromium,firefox,webkit
    python3 scripts/verify_replayweb.py --screenshots
"""

from __future__ import annotations

import argparse
import functools
import http.server
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "docs" / "assets"


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, fmt: str, *args: object) -> None:
        pass


class QuietServer(http.server.ThreadingHTTPServer):
    def handle_error(self, request, client_address) -> None:
        exc = sys.exc_info()[1]
        if isinstance(exc, (BrokenPipeError, ConnectionResetError)):
            return
        super().handle_error(request, client_address)


def start_server() -> tuple[http.server.ThreadingHTTPServer, int]:
    handler = functools.partial(QuietHandler, directory=str(ROOT))
    httpd = QuietServer(("127.0.0.1", 0), handler)
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    return httpd, httpd.server_address[1]


def wait_for_text(page, needle: str, timeout_s: float = 45.0):
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        for frame in page.frames:
            try:
                text = frame.locator("body").inner_text(timeout=1000)
            except Exception:
                continue
            if needle in text:
                return frame
        page.wait_for_timeout(500)
    return None


def is_known_optional_404(url: str) -> bool:
    return (
        url.endswith("/replay/ui.js")
        or "/replay/w/api/c/" in url
        or url.endswith("/favicon.ico")
    )


def run_browser(playwright, name: str, base: str, screenshots: bool, cc_wacz: Path | None) -> bool:
    try:
        browser = getattr(playwright, name).launch(headless=True)
    except Exception as exc:
        print(f"SKIP {name}: {str(exc).splitlines()[0][:160]}")
        return False

    ok = True
    page_errors: list[str] = []
    console_errors: list[str] = []
    bad_responses: list[tuple[int, str]] = []
    context = browser.new_context(viewport={"width": 1280, "height": 900})
    page = context.new_page()
    page.on("pageerror", lambda err: page_errors.append(str(err)[:200]))
    def on_console(msg) -> None:
        if msg.type != "error":
            return
        location = msg.location or {}
        location_url = location.get("url", "")
        if is_known_optional_404(location_url):
            return
        if "ServiceWorker intercepted the request" in msg.text and "replaywebpage" in location_url:
            return
        console_errors.append(msg.text[:200])

    page.on("console", on_console)
    page.on(
        "response",
        lambda res: bad_responses.append((res.status, res.url))
        if res.status >= 400 and not is_known_optional_404(res.url)
        else None,
    )

    try:
        page.goto(f"{base}/examples/replayweb/", wait_until="load", timeout=60000)
        if wait_for_text(page, "MoonBit WARC CLI Sample") is None:
            page.reload(wait_until="load", timeout=60000)
        if wait_for_text(page, "MoonBit WARC CLI Sample") is None:
            print(f"FAIL {name}: examples/replayweb did not replay sample-cli.wacz")
            ok = False
        else:
            print(f"PASS {name}: examples/replayweb -> sample-cli.wacz")

        page.click("#btn-tm")
        if wait_for_text(page, "MoonBit WARC Time Machine") is None:
            print(f"FAIL {name}: examples/replayweb did not replay sample-timemachine.wacz")
            ok = False
        else:
            print(f"PASS {name}: examples/replayweb -> sample-timemachine.wacz")
            if screenshots and name == "chromium":
                ASSETS.mkdir(parents=True, exist_ok=True)
                page.screenshot(path=str(ASSETS / "replayweb-embed.png"), full_page=True)

        if cc_wacz is not None and cc_wacz.exists():
            page.click("#btn-cc")
            if wait_for_text(page, "User-agent") is None:
                print(f"FAIL {name}: examples/replayweb did not replay cc-robotstxt.wacz")
                ok = False
            else:
                print(f"PASS {name}: examples/replayweb -> cc-robotstxt.wacz")
                if screenshots and name == "chromium":
                    ASSETS.mkdir(parents=True, exist_ok=True)
                    page.screenshot(path=str(ASSETS / "replayweb-cc.png"), full_page=True)

        page.goto(f"{base}/docs/replayweb.html", wait_until="load", timeout=60000)
        if wait_for_text(page, "MoonBit WARC Time Machine") is None:
            print(f"FAIL {name}: docs/replayweb.html did not replay sample-timemachine.wacz")
            ok = False
        else:
            print(f"PASS {name}: docs/replayweb.html -> sample-timemachine.wacz")
            if screenshots and name == "chromium":
                ASSETS.mkdir(parents=True, exist_ok=True)
                page.screenshot(path=str(ASSETS / "replayweb-pages.png"), full_page=True)
    finally:
        context.close()
        browser.close()

    if page_errors:
        ok = False
        print(f"FAIL {name}: page errors: {page_errors[:3]}")
    if bad_responses:
        ok = False
        print(f"FAIL {name}: unexpected HTTP errors: {bad_responses[:5]}")
    if console_errors:
        ok = False
        print(f"FAIL {name}: unexpected console errors: {console_errors[:5]}")
    if ok:
        print(f"INFO {name}: 0 unexpected console errors (known optional ReplayWeb.page 404s filtered)")
    return ok


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--browsers",
        default="chromium,firefox,webkit",
        help="Comma-separated Playwright browsers (default: chromium,firefox,webkit)",
    )
    parser.add_argument(
        "--screenshots",
        action="store_true",
        help="Write Chromium screenshots to docs/assets/replayweb-*.png",
    )
    parser.add_argument(
        "--cc-wacz",
        default=str(ROOT / "examples" / "replayweb" / "cc-robotstxt.wacz"),
        help="Optional real Common Crawl WACZ to replay (default: examples/replayweb/cc-robotstxt.wacz)",
    )
    args = parser.parse_args()

    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("ERROR: playwright is not installed. Run: python3 -m pip install playwright", file=sys.stderr)
        return 2

    cc_wacz = Path(args.cc_wacz) if args.cc_wacz else None
    httpd, port = start_server()
    base = f"http://127.0.0.1:{port}"
    print(f"Serving {ROOT} at {base}")
    results: list[tuple[str, bool]] = []
    try:
        with sync_playwright() as playwright:
            for name in [b.strip() for b in args.browsers.split(",") if b.strip()]:
                results.append((name, run_browser(playwright, name, base, args.screenshots, cc_wacz)))
    finally:
        httpd.shutdown()
        httpd.server_close()

    ran = [name for name, _ in results if _ is not None]
    passed = [name for name, ok in results if ok]
    print(f"SUMMARY: {len(passed)}/{len(results)} browsers passed ({', '.join(passed) or 'none'})")
    return 0 if results and len(passed) == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
