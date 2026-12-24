# Quality gates

Scripts in this directory are run by `.github/workflows/ci.yml` (blocking PR/main
checks), `.github/workflows/nightly.yml` (non-blocking scheduled deep checks),
and the local pre-commit hook.

| Script | What it enforces |
| --- | --- |
| `check_docs.py` | README/dossier byte budgets, `README.md` == `README.mbt.md`, relative Markdown/HTML links, version markers, and cross-doc numeric consistency (tests, wasm-gc, benchmarks, fixtures, doc-tests, diagnostic codes, packages). `--check-actual-tests` also compares claimed test counts with static test blocks. |
| `check_notice.py` | Apache-2.0 4(d) upstream NOTICE block, `docs/NOTICE`/`docs/LICENSE` parity, verbatim JS bundle header, and zero-import Wasm artifacts (`--skip-wasm` skips the Node check). |
| `check_package.py` | `moon package --list` contains no non-package files (`scripts/`, `fixtures/`, `docs/`, `tools/`, etc.). |
| `check_bench.py` | Runs `moon bench --release --target native`, requires 10/10 pass, and fails if any benchmark exceeds `bench_baseline.json` × `max_regression_factor` (override with `BENCH_MAX_REGRESSION_FACTOR`). |
| `mutation_spot_check.py` | Deterministic operator mutants across core packages in a temporary tree; fails `--strict` when fewer than 6 mutants apply, fewer than 5 are killed, or the kill score drops below 0.5. |
| `pre-commit` | Fast local gate: docs, NOTICE parity, `moon fmt --check`, `moon info` `.mbti` drift, and package hygiene. |
| `install-hooks.sh` | Sets `core.hooksPath=tools/gates` so `pre-commit` runs on commit (`--uninstall` clears it). |

`tools/gates/.moonignore` keeps these scripts out of the mooncakes package archive.
