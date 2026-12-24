# Security Policy

## Supported versions

Security fixes are provided for the latest released `0.8.x` line on `main`.
Older releases may not receive fixes; please reproduce issues on the latest
release or `main` before reporting.

| Version | Supported |
| --- | --- |
| 0.8.x (latest) | Yes |
| < 0.8.0 | No |

## Reporting a vulnerability

Please do **not** open a public issue for a security vulnerability. Use
GitHub's private vulnerability reporting:

<https://github.com/XinOrigin/moon-warc/security/advisories/new>

Include as much of the following as you can:

- A description of the issue and its impact (for example: panic/abort, infinite
  loop, memory growth, digest bypass, path traversal, or incorrect validation).
- A minimal reproducer: the input archive (or a hex/base64 snippet), the exact
  command or API call, and the observed output.
- The `moon-warc` version/commit, MoonBit toolchain version, target
  (`native`/`js`/`wasm`/`wasm-gc`), and operating system.
- Any suggested fix or mitigation.

Do not include secrets, private web archives, or personal data in the report.
If a reproducer contains sensitive data, reduce it to a synthetic minimal case
first.

## Scope

In scope:

- `moon-warc` library packages (`codec`, `gzip`, `zip`, `digest`, `header`,
  `http_payload`, `surt`, `cdxj`, `validate`, `pipeline`, `corpus`, root
  facade).
- `cmd/moon-warc` CLI parsing and file handling.
- WACZ 1.1.1 packaging/verification, ZIP parsing, gzip/DEFLATE decoding,
  HTTP payload parsing, digest verification, and corpus HTML cleaning.
- The browser demo assets in `docs/` (for example `srcdoc` sandboxing and CSP
  handling).

Out of scope:

- Vulnerabilities in third-party tools used only for optional verification
  (`warcio`, `wacz`, `cdxj-indexer`, Playwright, ReplayWeb.page).
- Denial of service caused solely by intentionally huge inputs beyond the
  documented `ReaderLimits` / `RemoteSessionLimits` defaults, unless the limits
  can be bypassed.
- Issues that require a compromised local machine or modified toolchain.

## What to expect

This is a volunteer-maintained open-source project. Reports are reviewed on a
best-effort basis; we aim to acknowledge valid reports within a few days and
coordinate disclosure through the GitHub advisory. There is no bug bounty
program. Please allow time for a fix before public disclosure.

## Safe harbor

We will not pursue legal action against researchers who report vulnerabilities
in good faith, avoid privacy violations and destructive testing, and give the
maintainers reasonable time to address the issue before disclosure.
