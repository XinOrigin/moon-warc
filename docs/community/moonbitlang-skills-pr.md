# moonbitlang/skills PR draft

Target repository: <https://github.com/moonbitlang/skills>

## Suggested PR

**Title:** `Add moon-warc skill for WARC/WACZ and web-corpus workflows`

**Branch:** `add-moon-warc-skill`

**Files:**

- `skills/moon-warc/SKILL.md` — copy from
  [`moonbitlang-skills/SKILL.md`](moonbitlang-skills/SKILL.md) in this folder.

**Body:**

```markdown
## What

Adds a `moon-warc` skill under `skills/moon-warc/SKILL.md`.

The skill helps agents use [`XinOrigin/moon_warc`](https://github.com/XinOrigin/moon-warc)
for WARC/WARC.GZ/WACZ 1.1.1 tasks in MoonBit:

- CLI workflows (`inspect`, `validate`, `index`, `pack`, `verify`, `clean`)
- Library APIs for parsing, validation, CDXJ/SURT, WACZ, HTTP 206 remote
  replay, and FineWeb-inspired corpus cleaning
- Strict vs compat validation and lenient parsing semantics
- Common pitfalls (SURT lexical ordering, chunked payload digests, revisit
  digest resolution, WACZ offset alignment, target support)

## Why it fits

- MoonBit-native library and CLI with zero third-party dependencies.
- Covers a real ecosystem gap: web archiving, Common Crawl, and LLM-corpus
  workflows in MoonBit.
- Content is grounded in the repository's docs and verified commands
  (`docs/ECOSYSTEM.md`, `docs/COMMON_CRAWL.md`, `docs/REPLAYWEB.md`,
  `docs/CONSUMER.md`).

## Validation

- [x] `skills/moon-warc/SKILL.md` has YAML frontmatter with `name` and
      `description` (lowercase hyphenated name, description states when to use).
- [x] No changes to existing skills or `skills.sources.json` (this is a new
      directly maintained skill, not a vendored upstream mirror).
- [x] Markdown renders cleanly; commands match the repository's CLI help.
- [x] No secrets, credentials, or private data.

## Notes

The skill is intentionally concise and points to the repository docs for full
examples. If the maintainers prefer a different skill name or scope, happy to
adjust.
```
