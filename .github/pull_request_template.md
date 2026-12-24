## Summary

<!-- What problem does this PR solve, and what changed? Keep it focused. -->

## Changes

- 
- 

## Verification

<!-- Paste the commands you ran and their results. -->

- [ ] `moon fmt --check`
- [ ] `moon check --warn-list '@a' --target all`
- [ ] `moon test --warn-list '@a' --target all` (wasm / wasm-gc / js / native)
- [ ] `moon info` (no `.mbti` drift)
- [ ] `python3 scripts/verify_oracle.py` (if codecs/digests changed)
- [ ] `bash scripts/verify_cli.sh` (if CLI changed)
- [ ] `python3 scripts/verify_interop.py` (if interop fixtures changed)
- [ ] `bash scripts/verify_all.sh` (full local gate)

Results:

```text
<!-- e.g. wasm 384/384, wasm-gc 377/377, js 384/384, native 384/384 -->
```

## Scope and compatibility

- [ ] Library API changes are reflected in `pkg.generated.mbti` and documented.
- [ ] No new external dependencies (only `moonbitlang/core`).
- [ ] Works on all four targets (`wasm`, `wasm-gc`, `js`, `native`) or the
      target limitation is documented.
- [ ] `moon package --list` contains no non-package files.
- [ ] `README.md` and `README.mbt.md` remain byte-identical (if touched).
- [ ] `CHANGELOG.md` / docs updated when behavior or public APIs change.

## Related issues

<!-- Fixes #... / Refs #... -->

## AI assistance

<!-- If AI tools were used, describe how and confirm you reviewed and tested the result. -->
