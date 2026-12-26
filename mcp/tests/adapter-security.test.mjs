import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { chmodSync, existsSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { DatabaseSync } from "node:sqlite";
import { CliExecutionAdapter } from "../dist/adapter/cli.js";
import { requestHash, stripControlFields } from "../dist/canonical.js";
import { loadConfig } from "../dist/config.js";
import { Engine } from "../dist/engine.js";
import { Logger } from "../dist/log.js";
import {
  buildWarc,
  connectSdkHost,
  makeTempDir,
  registerArchive,
  REPO_ROOT,
  SAMPLE_WACZ,
  SAMPLE_WARC,
} from "./helpers.mjs";

const REAL_BIN = path.join(
  REPO_ROOT,
  "_build",
  "native",
  "release",
  "build",
  "cmd",
  "moon-warc",
  "moon-warc.exe",
);

test("every tool envelope carries complete provenance with matching inputs_hash and content_trust", async () => {
  const host = await connectSdkHost();
  try {
    const registerArgs = { source: { kind: "path", path: SAMPLE_WACZ } };
    const register = await host.call("register_archive", registerArgs);
    assert.equal(register.isError, false);
    const archiveId = register.structuredContent.result.archive_id;

    const inspect = await host.call("inspect_archive", { archive_id: archiveId });
    const validate = await host.call("validate_archive", { archive_id: archiveId });
    const search = await host.call("search_snapshots", { archive_id: archiveId });
    const item = search.structuredContent.result.items[0];
    const get = await host.call("get_snapshot", { archive_id: archiveId, snapshot_id: item.snapshot_id });
    const compare = await host.call("compare_snapshots", {
      left: { archive_id: archiveId, snapshot_id: item.snapshot_id },
      right: { archive_id: archiveId, snapshot_id: item.snapshot_id },
    });

    const calls = [
      ["register_archive", registerArgs, register, "mixed"],
      ["inspect_archive", { archive_id: archiveId }, inspect, "untrusted"],
      ["validate_archive", { archive_id: archiveId }, validate, "untrusted"],
      ["search_snapshots", { archive_id: archiveId }, search, "untrusted"],
      ["get_snapshot", { archive_id: archiveId, snapshot_id: item.snapshot_id }, get, "untrusted"],
      [
        "compare_snapshots",
        {
          left: { archive_id: archiveId, snapshot_id: item.snapshot_id },
          right: { archive_id: archiveId, snapshot_id: item.snapshot_id },
        },
        compare,
        "untrusted",
      ],
    ];
    for (const [tool, args, res, expectedTrust] of calls) {
      assert.equal(res.isError, false, tool);
      const sc = res.structuredContent;
      assert.equal(sc.ok, true, tool);
      assert.equal(sc.status, "completed", tool);
      assert.equal(sc.job, null, tool);
      assert.deepEqual(Object.keys(sc).sort(), ["job", "ok", "provenance", "result", "status", "warnings"], tool);
      assert.equal(res.content[0].text, JSON.stringify(sc), tool);
      const prov = sc.provenance;
      for (const field of [
        "schema",
        "tool",
        "tool_version",
        "contract_version",
        "engine_version",
        "moon_warc_version",
        "adapter",
        "request_id",
        "tenant_id",
        "agent_id",
        "inputs_hash",
        "generated_at",
        "content_trust",
      ]) {
        assert.notEqual(prov[field], undefined, `${tool} provenance.${field}`);
      }
      assert.equal(prov.tool, tool);
      assert.equal(prov.schema, "moon-warc.provenance/1", tool);
      assert.equal(prov.tool_version, "0.9.0");
      assert.equal(prov.contract_version, "moon-warc.mcp/1");
      assert.equal(prov.engine_version, "0.9.0");
      assert.equal(prov.moon_warc_version, "0.9.0");
      assert.equal(prov.adapter, "cli");
      assert.match(prov.request_id, /^req_[0-9A-HJKMNP-TV-Z]{26}$/);
      assert.equal(prov.tenant_id, "local");
      assert.equal(prov.agent_id, "local");
      assert.equal(prov.inputs_hash, requestHash(stripControlFields(args)), tool);
      assert.ok(prov.generated_at);
      assert.equal(prov.content_trust, expectedTrust, tool);
      assert.equal(prov.archive_id, archiveId, tool);
    }
    const archiveSha = register.structuredContent.result.sha256;
    assert.match(archiveSha, /^sha256:[0-9a-f]{64}$/);
    assert.equal(register.structuredContent.provenance.archive_sha256, archiveSha);
    assert.equal(inspect.structuredContent.provenance.archive_sha256, archiveSha);
    assert.equal(validate.structuredContent.provenance.job_id !== undefined, true);
    assert.deepEqual(get.structuredContent.provenance.snapshot_ids, [item.snapshot_id]);
    assert.deepEqual(compare.structuredContent.provenance.snapshot_ids, [item.snapshot_id, item.snapshot_id]);
  } finally {
    await host.close();
  }
});

test("error envelopes carry provenance and E_* codes for every tool", async () => {
  const host = await connectSdkHost();
  try {
    const missingId = `arc_${"0".repeat(26)}`;
    const calls = [
      ["register_archive", { source: { kind: "path", path: path.join(REPO_ROOT, "does-not-exist.warc") } }],
      ["inspect_archive", { archive_id: missingId }],
      ["validate_archive", { archive_id: missingId }],
      ["search_snapshots", { archive_id: missingId }],
      ["get_snapshot", { archive_id: missingId, url: "https://example.test/" }],
      ["compare_snapshots", { left: { archive_id: missingId, url: "https://example.test/" }, right: { archive_id: missingId, url: "https://example.test/" } }],
    ];
    for (const [tool, args] of calls) {
      const res = await host.call(tool, args);
      assert.equal(res.isError, true, tool);
      const sc = res.structuredContent;
      assert.equal(sc.ok, false);
      assert.deepEqual(Object.keys(sc).sort(), ["error", "ok", "provenance"]);
      assert.equal(res.content[0].text, JSON.stringify(sc));
      assert.match(sc.error.code, /^E_[A-Z_]+$/);
      assert.equal(typeof sc.error.retryable, "boolean");
      assert.equal(typeof sc.error.message, "string");
      assert.match(sc.error.request_id, /^req_[0-9A-HJKMNP-TV-Z]{26}$/);
      assert.equal(sc.error.request_id, sc.provenance.request_id);
      assert.equal(sc.provenance.schema, "moon-warc.provenance/1");
      assert.equal(sc.provenance.inputs_hash, requestHash(stripControlFields(args)));
      assert.equal(sc.provenance.content_trust, "trusted");
      assert.match(sc.provenance.request_id, /^req_[0-9A-HJKMNP-TV-Z]{26}$/);
      if (tool !== "register_archive") {
        assert.equal(sc.provenance.archive_id, missingId);
        assert.equal(sc.provenance.archive_sha256, undefined);
      }
    }
  } finally {
    await host.close();
  }
});

test("CliExecutionAdapter passes argv arrays without a shell and uses -- before positional paths", async () => {
  const tmp = makeTempDir("moon-warc-adapter-");
  try {
    const argsFile = path.join(tmp.dir, "args.txt");
    const script = path.join(tmp.dir, "argv-cli.sh");
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-argv'; exit 0; fi\nprintf '%s\\n' "$@" > '${argsFile}'\necho '{"file":"x","format":"warc","size_bytes":1,"records":1,"types":{},"offsets":{"first":0,"last":0,"total_record_bytes":1,"total_payload_bytes":1,"min_record_length":1,"max_record_length":1}}'\nexit 0\n`,
    );
    chmodSync(script, 0o755);
    const config = loadConfig({
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_BIN: script,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
    });
    const adapter = new CliExecutionAdapter(config, new Logger("silent"));
    const weirdPath = path.join(tmp.dir, "a b; $(touch pwned) 'quoted'.warc");
    const output = await adapter.inspect(weirdPath);
    assert.equal(output.records, 1);
    const args = (await import("node:fs")).readFileSync(argsFile, "utf8").trim().split("\n");
    assert.deepEqual(args, ["inspect", "--json", "--", weirdPath]);
  } finally {
    tmp.cleanup();
  }
});

test("CliExecutionAdapter escalates SIGTERM to SIGKILL after the grace period", async () => {
  const tmp = makeTempDir("moon-warc-kill-");
  try {
    const script = path.join(tmp.dir, "stubborn.sh");
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-stubborn'; exit 0; fi\ntrap '' TERM\nwhile true; do sleep 1; done\n`,
    );
    chmodSync(script, 0o755);
    const config = loadConfig({
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_BIN: script,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
    });
    const adapter = new CliExecutionAdapter(config, new Logger("silent"));
    const started = Date.now();
    const result = await adapter.run(["inspect", "--json", "--", "x"], { timeoutMs: 200 });
    const elapsed = Date.now() - started;
    assert.equal(result.timedOut, true);
    assert.equal(result.signal, "SIGKILL");
    assert.ok(elapsed >= 4900, `expected SIGTERM grace period before SIGKILL, elapsed ${elapsed}ms`);
  } finally {
    tmp.cleanup();
  }
});

test("CliExecutionAdapter sanitizes stderr tails and maps exit codes 0/1/2", async () => {
  const tmp = makeTempDir("moon-warc-exit-");
  try {
    const script = path.join(tmp.dir, "exit-cli.sh");
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.0.0-exit'; exit 0; fi\ncase "$1" in\n  inspect) printf 'bad\\000\\033[31m news\\nline\\n' >&2; exit 3 ;;\n  validate) echo '{"valid":false,"format":"warc","mode":"strict","record_count":0,"error_count":1,"warning_count":0,"diagnostics":[{"severity":"error","code":"X","record_index":-1,"offset":0,"message":"bad"}]}'; exit 1 ;;\n  index) echo 'failed to stat /x: No such file or directory' >&2; exit 2 ;;\n  *) exit 2 ;;\nesac\n`,
    );
    chmodSync(script, 0o755);
    const config = loadConfig({
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_BIN: script,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
    });
    const adapter = new CliExecutionAdapter(config, new Logger("silent"));
    await assert.rejects(
      () => adapter.inspect("/x"),
      (err) => {
        assert.equal(err.code, "E_ADAPTER_ERROR");
        assert.equal(err.details.exit_code, 3);
        assert.ok(!err.details.stderr_tail.includes("\u0000"));
        assert.ok(!err.details.stderr_tail.includes("\n"));
        return true;
      },
    );
    const invalid = await adapter.validate("/x", "strict");
    assert.equal(invalid.valid, false);
    assert.equal(invalid.diagnostics[0].code, "X");
    await assert.rejects(
      () => adapter.index("/x", path.join(tmp.dir, "out.jsonl"), `arc_${"0".repeat(26)}`),
      (err) => err.code === "E_PATH_NOT_FOUND",
    );
  } finally {
    tmp.cleanup();
  }
});

test("CliExecutionAdapter consumes index --format jsonl with --archive-id and parses records", async () => {
  const tmp = makeTempDir("moon-warc-index-jsonl-");
  try {
    const archiveId = `arc_${"0".repeat(26)}`;
    const argsFile = path.join(tmp.dir, "index-args.txt");
    const fixture = path.join(tmp.dir, "index.jsonl");
    writeFileSync(
      fixture,
      [
        JSON.stringify({
          snapshot_id: `snap_${"0".repeat(26)}`,
          record_id: "<urn:uuid:test-1>",
          offset: 431,
          length: 1622,
          url: "https://example.test/page",
          surt: "test,example)/page",
          timestamp: "20261001080000",
          mime: "text/html",
          status: 200,
          digest: "sha256:abc",
          record_type: "response",
          filename: "member.warc.gz",
        }),
        JSON.stringify({
          snapshot_id: `snap_${"1".repeat(26)}`,
          record_id: null,
          offset: 0,
          length: 100,
          url: "",
          surt: "",
          timestamp: "20261001080000",
          mime: "application/warc-fields",
          status: null,
          digest: null,
          record_type: "warcinfo",
          filename: "member.warc.gz",
        }),
      ].join("\n") + "\n",
    );
    const script = path.join(tmp.dir, "index-cli.sh");
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-jsonl'; exit 0; fi\nif [ "$1" = "index" ]; then\n  printf '%s\\n' "$@" > '${argsFile}'\n  out=""\n  prev=""\n  for arg in "$@"; do\n    if [ "$prev" = "-o" ]; then out="$arg"; fi\n    prev="$arg"\n  done\n  cp '${fixture}' "$out"\n  echo "Wrote jsonl index (2 records) to $out"\n  exit 0\nfi\nexit 2\n`,
    );
    chmodSync(script, 0o755);
    const config = loadConfig({
      MOON_WARC_HOME: tmp.dir,
      MOON_WARC_BIN: script,
      MOON_WARC_MCP_LOG_LEVEL: "silent",
    });
    const adapter = new CliExecutionAdapter(config, new Logger("silent"));
    const outPath = path.join(tmp.dir, "out.jsonl");
    const weirdPath = path.join(tmp.dir, "a b; $(touch pwned) 'quoted'.warc");
    const output = await adapter.index(weirdPath, outPath, archiveId);
    const args = (await import("node:fs")).readFileSync(argsFile, "utf8").trim().split("\n");
    assert.deepEqual(args, [
      "index",
      "--format",
      "jsonl",
      "--archive-id",
      archiveId,
      "-o",
      outPath,
      "--",
      weirdPath,
    ]);
    assert.equal(output.records.length, 2);
    assert.deepEqual(output.records[0], {
      snapshot_id: `snap_${"0".repeat(26)}`,
      record_id: "<urn:uuid:test-1>",
      offset: 431,
      length: 1622,
      url: "https://example.test/page",
      surt: "test,example)/page",
      timestamp: "20261001080000",
      mime: "text/html",
      status: 200,
      digest: "sha256:abc",
      record_type: "response",
      filename: "member.warc.gz",
    });
    assert.equal(output.records[1].record_id, null);
    assert.equal(output.records[1].status, null);
    assert.equal(output.records[1].mime, "application/warc-fields");
    assert.equal(output.records[1].filename, "member.warc.gz");
  } finally {
    tmp.cleanup();
  }
});

test("CliExecutionAdapter maps malformed JSONL index output to E_ARCHIVE_CORRUPT", async () => {
  const tmp = makeTempDir("moon-warc-index-bad-");
  try {
    const validId = `snap_${"0".repeat(26)}`;
    const cases = [
      ["not json\n", /invalid JSON/],
      [
        `${JSON.stringify({ snapshot_id: validId, offset: -1, length: 2, url: "", surt: "", timestamp: "", record_type: "response" })}\n`,
        /invalid offset or length/,
      ],
      [
        `${JSON.stringify({ snapshot_id: "snap_bad", offset: 0, length: 2, url: "", surt: "", timestamp: "", record_type: "response" })}\n`,
        /invalid snapshot_id/,
      ],
      [
        `${JSON.stringify({ snapshot_id: validId, offset: 0, length: 2, url: 5, surt: "", timestamp: "", record_type: "response" })}\n`,
        /missing required string fields/,
      ],
    ];
    for (const [index, [body, pattern]] of cases.entries()) {
      const fixture = path.join(tmp.dir, `bad-${index}.jsonl`);
      writeFileSync(fixture, body);
      const script = path.join(tmp.dir, `bad-${index}.sh`);
      writeFileSync(
        script,
        `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-jsonl'; exit 0; fi\nif [ "$1" = "index" ]; then\n  out=""\n  prev=""\n  for arg in "$@"; do\n    if [ "$prev" = "-o" ]; then out="$arg"; fi\n    prev="$arg"\n  done\n  cp '${fixture}' "$out"\n  exit 0\nfi\nexit 2\n`,
      );
      chmodSync(script, 0o755);
      const config = loadConfig({
        MOON_WARC_HOME: tmp.dir,
        MOON_WARC_BIN: script,
        MOON_WARC_MCP_LOG_LEVEL: "silent",
      });
      const adapter = new CliExecutionAdapter(config, new Logger("silent"));
      await assert.rejects(
        () => adapter.index("/x", path.join(tmp.dir, `out-${index}.jsonl`), `arc_${"0".repeat(26)}`),
        (err) => {
          assert.equal(err.code, "E_ARCHIVE_CORRUPT");
          assert.equal(err.source, "cli");
          assert.equal(err.details.stage, "index");
          assert.match(err.message, pattern);
          return true;
        },
      );
    }
  } finally {
    tmp.cleanup();
  }
});

test(
  "ReplayService prefers the CLI snapshot subcommand when available",
  { skip: !existsSync(REAL_BIN) && "native CLI not built; run moon build cmd/moon-warc --target native --release" },
  async () => {
  const tmp = makeTempDir("moon-warc-cli-snapshot-");
  try {
    const body = "from-cli";
    const bodySha = `sha256:${createHash("sha256").update(body).digest("hex")}`;
    const argsFile = path.join(tmp.dir, "snapshot-args.txt");
    const script = path.join(tmp.dir, "snapshot-cli.sh");
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-snap'; exit 0; fi\nif [ "$1" = "snapshot" ]; then\n  printf '%s\\n' "$@" > '${argsFile}'\n  echo '{"url":"https://cli.example/snap","timestamp":"20260101000000000","record_type":"response","http_status":201,"mime":"text/plain","offset":0,"length":10,"headers":{"content-type":"text/plain"},"body":{"encoding":"utf8","data":"${body}","bytes":${body.length},"total_bytes":${body.length},"sha256":"${bodySha}","truncated":false,"decoded":true,"content_encoding":null}}'\n  exit 0\nfi\nexec '${REAL_BIN}' "$@"\n`,
    );
    chmodSync(script, 0o755);
    const host = await connectSdkHost({ env: { MOON_WARC_BIN: script } });
    try {
      const record = await registerArchive(host, SAMPLE_WACZ);
      const search = await host.call("search_snapshots", { archive_id: record.archive_id });
      const item = search.structuredContent.result.items[0];
      const res = await host.call("get_snapshot", { archive_id: record.archive_id, snapshot_id: item.snapshot_id });
      assert.equal(res.isError, false);
      assert.equal(res.structuredContent.result.url, "https://cli.example/snap");
      assert.equal(res.structuredContent.result.http_status, 201);
      assert.equal(res.structuredContent.result.body.data, body);
      assert.equal(res.structuredContent.result.body.sha256, bodySha);
      assert.equal(res.structuredContent.provenance.moon_warc_version, "0.9.0-snap");
      const { readFileSync } = await import("node:fs");
      const args = readFileSync(argsFile, "utf8").trim().split("\n");
      assert.ok(args.includes("--snapshot-id"));
      assert.equal(args[args.indexOf("--snapshot-id") + 1], item.snapshot_id);
      assert.ok(args.includes("--archive-id"));
      assert.equal(args[args.indexOf("--archive-id") + 1], record.archive_id);
      assert.ok(!args.includes("--no-body"));
      const noBody = await host.call("get_snapshot", {
        archive_id: record.archive_id,
        snapshot_id: item.snapshot_id,
        include_body: false,
      });
      assert.equal(noBody.isError, false);
      assert.equal(noBody.structuredContent.result.body, null);
      const noBodyArgs = readFileSync(argsFile, "utf8").trim().split("\n");
      assert.ok(noBodyArgs.includes("--no-body"));
    } finally {
      await host.close();
    }
  } finally {
    tmp.cleanup();
  }
  },
);

test(
  "ReplayService normalizes 14-digit CLI snapshot timestamps to 17 digits",
  { skip: !existsSync(REAL_BIN) && "native CLI not built; run moon build cmd/moon-warc --target native --release" },
  async () => {
    const tmp = makeTempDir("moon-warc-cli-timestamp-");
    try {
      const body = "timestamp-body";
      const bodySha = `sha256:${createHash("sha256").update(body).digest("hex")}`;
      const argsFile = path.join(tmp.dir, "snapshot-args.txt");
      const script = path.join(tmp.dir, "snapshot-cli.sh");
      writeFileSync(
        script,
        `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-snap'; exit 0; fi\nif [ "$1" = "snapshot" ]; then\n  printf '%s\\n' "$@" > '${argsFile}'\n  echo '{"url":"https://cli.example/snap","surt":"example,cli)/snap","timestamp":"20260101080000","record_type":"response","http_status":200,"mime":"text/plain","offset":0,"length":10,"headers":{"content-type":"text/plain"},"body":{"encoding":"utf8","data":"${body}","bytes":${body.length},"total_bytes":${body.length},"sha256":"${bodySha}","truncated":false,"decoded":true,"content_encoding":null}}'\n  exit 0\nfi\nexec '${REAL_BIN}' "$@"\n`,
      );
      chmodSync(script, 0o755);
      const host = await connectSdkHost({ env: { MOON_WARC_BIN: script } });
      try {
        const record = await registerArchive(host, SAMPLE_WACZ);
        const search = await host.call("search_snapshots", { archive_id: record.archive_id });
        const item = search.structuredContent.result.items[0];
        const res = await host.call("get_snapshot", {
          archive_id: record.archive_id,
          snapshot_id: item.snapshot_id,
          max_body_bytes: 64,
        });
        assert.equal(res.isError, false);
        assert.equal(res.structuredContent.result.timestamp, "20260101080000000");
        assert.match(res.structuredContent.result.timestamp, /^\d{17}$/);
        const { readFileSync } = await import("node:fs");
        const args = readFileSync(argsFile, "utf8").trim().split("\n");
        assert.ok(args.includes("--snapshot-id"));
        assert.equal(args[args.indexOf("--snapshot-id") + 1], item.snapshot_id);
        assert.ok(args.includes("--archive-id"));
        assert.equal(args[args.indexOf("--archive-id") + 1], record.archive_id);
        assert.equal(args[args.indexOf("--max-body-bytes") + 1], "64");
        assert.equal(args[args.indexOf("--body-encoding") + 1], "auto");
        const separator = args.indexOf("--");
        assert.ok(separator > 0);
        assert.ok(separator < args.length - 1);
        assert.ok(args[separator + 1].includes("blobs"));

        const compare = await host.call("compare_snapshots", {
          left: { archive_id: record.archive_id, snapshot_id: item.snapshot_id },
          right: { archive_id: record.archive_id, snapshot_id: item.snapshot_id },
        });
        assert.equal(compare.isError, false);
        assert.equal(compare.structuredContent.result.left.timestamp, "20260101080000000");
        assert.equal(compare.structuredContent.result.right.timestamp, "20260101080000000");
        const compareArgs = readFileSync(argsFile, "utf8").trim().split("\n");
        assert.equal(compareArgs[compareArgs.indexOf("--body-encoding") + 1], "base64");
        assert.equal(compareArgs[compareArgs.indexOf("--max-body-bytes") + 1], "8388608");
      } finally {
        await host.close();
      }
    } finally {
      tmp.cleanup();
    }
  },
);

test("search_snapshots reduces page size to stay within MAX_INLINE_BYTES and returns a valid cursor", async () => {
  const tmp = makeTempDir("moon-warc-search-inline-");
  try {
    const records = [];
    for (let i = 0; i < 200; i += 1) {
      const suffix = `${String(i).padStart(4, "0")}-${"a".repeat(1500)}`;
      records.push({
        type: "response",
        url: `https://example.test/${suffix}`,
        date: `2026-01-01T00:00:${String(i % 60).padStart(2, "0")}Z`,
        body: `<p>${i}</p>`,
      });
    }
    const file = path.join(tmp.dir, "many.warc");
    writeFileSync(file, buildWarc(records));
    const host = await connectSdkHost();
    try {
      const record = await registerArchive(host, file);
      const res = await host.call("search_snapshots", { archive_id: record.archive_id, limit: 500 });
      assert.equal(res.isError, false);
      const sc = res.structuredContent;
      const serialized = Buffer.byteLength(JSON.stringify(sc), "utf8");
      assert.ok(serialized <= 262144, `serialized ${serialized} exceeds MAX_INLINE_BYTES`);
      assert.equal(sc.result.total_estimate, 200);
      assert.ok(sc.result.items.length > 0 && sc.result.items.length < 200);
      assert.equal(sc.result.has_more, true);
      assert.ok(sc.result.next_cursor);
      const next = await host.call("search_snapshots", {
        archive_id: record.archive_id,
        limit: 500,
        cursor: sc.result.next_cursor,
      });
      assert.equal(next.isError, false);
      assert.ok(next.structuredContent.result.items.length > 0);
      assert.notEqual(
        next.structuredContent.result.items[0].snapshot_id,
        sc.result.items[0].snapshot_id,
      );
    } finally {
      await host.close();
    }
  } finally {
    tmp.cleanup();
  }
});

test("compare_snapshots truncates large diffs at max_diff_bytes", async () => {
  const tmp = makeTempDir("moon-warc-diff-");
  try {
    const leftLines = [];
    const rightLines = [];
    for (let i = 0; i < 4000; i += 1) {
      leftLines.push(`line ${i} ${"l".repeat(40)}`);
      rightLines.push(`line ${i} ${"r".repeat(40)}`);
    }
    const file = path.join(tmp.dir, "diff.warc");
    writeFileSync(
      file,
      buildWarc([
        { type: "response", url: "https://example.test/diff", date: "2026-01-01T00:00:00Z", body: leftLines.join("\n"), contentType: "text/plain" },
        { type: "response", url: "https://example.test/diff", date: "2026-02-01T00:00:00Z", body: rightLines.join("\n"), contentType: "text/plain" },
      ]),
    );
    const host = await connectSdkHost();
    try {
      const record = await registerArchive(host, file);
      const started = Date.now();
      const res = await host.call("compare_snapshots", {
        left: { archive_id: record.archive_id, url: "https://example.test/diff", timestamp: "20260101" },
        right: { archive_id: record.archive_id, url: "https://example.test/diff", timestamp: "20260201" },
        max_diff_bytes: 131072,
      });
      const elapsed = Date.now() - started;
      assert.equal(res.isError, false);
      assert.ok(elapsed < 2000, `compare_snapshots took ${elapsed} ms`);
      const body = res.structuredContent.result.body;
      assert.equal(body.diff_truncated, true);
      assert.ok(Buffer.byteLength(body.diff, "utf8") <= 131072);
      assert.equal(body.lines_added, 4000);
      assert.equal(body.lines_removed, 4000);
      assert.ok(Buffer.byteLength(JSON.stringify(res.structuredContent), "utf8") <= 262144);
    } finally {
      await host.close();
    }
  } finally {
    tmp.cleanup();
  }
});

test("register_archive rejects literal .. traversal segments", async () => {
  const tmp = makeTempDir("moon-warc-dotdot-");
  try {
    const root = path.join(tmp.dir, "root");
    const outside = path.join(tmp.dir, "outside");
    const { mkdirSync, readFileSync } = await import("node:fs");
    mkdirSync(root, { recursive: true });
    mkdirSync(outside, { recursive: true });
    writeFileSync(path.join(outside, "x.warc"), readFileSync(SAMPLE_WARC));
    const host = await connectSdkHost({ env: { MOON_WARC_ROOTS: root } });
    try {
      const res = await host.call("register_archive", {
        source: { kind: "path", path: `${root}/../outside/x.warc` },
      });
      assert.equal(res.isError, true);
      assert.equal(res.structuredContent.error.code, "E_PATH_OUTSIDE_ROOT");
    } finally {
      await host.close();
    }
  } finally {
    tmp.cleanup();
  }
});

test("read-only scopes deny register/validate with E_FORBIDDEN and audit the denial", async () => {
  const host = await connectSdkHost({ env: { MOON_WARC_SCOPES: "read" } });
  try {
    const reg = await host.call("register_archive", { source: { kind: "path", path: SAMPLE_WARC } });
    assert.equal(reg.isError, true);
    assert.equal(reg.structuredContent.error.code, "E_FORBIDDEN");
    assert.equal(reg.structuredContent.error.details.required_scope, "write");
    const missingId = `arc_${"0".repeat(26)}`;
    const val = await host.call("validate_archive", { archive_id: missingId });
    assert.equal(val.isError, true);
    assert.equal(val.structuredContent.error.code, "E_FORBIDDEN");
    assert.equal(val.structuredContent.error.details.required_scope, "run");
    const inspect = await host.call("inspect_archive", { archive_id: missingId });
    assert.equal(inspect.isError, true);
    assert.equal(inspect.structuredContent.error.code, "E_NOT_FOUND");
    const db = new DatabaseSync(path.join(host.home, "metadata.sqlite3"));
    try {
      const rows = db
        .prepare("SELECT tool_name, outcome, error_code FROM audit_events WHERE outcome = 'error' ORDER BY tool_name")
        .all();
      assert.deepEqual(
        rows.map((row) => [row.tool_name, row.error_code]),
        [
          ["register_archive", "E_FORBIDDEN"],
          ["validate_archive", "E_FORBIDDEN"],
        ],
      );
    } finally {
      db.close();
    }
  } finally {
    await host.close();
  }
});

test("register_archive rejects local path sources over HTTP transport", async () => {
  const tmp = makeTempDir("moon-warc-http-");
  try {
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const engine = await Engine.create({ config, logger: new Logger("silent") });
    try {
      const ctx = engine.createContext({ transport: "http" });
      await assert.rejects(
        () => engine.archive.register({ source: { kind: "path", path: SAMPLE_WARC } }, ctx),
        (err) => err.code === "E_FORBIDDEN" && err.details.reason === "http_path_source_forbidden",
      );
    } finally {
      await engine.close();
    }
  } finally {
    tmp.cleanup();
  }
});

test("validate_archive writes success and error audit events", async () => {
  const host = await connectSdkHost();
  try {
    const record = await registerArchive(host, SAMPLE_WARC);
    const ok = await host.call("validate_archive", { archive_id: record.archive_id });
    assert.equal(ok.isError, false);
    const missing = await host.call("validate_archive", { archive_id: `arc_${"0".repeat(26)}` });
    assert.equal(missing.isError, true);
    const db = new DatabaseSync(path.join(host.home, "metadata.sqlite3"));
    try {
      const rows = db
        .prepare("SELECT action, outcome, error_code FROM audit_events WHERE tool_name = 'validate_archive' ORDER BY rowid")
        .all();
      assert.deepEqual(
        rows.map((row) => [row.action, row.outcome, row.error_code]),
        [
          ["submit_job", "success", null],
          ["complete_job", "success", null],
          ["validate_archive", "error", "E_NOT_FOUND"],
        ],
      );
    } finally {
      db.close();
    }
  } finally {
    await host.close();
  }
});

test("read-only tools audit E_FORBIDDEN denials", async () => {
  const host = await connectSdkHost({ env: { MOON_WARC_SCOPES: "write,run" } });
  try {
    const record = await registerArchive(host, SAMPLE_WACZ);
    const archiveId = record.archive_id;
    const calls = [
      ["inspect_archive", { archive_id: archiveId }],
      ["search_snapshots", { archive_id: archiveId }],
      ["get_snapshot", { archive_id: archiveId, url: "https://example.test/" }],
      [
        "compare_snapshots",
        {
          left: { archive_id: archiveId, url: "https://example.test/" },
          right: { archive_id: archiveId, url: "https://example.test/" },
        },
      ],
    ];
    for (const [tool, args] of calls) {
      const res = await host.call(tool, args);
      assert.equal(res.isError, true, tool);
      assert.equal(res.structuredContent.error.code, "E_FORBIDDEN", tool);
      assert.equal(res.structuredContent.error.details.required_scope, "read", tool);
    }
    const db = new DatabaseSync(path.join(host.home, "metadata.sqlite3"));
    try {
      const rows = db
        .prepare("SELECT tool_name, action, target_id, error_code FROM audit_events WHERE outcome = 'denied' ORDER BY tool_name")
        .all();
      assert.deepEqual(
        rows.map((row) => [row.tool_name, row.action, row.target_id, row.error_code]),
        [
          ["compare_snapshots", "compare_snapshots", archiveId, "E_FORBIDDEN"],
          ["get_snapshot", "get_snapshot", archiveId, "E_FORBIDDEN"],
          ["inspect_archive", "inspect_archive", archiveId, "E_FORBIDDEN"],
          ["search_snapshots", "search_snapshots", archiveId, "E_FORBIDDEN"],
        ],
      );
    } finally {
      db.close();
    }
  } finally {
    await host.close();
  }
});

test("compare_snapshots denial audit records both selectors and request info", async () => {
  const host = await connectSdkHost({ env: { MOON_WARC_SCOPES: "write,run" } });
  try {
    const left = await registerArchive(host, SAMPLE_WACZ);
    const right = await registerArchive(host, SAMPLE_WARC);
    const res = await host.call("compare_snapshots", {
      left: { archive_id: left.archive_id, url: "https://example.test/left", timestamp: "20260101" },
      right: { archive_id: right.archive_id, url: "https://example.test/right", timestamp: "20260202" },
      mode: "metadata",
    });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.error.code, "E_FORBIDDEN");
    const db = new DatabaseSync(path.join(host.home, "metadata.sqlite3"));
    try {
      const row = db
        .prepare(
          "SELECT target_id, detail_json FROM audit_events WHERE tool_name = 'compare_snapshots' AND outcome = 'denied'",
        )
        .get();
      assert.equal(row.target_id, left.archive_id);
      const detail = JSON.parse(row.detail_json);
      assert.deepEqual(detail.left, {
        archive_id: left.archive_id,
        snapshot_id: null,
        url: "https://example.test/left",
        timestamp: "20260101",
      });
      assert.deepEqual(detail.right, {
        archive_id: right.archive_id,
        snapshot_id: null,
        url: "https://example.test/right",
        timestamp: "20260202",
      });
      assert.equal(detail.mode, "metadata");
    } finally {
      db.close();
    }
  } finally {
    await host.close();
  }
});

test("private archive access denial is audited for read tools", async () => {
  const home = makeTempDir("moon-warc-private-audit-");
  try {
    const owner = await connectSdkHost({ env: { MOON_WARC_HOME: home.dir, MOON_WARC_AGENT_ID: "agent-1" } });
    let archiveId;
    try {
      const record = await registerArchive(owner, SAMPLE_WACZ, { visibility: "private" });
      archiveId = record.archive_id;
    } finally {
      await owner.close();
    }
    const other = await connectSdkHost({ env: { MOON_WARC_HOME: home.dir, MOON_WARC_AGENT_ID: "agent-2" } });
    try {
      const res = await other.call("inspect_archive", { archive_id: archiveId });
      assert.equal(res.isError, true);
      assert.equal(res.structuredContent.error.code, "E_FORBIDDEN");
      assert.equal(res.structuredContent.error.details.reason, "private_archive");
      const db = new DatabaseSync(path.join(home.dir, "metadata.sqlite3"));
      try {
        const row = db
          .prepare("SELECT agent_id, tool_name, outcome, error_code, target_id FROM audit_events WHERE outcome = 'denied'")
          .get();
        assert.equal(row.agent_id, "agent-2");
        assert.equal(row.tool_name, "inspect_archive");
        assert.equal(row.error_code, "E_FORBIDDEN");
        assert.equal(row.target_id, archiveId);
      } finally {
        db.close();
      }
    } finally {
      await other.close();
    }
  } finally {
    home.cleanup();
  }
});

test("CliExecutionAdapter maps exit 1 stdout JSON error envelopes", async () => {
  const tmp = makeTempDir("moon-warc-cli-error-");
  try {
    const script = path.join(tmp.dir, "error-cli.sh");
    writeFileSync(
      script,
      `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-err'; exit 0; fi\necho '{"ok":false,"error":"snapshot not found for snapshot_id snap_x"}'\nexit 1\n`,
    );
    chmodSync(script, 0o755);
    const config = loadConfig({ MOON_WARC_HOME: tmp.dir, MOON_WARC_BIN: script, MOON_WARC_MCP_LOG_LEVEL: "silent" });
    const adapter = new CliExecutionAdapter(config, new Logger("silent"));
    await assert.rejects(
      () => adapter.snapshot({ path: "/tmp/example.warc", snapshotId: "snap_x" }),
      (err) => err.code === "E_NOT_FOUND",
    );
    await assert.rejects(
      () => adapter.inspect("/tmp/example.warc"),
      (err) => err.code === "E_NOT_FOUND",
    );
  } finally {
    tmp.cleanup();
  }
});
