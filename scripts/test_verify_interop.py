#!/usr/bin/env python3
"""Unit tests for scripts/verify_interop.py offline mode."""

from __future__ import annotations

import base64
import contextlib
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

SCRIPT_PATH = Path(__file__).resolve().parent / "verify_interop.py"
SPEC = importlib.util.spec_from_file_location("verify_interop", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
verify_interop = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verify_interop)


def b64(value: str) -> str:
    return base64.urlsafe_b64encode(value.encode("utf-8")).decode("ascii").rstrip("=")


def rec_line(prefix: str, index: int, uri: str = "https://example.org/") -> str:
    return "|".join(
        [
            prefix,
            str(index),
            "0",
            "100",
            "response",
            b64("urn:uuid:00000000-0000-0000-0000-000000000001"),
            b64(uri),
            "10",
            b64("sha1:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            b64("sha1:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
        ]
    )


def inspect_output(
    parse: str = "ok",
    records: int = 1,
    strict: tuple[bool, int, int, list[str]] = (True, 0, 0, []),
    compat: tuple[bool, int, int, list[str]] = (True, 0, 0, []),
    cdxj_lines: list[str] | None = None,
) -> str:
    lines = ["FORMAT|warc"]
    if parse == "ok":
        lines.append(f"PARSE|ok|{records}")
        for index in range(records):
            lines.append(rec_line("REC", index))
        for tag, (valid, errors, warnings, codes) in (("strict", strict), ("compat", compat)):
            lines.append(f"VALIDATE|{tag}|{'true' if valid else 'false'}|{errors}|{warnings}|{records}")
            for index, code in enumerate(codes):
                lines.append(f"DIAG|{tag}|Error|{code}|{index}|0|{b64('message')}")
        if cdxj_lines is not None:
            for line in cdxj_lines:
                lines.append("CDXJ|" + b64(line))
            lines.append(f"CDXJ_COUNT|{len(cdxj_lines)}")
    else:
        lines.append("PARSE|err|" + b64("InvalidTrailingSeparator"))
    return "\n".join(lines) + "\n"


def lenient_output(complete: bool = True, records: int = 1, codes: list[str] | None = None) -> str:
    lines = [f"LENIENT|{'true' if complete else 'false'}|{records}"]
    for index in range(records):
        lines.append(rec_line("LREC", index))
    for index, code in enumerate(codes or []):
        lines.append(f"LDIAG|Error|{code}|{index}|0|{b64('message')}")
    return "\n".join(lines) + "\n"


def wacz_ok_output() -> str:
    return "WACZ|ok|1.1.1|6|4|2|2|2\n"


def wacz_err_output(message: str) -> str:
    return "WACZ|err|" + b64(message) + "\n"


def fake_run_cmd(cmd, cwd=None, timeout=300):
    return subprocess.CompletedProcess(cmd, 0, stdout="moon 0.1.20261218\n", stderr="")


def write_file(root: Path, rel: str, data: bytes) -> Path:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


def write_manifest(root: Path, fixtures: list[dict]) -> None:
    (root / "MANIFEST.json").write_text(
        json.dumps({"schema": 1, "fixtures": fixtures}, indent=2) + "\n",
        encoding="utf-8",
    )


def warc_fixture(root: Path, expected_overrides: dict | None = None) -> dict:
    data = b"WARC/1.0\r\n\r\n"
    write_file(root, "warcio/test.warc", data)
    expected = {
        "moon_parse": "ok",
        "moon_records": 1,
        "moon_strict": {"valid": True, "errors": 0, "warnings": 0, "codes": []},
        "moon_compat": {"valid": True, "errors": 0, "warnings": 0, "codes": []},
        "moon_lenient": {"complete": True, "records": 1, "codes": []},
        "moon_cdxj": {"lines": 1},
        "moon_encode_warcio_check": {"exit": 0, "parse_ok": True, "digest_failures": 0},
    }
    if expected_overrides:
        expected.update(expected_overrides)
    return {
        "id": "test-warc",
        "path": "warcio/test.warc",
        "kind": "warc",
        "sha256": hashlib.sha256(data).hexdigest(),
        "bytes": len(data),
        "expected": expected,
    }


class OfflineModeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="verify-interop-test-")
        self.root = Path(self.tmp.name)
        self.fixtures = self.root / "fixtures"
        self.fixtures.mkdir()
        self.repo = self.root / "repo"
        self.repo.mkdir()

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def run_main(self, argv: list[str], probe, offline: bool = True) -> tuple[int, str, str]:
        stdout = io.StringIO()
        stderr = io.StringIO()
        patches = [
            mock.patch.object(verify_interop, "build_probe", lambda probe_dir: None),
            mock.patch.object(verify_interop, "run_probe", probe),
            mock.patch.object(verify_interop, "run_cmd", fake_run_cmd),
            mock.patch.object(verify_interop, "REPO_ROOT", self.repo),
        ]
        if offline:
            patches.extend(
                [
                    mock.patch.object(verify_interop, "check_dependencies", side_effect=AssertionError("check_dependencies must not run offline")),
                    mock.patch.object(verify_interop, "run_warcio_check", side_effect=AssertionError("warcio must not run offline")),
                    mock.patch.object(verify_interop, "run_wacz_validate", side_effect=AssertionError("wacz must not run offline")),
                    mock.patch.object(verify_interop, "run_cdxj_indexer", side_effect=AssertionError("cdxj-indexer must not run offline")),
                    mock.patch.object(verify_interop, "run_reverse_tests", side_effect=AssertionError("reverse tests must not run offline")),
                ]
            )
        with contextlib.ExitStack() as stack:
            for patch in patches:
                stack.enter_context(patch)
            stack.enter_context(mock.patch.object(sys, "argv", ["verify_interop.py"] + argv))
            stack.enter_context(contextlib.redirect_stdout(stdout))
            stack.enter_context(contextlib.redirect_stderr(stderr))
            code = verify_interop.main()
        return code, stdout.getvalue(), stderr.getvalue()

    def test_offline_passes_and_skips_reference_tools(self) -> None:
        write_manifest(self.fixtures, [warc_fixture(self.fixtures)])
        json_path = self.root / "report.json"

        def probe(args, timeout=120):
            if args[0] == "inspect":
                return inspect_output(cdxj_lines=['com,example)/ 20240101000000 {"url": "https://example.com/"}'])
            if args[0] == "lenient":
                return lenient_output()
            if args[0] == "encode":
                return "ENCODE|ok|123|1\n"
            raise AssertionError(args)

        code, stdout, stderr = self.run_main(
            ["--offline", "--fixtures", str(self.fixtures), "--json", str(json_path)], probe
        )
        self.assertEqual(code, 0, stderr)
        self.assertIn("reference: offline mode (reference tools skipped)", stdout)
        self.assertIn("SUMMARY: fixtures 1/1 passed, reverse 0/0 passed", stdout)
        self.assertIn("RESULT: PASS (offline mode: reference-tool comparisons skipped)", stdout)
        report = json.loads(json_path.read_text(encoding="utf-8"))
        self.assertEqual(report["mode"], "offline")
        self.assertEqual(report["tool_versions"], {})
        self.assertIsNone(report["reverse"])
        self.assertEqual(report["summary"], {"fixtures_passed": 1, "fixtures_failed": 0, "reverse_passed": 0, "reverse_failed": 0})
        fixture = report["fixtures"][0]
        self.assertEqual(fixture["status"], "PASS")
        names = {check["name"] for check in fixture["checks"]}
        self.assertTrue({"sha256", "bytes", "moon_parse", "moon_records", "moon_strict", "moon_compat", "moon_lenient", "moon_cdxj_count", "moon_encode"} <= names)
        self.assertFalse({"warcio_check", "cdxj_indexer", "cdxj_semantic", "moon_encode_warcio_check"} & names)

    def test_no_reference_alias(self) -> None:
        write_manifest(self.fixtures, [warc_fixture(self.fixtures)])
        json_path = self.root / "report.json"

        def probe(args, timeout=120):
            if args[0] == "inspect":
                return inspect_output(cdxj_lines=['com,example)/ 20240101000000 {"url": "https://example.com/"}'])
            if args[0] == "lenient":
                return lenient_output()
            if args[0] == "encode":
                return "ENCODE|ok|123|1\n"
            raise AssertionError(args)

        code, stdout, _ = self.run_main(
            ["--no-reference", "--fixtures", str(self.fixtures), "--json", str(json_path)], probe
        )
        self.assertEqual(code, 0)
        self.assertIn("reference: offline mode (reference tools skipped)", stdout)
        self.assertEqual(json.loads(json_path.read_text(encoding="utf-8"))["mode"], "offline")

    def test_offline_detects_hash_mismatch(self) -> None:
        fixture = warc_fixture(self.fixtures)
        fixture["sha256"] = "0" * 64
        write_manifest(self.fixtures, [fixture])
        json_path = self.root / "report.json"

        def probe(args, timeout=120):
            if args[0] == "inspect":
                return inspect_output(cdxj_lines=['com,example)/ 20240101000000 {"url": "https://example.com/"}'])
            if args[0] == "lenient":
                return lenient_output()
            if args[0] == "encode":
                return "ENCODE|ok|123|1\n"
            raise AssertionError(args)

        code, stdout, _ = self.run_main(
            ["--offline", "--fixtures", str(self.fixtures), "--json", str(json_path)], probe
        )
        self.assertEqual(code, 1)
        self.assertIn("RESULT: FAIL", stdout)
        report = json.loads(json_path.read_text(encoding="utf-8"))
        self.assertEqual(report["summary"]["fixtures_failed"], 1)
        checks = {check["name"]: check for check in report["fixtures"][0]["checks"]}
        self.assertFalse(checks["sha256"]["ok"])

    def test_offline_detects_expected_mismatch(self) -> None:
        fixture = warc_fixture(
            self.fixtures,
            {"moon_strict": {"valid": False, "errors": 1, "warnings": 0, "codes": ["BLOCK_DIGEST_MISMATCH"]}},
        )
        write_manifest(self.fixtures, [fixture])

        def probe(args, timeout=120):
            if args[0] == "inspect":
                return inspect_output(cdxj_lines=['com,example)/ 20240101000000 {"url": "https://example.com/"}'])
            if args[0] == "lenient":
                return lenient_output()
            if args[0] == "encode":
                return "ENCODE|ok|123|1\n"
            raise AssertionError(args)

        code, stdout, _ = self.run_main(["--offline", "--fixtures", str(self.fixtures)], probe)
        self.assertEqual(code, 1)
        self.assertIn("RESULT: FAIL", stdout)

    def test_offline_missing_manifest_returns_2(self) -> None:
        code, _, stderr = self.run_main(["--offline", "--fixtures", str(self.fixtures)], lambda args, timeout=120: "")
        self.assertEqual(code, 2)
        self.assertIn("manifest not found", stderr)

    def test_full_mode_requires_dependencies(self) -> None:
        write_manifest(self.fixtures, [warc_fixture(self.fixtures)])
        with mock.patch.object(verify_interop, "check_dependencies", return_value=None):
            with mock.patch.object(sys, "argv", ["verify_interop.py", "--fixtures", str(self.fixtures)]):
                with contextlib.redirect_stderr(io.StringIO()):
                    code = verify_interop.main()
        self.assertEqual(code, 2)

    def test_offline_cdxj_compares_committed_lines(self) -> None:
        source_data = b"WARC/1.0\r\n\r\n"
        write_file(self.fixtures, "warcio/test.warc", source_data)
        cdxj_line = 'com,example)/ 20240101000000 {"url": "https://example.com/", "mime": "text/html", "status": "200", "digest": "sha1:abc", "offset": "0", "length": "100", "filename": "test.warc"}'
        cdxj_data = (cdxj_line + "\n").encode("utf-8")
        write_file(self.fixtures, "cdxj/test.cdxj", cdxj_data)
        write_manifest(
            self.fixtures,
            [
                {
                    "id": "test-cdxj",
                    "path": "cdxj/test.cdxj",
                    "kind": "cdxj",
                    "source_fixture": "warcio/test.warc",
                    "sha256": hashlib.sha256(cdxj_data).hexdigest(),
                    "bytes": len(cdxj_data),
                    "expected": {"lines": 1, "reproducible": True},
                }
            ],
        )
        json_path = self.root / "report.json"

        def probe(args, timeout=120):
            if args[0] == "inspect":
                return inspect_output(cdxj_lines=[cdxj_line])
            raise AssertionError(args)

        code, _, _ = self.run_main(
            ["--offline", "--fixtures", str(self.fixtures), "--json", str(json_path)], probe
        )
        self.assertEqual(code, 0)
        report = json.loads(json_path.read_text(encoding="utf-8"))
        fixture = report["fixtures"][0]
        self.assertEqual(fixture["status"], "PASS")
        checks = {check["name"]: check for check in fixture["checks"]}
        self.assertTrue(checks["cdxj_lines"]["ok"])
        self.assertTrue(checks["cdxj_semantic"]["ok"])
        self.assertNotIn("cdxj_reproducible", checks)
        self.assertEqual(fixture["cdxj_compare"]["status"], "match")

    def test_offline_cdxj_detects_semantic_mismatch(self) -> None:
        source_data = b"WARC/1.0\r\n\r\n"
        write_file(self.fixtures, "warcio/test.warc", source_data)
        committed = 'com,example)/ 20240101000000 {"url": "https://example.com/", "mime": "text/html", "status": "200", "digest": "sha1:abc", "offset": "0", "length": "100", "filename": "test.warc"}'
        moon_line = 'com,other)/ 20240101000000 {"url": "https://other.example/", "mime": "text/html", "status": "200", "digest": "sha1:abc", "offset": "0", "length": "100", "filename": "test.warc"}'
        cdxj_data = (committed + "\n").encode("utf-8")
        write_file(self.fixtures, "cdxj/test.cdxj", cdxj_data)
        write_manifest(
            self.fixtures,
            [
                {
                    "id": "test-cdxj",
                    "path": "cdxj/test.cdxj",
                    "kind": "cdxj",
                    "source_fixture": "warcio/test.warc",
                    "sha256": hashlib.sha256(cdxj_data).hexdigest(),
                    "bytes": len(cdxj_data),
                    "expected": {"lines": 1, "reproducible": True},
                }
            ],
        )

        def probe(args, timeout=120):
            if args[0] == "inspect":
                return inspect_output(cdxj_lines=[moon_line])
            raise AssertionError(args)

        code, stdout, _ = self.run_main(["--offline", "--fixtures", str(self.fixtures)], probe)
        self.assertEqual(code, 1)
        self.assertIn("RESULT: FAIL", stdout)

    def test_offline_wacz_checks_moon_and_embedded_archives(self) -> None:
        wacz_path = self.fixtures / "py-wacz" / "test.wacz"
        wacz_path.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(wacz_path, "w") as zf:
            zf.writestr("archive/example.warc", b"WARC/1.0\r\n\r\n")
        data = wacz_path.read_bytes()
        write_manifest(
            self.fixtures,
            [
                {
                    "id": "test-wacz",
                    "path": "py-wacz/test.wacz",
                    "kind": "wacz",
                    "sha256": hashlib.sha256(data).hexdigest(),
                    "bytes": len(data),
                    "expected": {
                        "wacz_validate": {"exit": 0, "valid": True},
                        "moon_wacz": {
                            "ok": True,
                            "wacz_version": "1.1.1",
                            "entry_count": 6,
                            "resource_count": 4,
                            "page_count": 2,
                            "cdxj_entry_count": 2,
                            "range_verified_records": 2,
                        },
                    },
                }
            ],
        )
        json_path = self.root / "report.json"

        def probe(args, timeout=120):
            if args[0] == "wacz":
                return wacz_ok_output()
            if args[0] == "inspect":
                return inspect_output()
            raise AssertionError(args)

        code, stdout, _ = self.run_main(
            ["--offline", "--fixtures", str(self.fixtures), "--json", str(json_path)], probe
        )
        self.assertEqual(code, 0)
        self.assertNotIn("valid=None", stdout)
        report = json.loads(json_path.read_text(encoding="utf-8"))
        fixture = report["fixtures"][0]
        self.assertEqual(fixture["status"], "PASS")
        names = {check["name"] for check in fixture["checks"]}
        self.assertIn("moon_wacz", names)
        self.assertIn("embedded_moon_inspect[example.warc]", names)
        self.assertNotIn("wacz_validate", names)
        self.assertNotIn("embedded_warcio_check[example.warc]", names)

    def test_offline_wacz_expected_error(self) -> None:
        wacz_path = self.fixtures / "py-wacz" / "invalid.wacz"
        wacz_path.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(wacz_path, "w") as zf:
            zf.writestr("datapackage.json", b"{}")
        data = wacz_path.read_bytes()
        write_manifest(
            self.fixtures,
            [
                {
                    "id": "test-wacz-invalid",
                    "path": "py-wacz/invalid.wacz",
                    "kind": "wacz",
                    "sha256": hashlib.sha256(data).hexdigest(),
                    "bytes": len(data),
                    "expected": {
                        "wacz_validate": {"exit": 1, "valid": False},
                        "moon_wacz": {"ok": False, "error_contains": "datapackage-digest.json"},
                    },
                }
            ],
        )

        def probe(args, timeout=120):
            if args[0] == "wacz":
                return wacz_err_output("missing or corrupt datapackage-digest.json")
            raise AssertionError(args)

        code, _, _ = self.run_main(["--offline", "--fixtures", str(self.fixtures)], probe)
        self.assertEqual(code, 0)


if __name__ == "__main__":
    unittest.main()
