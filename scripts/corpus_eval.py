#!/usr/bin/env python3
"""Reproducible extraction-quality evaluation: moon-warc corpus vs trafilatura.

Dataset: WebMainBench (opendatalab/WebMainBench, Apache-2.0), 7,809 human-annotated
pages with `html` and `main_html` fields. This script deterministically samples 300
pages (150 English + 150 Chinese across news/blog/forum/e-commerce/other), extracts
plain text from `main_html` as ground truth, runs both extractors, and reports
token-level precision/recall/F1 plus extraction latency.

Usage:
  python3 scripts/corpus_eval.py \
      --dataset /path/to/webmainbench.jsonl \
      --work-dir /tmp/moon_warc_corpus_eval

Requires: trafilatura (pip install trafilatura) and lxml (trafilatura dependency).
The moon-warc side is executed through `moon run scripts/corpus_eval --target native`.
"""

from __future__ import annotations

import argparse
import collections
import json
import os
import pathlib
import random
import re
import statistics
import subprocess
import sys
import time
import unicodedata

SEED = 20261224
MAX_HTML_BYTES = 2_000_000
PLAN = {
    ("zh", "news"): 50,
    ("zh", "blog"): 22,
    ("zh", "forum"): 27,
    ("zh", "ecommerce"): 41,
    ("zh", "other"): 10,
    ("en", "news"): 45,
    ("en", "blog"): 35,
    ("en", "forum"): 35,
    ("en", "ecommerce"): 30,
    ("en", "other"): 5,
}
CATEGORIES = ["news", "blog", "forum", "ecommerce", "other"]
LANGUAGES = ["en", "zh"]

CJK_RE = re.compile(r"[\u4e00-\u9fff]")
LATIN_RE = re.compile(r"[A-Za-z]")
TAG_RE = re.compile(r"<[^>]+>")
BLOCK_TAGS = {
    "p", "div", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6",
    "tr", "td", "th", "table", "blockquote", "pre", "section", "article",
    "header", "footer", "aside", "nav", "br", "hr", "figure", "figcaption",
    "dl", "dt", "dd",
}


def classify_url(url: str) -> str:
    u = (url or "").lower()
    if any(k in u for k in [
        "/forum", "/thread", "/topic", "/discussion", "bbs.", "tieba",
        "reddit.com", "stackexchange", "discourse", "v2ex", "hupu",
        "zhihu.com/question", "quora.com", "/questions/", "/question/",
        "/community/", "/groups/", "douban.com/group", "read.php?tid=",
        "forum.php", "showtopic", "/t/",
    ]):
        return "forum"
    if any(k in u for k in [
        "/product", "/products/", "/item/", "/goods/", "/shop/", "/store/",
        "/dp/", "/buy", "/cart", "amazon.", "taobao.", "tmall.", "jd.com",
        "ebay.", "etsy.", "aliexpress.", "shopify", "product-page", "usedcars",
        "/listing", "/p/",
    ]):
        return "ecommerce"
    if any(k in u for k in [
        "/blog", "/post", "/posts/", "medium.com", "blogspot", "wordpress",
        "csdn.net", "cnblogs.com", "jianshu.com", "fc2.com/blog", "blog.",
        "/archives/",
    ]):
        return "blog"
    if any(k in u for k in [
        "/news", "/article", "/story", "/press", "news.", "/content_",
        "/c.html", "gmw.cn", "news.cn", "xinhua", "people.com.cn", "/stories/",
        "/2024/", "/2025/", "/2026/",
    ]):
        return "news"
    return "other"


def detect_lang(main_html: str) -> str | None:
    text = TAG_RE.sub(" ", main_html or "")
    cjk = len(CJK_RE.findall(text))
    latin = len(LATIN_RE.findall(text))
    if cjk + latin < 100:
        return None
    if cjk > latin * 0.5:
        return "zh"
    if latin > cjk * 2:
        return "en"
    return None


def select_pages(dataset_path: str, work_dir: pathlib.Path) -> list[dict]:
    buckets: dict[tuple[str, str], list[dict]] = collections.defaultdict(list)
    with open(dataset_path, encoding="utf-8") as f:
        for line in f:
            row = json.loads(line)
            html = row.get("html") or ""
            if len(html) > MAX_HTML_BYTES:
                continue
            main_html = row.get("main_html") or ""
            lang = detect_lang(main_html)
            if lang is None:
                continue
            category = classify_url(row.get("url") or "")
            buckets[(lang, category)].append(row)
    rng = random.Random(SEED)
    selected: list[dict] = []
    for key, want in PLAN.items():
        pool = buckets[key]
        rng.shuffle(pool)
        for row in pool[:want]:
            selected.append({
                "id": row["track_id"],
                "url": row.get("url"),
                "lang": key[0],
                "category": key[1],
                "html": row["html"],
                "main_html": row.get("main_html") or "",
                "meta": row.get("meta"),
            })
    selected.sort(key=lambda r: (r["lang"], r["category"], r["id"]))
    pages_dir = work_dir / "pages"
    pages_dir.mkdir(parents=True, exist_ok=True)
    with open(work_dir / "selected.jsonl", "w", encoding="utf-8") as sf, \
            open(work_dir / "manifest.tsv", "w", encoding="utf-8") as mf:
        for row in selected:
            sf.write(json.dumps(row, ensure_ascii=False) + "\n")
            page_path = pages_dir / f"{row['id']}.html"
            page_path.write_text(row["html"], encoding="utf-8")
            mf.write(f"{row['id']}\t{page_path.resolve()}\n")
    return selected


def html_to_text(main_html: str) -> str:
    from lxml import html as lxml_html

    try:
        doc = lxml_html.fromstring(main_html)
    except Exception:
        return ""
    for bad in doc.xpath("//script|//style|//noscript|//template"):
        bad.drop_tree()
    parts: list[str] = []

    def walk(el) -> None:
        tag = el.tag if isinstance(el.tag, str) else ""
        if tag in BLOCK_TAGS:
            parts.append("\n")
        if el.text:
            parts.append(el.text)
        for child in el:
            walk(child)
            if child.tail:
                parts.append(child.tail)
        if tag in BLOCK_TAGS:
            parts.append("\n")

    walk(doc)
    return "".join(parts)


def normalize(text: str) -> str:
    text = unicodedata.normalize("NFKC", text or "").lower()
    return re.sub(r"\s+", " ", text).strip()


def is_cjk(ch: str) -> bool:
    return "\u4e00" <= ch <= "\u9fff" or "\u3400" <= ch <= "\u4dbf"


def tokenize(text: str) -> list[str]:
    tokens: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ("a" <= ch <= "z") or ("0" <= ch <= "9"):
            j = i
            while j < n and (("a" <= text[j] <= "z") or ("0" <= text[j] <= "9")):
                j += 1
            tokens.append(text[i:j])
            i = j
        elif is_cjk(ch):
            j = i
            while j < n and is_cjk(text[j]):
                j += 1
            run = text[i:j]
            if len(run) == 1:
                tokens.append(run)
            else:
                tokens.extend(run[k:k + 2] for k in range(len(run) - 1))
            i = j
        else:
            i += 1
    return tokens


def prf(pred: list[str], gold: list[str]) -> tuple[float, float, float]:
    pc = collections.Counter(pred)
    gc = collections.Counter(gold)
    overlap = sum((pc & gc).values())
    p = overlap / len(pred) if pred else 0.0
    r = overlap / len(gold) if gold else 0.0
    f1 = 2 * p * r / (p + r) if p + r > 0 else 0.0
    return p, r, f1


def bigrams(tokens: list[str]) -> list[tuple[str, str]]:
    return list(zip(tokens, tokens[1:]))


def run_trafilatura(selected: list[dict], work_dir: pathlib.Path) -> dict[str, dict]:
    import trafilatura

    out: dict[str, dict] = {}
    with open(work_dir / "traf_out.jsonl", "w", encoding="utf-8") as f:
        for row in selected:
            start = time.perf_counter()
            try:
                text = trafilatura.extract(
                    row["html"],
                    url=row.get("url"),
                    include_comments=False,
                    include_tables=True,
                    output_format="txt",
                )
                err = None
            except Exception as exc:  # pragma: no cover - defensive
                text = None
                err = str(exc)
            ms = (time.perf_counter() - start) * 1000.0
            rec = {"id": row["id"], "text": text or "", "ms": ms, "error": err}
            out[row["id"]] = rec
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    return out


def run_moon_warc(work_dir: pathlib.Path, repo_root: pathlib.Path) -> dict[str, dict]:
    out_path = work_dir / "moon_out.jsonl"
    cmd = [
        "moon", "run", "scripts/corpus_eval", "--target", "native", "--",
        str(work_dir / "manifest.tsv"), str(out_path),
    ]
    subprocess.run(cmd, cwd=repo_root, check=True)
    out: dict[str, dict] = {}
    with open(out_path, encoding="utf-8") as f:
        for line in f:
            rec = json.loads(line)
            out[rec["id"]] = rec
    return out


def summarize(rows: list[dict], tool: str) -> dict:
    rs = [r for r in rows if r["tool"] == tool]
    result = {
        "n": len(rs),
        "macro_precision": statistics.mean(r["p"] for r in rs),
        "macro_recall": statistics.mean(r["r"] for r in rs),
        "macro_f1": statistics.mean(r["f1"] for r in rs),
        "macro_bigram_f1": statistics.mean(r["bf1"] for r in rs),
        "median_f1": statistics.median(r["f1"] for r in rs),
        "empty_outputs": sum(1 for r in rs if r["empty"]),
        "mean_ms": statistics.mean(r["ms"] for r in rs),
        "median_ms": statistics.median(r["ms"] for r in rs),
        "total_ms": sum(r["ms"] for r in rs),
        "mean_len_ratio": statistics.mean(r["pred_len"] / r["gold_len"] for r in rs),
    }
    for lang in LANGUAGES:
        ls = [r for r in rs if r["lang"] == lang]
        result[f"lang_{lang}"] = {
            "n": len(ls),
            "precision": statistics.mean(r["p"] for r in ls),
            "recall": statistics.mean(r["r"] for r in ls),
            "f1": statistics.mean(r["f1"] for r in ls),
            "bigram_f1": statistics.mean(r["bf1"] for r in ls),
        }
    for cat in CATEGORIES:
        cs = [r for r in rs if r["category"] == cat]
        if cs:
            result[f"category_{cat}"] = {
                "n": len(cs),
                "precision": statistics.mean(r["p"] for r in cs),
                "recall": statistics.mean(r["r"] for r in cs),
                "f1": statistics.mean(r["f1"] for r in cs),
            }
    return result


def render_markdown(summary: dict, n_pages: int) -> str:
    lines = []
    lines.append(f"Pages: {n_pages}")
    lines.append("")
    lines.append("| Tool | P | R | F1 | Bigram F1 | Median F1 | ms/page | Total ms | Len ratio | Empty |")
    lines.append("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    for tool, label in [("moon", "moon-warc corpus"), ("traf", "trafilatura")]:
        s = summary[tool]
        lines.append(
            f"| {label} | {s['macro_precision']:.4f} | {s['macro_recall']:.4f} | "
            f"{s['macro_f1']:.4f} | {s['macro_bigram_f1']:.4f} | {s['median_f1']:.4f} | "
            f"{s['mean_ms']:.2f} | {s['total_ms']:.1f} | {s['mean_len_ratio']:.2f} | "
            f"{s['empty_outputs']} |"
        )
    lines.append("")
    lines.append("| Language | Tool | n | P | R | F1 | Bigram F1 |")
    lines.append("| --- | --- | --- | --- | --- | --- | --- |")
    for lang in LANGUAGES:
        for tool, label in [("moon", "moon-warc"), ("traf", "trafilatura")]:
            s = summary[tool][f"lang_{lang}"]
            lines.append(
                f"| {lang} | {label} | {s['n']} | {s['precision']:.4f} | "
                f"{s['recall']:.4f} | {s['f1']:.4f} | {s['bigram_f1']:.4f} |"
            )
    lines.append("")
    lines.append("| Category | Tool | n | P | R | F1 |")
    lines.append("| --- | --- | --- | --- | --- | --- |")
    for cat in CATEGORIES:
        for tool, label in [("moon", "moon-warc"), ("traf", "trafilatura")]:
            key = f"category_{cat}"
            if key in summary[tool]:
                s = summary[tool][key]
                lines.append(
                    f"| {cat} | {label} | {s['n']} | {s['precision']:.4f} | "
                    f"{s['recall']:.4f} | {s['f1']:.4f} |"
                )
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dataset", required=True, help="Path to WebMainBench webmainbench.jsonl")
    parser.add_argument("--work-dir", default="/tmp/moon_warc_corpus_eval")
    parser.add_argument("--skip-select", action="store_true", help="Reuse existing selected.jsonl")
    args = parser.parse_args()
    work_dir = pathlib.Path(args.work_dir)
    work_dir.mkdir(parents=True, exist_ok=True)
    repo_root = pathlib.Path(__file__).resolve().parent.parent

    if args.skip_select and (work_dir / "selected.jsonl").exists():
        selected = [json.loads(line) for line in open(work_dir / "selected.jsonl", encoding="utf-8")]
    else:
        selected = select_pages(args.dataset, work_dir)
    print(f"selected {len(selected)} pages", file=sys.stderr)

    moon = run_moon_warc(work_dir, repo_root)
    traf = run_trafilatura(selected, work_dir)

    rows = []
    for row in selected:
        gold = tokenize(normalize(html_to_text(row["main_html"])))
        if not gold:
            continue
        for tool, out in [("moon", moon[row["id"]]), ("traf", traf[row["id"]])]:
            pred = tokenize(normalize(out["text"]))
            p, r, f1 = prf(pred, gold)
            _, _, bf1 = prf(bigrams(pred), bigrams(gold))
            rows.append({
                "id": row["id"], "tool": tool, "lang": row["lang"],
                "category": row["category"], "p": p, "r": r, "f1": f1,
                "bf1": bf1, "ms": out["ms"], "pred_len": len(pred),
                "gold_len": len(gold), "empty": len(pred) == 0,
            })
    summary = {tool: summarize(rows, tool) for tool in ["moon", "traf"]}
    with open(work_dir / "results.json", "w", encoding="utf-8") as f:
        json.dump({"pages": len(selected), "summary": summary}, f, indent=2)
    report = render_markdown(summary, len(selected))
    (work_dir / "report.md").write_text(report, encoding="utf-8")
    print(report)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
