#!/usr/bin/env python3
"""Cross-browser smoke test for the moon-warc GitHub Pages demo (docs/index.html).

Requires Playwright (optional, not needed for the library/CLI itself):

    python3 -m pip install playwright
    python3 -m playwright install chromium firefox webkit

Usage:

    python3 scripts/verify_pages.py
    python3 scripts/verify_pages.py --browsers chromium,firefox,webkit --screenshots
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
DOCS = ROOT / "docs"
ASSETS = DOCS / "assets"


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
    handler = functools.partial(QuietHandler, directory=str(DOCS))
    httpd = QuietServer(("127.0.0.1", 0), handler)
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    return httpd, httpd.server_address[1]


def wait_until(page, predicate, timeout_s: float = 20.0) -> bool:
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        try:
            if predicate():
                return True
        except Exception:
            pass
        page.wait_for_timeout(250)
    return False


def text(page, selector: str) -> str:
    return page.locator(selector).inner_text(timeout=2000).strip()


def run_browser(playwright, name: str, base: str, screenshots: bool) -> bool:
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
    page.on(
        "console",
        lambda msg: console_errors.append(msg.text[:200]) if msg.type == "error" else None,
    )
    page.on(
        "response",
        lambda res: bad_responses.append((res.status, res.url))
        if res.status >= 400
        else None,
    )

    try:
        page.goto(f"{base}/index.html", wait_until="load", timeout=60000)
        if not wait_until(page, lambda: "moon-warc" in text(page, "#engine-ver")):
            print(f"FAIL {name}: engine did not load")
            ok = False
        if not wait_until(page, lambda: "PASS" in text(page, "#st-valid")):
            print(f"FAIL {name}: initial built-in sample did not validate")
            ok = False
        else:
            print(f"PASS {name}: initial built-in sample")

        page.click("#btn-real-cli")
        if not wait_until(page, lambda: "4" in text(page, "#st-count")):
            print(f"FAIL {name}: real sample-cli.warc.gz did not load")
            ok = False
        else:
            fmt = text(page, "#st-format")
            valid = text(page, "#st-valid")
            if "warc.gz" not in fmt or "PASS" not in valid:
                print(f"FAIL {name}: real sample-cli.warc.gz unexpected state: {fmt} / {valid}")
                ok = False
            else:
                print(f"PASS {name}: real sample-cli.warc.gz -> {fmt}, {valid}")

        page.click("#btn-real-wacz")
        if not wait_until(page, lambda: "5" in text(page, "#st-count")):
            print(f"FAIL {name}: real sample-timemachine.wacz did not load")
            ok = False
        else:
            fmt = text(page, "#st-format")
            valid = text(page, "#st-valid")
            if "WACZ" not in fmt or "PASS" not in valid:
                print(f"FAIL {name}: real sample-timemachine.wacz unexpected state: {fmt} / {valid}")
                ok = False
            else:
                print(f"PASS {name}: real sample-timemachine.wacz -> {fmt}, {valid}")
                if screenshots and name == "chromium":
                    ASSETS.mkdir(parents=True, exist_ok=True)
                    page.evaluate("window.scrollTo(0, 0)")
                    page.screenshot(path=str(ASSETS / "pages-start-here.jpg"), type="jpeg", quality=85, full_page=False)

        page.click("#btn-start-corpus")
        if not wait_until(page, lambda: text(page, "#cp-kept") not in ("-", "")):
            print(f"FAIL {name}: corpus cleaning did not run")
            ok = False
        else:
            print(f"PASS {name}: corpus cleaning -> kept {text(page, '#cp-kept')}")

        page.click("#btn-start-remote")
        if not wait_until(page, lambda: page.locator("#tab-remote206").is_visible()):
            print(f"FAIL {name}: remote 206 tab did not open")
            ok = False
        page.click("#btn-remote-sim")
        if not wait_until(page, lambda: "56,115" in text(page, "#tm-total")):
            print(f"FAIL {name}: offline 206 simulation did not finish")
            ok = False
        else:
            print(
                f"PASS {name}: offline 206 simulation -> total {text(page, '#tm-total')}, "
                f"saved {text(page, '#tm-saved')}, {text(page, '#tm-reqs')}"
            )
    finally:
        context.close()
        browser.close()

    if page_errors:
        ok = False
        print(f"FAIL {name}: page errors: {page_errors[:3]}")
    if console_errors:
        ok = False
        print(f"FAIL {name}: console errors: {console_errors[:5]}")
    if bad_responses:
        ok = False
        print(f"FAIL {name}: HTTP errors: {bad_responses[:5]}")
    if ok:
        print(f"INFO {name}: 0 console errors, 0 page errors, 0 HTTP errors")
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
        help="Write Chromium screenshot to docs/assets/pages-start-here.jpg",
    )
    args = parser.parse_args()

    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("ERROR: playwright is not installed. Run: python3 -m pip install playwright", file=sys.stderr)
        return 2

    httpd, port = start_server()
    base = f"http://127.0.0.1:{port}"
    print(f"Serving {DOCS} at {base}")
    results: list[tuple[str, bool]] = []
    try:
        with sync_playwright() as playwright:
            for name in [b.strip() for b in args.browsers.split(",") if b.strip()]:
                results.append((name, run_browser(playwright, name, base, args.screenshots)))
    finally:
        httpd.shutdown()
        httpd.server_close()

    passed = [name for name, ok in results if ok]
    print(f"SUMMARY: {len(passed)}/{len(results)} browsers passed ({', '.join(passed) or 'none'})")
    return 0 if results and len(passed) == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
