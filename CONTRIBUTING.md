# Contributing to moon-warc

Thanks for helping improve `moon-warc` — a pure-MoonBit, zero-dependency
toolkit for ISO 28500 WARC, `.warc.gz`, WACZ 1.1.1, CDXJ/SURT, HTTP 206 remote
replay, and FineWeb-style web-corpus cleaning.

## Ways to contribute

- Report bugs with a minimal archive or command (see the issue templates).
- Improve real-world interoperability: add a small, license-clean fixture and
  record its provenance in `fixtures/interop/MANIFEST.json`.
- Add tests, fuzz/property cases, or documentation.
- Share downstream examples, benchmarks, or integration notes.
- Propose focused features that fit the project scope; open an issue first for
  large changes or new public APIs.

## Development setup

Requirements:

- MoonBit toolchain (`moon` / `moonc`); CI installs the latest stable release.
  The current codebase is verified with `moon 0.1.20261218` /
  `moonc v1.0.0-rc3` or newer.
- Python 3 (for `scripts/verify_oracle.py`, `scripts/verify_interop.py`, and
  helper scripts).
- Node.js 22+ for the browser-bundle checks in `scripts/verify_all.sh`.
- Optional: `warcio==1.8.2`, `wacz==0.6.0`, `cdxj-indexer==1.5.0` for the
  interoperability matrix; Playwright for the optional Pages/ReplayWeb checks.

```bash
git clone https://github.com/XinOrigin/moon-warc.git
cd moon-warc
moon check --warn-list '@a' --target all
moon test --warn-list '@a' --target all
```

## Before opening a pull request

Run the checks that cover your change:

```bash
moon fmt --check
moon check --warn-list '@a' --target all
moon test --warn-list '@a' --target all
moon info && git diff --exit-code -- '*.mbti'   # keep interfaces in sync
moon bench --release --target native            # if you touched hot paths
bash scripts/verify_cli.sh                      # if you touched cmd/moon-warc
python3 scripts/verify_oracle.py                # if you touched codecs/digests
python3 scripts/verify_interop.py               # if you touched interop fixtures
bash scripts/verify_all.sh                      # full local gate
```

Optional ecosystem checks (require Playwright):

```bash
python3 scripts/verify_pages.py
python3 scripts/verify_replayweb.py
```

## Coding guidelines

- **Zero external dependencies.** The library must keep building with only
  `moonbitlang/core`. Do not add third-party packages without prior discussion.
- **Sans-IO core.** Parsers and state machines operate on `Bytes`/`BytesView`
  and do not perform I/O; file/network adapters live in `cmd/moon-warc` or
  examples.
- **All four targets.** Library code must compile and pass tests on `wasm`,
  `wasm-gc`, `js`, and `native`. Use explicit unsigned integer arithmetic and
  avoid target-specific assumptions in shared code.
- **Fail closed.** Digest, WACZ, ZIP, gzip, and HTTP parsing must reject
  malformed or ambiguous input with a structured error; never silently accept a
  truncated archive or mismatched digest.
- **Keep the package clean.** `moon package --list` must not include `scripts/`,
  `fixtures/`, `.github/`, `docs/`, or temporary files. Update `.moonignore`
  when adding non-package files.
- **Formatting and interfaces.** Run `moon fmt` and `moon info`; commit the
  regenerated `pkg.generated.mbti` files.
- **Tests.** Add a regression test for every bug fix and a negative case for
  every new validation rule. Do not weaken or delete existing tests to make a
  change pass.
- **Documentation.** Update the relevant doc (`README.md`/`README.mbt.md` stay
  byte-identical, `CHANGELOG.md`, `docs/`, or `docs/INTEROP.md`) when behavior
  or public APIs change. Keep claims tied to reproducible commands and evidence.
- **AI assistance.** If you used AI tools, disclose it in the PR description
  and follow the project's `AI_USAGE.md` policy: you are responsible for
  understanding, testing, and explaining every line you submit.

## Pull request process

1. Open an issue for non-trivial changes so the design can be discussed first.
2. Branch from `main` and keep the diff focused; avoid unrelated formatting
   churn.
3. Fill in the pull request template, including the verification commands you
   ran and their results.
4. Make sure CI is green on Linux, macOS, and Windows before requesting review.
5. Be responsive to review comments; push follow-up commits to the same branch.

## Commit messages

Use a short imperative subject, optionally with a conventional prefix
(`fix:`, `feat:`, `test:`, `docs:`, `chore:`). Explain the why in the body when
it is not obvious. Reference issues with `Fixes #123` or `Refs #123`.

## Reporting security issues

Do not open a public issue for vulnerabilities. Follow [`SECURITY.md`](SECURITY.md)
and use GitHub's private vulnerability reporting.

## Community standards

All participants are expected to follow [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md).
Be respectful, assume good faith, and keep discussions focused on the technical
problem.
