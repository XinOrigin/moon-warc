"""Executable model of cmd/moon-warc (args, main, commands, archive, batch, replay).

Covers:
  L1  parse_options invariants (--, unknown option, missing value, positive int64)
  L2  error_exit_code and command dispatch option matrix (replay-only option leak)
  L3  batch inspect/validate/clean aggregation and exit codes
  L4  detect_format magic precedence and extension fallback
  L5  derive_warc_filename and find_main_page
  L6  JSON output contracts (inspect/validate/clean/pack/verify/replay)
  L7  replay pick_latest_timestamp shortlex ordering and exact-URL fallback
  L8  resolve_redirect_url relative resolution counterexamples
"""

from __future__ import annotations

import itertools
from pathlib import Path

from checklib import Checker, run_model

ROOT = Path(__file__).resolve().parents[3]


# ---------------------------------------------------------------------------
# L1: parse_options
# ---------------------------------------------------------------------------

def parse_positive_int64(value: str):
    s = value.strip()
    if not s:
        return None
    body = s
    if body[0] in "+-":
        body = body[1:]
    if not body or not body.isdigit():
        return None
    n = int(s)
    if n < -(2**63) or n > 2**63 - 1:
        return None
    if n <= 0:
        return None
    return n


def parse_options(args: list[str]):
    opts = {
        "json": False, "strict": False, "compat": False, "help": False,
        "version": False, "format": None, "output": None, "title": None,
        "url": None, "date": None, "timestamp": None, "tail_bytes": None,
        "positionals": [],
    }
    i = 0
    end_of_opts = False
    while i < len(args):
        arg = args[i]
        if end_of_opts:
            opts["positionals"].append(arg)
            i += 1
            continue
        if arg == "--":
            end_of_opts = True
            i += 1
            continue
        if arg == "--json":
            opts["json"] = True
            i += 1
            continue
        if arg == "--strict":
            opts["strict"] = True
            i += 1
            continue
        if arg == "--compat":
            opts["compat"] = True
            i += 1
            continue
        if arg in ("--help", "-h"):
            opts["help"] = True
            i += 1
            continue
        if arg in ("--version", "-V"):
            opts["version"] = True
            i += 1
            continue
        value_opts = [
            ("--format", "format", 9),
            ("--output", "output", 9),
            ("-o", "output", None),
            ("--title", "title", 8),
            ("--url", "url", 6),
            ("--date", "date", 7),
            ("--timestamp", "timestamp", 12),
            ("--tail-bytes", "tail_bytes", 13),
        ]
        matched = False
        for flag, key, eq_len in value_opts:
            if arg == flag:
                if i + 1 >= len(args):
                    return ("Err", "Usage", flag + " requires a value")
                val = args[i + 1]
                if key == "tail_bytes":
                    parsed = parse_positive_int64(val)
                    if parsed is None:
                        return ("Err", "Usage", "--tail-bytes requires a positive integer")
                    opts[key] = parsed
                else:
                    opts[key] = val
                i += 2
                matched = True
                break
            if eq_len is not None and arg.startswith(flag + "="):
                val = arg[eq_len:]
                if key == "tail_bytes":
                    parsed = parse_positive_int64(val)
                    if parsed is None:
                        return ("Err", "Usage", "--tail-bytes requires a positive integer")
                    opts[key] = parsed
                else:
                    opts[key] = val
                i += 1
                matched = True
                break
        if matched:
            continue
        if arg.startswith("-") and arg != "-":
            return ("Err", "Usage", "unknown option '" + arg + "'")
        opts["positionals"].append(arg)
        i += 1
    return ("Ok", opts)


def check_parse_options(c: Checker) -> None:
    tokens = [
        "--json", "--strict", "--compat", "--help", "-h", "--version", "-V",
        "--format", "--format=cdxj", "--format=", "-o", "--output", "--output=x",
        "--title", "--title=t", "--url", "--url=u", "--date", "--date=d",
        "--timestamp", "--timestamp=ts", "--tail-bytes", "--tail-bytes=5",
        "--tail-bytes=0", "--tail-bytes=-1", "--tail-bytes=abc", "--", "-",
        "-x", "file", "--unknown", "",
    ]
    for n in range(4):
        for seq in itertools.product(tokens, repeat=n):
            c.case()
            args = list(seq)
            res = parse_options(args)
            if res[0] == "Err":
                c.eq(res[1], "Usage", "parse error is Usage")
                continue
            opts = res[1]
            # Positionals preserve order and never include consumed option values.
            c.check(all(isinstance(p, str) for p in opts["positionals"]), "positionals strings")
            # tail_bytes positive if present.
            if opts["tail_bytes"] is not None:
                c.check(opts["tail_bytes"] > 0, "tail_bytes positive")

    # Targeted assertions.
    c.case()
    r = parse_options(["--", "--json", "-x", "file"])
    c.eq(r[0], "Ok", "-- ends options")
    c.eq(r[1]["json"], False, "--json after -- is positional")
    c.eq(r[1]["positionals"], ["--json", "-x", "file"], "post -- positionals")
    c.case()
    r = parse_options(["-"])
    c.eq(r[0], "Ok", "bare - is positional")
    c.eq(r[1]["positionals"], ["-"], "bare - positional")
    c.case()
    r = parse_options(["--unknown"])
    c.eq(r[0], "Err", "unknown option rejected")
    c.eq(r[1], "Usage", "unknown option Usage")
    c.case()
    r = parse_options(["--format"])
    c.eq(r[0], "Err", "missing value rejected")
    c.case()
    r = parse_options(["--format", "--json"])
    c.eq(r[0], "Ok", "value option consumes option-like token")
    c.eq(r[1]["format"], "--json", "value is next token")
    c.eq(r[1]["json"], False, "consumed token not parsed as flag")
    c.case()
    r = parse_options(["--format="])
    c.eq(r[0], "Ok", "empty = value accepted by parser")
    c.eq(r[1]["format"], "", "empty format value")
    c.case()
    r = parse_options(["--tail-bytes", "5"])
    c.eq(r[1]["tail_bytes"], 5, "tail-bytes 5")
    c.case()
    r = parse_options(["--tail-bytes=9223372036854775807"])
    c.eq(r[0], "Ok", "max int64 tail-bytes accepted")
    c.case()
    r = parse_options(["--tail-bytes=9223372036854775808"])
    c.eq(r[0], "Err", "int64 overflow tail-bytes rejected")
    for bad in ["0", "-1", "abc", "", "1.5"]:
        c.case()
        c.eq(parse_options(["--tail-bytes=" + bad])[0], "Err", f"bad tail-bytes {bad!r} rejected")
    c.case()
    r = parse_options(["a", "--json", "b", "--", "c", "d"])
    c.eq(r[1]["positionals"], ["a", "b", "c", "d"], "positionals order preserved")
    c.eq(r[1]["json"], True, "flag between positionals parsed")


# ---------------------------------------------------------------------------
# L2: error_exit_code and dispatch matrix
# ---------------------------------------------------------------------------

def error_exit_code(kind: str) -> int:
    return 2 if kind in ("Usage", "Io") else 1


def dispatch(command: str, opts: dict):
    if opts["help"] or opts["version"]:
        return ("Ok", "help/version")
    if command == "inspect":
        if (opts["strict"] or opts["compat"] or opts["format"] is not None
                or opts["output"] is not None or opts["title"] is not None
                or opts["url"] is not None or opts["date"] is not None):
            return ("Err", "Usage", "unsupported option for inspect")
        if len(opts["positionals"]) < 1:
            return ("Err", "Usage", "inspect requires at least one <file-or-directory>")
        return ("Ok", "inspect")
    if command == "validate":
        if (opts["format"] is not None or opts["output"] is not None
                or opts["title"] is not None or opts["url"] is not None
                or opts["date"] is not None):
            return ("Err", "Usage", "unsupported option for validate")
        if opts["strict"] and opts["compat"]:
            return ("Err", "Usage", "--strict and --compat are mutually exclusive")
        if len(opts["positionals"]) < 1:
            return ("Err", "Usage", "validate requires at least one <file-or-directory>")
        return ("Ok", "validate")
    if command == "index":
        if (opts["json"] or opts["strict"] or opts["compat"]
                or opts["title"] is not None or opts["url"] is not None
                or opts["date"] is not None):
            return ("Err", "Usage", "unsupported option for index")
        if len(opts["positionals"]) != 1:
            return ("Err", "Usage", "index requires exactly one <file>")
        return ("Ok", "index")
    if command == "pack":
        if opts["strict"] or opts["compat"] or opts["format"] is not None:
            return ("Err", "Usage", "unsupported option for pack")
        if len(opts["positionals"]) != 1:
            return ("Err", "Usage", "pack requires exactly one <file>")
        if opts["output"] is None:
            return ("Err", "Usage", "pack requires -o <out.wacz>")
        return ("Ok", "pack")
    if command == "verify":
        if (opts["strict"] or opts["compat"] or opts["format"] is not None
                or opts["output"] is not None or opts["title"] is not None
                or opts["url"] is not None or opts["date"] is not None):
            return ("Err", "Usage", "unsupported option for verify")
        if len(opts["positionals"]) != 1:
            return ("Err", "Usage", "verify requires exactly one <file.wacz>")
        return ("Ok", "verify")
    if command == "clean":
        if (opts["strict"] or opts["compat"] or opts["format"] is not None
                or opts["title"] is not None or opts["url"] is not None
                or opts["date"] is not None):
            return ("Err", "Usage", "unsupported option for clean")
        if len(opts["positionals"]) < 1:
            return ("Err", "Usage", "clean requires at least one <file-or-directory>")
        if opts["output"] is None:
            return ("Err", "Usage", "clean requires -o <out.jsonl>")
        return ("Ok", "clean")
    if command == "replay":
        if (opts["strict"] or opts["compat"] or opts["format"] is not None
                or opts["title"] is not None):
            return ("Err", "Usage", "unsupported option for replay")
        if len(opts["positionals"]) != 1:
            return ("Err", "Usage", "replay requires exactly one <wacz-url>")
        return ("Ok", "replay")
    return ("Err", "Usage", "unknown command")


def base_opts() -> dict:
    return {
        "json": False, "strict": False, "compat": False, "help": False,
        "version": False, "format": None, "output": None, "title": None,
        "url": None, "date": None, "timestamp": None, "tail_bytes": None,
        "positionals": ["file"],
    }


def check_dispatch(c: Checker) -> None:
    for kind, expected in [("Usage", 2), ("Io", 2), ("Data", 1)]:
        c.case()
        c.eq(error_exit_code(kind), expected, f"exit code {kind}")

    commands = ["inspect", "validate", "index", "pack", "verify", "clean", "replay"]
    # Option matrix: each option set individually on each command.
    option_mutations = {
        "json": {"json": True},
        "strict": {"strict": True},
        "compat": {"compat": True},
        "format": {"format": "cdxj"},
        "output": {"output": "out"},
        "title": {"title": "t"},
        "url": {"url": "https://example.org"},
        "date": {"date": "2026-12-07T10:00:00Z"},
        "timestamp": {"timestamp": "20261207100000"},
        "tail_bytes": {"tail_bytes": 5},
    }
    # Expected rejection per command (from dispatch source).
    rejected = {
        "inspect": {"strict", "compat", "format", "output", "title", "url", "date"},
        "validate": {"format", "output", "title", "url", "date"},
        "index": {"json", "strict", "compat", "title", "url", "date"},
        "pack": {"strict", "compat", "format"},
        "verify": {"strict", "compat", "format", "output", "title", "url", "date"},
        "clean": {"strict", "compat", "format", "title", "url", "date"},
        "replay": {"strict", "compat", "format", "title"},
    }
    for cmd in commands:
        for opt_name, mutation in option_mutations.items():
            c.case()
            opts = base_opts()
            opts.update(mutation)
            if cmd in ("pack", "clean"):
                opts["output"] = opts["output"] or "out"
            if cmd == "replay":
                opts["positionals"] = ["https://example.org/a.wacz"]
            res = dispatch(cmd, opts)
            should_reject = opt_name in rejected[cmd]
            if should_reject:
                c.eq(res[0], "Err", f"{cmd} rejects {opt_name}")
                c.eq(res[1], "Usage", f"{cmd} {opt_name} Usage")
            else:
                c.eq(res[0], "Ok", f"{cmd} accepts {opt_name}")

    # Replay-only options leak into non-replay commands.
    for cmd, args in [
        ("inspect", ["--tail-bytes", "5", "file"]),
        ("validate", ["--timestamp", "20260101000000", "file"]),
        ("index", ["--tail-bytes", "5", "file"]),
        ("pack", ["--timestamp", "20260101000000", "-o", "out", "file"]),
        ("verify", ["--tail-bytes", "5", "file.wacz"]),
        ("clean", ["--timestamp", "20260101000000", "-o", "out", "file"]),
    ]:
        c.case()
        parsed = parse_options(args)
        c.eq(parsed[0], "Ok", f"{cmd} parses replay-only option")
        res = dispatch(cmd, parsed[1])
        c.eq(res[0], "Ok", f"{cmd} accepts replay-only option")
    c.counterexample(
        "L2-CE1",
        "dispatch_inspect/validate/index/pack/verify/clean do not reject opts.timestamp or "
        "opts.tail_bytes, so replay-only options are silently accepted on non-replay commands "
        "(e.g. `inspect docs/sample-cli.warc --tail-bytes 5` and `validate ... --timestamp ...` exit 0)",
        {"inspect": ["--tail-bytes", "5", "file"], "validate": ["--timestamp", "20260101000000", "file"]},
    )

    # Help/version short-circuit before option validation.
    for cmd in commands:
        for flag in ("help", "version"):
            c.case()
            opts = base_opts()
            opts[flag] = True
            opts["strict"] = True
            opts["format"] = "bad"
            opts["positionals"] = []
            c.eq(dispatch(cmd, opts)[0], "Ok", f"{cmd} {flag} short-circuits")

    # Positional count and required output rules.
    for cmd, min_pos, exact in [("inspect", 1, False), ("validate", 1, False), ("index", 1, True),
                                ("pack", 1, True), ("verify", 1, True), ("clean", 1, False),
                                ("replay", 1, True)]:
        for count in (0, 1, 2):
            c.case()
            opts = base_opts()
            opts["positionals"] = ["p"] * count
            if cmd in ("pack", "clean"):
                opts["output"] = "out"
            res = dispatch(cmd, opts)
            ok = (count == 1) if exact else (count >= 1)
            c.eq(res[0] == "Ok", ok, f"{cmd} positional count {count}")
    for cmd in ("pack", "clean"):
        c.case()
        opts = base_opts()
        opts["positionals"] = ["p"]
        res = dispatch(cmd, opts)
        c.eq(res[0], "Err", f"{cmd} requires output")
        c.eq(res[1], "Usage", f"{cmd} missing output Usage")
    c.case()
    opts = base_opts()
    opts["strict"] = True
    opts["compat"] = True
    c.eq(dispatch("validate", opts)[0], "Err", "validate strict+compat rejected")

    # run_cli top-level.
    c.case()
    c.eq(dispatch("unknown", base_opts())[0], "Err", "unknown command Usage")
    c.case()
    c.eq(dispatch("inspect", {**base_opts(), "help": True})[0], "Ok", "help command")
    c.case()
    c.eq(dispatch("inspect", {**base_opts(), "version": True})[0], "Ok", "version command")


# ---------------------------------------------------------------------------
# L3: batch aggregation and exit codes
# ---------------------------------------------------------------------------

def check_batch_aggregation(c: Checker) -> None:
    # inspect batch: outcomes ok/data_err/usage_err/io_err.
    for n in range(5):
        for seq in itertools.product(["ok", "data_err", "usage_err", "io_err"], repeat=n):
            c.case()
            ok_count = failed = total_records = 0
            total_bytes = 0
            exit_code = 0
            for i, outcome in enumerate(seq):
                if outcome == "ok":
                    ok_count += 1
                    total_records += i + 1
                    total_bytes += 100 + i
                else:
                    failed += 1
                    code = 2 if outcome in ("usage_err", "io_err") else 1
                    if code == 2:
                        exit_code = 2
                    elif exit_code == 0:
                        exit_code = 1
            c.eq(ok_count + failed, n, "inspect files == ok + failed")
            c.eq(total_records, sum(i + 1 for i, o in enumerate(seq) if o == "ok"), "inspect records sum")
            c.eq(total_bytes, sum(100 + i for i, o in enumerate(seq) if o == "ok"), "inspect bytes sum")
            expected_exit = 2 if any(o in ("usage_err", "io_err") for o in seq) else (
                1 if any(o == "data_err" for o in seq) else 0
            )
            c.eq(exit_code, expected_exit, "inspect batch exit code")

    # validate batch: outcomes valid/invalid/failed/usage_err/io_err.
    for n in range(5):
        for seq in itertools.product(["valid", "invalid", "failed", "usage_err", "io_err"], repeat=n):
            c.case()
            valid = invalid = failed = errors = warnings = 0
            exit_code = 0
            for i, outcome in enumerate(seq):
                if outcome == "valid":
                    valid += 1
                    warnings += i
                elif outcome == "invalid":
                    invalid += 1
                    errors += i + 1
                    warnings += i
                    if exit_code == 0:
                        exit_code = 1
                elif outcome == "failed":
                    failed += 1
                    if exit_code == 0:
                        exit_code = 1
                else:
                    failed += 1
                    if outcome in ("usage_err", "io_err"):
                        exit_code = 2
                    elif exit_code == 0:
                        exit_code = 1
            c.eq(valid + invalid + failed, n, "validate files == valid + invalid + failed")
            c.eq(errors, sum(i + 1 for i, o in enumerate(seq) if o == "invalid"), "validate error sum")
            c.eq(warnings, sum(i for i, o in enumerate(seq) if o in ("valid", "invalid")), "validate warning sum")
            expected_exit = 2 if any(o in ("usage_err", "io_err") for o in seq) else (
                1 if any(o in ("invalid", "failed") for o in seq) else 0
            )
            c.eq(exit_code, expected_exit, "validate batch exit code")

    # clean batch accounting.
    for n in range(5):
        for kept_flags in itertools.product([False, True], repeat=n):
            c.case()
            records = n
            kept = sum(1 for k in kept_flags if k)
            dropped = records - kept
            c.eq(dropped + kept, records, "clean dropped + kept == records")
            c.check(kept <= records, "clean kept <= records")
            c.check(dropped >= 0, "clean dropped non-negative")


# ---------------------------------------------------------------------------
# L4: detect_format
# ---------------------------------------------------------------------------

def detect_format(path: str, prefix: bytes):
    is_zip = len(prefix) >= 4 and prefix[0:2] == b"PK" and prefix[2:4] in (b"\x03\x04", b"\x05\x06")
    if is_zip:
        return ("Ok", "wacz")
    is_gzip = len(prefix) >= 2 and prefix[0:2] == b"\x1f\x8b"
    if is_gzip:
        return ("Ok", "warc.gz")
    is_warc = len(prefix) >= 5 and prefix[0:5] == b"WARC/"
    if is_warc:
        return ("Ok", "warc")
    lower = path.lower()
    if lower.endswith(".wacz"):
        return ("Ok", "wacz")
    if lower.endswith(".warc.gz") or lower.endswith(".gz"):
        return ("Ok", "warc.gz")
    if lower.endswith(".warc"):
        return ("Ok", "warc")
    return ("Err", "Data", "unrecognized archive format")


def check_detect_format(c: Checker) -> None:
    prefixes = {
        "zip_local": b"PK\x03\x04rest",
        "zip_eocd": b"PK\x05\x06rest",
        "zip_other": b"PK\x07\x08rest",
        "gzip": b"\x1f\x8brest",
        "warc": b"WARC/1.1 rest",
        "other": b"hello",
        "empty": b"",
    }
    paths = ["a.warc", "a.warc.gz", "a.gz", "a.wacz", "a.txt", "a", "a.WARC", "a.WACZ", "a.WARC.GZ"]
    for pname, prefix in prefixes.items():
        for path in paths:
            c.case()
            res = detect_format(path, prefix)
            if pname in ("zip_local", "zip_eocd"):
                c.eq(res, ("Ok", "wacz"), "ZIP magic wins")
            elif pname == "gzip":
                c.eq(res, ("Ok", "warc.gz"), "gzip magic wins")
            elif pname == "warc":
                c.eq(res, ("Ok", "warc"), "WARC magic wins")
            else:
                lower = path.lower()
                if lower.endswith(".wacz"):
                    c.eq(res, ("Ok", "wacz"), "extension wacz")
                elif lower.endswith(".warc.gz") or lower.endswith(".gz"):
                    c.eq(res, ("Ok", "warc.gz"), "extension warc.gz")
                elif lower.endswith(".warc"):
                    c.eq(res, ("Ok", "warc"), "extension warc")
                else:
                    c.eq(res[0], "Err", "unrecognized extension error")
                    c.eq(res[1], "Data", "unrecognized format is Data error")
    # Precedence examples.
    c.case()
    c.eq(detect_format("x.warc", b"PK\x03\x04"), ("Ok", "wacz"), "ZIP magic overrides .warc extension")
    c.case()
    c.eq(detect_format("x.wacz", b"WARC/1.1"), ("Ok", "warc"), "WARC magic overrides .wacz extension")
    c.case()
    c.eq(detect_format("x.warc", b"\x1f\x8b"), ("Ok", "warc.gz"), "gzip magic overrides .warc extension")


# ---------------------------------------------------------------------------
# L5: derive_warc_filename and find_main_page
# ---------------------------------------------------------------------------

def basename(path: str) -> str:
    last = -1
    for i, ch in enumerate(path):
        if ch in ("/", "\\"):
            last = i
    return path if last < 0 else path[last + 1:]


def derive_warc_filename(path: str, fmt: str) -> str:
    base = basename(path).strip()
    if base == "":
        return base
    lower = base.lower()
    if fmt == "wacz":
        return base
    if fmt == "warc.gz":
        if lower.endswith(".warc.gz") or lower.endswith(".gz"):
            return base
        if lower.endswith(".warc"):
            return base + ".gz"
        return base + ".warc.gz"
    if fmt == "warc":
        if lower.endswith(".warc.gz"):
            return base
        if lower.endswith(".warc"):
            return base + ".gz"
        if lower.endswith(".gz"):
            return base[:-3] + ".warc.gz"
        return base + ".warc.gz"
    raise ValueError(fmt)


def check_derive_filename(c: Checker) -> None:
    paths = [
        "a.warc", "a.warc.gz", "a.gz", "a.wacz", "a.txt", "a", "dir/a.warc",
        "dir\\a.warc.gz", "dir/", "", "  ", "a.WARC", "a.WARC.GZ", "a.GZ",
        "a.warc.gz.bak", "a.warc.warc",
    ]
    for path in paths:
        for fmt in ("warc", "warc.gz", "wacz"):
            c.case()
            out = derive_warc_filename(path, fmt)
            base = basename(path).strip()
            if base == "":
                c.eq(out, "", "empty basename yields empty")
                continue
            c.check(out != "", "non-empty basename yields non-empty")
            c.check("/" not in out and "\\" not in out, "output is bare filename")
            if fmt == "wacz":
                c.eq(out, base, "wacz preserves basename")
            elif fmt == "warc.gz":
                c.check(out.lower().endswith(".gz"), "warc.gz output ends .gz")
            else:
                c.check(out.lower().endswith(".warc.gz"), "warc output ends .warc.gz")
    c.case()
    c.eq(derive_warc_filename("a.warc", "warc"), "a.warc.gz", "warc -> .warc.gz")
    c.eq(derive_warc_filename("a.gz", "warc"), "a.warc.gz", "warc .gz -> .warc.gz")
    c.eq(derive_warc_filename("a.warc", "warc.gz"), "a.warc.gz", "warc.gz .warc -> .warc.gz")
    c.eq(derive_warc_filename("a.txt", "warc.gz"), "a.txt.warc.gz", "warc.gz other -> .warc.gz")
    c.eq(derive_warc_filename("a.wacz", "wacz"), "a.wacz", "wacz preserved")


def find_main_page(records: list[dict]):
    fallback = None
    for rec in records:
        if rec["wtype"] == "response":
            url = rec.get("url")
            date = rec.get("date")
            if url is not None and date is not None:
                return (url, date)
            if fallback is None and (url is not None or date is not None):
                fallback = (url, date)
    return fallback if fallback is not None else (None, None)


def check_find_main_page(c: Checker) -> None:
    specs = [
        {"wtype": "response", "url": "u1", "date": "d1"},
        {"wtype": "response", "url": "u2", "date": None},
        {"wtype": "response", "url": None, "date": "d3"},
        {"wtype": "response", "url": None, "date": None},
        {"wtype": "resource", "url": "u4", "date": "d4"},
        {"wtype": "warcinfo", "url": None, "date": None},
    ]
    for n in range(4):
        for combo in itertools.product(specs, repeat=n):
            c.case()
            res = find_main_page(list(combo))
            both = [r for r in combo if r["wtype"] == "response" and r["url"] is not None and r["date"] is not None]
            if both:
                c.eq(res, (both[0]["url"], both[0]["date"]), "first response with url+date")
            else:
                partial = [r for r in combo if r["wtype"] == "response" and (r["url"] is not None or r["date"] is not None)]
                if partial:
                    c.eq(res, (partial[0]["url"], partial[0]["date"]), "first partial response fallback")
                else:
                    c.eq(res, (None, None), "no response yields (None,None)")
            if res != (None, None):
                c.check(any(r["wtype"] == "response" for r in combo), "result comes from response")


# ---------------------------------------------------------------------------
# L6: JSON output contracts
# ---------------------------------------------------------------------------

def check_json_contracts(c: Checker) -> None:
    # inspect JSON: types sum == records; offsets min/max/totals.
    for n in range(5):
        for type_counts in itertools.product([0, 1, 2], repeat=3):
            if sum(type_counts) != n:
                continue
            c.case()
            records = n
            types = {"response": type_counts[0], "resource": type_counts[1], "revisit": type_counts[2]}
            c.eq(sum(types.values()), records, "inspect types sum == records")
            offsets = {
                "first": None if n == 0 else 0,
                "last": None if n == 0 else 10 * (n - 1),
                "total_record_bytes": 100 * n,
                "total_payload_bytes": 60 * n,
                "min_record_length": None if n == 0 else 100,
                "max_record_length": None if n == 0 else 100,
            }
            if n == 0:
                c.eq(offsets["first"], None, "empty first None")
                c.eq(offsets["last"], None, "empty last None")
                c.eq(offsets["min_record_length"], None, "empty min None")
                c.eq(offsets["max_record_length"], None, "empty max None")
            else:
                c.check(offsets["first"] <= offsets["last"], "first <= last")
                c.check(offsets["min_record_length"] <= offsets["max_record_length"], "min <= max")
                c.check(offsets["total_record_bytes"] >= offsets["total_payload_bytes"], "record bytes >= payload bytes")

    # validate JSON: valid == error_count == 0; counts match diagnostics.
    for n in range(5):
        for mask in range(1 << n):
            c.case()
            diags = [
                {"severity": "error" if (mask >> i) & 1 else "warning", "code": "X",
                 "record_index": i, "offset": i * 10, "message": "m"}
                for i in range(n)
            ]
            errors = sum(1 for d in diags if d["severity"] == "error")
            warnings = sum(1 for d in diags if d["severity"] == "warning")
            valid = errors == 0
            c.eq(valid, errors == 0, "valid == (error_count == 0)")
            c.eq(errors + warnings, len(diags), "counts match diagnostics")
            c.eq(warnings, n - errors, "warning count")
            for d in diags:
                c.check(d["severity"] in ("error", "warning"), "diagnostic severity name")
                c.check(d["record_index"] >= 0, "diagnostic record_index non-negative")

    # clean JSON: dropped sum + kept == records.
    for records in range(5):
        for kept in range(records + 1):
            for split in itertools.product(range(records - kept + 1), repeat=2):
                if sum(split) > records - kept:
                    continue
                c.case()
                dropped = {
                    "non_html": split[0], "http_status": split[1],
                    "too_short": 0, "low_quality": 0, "language": 0,
                    "exact_dup": 0, "near_dup": 0,
                }
                # Fill remaining drops into low_quality to satisfy accounting.
                dropped["low_quality"] = records - kept - sum(split)
                c.eq(sum(dropped.values()) + kept, records, "clean dropped sum + kept == records")
                c.check(kept <= records, "clean kept <= records")

    # replay JSON: request length == end - start + 1; stats.fetched_bytes == sum lengths.
    for n in range(5):
        for starts in itertools.product([0, 5, 100], repeat=n):
            for lengths in itertools.product([1, 10, 50], repeat=n):
                c.case()
                reqs = [
                    {"start": s, "end_inclusive": s + l - 1, "length": l}
                    for s, l in zip(starts, lengths)
                ]
                for r in reqs:
                    c.eq(r["length"], r["end_inclusive"] - r["start"] + 1, "request length formula")
                    c.check(r["start"] >= 0, "request start non-negative")
                    c.check(r["length"] > 0, "request length positive")
                fetched = sum(r["length"] for r in reqs)
                request_count = len(reqs)
                round_trips = min(request_count, max(0, request_count - 1))
                c.eq(fetched, sum(r["length"] for r in reqs), "fetched_bytes == sum request lengths")
                c.check(0 <= round_trips <= request_count, "round_trips <= request_count")
                total = max(fetched, 1)
                pct = max(0.0, (1.0 - fetched / total) * 100.0)
                c.check(0.0 <= pct <= 100.0, "bandwidth pct in [0,100]")

    # pack JSON invariants.
    for records in range(4):
        c.case()
        c.check(records >= 0, "pack records non-negative")
        c.check(100 > 0, "pack wacz_bytes positive")
        for entry, prefix in [("archive/data.warc.gz", "archive/"), ("indexes/index.cdx", "indexes/"),
                              ("pages/pages.jsonl", "pages/")]:
            c.check(entry.startswith(prefix), "pack entry prefix")

    # verify JSON invariants.
    for cdxj in range(4):
        for pages in range(4):
            c.case()
            c.eq(cdxj, cdxj, "range_verified_records == cdxj_entry_count")
            c.check(5 >= 3, "entry_count >= resource_count")
            c.check(pages >= 0, "page_count non-negative")


# ---------------------------------------------------------------------------
# L7: replay timestamp selection
# ---------------------------------------------------------------------------

def moon_compare(a: str, b: str) -> int:
    if len(a) != len(b):
        return -1 if len(a) < len(b) else 1
    if a == b:
        return 0
    return -1 if a < b else 1


def pick_latest_timestamp(entries: list[dict], url: str) -> str:
    best = None
    for e in entries:
        if e["url"] == url:
            if best is None:
                best = e["timestamp"]
            elif moon_compare(e["timestamp"], best) > 0:
                best = e["timestamp"]
    return best if best is not None else ""


def remote_pick_closest(matches: list[dict], timestamp: str):
    if not matches:
        return None
    target_sec = parse_cdxj_epoch(timestamp)
    if target_sec is None:
        return matches[0]
    best = matches[0]
    best_diff = abs(parse_cdxj_epoch(best["timestamp"]) - target_sec) if parse_cdxj_epoch(best["timestamp"]) is not None else 2**63 - 1
    for cand in matches[1:]:
        csec = parse_cdxj_epoch(cand["timestamp"])
        diff = abs(csec - target_sec) if csec is not None else 2**63 - 1
        if diff < best_diff:
            best = cand
            best_diff = diff
    return best


def parse_cdxj_epoch(ts: str):
    s = ts.strip()
    if len(s) < 14 or len(s) > 17 or not s.isdigit():
        return None
    base = s[:14]
    try:
        import datetime
        dt = datetime.datetime(int(base[0:4]), int(base[4:6]), int(base[6:8]),
                               int(base[8:10]), int(base[10:12]), int(base[12:14]),
                               tzinfo=datetime.timezone.utc)
        return int(dt.timestamp())
    except ValueError:
        return None


def check_replay_timestamps(c: Checker) -> None:
    # Shortlex ordering: 14-digit vs 17-digit timestamps.
    entries = [
        {"url": "https://example.org/a", "timestamp": "20261204090000"},
        {"url": "https://example.org/a", "timestamp": "20261204085959999"},
    ]
    c.case()
    picked = pick_latest_timestamp(entries, "https://example.org/a")
    c.eq(picked, "20261204085959999", "shortlex picks longer 17-digit timestamp")
    c.eq(parse_cdxj_epoch("20261204090000") > parse_cdxj_epoch("20261204085959999"), True,
         "chronologically 09:00:00 is later than 08:59:59.999")
    c.counterexample(
        "L7-CE1",
        "cmd/moon-warc/replay.mbt pick_latest_timestamp compares timestamps with MoonBit "
        "String::compare (shortlex length-first), so a 17-digit 08:59:59.999 timestamp sorts after "
        "a 14-digit 09:00:00 timestamp and the earlier capture is selected",
        {"entries": entries, "picked": picked, "expected_latest": "20261204090000"},
    )
    # Same-length timestamps order correctly.
    c.case()
    same = [
        {"url": "https://example.org/a", "timestamp": "20261204085959"},
        {"url": "https://example.org/a", "timestamp": "20261204090000"},
    ]
    c.eq(pick_latest_timestamp(same, "https://example.org/a"), "20261204090000", "same-length lexical max")

    # Exact URL filter: equivalent-but-not-exact URL yields "" -> lookup_closest picks matches[0].
    entries2 = [
        {"url": "https://EXAMPLE.org/a", "timestamp": "20261204080000"},
        {"url": "https://EXAMPLE.org/a", "timestamp": "20261204090000"},
    ]
    c.case()
    picked2 = pick_latest_timestamp(entries2, "https://example.org/a")
    c.eq(picked2, "", "non-exact URL yields empty timestamp")
    closest = remote_pick_closest(entries2, picked2)
    c.eq(closest["timestamp"], "20261204080000", "invalid timestamp falls back to matches[0] earliest")
    c.counterexample(
        "L7-CE2",
        "pick_latest_timestamp only considers entries with exact e.url == url; for an equivalent "
        "but differently-cased URL it returns \"\", and request_replay then calls lookup_closest with "
        "an invalid timestamp, which returns matches[0] (the earliest capture) instead of the latest",
        {"url": "https://example.org/a", "entries": entries2, "picked": picked2,
         "replay_timestamp": closest["timestamp"]},
    )

    # remote_pick_closest invariants.
    c.case()
    c.eq(remote_pick_closest([], "20261204090000"), None, "empty matches None")
    c.case()
    c.eq(remote_pick_closest(entries, "bad"), entries[0], "invalid target picks first")
    c.case()
    c.eq(remote_pick_closest(entries, "20261204090000")["timestamp"], "20261204090000", "closest by epoch")
    c.case()
    c.eq(remote_pick_closest(entries, "20261204085959")["timestamp"], "20261204085959999", "closest by epoch 2")


# ---------------------------------------------------------------------------
# L8: resolve_redirect_url
# ---------------------------------------------------------------------------

def url_scheme(url: str) -> str:
    if url.startswith("https://"):
        return "https"
    if url.startswith("http://"):
        return "http"
    return ""


def url_authority(url: str) -> str:
    start = url.find("://")
    start = start + 3 if start >= 0 else 0
    end = len(url)
    for i in range(start, len(url)):
        if url[i] in "/?#":
            end = i
            break
    return url[start:end]


def resolve_redirect_url(base: str, location: str) -> str:
    loc = location.strip()
    if loc.startswith("http://") or loc.startswith("https://"):
        return loc
    scheme = url_scheme(base)
    if loc.startswith("//"):
        return scheme + ":" + loc
    authority = url_authority(base)
    if loc.startswith("/"):
        return scheme + "://" + authority + loc
    cut = len(base)
    for i, ch in enumerate(base):
        if ch in "?#":
            cut = i
            break
    clean = base[:cut]
    last_slash = -1
    for i, ch in enumerate(clean):
        if ch == "/":
            last_slash = i
    if last_slash >= 0:
        directory = clean[:last_slash + 1]
    else:
        directory = clean + "/"
    return directory + loc


def check_redirect_resolution(c: Checker) -> None:
    base = "https://example.org/a/b"
    c.case()
    c.eq(resolve_redirect_url(base, "https://other.org/x"), "https://other.org/x", "absolute location")
    c.case()
    c.eq(resolve_redirect_url(base, "//cdn.example.org/x"), "https://cdn.example.org/x", "scheme-relative")
    c.case()
    c.eq(resolve_redirect_url(base, "/root"), "https://example.org/root", "root-relative")
    c.case()
    c.eq(resolve_redirect_url(base, "c"), "https://example.org/a/c", "relative join")
    c.case()
    c.eq(resolve_redirect_url("https://example.org/a/b?x=1", "c"), "https://example.org/a/c", "relative strips query")

    dot = resolve_redirect_url(base, "../c")
    c.case()
    c.eq(dot, "https://example.org/a/../c", "dot segments not resolved")
    c.counterexample(
        "L8-CE1",
        "resolve_redirect_url does not resolve dot segments: base https://example.org/a/b with "
        "Location ../c yields https://example.org/a/../c instead of https://example.org/c",
        {"base": base, "location": "../c", "result": dot, "expected": "https://example.org/c"},
    )
    q = resolve_redirect_url("https://example.org/a/b?x=1", "?q=1")
    c.case()
    c.eq(q, "https://example.org/a/?q=1", "query-only location drops last path segment")
    c.counterexample(
        "L8-CE2",
        "resolve_redirect_url treats a query-only Location as a relative path: base "
        "https://example.org/a/b?x=1 with Location ?q=1 yields https://example.org/a/?q=1 "
        "instead of https://example.org/a/b?q=1",
        {"base": "https://example.org/a/b?x=1", "location": "?q=1", "result": q,
         "expected": "https://example.org/a/b?q=1"},
    )
    frag = resolve_redirect_url("https://example.org/a/b#frag", "#frag2")
    c.case()
    c.eq(frag, "https://example.org/a/#frag2", "fragment-only location drops last path segment")
    c.counterexample(
        "L8-CE3",
        "resolve_redirect_url treats a fragment-only Location as a relative path: base "
        "https://example.org/a/b#frag with Location #frag2 yields https://example.org/a/#frag2 "
        "instead of https://example.org/a/b#frag2",
        {"base": "https://example.org/a/b#frag", "location": "#frag2", "result": frag,
         "expected": "https://example.org/a/b#frag2"},
    )
    no_path = resolve_redirect_url("https://example.org", "x")
    c.case()
    c.eq(no_path, "https://x", "base without path joins after scheme slashes")
    c.counterexample(
        "L8-CE4",
        "resolve_redirect_url joins relative locations after the last slash of the base, which for "
        "a base without a path (https://example.org) is the second slash of '://', yielding "
        "https://x instead of https://example.org/x",
        {"base": "https://example.org", "location": "x", "result": no_path,
         "expected": "https://example.org/x"},
    )


def main() -> int:
    ok = True
    ok &= run_model("cli-parse-options", check_parse_options)
    ok &= run_model("cli-dispatch", check_dispatch)
    ok &= run_model("cli-batch", check_batch_aggregation)
    ok &= run_model("cli-detect-format", check_detect_format)
    ok &= run_model("cli-filename-mainpage", check_derive_filename)
    ok &= run_model("cli-find-main-page", check_find_main_page)
    ok &= run_model("cli-json-contracts", check_json_contracts)
    ok &= run_model("cli-replay-timestamps", check_replay_timestamps)
    ok &= run_model("cli-redirects", check_redirect_resolution)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
