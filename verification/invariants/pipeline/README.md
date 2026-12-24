# Pipeline / validate / corpus / CLI implicit invariants

Executable models and z3 proofs for implicit invariants of `XinOrigin/moon-warc` at
base main `6ec6746`, covering `pipeline/` (`wacz`, `wacz_remote`, `segment`, `export`,
`filter`), `validate/`, `corpus/`, and `cmd/moon-warc/`.

Everything here is additive and self-contained: pure Python 3 standard library plus
the optional `z3` CLI (SMT-LIB2 via `subprocess`). No repository `.mbt` files are
modified. `.moonignore` contains `*` so the directory is invisible to MoonBit package
discovery.

## Run

```bash
bash verification/invariants/pipeline/run.sh
```

The suite is deterministic and finishes in about 1.5 seconds on the development
machine. If `z3` is not installed, SMT proofs print `SKIP` and the rest still runs.

## Files

| File | Scope |
| --- | --- |
| `checklib.py` | Tiny checker harness (`Checker`, `run_model`, z3 CLI helpers) |
| `validate_model.py` | `validate/validate.mbt`, `validate/revisit.mbt`, `validate/mode.mbt` |
| `segment_model.py` | `pipeline/segment.mbt` (`segment_record`, `reassemble_segments`) and validate/reassemble HTTP digest drift |
| `wacz_model.py` | `pipeline/wacz.mbt` package/verify limits and `pipeline/wacz_remote.mbt` session accounting, replay, manifest drift |
| `corpus_model.py` | `corpus/corpus.mbt`, `corpus/dedup.mbt`, `corpus/filters.mbt`, `corpus/html.mbt`, `pipeline/filter.mbt` |
| `cli_model.py` | `cmd/moon-warc/{args,main,commands,archive,batch,replay}.mbt` |
| `smt_proofs.py` | z3 proofs for segment arithmetic, SimHash pigeonhole, WACZ/remote bounds, MinHash recall bounds, timestamp lexical order |
| `check_code_anchors.py` | Pins model constants/behaviors to source lines and documentation claims |
| `REPORT.md` | Full invariant list, proofs, counterexamples, and undecided items |

## Conventions

- A model run prints `PASS <name>: <assertions> assertions, <cases> cases,
  <counterexamples> counterexample(s), <time>s`.
- Counterexamples are expected, reproducible findings recorded with a witness; they do
  not fail the suite. A `FAIL` means a modeled invariant was violated or the model
  itself is inconsistent.
- `check_code_anchors.py` fails if the source lines or documentation claims the models
  depend on move or change.
- `smt_proofs.py` prints `PROVED` for unsat proofs and `SAT` for tightness witnesses.

## Relation to existing verification work

`verification/formal` (PR #42) covers inflate, ZIP range planning, CDXJ, and the
`verify_wacz` state machine; `verification/concurrency` (PR #43) covers `wacz_remote`,
`segment`, and gzip concurrency. This directory complements them with the validation
report/revisit/segment-chain rules, segment/reassemble roundtrip and HTTP digest
drift, WACZ package/remote accounting and manifest-validation drift, corpus
stats/SimHash/MinHash/filter/entity invariants, and CLI option/dispatch/JSON/replay
invariants.
