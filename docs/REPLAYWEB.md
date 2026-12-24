# ReplayWeb.page Replay Verification

`moon-warc` packages WACZ 1.1.1 archives that replay in
[ReplayWeb.page](https://replayweb.page/) without conversion. This page records
the exact samples, commands, screenshots, and cross-browser checks run on
2026-12-24.

## Verified samples

| Sample | Size | Contents | How it was produced |
| --- | --- | --- | --- |
| [`docs/sample-timemachine.wacz`](sample-timemachine.wacz) | 56,113 B | 5 records: warcinfo, 3 HTML responses (2 English, 1 Chinese), 1 48 KiB binary resource; 4 CDXJ entries | `scripts/build_web_demo.py` (WACZ 1.1.1, PKWARE STORE) |
| [`examples/replayweb/sample-cli.wacz`](../examples/replayweb/sample-cli.wacz) | 3,639 B | 4 records: warcinfo, request, HTML response, 404 response; 2 CDXJ entries | `moon-warc pack docs/sample-cli.warc.gz` |
| `examples/replayweb/cc-robotstxt.wacz` (generated, not committed) | 2,129,529 B | 1,759 records from a real Common Crawl `CC-MAIN-2025-38` robotstxt segment; 879 responses, 879 range-verified records | `moon-warc pack` on the real CC segment (see [`COMMON_CRAWL.md`](COMMON_CRAWL.md)) |

The `sample-timemachine.wacz` title string now says `v0.8.8` (rebuilt with
`moonc v1.0.0-rc3+59b6157b9`); the archive structure, manifests, CDXJ, and
replay behavior are independent of that title.

## Quick start (local)

```bash
# from the repository root
python3 -m http.server 8000
# open http://127.0.0.1:8000/examples/replayweb/
# or   http://127.0.0.1:8000/docs/replayweb.html
```

- `examples/replayweb/` has a two/three-sample switcher (`sample-cli.wacz`,
  `sample-timemachine.wacz`, and the optional real Common Crawl WACZ).
- `docs/replayweb.html` is the GitHub Pages version that replays
  `sample-timemachine.wacz`; after merge it is live at
  <https://xinorigin.github.io/moon-warc/replayweb.html>.

## Generate and verify a WACZ with `moon-warc`

```bash
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz \
  -o examples/replayweb/sample-cli.wacz \
  --title "moon-warc CLI Sample" \
  --url "https://example.org/moonbit/warc.html" \
  --date "2026-12-24T00:00:02Z"

moon run cmd/moon-warc --target native -- verify examples/replayweb/sample-cli.wacz --json
```

`verify` reports `valid: true`, `wacz_version: "1.1.1"`, `entry_count: 5`,
`page_count: 1`, `cdxj_entry_count: 2`, and `range_verified_records: 2`.

For the real Common Crawl sample:

```bash
curl -fsSL -o /tmp/cc-robotstxt.warc.gz \
  https://data.commoncrawl.org/crawl-data/CC-MAIN-2025-38/segments/1757047532641.17/robotstxt/CC-MAIN-20250905112101-20250905142101-00000.warc.gz
moon run cmd/moon-warc --target native -- pack /tmp/cc-robotstxt.warc.gz \
  -o examples/replayweb/cc-robotstxt.wacz \
  --title "Common Crawl CC-MAIN-2025-38 robotstxt sample" \
  --url "https://hmw.ag/robots.txt" \
  --date "2025-09-05T11:21:54Z"
moon run cmd/moon-warc --target native -- verify examples/replayweb/cc-robotstxt.wacz --json
```

`scripts/demo_replayweb.sh` automates both packs and starts the local server.

## Embed in your own page

ReplayWeb.page provides the `<replay-web-page>` web component. The embed needs
the frontend `ui.js` and a same-origin service worker shim:

```html
<script src="https://cdn.jsdelivr.net/npm/replaywebpage@2.6.0/ui.js"></script>

<replay-web-page
  source="./sample-timemachine.wacz"
  url="https://moonbit-archive.org/index.html"
  embed="replay-with-info"
></replay-web-page>
```

Create `replay/sw.js` next to the page:

```js
importScripts("https://cdn.jsdelivr.net/npm/replaywebpage@2.6.0/sw.js");
```

`embed="replay-with-info"` shows the replayed page plus the archival receipt
dropdown. Use `embed="replayonly"` for a bare page or `embed="full"` for the
full ReplayWeb.page UI. The `source` URL must be same-origin or CORS-enabled.
For a fully offline/self-hosted deployment, download `ui.js` and `sw.js` from
`replaywebpage@2.6.0` next to the page and replace the CDN URLs; the repo keeps
only the tiny `replay/sw.js` shim and a placeholder `replay/ui.js` slot.

## Verification steps

1. Packed `docs/sample-cli.warc.gz` and the real Common Crawl robotstxt segment
   with `moon-warc pack`; both passed `moon-warc verify --json`.
2. Served the repository root with `python3 -m http.server` on `127.0.0.1`.
3. Opened `examples/replayweb/` in Chromium, Firefox, and WebKit via Playwright.
   Waited for the ReplayWeb.page replay iframe (`/replay/w/...`) and asserted
   the replayed page text:
   - `sample-cli.wacz` → `MoonBit WARC CLI Sample`
   - `sample-timemachine.wacz` → `MoonBit WARC Time Machine`
   - `cc-robotstxt.wacz` → `User-agent:` (real `hmw.ag/robots.txt` content)
4. Opened `docs/replayweb.html` and asserted `MoonBit WARC Time Machine`.
5. Captured the screenshots below with Chromium.

Reproduce with:

```bash
python3 -m pip install playwright
python3 -m playwright install chromium firefox webkit
python3 scripts/verify_replayweb.py --screenshots
```

## Results (2026-12-24)

| Browser | `examples/replayweb` CLI sample | Time machine sample | Real CC robotstxt | `docs/replayweb.html` | Unexpected console/HTTP errors |
| --- | --- | --- | --- | --- | --- |
| Chromium 161.0.8219.4 | PASS | PASS | PASS | PASS | 0 |
| Firefox 162.0.1 | PASS | PASS | PASS | PASS | 0 |
| WebKit 27.2 | PASS | PASS | PASS | PASS | 0 |

ReplayWeb.page itself logs two benign optional requests that are filtered by
the verifier: the first `/replay/w/api/c/<id>?all=1` call before the service
worker is ready, and the archived page's missing `favicon.ico`. Neither affects
replay.

## Screenshots

![ReplayWeb.page embed replaying moon-warc WACZ](assets/replayweb-embed.png)

*`examples/replayweb/` replaying `sample-timemachine.wacz` via the official
`<replay-web-page>` component.*

![ReplayWeb.page Pages replay page](assets/replayweb-pages.png)

*`docs/replayweb.html`, the GitHub Pages replay entry point.*

![Real Common Crawl robotstxt replay](assets/replayweb-cc.png)

*A real `CC-MAIN-2025-38` robotstxt segment packed by `moon-warc` and replayed
in ReplayWeb.page.*

## Notes and limitations

- ReplayWeb.page is AGPL-3.0; this repository does not vendor its code. The
  demo loads the pinned `replaywebpage@2.6.0` assets from jsDelivr.
- ReplayWeb.page uses HTTP Range requests when the server supports them. GitHub
  Pages currently answers Range requests with `200 OK` (full file), so the
  56 KiB sample is downloaded whole; host large WACZ files on a Range-capable
  server (S3, R2, nginx with `Accept-Ranges`) for partial replay.
- The official `https://replayweb.page/?source=http://127.0.0.1:...` page is
  blocked by mixed-content rules for local HTTP sources; use the local embed
  page or serve the WACZ over HTTPS.
- The Pages demo (`docs/index.html`) is checked separately with
  `python3 scripts/verify_pages.py --screenshots`: Chromium, Firefox, and WebKit
  all pass with 0 console errors, 0 page errors, 0 HTTP errors, 0 `innerHTML`
  occurrences, and the `srcdoc` CSP intact.

![Pages Start here panel](assets/pages-start-here.jpg)

*The new “从这里开始 / Start here” panel on `docs/index.html` with real sample
buttons (`sample-cli.warc.gz`, `sample-timemachine.wacz`) and the ReplayWeb.page
entry point.*
