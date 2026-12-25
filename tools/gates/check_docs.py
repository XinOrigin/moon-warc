#!/usr/bin/env python3
"""Documentation gates: size budgets, relative links, and numeric consistency."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from urllib.parse import unquote

SIZE_LIMITS = {
    "README.md": 10 * 1024,
    "README.mbt.md": 10 * 1024,
    "README.en.md": 10 * 1024,
    "docs/Q2_JUDGING_DOSSIER.md": 12 * 1024,
}

SKIP_DIRS = {".git", "target", "_build", "node_modules", "_interop_probe_tmp", "__pycache__"}

LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)\n]+)\)")
REF_DEF_RE = re.compile(r"^\[[^\]]+\]:\s*(\S+)", re.M)
FENCE_RE = re.compile(r"```.*?```|~~~.*?~~~", re.S)
HTML_REF_RE = re.compile(r"""(?:src|href)=["']([^"']+)["']""")
SCHEME_RE = re.compile(r"^[a-zA-Z][a-zA-Z0-9+.-]*:")


def read_text(root: Path, rel: str) -> str | None:
    path = root / rel
    if not path.is_file():
        return None
    return path.read_text(encoding="utf-8", errors="replace")


def package_runs_on_wasm_gc(package_dir: Path) -> bool:
    path = package_dir / "moon.pkg"
    if not path.is_file():
        return True
    match = re.search(
        r'supported_targets\s*=\s*"([^"]+)"',
        path.read_text(encoding="utf-8", errors="replace"),
    )
    if match is None:
        return True
    return "wasm-gc" in match.group(1).split("+")


def check_sizes(root: Path, errors: list[str], notes: list[str]) -> None:
    for rel, limit in SIZE_LIMITS.items():
        path = root / rel
        if not path.is_file():
            errors.append(f"missing required doc: {rel}")
            continue
        size = path.stat().st_size
        if size > limit:
            errors.append(f"{rel} is {size} bytes, exceeds {limit}-byte budget")
        else:
            notes.append(f"size {rel}: {size}/{limit} bytes")
    readme = root / "README.md"
    readme_mbt = root / "README.mbt.md"
    if readme.is_file() and readme_mbt.is_file():
        if readme.read_bytes() != readme_mbt.read_bytes():
            errors.append("README.md and README.mbt.md are not byte-identical")
        else:
            notes.append("README.md == README.mbt.md (byte-identical)")


def iter_markdown(root: Path):
    for path in sorted(root.rglob("*.md")):
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        yield path


def check_links(root: Path, errors: list[str], notes: list[str]) -> None:
    checked = 0
    for md in iter_markdown(root):
        text = md.read_text(encoding="utf-8", errors="replace")
        text = FENCE_RE.sub(lambda m: "\n" * m.group(0).count("\n"), text)
        targets: list[tuple[int, str]] = []
        for m in LINK_RE.finditer(text):
            targets.append((text[: m.start()].count("\n") + 1, m.group(1)))
        for m in REF_DEF_RE.finditer(text):
            targets.append((text[: m.start()].count("\n") + 1, m.group(1)))
        for line_no, raw in targets:
            target = raw.strip()
            if target.startswith("<") and ">" in target:
                target = target[1 : target.index(">")]
            elif " " in target:
                target = target.split()[0]
            if not target or target.startswith("#") or target.startswith("//") or SCHEME_RE.match(target):
                continue
            target = target.split("#", 1)[0].split("?", 1)[0]
            if not target:
                continue
            target = unquote(target)
            checked += 1
            if target.startswith("/"):
                resolved = (root / target.lstrip("/")).resolve()
            else:
                resolved = (md.parent / target).resolve()
            if not resolved.exists():
                rel_md = md.relative_to(root)
                errors.append(f"{rel_md}:{line_no}: broken relative link: {raw.strip()}")
    for html in sorted(root.glob("docs/**/*.html")):
        if any(part in SKIP_DIRS for part in html.parts):
            continue
        text = html.read_text(encoding="utf-8", errors="replace")
        for m in HTML_REF_RE.finditer(text):
            raw = m.group(1).strip()
            if not raw or raw.startswith("#") or raw.startswith("//") or SCHEME_RE.match(raw):
                continue
            target = raw.split("#", 1)[0].split("?", 1)[0]
            if not target:
                continue
            checked += 1
            resolved = (html.parent / unquote(target)).resolve()
            if not resolved.exists():
                errors.append(f"{html.relative_to(root)}: broken local asset: {raw}")
    notes.append(f"relative links checked: {checked}")


def check_version(root: Path, errors: list[str], notes: list[str]) -> None:
    mod = read_text(root, "moon.mod")
    if mod is None:
        errors.append("missing moon.mod")
        return
    m = re.search(r'^version\s*=\s*"([^"]+)"', mod, re.M)
    if not m:
        errors.append("moon.mod has no version field")
        return
    version = m.group(1)
    checks = [
        ("README.md", f"Version-v{version}"),
        ("README.md", f"当前发布 `v{version}`"),
        ("README.en.md", f"Version-v{version}"),
        ("README.en.md", f"Current release `v{version}`"),
        ("docs/Q2_JUDGING_DOSSIER.md", f"当前发布 `v{version}`"),
    ]
    for rel, needle in checks:
        text = read_text(root, rel)
        if text is None:
            errors.append(f"missing {rel}")
        elif needle not in text:
            errors.append(f"{rel}: missing version marker {needle!r} (moon.mod version {version})")
    changelog = read_text(root, "CHANGELOG.md")
    if changelog is None:
        errors.append("missing CHANGELOG.md")
    elif not re.search(rf"^## \[{re.escape(version)}\]", changelog, re.M):
        errors.append(f"CHANGELOG.md: missing '## [{version}]' heading for moon.mod version")
    notes.append(f"version consistency: {version}")


def collect_claims(root: Path, specs: list[tuple[str, str]], errors: list[str], label: str) -> list[int]:
    values: list[int] = []
    for rel, pattern in specs:
        text = read_text(root, rel)
        if text is None:
            errors.append(f"{label}: missing {rel}")
            continue
        for m in re.finditer(pattern, text):
            values.append(int(m.group(1)))
    return values


def require_uniform(
    label: str,
    values: list[int],
    errors: list[str],
    notes: list[str],
    expected: int | None = None,
) -> None:
    if not values:
        errors.append(f"{label}: no claims found in docs")
        return
    unique = sorted(set(values))
    if len(unique) > 1:
        errors.append(f"{label}: inconsistent claims across docs: {unique}")
        return
    value = unique[0]
    if expected is not None and value != expected:
        errors.append(f"{label}: docs claim {value}, repository has {expected}")
        return
    notes.append(f"{label}: {value} (consistent)")


def check_numbers(root: Path, errors: list[str], notes: list[str], check_actual_tests: bool = False) -> None:
    test_specs = [
        ("README.md", r"四端测试(?:通过)?（(\d+)\s*项"),
        ("README.en.md", r"Tests pass on 4 targets \((\d+) on main"),
        ("docs/Q2_JUDGING_DOSSIER.md", r"(\d+)\s*项四端测试"),
        ("docs/Q2_JUDGING_DOSSIER.md", r"（(\d+)\s*项，main"),
        ("docs/EVIDENCE.md", r"\| (\d+) tests on main"),
        ("docs/FAQ.md", r"\*\*(\d+) 个测试用例\*\*"),
        ("docs/FAQ.md", r"（\*\*(\d+) 项\*\*"),
        ("AI_USAGE.md", r"全套 \*\*(\d+) 项\*\*四端测试"),
        ("docs/BENCHMARKS.md", r"\*\*(\d+) tests\*\*"),
        ("docs/FEISHU_COPY.md", r"(\d+)\s*项四端测试"),
    ]
    test_values = collect_claims(root, test_specs, errors, "test count")
    require_uniform("test count", test_values, errors, notes)

    static_total = 0
    static_bench = 0
    static_no_wasm_gc = 0
    for path in root.rglob("*.mbt"):
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        count = len(
            re.findall(r'^(?:async\s+)?test\s+"', path.read_text(encoding="utf-8", errors="replace"), re.M)
        )
        static_total += count
        if path.name == "moon_warc_bench_test.mbt":
            static_bench += count
        elif not package_runs_on_wasm_gc(path.parent):
            static_no_wasm_gc += count
    readme_mbt_text = read_text(root, "README.mbt.md") or ""
    static_doc = len(re.findall(r"```moonbit check", readme_mbt_text))
    static_main = static_total - static_bench + static_doc
    static_wasm_gc = static_main - static_no_wasm_gc
    notes.append(f"static test blocks: main={static_main}, wasm-gc={static_wasm_gc}")
    if check_actual_tests and test_values and len(set(test_values)) == 1 and test_values[0] != static_main:
        errors.append(f"test count: docs claim {test_values[0]}, static test blocks = {static_main}")

    wasm_gc_specs = [
        ("README.md", r"wasm-gc (\d+)(?![.\d])"),
        ("README.en.md", r"wasm-gc (\d+)(?![.\d])"),
        ("docs/Q2_JUDGING_DOSSIER.md", r"wasm-gc (\d+)(?![.\d])"),
        ("docs/EVIDENCE.md", r"wasm-gc (\d+)(?![.\d])"),
        ("docs/FAQ.md", r"wasm-gc (\d+)(?![.\d])"),
        ("AI_USAGE.md", r"wasm-gc (\d+)(?![.\d])"),
        ("docs/BENCHMARKS.md", r"(\d+) wasm-gc"),
        ("docs/FEISHU_COPY.md", r"wasm-gc \*\*(\d+)/"),
    ]
    wasm_gc_values = collect_claims(root, wasm_gc_specs, errors, "wasm-gc test count")
    if wasm_gc_values:
        require_uniform("wasm-gc test count", wasm_gc_values, errors, notes)
        if test_values and len(set(test_values)) == 1 and wasm_gc_values[0] > test_values[0]:
            errors.append(
                f"wasm-gc test count {wasm_gc_values[0]} exceeds main test count {test_values[0]}"
            )
        if check_actual_tests and len(set(wasm_gc_values)) == 1 and wasm_gc_values[0] != static_wasm_gc:
            errors.append(
                f"wasm-gc test count: docs claim {wasm_gc_values[0]}, static test blocks = {static_wasm_gc}"
            )

    bench_file = read_text(root, "moon_warc_bench_test.mbt")
    bench_actual = len(re.findall(r'^test "bench:', bench_file or "", re.M))
    bench_specs = [
        ("README.md", r"(\d+) 项原生微基准"),
        ("README.en.md", r"(\d+) native microbenchmarks"),
        ("docs/Q2_JUDGING_DOSSIER.md", r"(\d+)/10 `moon bench"),
        ("docs/FAQ.md", r"\*\*(\d+) 项\*\* `moon bench"),
        ("docs/FAQ.md", r"\*\*(\d+) 项\*\* \[`moon_warc_bench_test"),
        ("AI_USAGE.md", r"\*\*(\d+) 项\*\* \[`moon_warc_bench_test"),
        ("docs/BENCHMARKS.md", r"(\d+) Cases"),
        ("docs/BENCHMARKS.md", r"defines \*\*(\d+)\*\*"),
        ("docs/BENCHMARKS.md", r"(\d+)/10 `moon bench"),
        ("docs/FEISHU_COPY.md", r"(\d+) 项基准"),
    ]
    bench_values = collect_claims(root, bench_specs, errors, "bench count")
    require_uniform("bench count", bench_values, errors, notes, expected=bench_actual)

    manifest_path = root / "fixtures/interop/MANIFEST.json"
    fixture_actual = None
    if manifest_path.is_file():
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            fixture_actual = len(manifest.get("fixtures", []))
        except Exception as exc:
            errors.append(f"fixtures/interop/MANIFEST.json: cannot parse: {exc}")
    else:
        errors.append("missing fixtures/interop/MANIFEST.json")
    fixture_specs = [
        ("README.md", r"(\d+) 个真实互操作夹具"),
        ("README.en.md", r"(\d+) real-world interop fixtures"),
        ("README.en.md", r"(\d+) fixtures"),
        ("docs/Q2_JUDGING_DOSSIER.md", r"(\d+) 个夹具"),
        ("docs/Q2_JUDGING_DOSSIER.md", r"(\d+) 个真实互操作夹具"),
        ("docs/EVIDENCE.md", r"(\d+) fixtures"),
        ("docs/FAQ.md", r"(\d+) 个夹具"),
        ("docs/FAQ.md", r"(\d+) 个真实互操作夹具"),
        ("docs/FEISHU_COPY.md", r"(\d+) 互操作夹具"),
        ("docs/INTEROP.md", r"(\d+) fixtures"),
    ]
    fixture_values = collect_claims(root, fixture_specs, errors, "fixture count")
    require_uniform("fixture count", fixture_values, errors, notes, expected=fixture_actual)

    readme_mbt = read_text(root, "README.mbt.md") or ""
    doc_test_actual = len(re.findall(r"```moonbit check", readme_mbt))
    doc_test_specs = [
        ("README.md", r"以下 (\d+) 个示例由 `moon test` 编译执行"),
        ("docs/Q2_JUDGING_DOSSIER.md", r"(\d+) 个 `moonbit check` 文档测试"),
        ("docs/Q2_JUDGING_DOSSIER.md", r"(\d+) 个可执行文档测试"),
        ("docs/EVIDENCE.md", r"(\d+) `moonbit check` blocks"),
        ("AI_USAGE.md", r"(\d+) 项 `README.mbt.md` 文档测试"),
    ]
    doc_test_values = collect_claims(root, doc_test_specs, errors, "doc-test count")
    require_uniform("doc-test count", doc_test_values, errors, notes, expected=doc_test_actual)

    diag_specs = [
        ("docs/Q2_JUDGING_DOSSIER.md", r"(\d+) 个诊断码"),
        ("docs/EVIDENCE.md", r"(\d+) unique codes"),
        ("docs/FAQ.md", r"(\d+) 个诊断码"),
        ("docs/FEISHU_COPY.md", r"(\d+) 诊断码"),
        ("docs/BENCHMARKS.md", r"\*\*(\d+)\*\* diagnostic codes"),
    ]
    diag_values = collect_claims(root, diag_specs, errors, "diagnostic-code count")
    require_uniform("diagnostic-code count", diag_values, errors, notes)

    pkg_files = [
        p
        for p in root.rglob("moon.pkg")
        if not any(part in SKIP_DIRS for part in p.parts)
        and p.relative_to(root).parts[0] not in {"examples", "scripts"}
    ]
    pkg_actual = len(pkg_files)
    pkg_specs = [
        ("docs/FAQ.md", r"(\d+) 个包"),
        ("AI_USAGE.md", r"(\d+) 个包"),
        ("AI_USAGE.md", r"(\d+) 个子包"),
        ("docs/BENCHMARKS.md", r"(\d+) packages"),
    ]
    pkg_values = collect_claims(root, pkg_specs, errors, "package count")
    require_uniform("package count", pkg_values, errors, notes, expected=pkg_actual)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=str(Path(__file__).resolve().parents[2]))
    parser.add_argument("--check-actual-tests", action="store_true")
    args = parser.parse_args()
    root = Path(args.root).resolve()
    errors: list[str] = []
    notes: list[str] = []
    check_sizes(root, errors, notes)
    check_links(root, errors, notes)
    check_version(root, errors, notes)
    check_numbers(root, errors, notes, args.check_actual_tests)
    for note in notes:
        print(f"[ok] {note}")
    for err in errors:
        print(f"[error] {err}", file=sys.stderr)
    if errors:
        print(f"docs gates failed: {len(errors)} error(s)", file=sys.stderr)
        return 1
    print("docs gates passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
