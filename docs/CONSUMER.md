# Using `moon-warc` from a MoonBit project (`moon add`)

`XinOrigin/moon_warc` is published on mooncakes.io. A fresh MoonBit project can
add it, compile, and run on native and JavaScript targets with zero third-party
dependencies.

## 1. Create a project and add the package

```bash
moon new my-warc-app
cd my-warc-app
moon add XinOrigin/moon_warc
```

`moon add` updates `moon.mod`:

```toml
import {
  "XinOrigin/moon_warc@0.8.8",
}
```

Pin a version explicitly if you want reproducible builds:
`moon add XinOrigin/moon_warc@0.8.8`.

## 2. Import it in a package

Replace `cmd/main/moon.pkg` with:

```text
import {
  "XinOrigin/moon_warc" @warc,
}

pkgtype(kind: "executable")
```

## 3. Run a minimal program

Replace `cmd/main/main.mbt` with:

```moonbit
///|
fn main {
  let raw = @warc.sample_archive_bytes()
  let records = match @warc.parse_archive(raw) {
    Ok(recs) => recs
    Err(e) => abort("parse error: \{Debug::to_repr(e).to_string()}")
  }
  let report = @warc.validate_archive(records)
  let cdxj = @warc.build_cdxj_index(records, filename="sample.warc")
  println("moon-warc v\{@warc.library_version()}")
  println(
    "records=\{records.length().to_string()} valid=\{report.is_valid().to_string()} errors=\{report.error_count.to_string()} cdxj_entries=\{cdxj.length().to_string()}",
  )
  println(cdxj.format_all())
}
```

Run it on native and JavaScript:

```bash
moon run cmd/main --target native
moon run cmd/main --target js
```

Verified output (identical on both targets):

```text
moon-warc v0.8.8
records=6 valid=true errors=0 cdxj_entries=3
org,example)/index.html 20261125120001 {"url":"https://example.org/index.html","mime":"text/html","status":"200","digest":"sha256:PYDFIEG33DIQDE7JE73F4LKHUKHF6CWBTGOAYMQJWHUEG5PKBZ7A====","length":"658","offset":"968","filename":"sample.warc","warc-type":"response"}
org,example)/index.html 20261125121500 {"url":"https://example.org/index.html","mime":"warc/revisit","digest":"sha256:PYDFIEG33DIQDE7JE73F4LKHUKHF6CWBTGOAYMQJWHUEG5PKBZ7A====","length":"669","offset":"2519","filename":"sample.warc","warc-type":"revisit"}
org,example,cdn)/app.json 20261125120005 {"url":"https://cdn.example.org/app.json","mime":"application/json","status":"200","digest":"sha256:APOI67ZDJSRHVPVLBSCDTNKNGTCELBQREHFF6TKQVTT2FLZCRN5Q====","length":"436","offset":"2083","filename":"sample.warc","warc-type":"resource"}
```

## Notes

- The module name uses an underscore (`XinOrigin/moon_warc`); the GitHub
  repository uses a hyphen (`XinOrigin/moon-warc`).
- `moon add` only edits `moon.mod`; add the `import` block to the package that
  uses the library (`cmd/main/moon.pkg` or your own package).
- The root package re-exports the main APIs (`parse_archive`, `validate_archive`,
  `build_cdxj_index`, `package_wacz`, `verify_wacz`, `build_corpus`,
  `export_corpus_jsonl`, `simulate_remote_wacz_replay`, etc.). Subpackages such
  as `XinOrigin/moon_warc/corpus` and `XinOrigin/moon_warc/pipeline` can be
  imported directly when you need their types.
- `moon-warc` supports `wasm`, `wasm-gc`, `js`, and `native`. The CLI package
  `cmd/moon-warc` supports `native`, `js`, and `wasm` (its file I/O uses
  `moonbitlang/core/async/fs` on native/wasm and Node `fs` on JS).
- Verified on 2026-12-24 with moon `0.1.20261218` / moonc `v1.0.0-rc3` and
  `XinOrigin/moon_warc@0.8.6` from mooncakes.io; `@0.8.7` was published on
  2026-12-24; `@0.8.8` is the v0.8.8 release (re-verify the consumer install
  after publish).

For a complete downstream example, see
[`examples/corpus_to_jsonl`](../examples/corpus_to_jsonl/) and
[`examples/crawler_to_rag`](../examples/crawler_to_rag/).
