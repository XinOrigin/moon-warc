import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { chmodSync, writeFileSync } from "node:fs";
import path from "node:path";
import { gzipSync } from "node:zlib";
import { after, before, test } from "node:test";
import { snapshotIdFor } from "../dist/ids.js";
import {
  buildWarc,
  connectSdkHost,
  makeTempDir,
  registerArchive,
  SAMPLE_WACZ,
  SAMPLE_WARC,
} from "./helpers.mjs";

let tmp;
let host;
let waczId;
let waczSha;
let warcId;
let warcSha;
let synthId;
let synthSha;
let synthFile;

const HTML_V1 = "<html><head><title>One</title></head><body><p>hello world alpha beta</p></body></html>";
const HTML_V2 = "<html><head><title>Two</title></head><body><p>hello world alpha gamma delta</p></body></html>";

before(async () => {
  tmp = makeTempDir("moon-warc-search-");
  host = await connectSdkHost();
  const waczRecord = await registerArchive(host, SAMPLE_WACZ);
  waczId = waczRecord.archive_id;
  waczSha = waczRecord.sha256;
  const warcRecord = await registerArchive(host, SAMPLE_WARC);
  warcId = warcRecord.archive_id;
  warcSha = warcRecord.sha256;
  const gzBody = gzipSync(Buffer.from("<html><body>gzipped content here</body></html>"));
  const chunked = "5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n";
  synthFile = path.join(tmp.dir, "synth.warc");
  writeFileSync(
    synthFile,
    buildWarc([
      { type: "warcinfo", body: "software: test\r\n" },
      { type: "response", url: "https://example.test/page", date: "2026-01-01T00:00:00Z", body: HTML_V1 },
      { type: "response", url: "https://example.test/page", date: "2026-06-01T00:00:00Z", body: HTML_V2 },
      {
        type: "response",
        url: "https://example.test/gz",
        date: "2026-02-01T00:00:00Z",
        body: gzBody,
        headers: { "Content-Encoding": "gzip" },
      },
      {
        type: "response",
        url: "https://example.test/chunked",
        date: "2026-03-01T00:00:00Z",
        body: chunked,
        contentType: "text/plain",
        headers: { "Transfer-Encoding": "chunked" },
      },
      {
        type: "response",
        url: "https://example.test/br",
        date: "2026-04-01T00:00:00Z",
        body: Buffer.from([0x1b, 0x02, 0x03, 0x04]),
        headers: { "Content-Encoding": "br" },
      },
      {
        type: "resource",
        url: "https://example.test/data.bin",
        date: "2026-05-01T00:00:00Z",
        body: Buffer.from([0, 1, 2, 3, 4, 5, 255]),
        contentType: "application/octet-stream",
      },
      {
        type: "resource",
        url: "https://example.test/other.bin",
        date: "2026-05-02T00:00:00Z",
        body: Buffer.from([9, 8, 7, 6]),
        contentType: "application/octet-stream",
      },
    ]),
  );
  const synthRecord = await registerArchive(host, synthFile);
  synthId = synthRecord.archive_id;
  synthSha = synthRecord.sha256;
});

after(async () => {
  await host?.close();
  tmp?.cleanup();
});

test("search_snapshots builds the index lazily and returns deterministic snapshot summaries", async () => {
  const first = await host.call("search_snapshots", { archive_id: waczId });
  assert.equal(first.isError, false);
  const sc = first.structuredContent;
  assert.equal(sc.ok, true);
  const page = sc.result;
  assert.equal(page.archive_id, waczId);
  assert.equal(page.items.length, 5);
  assert.equal(page.total_estimate, 5);
  assert.equal(page.has_more, false);
  assert.equal(page.next_cursor, null);
  assert.equal(page.index.records, 5);
  assert.ok(page.index.built_at);
  assert.deepEqual(
    page.items.map((item) => item.url),
    [
      "",
      "https://moonbit-archive.org/assets/dataset.bin",
      "https://moonbit-archive.org/index.html",
      "https://moonbit-archive.org/index.html",
      "https://moonbit-archive.org/zh/guide.html",
    ],
  );
  assert.equal(page.items[0].record_type, "warcinfo");
  assert.equal(page.items[0].surt, "");
  for (const item of page.items) {
    assert.match(item.snapshot_id, /^snap_[0-9A-HJKMNP-TV-Z]{26}$/);
    assert.match(item.timestamp, /^\d{17}$/);
    if (item.record_type !== "warcinfo") {
      assert.ok(item.surt.length > 0);
    }
    assert.ok(Number.isInteger(item.offset));
    assert.ok(Number.isInteger(item.length));
  }
  assert.equal(sc.provenance.archive_id, waczId);
  assert.equal(sc.provenance.archive_sha256, waczSha);
  assert.equal(sc.provenance.content_trust, "untrusted");
  for (const item of page.items) {
    assert.equal(item.snapshot_id, snapshotIdFor(waczId, item.offset, item.length));
  }

  const second = await host.call("search_snapshots", { archive_id: waczId });
  assert.equal(second.structuredContent.result.index.built_at, page.index.built_at);
  assert.deepEqual(
    second.structuredContent.result.items.map((item) => item.snapshot_id),
    page.items.map((item) => item.snapshot_id),
  );

  const fresh = await connectSdkHost();
  try {
    const freshRecord = await registerArchive(fresh, SAMPLE_WACZ);
    const freshSearch = await fresh.call("search_snapshots", { archive_id: freshRecord.archive_id });
    const freshItems = freshSearch.structuredContent.result.items;
    assert.notEqual(freshRecord.archive_id, waczId);
    assert.deepEqual(
      freshItems.map((item) => item.snapshot_id),
      freshItems.map((item) => snapshotIdFor(freshRecord.archive_id, item.offset, item.length)),
    );
    assert.deepEqual(
      freshItems.map((item) => [item.url, item.offset, item.length]),
      page.items.map((item) => [item.url, item.offset, item.length]),
    );
  } finally {
    await fresh.close();
  }
});

test("search_snapshots indexes jsonl records with logical offsets and CLI snapshot_ids", async () => {
  const res = await host.call("search_snapshots", {
    archive_id: waczId,
    url: "https://moonbit-archive.org/index.html",
  });
  assert.equal(res.isError, false);
  const items = res.structuredContent.result.items;
  assert.equal(items.length, 2);
  const first = items.find((item) => item.timestamp === "20261001080000000");
  assert.ok(first);
  assert.equal(first.offset, 431);
  assert.equal(first.length, 1622);
  assert.equal(first.snapshot_id, snapshotIdFor(waczId, 431, 1622));
  assert.equal(first.record_id, "<urn:uuid:70000000-0000-4000-8000-000000000002>");
  assert.equal(first.digest, "sha256:AQFQXWFBU56L54FGRIRM6WASUMF4ID4J7MGASKPOKD4I3KGQUERQ====");
  assert.equal(first.mime, "text/html");
  assert.equal(first.http_status, 200);
  assert.equal(first.record_type, "response");
  assert.equal("filename" in first, false);
});

test("search_snapshots enforces MAX_RECORDS over jsonl index records", async () => {
  const script = path.join(tmp.dir, "index-limit-cli.sh");
  const fixture = path.join(tmp.dir, "limit.jsonl");
  writeFileSync(
    fixture,
    [
      {
        snapshot_id: `snap_${"0".repeat(26)}`,
        record_id: null,
        offset: 0,
        length: 10,
        url: "https://example.test/a",
        surt: "test,example)/a",
        timestamp: "20260101000000",
        mime: "text/plain",
        status: 200,
        digest: null,
        record_type: "response",
        filename: "x.warc",
      },
      {
        snapshot_id: `snap_${"1".repeat(26)}`,
        record_id: null,
        offset: 10,
        length: 10,
        url: "https://example.test/b",
        surt: "test,example)/b",
        timestamp: "20260101000000",
        mime: "text/plain",
        status: 200,
        digest: null,
        record_type: "response",
        filename: "x.warc",
      },
    ]
      .map((record) => JSON.stringify(record))
      .join("\n") + "\n",
  );
  writeFileSync(
    script,
    `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 'moon-warc 0.9.0-limit'; exit 0; fi\nif [ "$1" = "index" ]; then\n  out=""\n  prev=""\n  for arg in "$@"; do\n    if [ "$prev" = "-o" ]; then out="$arg"; fi\n    prev="$arg"\n  done\n  cp '${fixture}' "$out"\n  exit 0\nfi\nexit 2\n`,
  );
  chmodSync(script, 0o755);
  const limitHost = await connectSdkHost({
    env: { MOON_WARC_BIN: script, MOON_WARC_MCP_MAX_RECORDS: "1" },
  });
  try {
    const record = await registerArchive(limitHost, SAMPLE_WARC);
    const res = await limitHost.call("search_snapshots", { archive_id: record.archive_id });
    assert.equal(res.isError, true);
    assert.equal(res.structuredContent.error.code, "E_LIMIT_EXCEEDED");
    assert.equal(res.structuredContent.error.details.limit, "MAX_RECORDS");
    assert.equal(res.structuredContent.error.details.max, 1);
    assert.equal(res.structuredContent.error.details.actual, 2);
  } finally {
    await limitHost.close();
  }
});

test("search_snapshots applies URL, prefix, text, time, MIME, status, and record_type filters", async () => {
  const cases = [
    [{ url: "https://moonbit-archive.org/index.html" }, 2],
    [{ url_prefix: "https://moonbit-archive.org/zh/" }, 1],
    [{ surt_prefix: "org,moonbit-archive)/index" }, 2],
    [{ text: "GUIDE" }, 1],
    [{ from: "20261204", to: "20261204" }, 4],
    [{ from: "20261001", to: "20261001" }, 1],
    [{ mime: "text/*" }, 3],
    [{ mime: "application/octet-stream" }, 1],
    [{ mime: "application/warc-fields" }, 1],
    [{ status: 200 }, 3],
    [{ status: 404 }, 0],
    [{ record_type: "resource" }, 1],
    [{ record_type: "response" }, 3],
    [{ record_type: "warcinfo" }, 1],
    [{ url: "https://moonbit-archive.org/index.html", from: "20261201" }, 1],
  ];
  for (const [filter, expected] of cases) {
    const res = await host.call("search_snapshots", { archive_id: waczId, ...filter });
    assert.equal(res.isError, false, JSON.stringify(filter));
    assert.equal(res.structuredContent.result.items.length, expected, JSON.stringify(filter));
    assert.equal(res.structuredContent.result.total_estimate, expected, JSON.stringify(filter));
  }
});

test("search_snapshots sorts and paginates with keyset cursors bound to the query", async () => {
  const asc = await host.call("search_snapshots", { archive_id: waczId, sort: "time_asc" });
  const ascTimestamps = asc.structuredContent.result.items.map((item) => item.timestamp);
  assert.deepEqual(ascTimestamps, [...ascTimestamps].sort());

  const desc = await host.call("search_snapshots", { archive_id: waczId, sort: "time_desc" });
  const descTimestamps = desc.structuredContent.result.items.map((item) => item.timestamp);
  assert.deepEqual(descTimestamps, [...descTimestamps].sort().reverse());

  const page1 = await host.call("search_snapshots", { archive_id: waczId, limit: 2 });
  assert.equal(page1.structuredContent.result.items.length, 2);
  assert.equal(page1.structuredContent.result.has_more, true);
  assert.ok(page1.structuredContent.result.next_cursor);
  const page2 = await host.call("search_snapshots", {
    archive_id: waczId,
    limit: 2,
    cursor: page1.structuredContent.result.next_cursor,
  });
  assert.equal(page2.structuredContent.result.items.length, 2);
  assert.equal(page2.structuredContent.result.has_more, true);
  assert.ok(page2.structuredContent.result.next_cursor);
  const page3 = await host.call("search_snapshots", {
    archive_id: waczId,
    limit: 2,
    cursor: page2.structuredContent.result.next_cursor,
  });
  assert.equal(page3.structuredContent.result.items.length, 1);
  assert.equal(page3.structuredContent.result.has_more, false);
  assert.equal(page3.structuredContent.result.next_cursor, null);
  const combined = [
    ...page1.structuredContent.result.items,
    ...page2.structuredContent.result.items,
    ...page3.structuredContent.result.items,
  ].map((item) => item.snapshot_id);
  assert.equal(new Set(combined).size, 5);

  const mismatch = await host.call("search_snapshots", {
    archive_id: waczId,
    mime: "text/*",
    cursor: page1.structuredContent.result.next_cursor,
  });
  assert.equal(mismatch.isError, true);
  assert.equal(mismatch.structuredContent.error.code, "E_INVALID_ARGUMENT");
  assert.equal(mismatch.structuredContent.error.details.field, "cursor");

  const malformed = await host.call("search_snapshots", { archive_id: waczId, cursor: "not-a-cursor" });
  assert.equal(malformed.isError, true);
  assert.equal(malformed.structuredContent.error.code, "E_INVALID_ARGUMENT");

  const otherArchive = await host.call("search_snapshots", { archive_id: warcId, limit: 1 });
  assert.equal(otherArchive.isError, false);
  const crossArchive = await host.call("search_snapshots", {
    archive_id: waczId,
    cursor: otherArchive.structuredContent.result.next_cursor ?? "e30",
  });
  assert.equal(crossArchive.isError, true);
  assert.equal(crossArchive.structuredContent.error.code, "E_INVALID_ARGUMENT");
});

test("search_snapshots rejects invalid filters and injection strings safely", async () => {
  const unknown = await host.call("search_snapshots", { archive_id: `arc_${"0".repeat(26)}` });
  assert.equal(unknown.isError, true);
  assert.equal(unknown.structuredContent.error.code, "E_NOT_FOUND");

  const badRange = await host.call("search_snapshots", { archive_id: waczId, from: "20261231", to: "20260101" });
  assert.equal(badRange.isError, true);
  assert.equal(badRange.structuredContent.error.code, "E_INVALID_ARGUMENT");

  for (const args of [
    { archive_id: waczId, from: "2026-01-01" },
    { archive_id: waczId, limit: 501 },
    { archive_id: waczId, limit: 0 },
    { archive_id: waczId, status: 99 },
    { archive_id: waczId, sort: "bogus" },
    { archive_id: waczId, record_type: "bogus" },
    { archive_id: waczId, text: "" },
  ]) {
    const res = await host.call("search_snapshots", args);
    assert.equal(res.isError, true, JSON.stringify(args));
    assert.match(res.content[0].text, /Input validation error/);
  }

  for (const injection of ["' OR 1=1 --", "%", "_", "'; DROP TABLE snapshots; --"]) {
    const res = await host.call("search_snapshots", { archive_id: waczId, text: injection });
    assert.equal(res.isError, false);
    assert.equal(res.structuredContent.result.items.length, 0);
  }
});

test("get_snapshot resolves by snapshot_id, url, latest, and timestamp with bounded previews", async () => {
  const search = await host.call("search_snapshots", { archive_id: waczId });
  const items = search.structuredContent.result.items;
  const target = items.find((item) => item.url.endsWith("index.html") && item.timestamp.startsWith("20261001"));
  assert.ok(target);

  const byId = await host.call("get_snapshot", {
    archive_id: waczId,
    snapshot_id: target.snapshot_id,
    max_body_bytes: 100,
  });
  assert.equal(byId.isError, false);
  const sc = byId.structuredContent;
  assert.equal(sc.ok, true);
  const detail = sc.result;
  assert.equal(detail.archive_id, waczId);
  assert.equal(detail.snapshot_id, target.snapshot_id);
  assert.equal(detail.url, target.url);
  assert.equal(detail.surt, target.surt);
  assert.equal(detail.timestamp, target.timestamp);
  assert.equal(detail.record_type, "response");
  assert.equal(detail.http_status, 200);
  assert.equal(detail.mime, "text/html");
  assert.equal(detail.offset, target.offset);
  assert.equal(detail.length, target.length);
  assert.equal(detail.body.encoding, "utf8");
  assert.equal(detail.body.bytes, 100);
  assert.ok(detail.body.total_bytes > 100);
  assert.equal(detail.body.truncated, true);
  assert.equal(detail.body.decoded, true);
  assert.equal(detail.body.content_encoding, null);
  assert.match(detail.body.sha256, /^sha256:[0-9a-f]{64}$/);
  assert.equal(detail.headers["content-type"].startsWith("text/html"), true);
  assert.deepEqual(sc.provenance.snapshot_ids, [target.snapshot_id]);
  assert.equal(sc.provenance.archive_id, waczId);
  assert.equal(sc.provenance.archive_sha256, waczSha);
  assert.equal(sc.provenance.content_trust, "untrusted");

  const byUrlLatest = await host.call("get_snapshot", {
    archive_id: waczId,
    url: "https://moonbit-archive.org/index.html",
  });
  assert.equal(byUrlLatest.isError, false);
  assert.equal(byUrlLatest.structuredContent.result.timestamp, "20261204080000000");
  assert.equal(byUrlLatest.structuredContent.result.body.truncated, false);
  assert.equal(byUrlLatest.structuredContent.result.body.bytes, byUrlLatest.structuredContent.result.body.total_bytes);

  const byUrlTimestamp = await host.call("get_snapshot", {
    archive_id: waczId,
    url: "https://moonbit-archive.org/index.html",
    timestamp: "20261001",
  });
  assert.equal(byUrlTimestamp.isError, false);
  assert.equal(byUrlTimestamp.structuredContent.result.timestamp, "20261001080000000");

  const noBody = await host.call("get_snapshot", {
    archive_id: waczId,
    snapshot_id: target.snapshot_id,
    include_body: false,
  });
  assert.equal(noBody.isError, false);
  assert.equal(noBody.structuredContent.result.body, null);

  const base64 = await host.call("get_snapshot", {
    archive_id: waczId,
    snapshot_id: target.snapshot_id,
    max_body_bytes: 32,
    body_encoding: "base64",
  });
  assert.equal(base64.isError, false);
  assert.equal(base64.structuredContent.result.body.encoding, "base64");
  assert.equal(base64.structuredContent.result.body.bytes, 32);
  assert.equal(Buffer.from(base64.structuredContent.result.body.data, "base64").length, 32);
});

test("get_snapshot URL selectors prefer capture records over request records sharing a timestamp", async () => {
  const captureFile = path.join(tmp.dir, "capture-select.warc");
  const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\"><text>smoke</text></svg>";
  writeFileSync(
    captureFile,
    buildWarc([
      {
        type: "response",
        url: "https://example.test/capture",
        date: "2026-01-01T00:00:00Z",
        body: HTML_V1,
      },
      {
        type: "request",
        url: "https://example.test/capture",
        date: "2026-01-01T00:00:00Z",
        body: "GET /capture HTTP/1.1\r\nHost: example.test\r\n\r\n",
        contentType: "application/http; msgtype=request",
      },
      {
        type: "response",
        url: "https://example.test/tie",
        date: "2026-01-02T00:00:00Z",
        body: HTML_V1,
      },
      {
        type: "request",
        url: "https://example.test/tie",
        date: "2026-01-02T00:00:00Z",
        body: "GET /tie HTTP/1.1\r\nHost: example.test\r\n\r\n",
        contentType: "application/http; msgtype=request",
      },
      {
        type: "resource",
        url: "https://example.test/icon.svg",
        date: "2026-01-03T00:00:00Z",
        body: svg,
        contentType: "image/svg+xml",
      },
    ]),
  );
  const captureRecord = await registerArchive(host, captureFile);
  const byUrl = await host.call("get_snapshot", {
    archive_id: captureRecord.archive_id,
    url: "https://example.test/capture",
  });
  assert.equal(byUrl.isError, false);
  assert.equal(byUrl.structuredContent.result.record_type, "response");
  assert.equal(byUrl.structuredContent.result.http_status, 200);
  assert.equal(byUrl.structuredContent.result.mime, "text/html");

  const byTimestamp = await host.call("get_snapshot", {
    archive_id: captureRecord.archive_id,
    url: "https://example.test/tie",
    timestamp: "20260102",
  });
  assert.equal(byTimestamp.isError, false);
  assert.equal(byTimestamp.structuredContent.result.record_type, "response");
  assert.equal(byTimestamp.structuredContent.result.http_status, 200);

  const svgAuto = await host.call("get_snapshot", {
    archive_id: captureRecord.archive_id,
    url: "https://example.test/icon.svg",
  });
  assert.equal(svgAuto.isError, false);
  assert.equal(svgAuto.structuredContent.result.mime, "image/svg+xml");
  assert.equal(svgAuto.structuredContent.result.body.encoding, "utf8");
  assert.equal(svgAuto.structuredContent.result.body.data, svg);
});

test("get_snapshot decodes gzip and chunked bodies and returns unsupported encodings raw", async () => {
  const gz = await host.call("get_snapshot", { archive_id: synthId, url: "https://example.test/gz" });
  assert.equal(gz.isError, false);
  assert.equal(gz.structuredContent.result.body.decoded, true);
  assert.equal(gz.structuredContent.result.body.content_encoding, "gzip");
  assert.equal(gz.structuredContent.result.body.data, "<html><body>gzipped content here</body></html>");
  assert.equal(gz.structuredContent.result.body.truncated, false);

  const chunked = await host.call("get_snapshot", { archive_id: synthId, url: "https://example.test/chunked" });
  assert.equal(chunked.isError, false);
  assert.equal(chunked.structuredContent.result.body.data, "hello world");
  assert.equal(chunked.structuredContent.result.body.decoded, true);

  const br = await host.call("get_snapshot", {
    archive_id: synthId,
    url: "https://example.test/br",
    body_encoding: "base64",
  });
  assert.equal(br.isError, false);
  assert.equal(br.structuredContent.result.body.decoded, false);
  assert.equal(br.structuredContent.result.body.content_encoding, "br");
  assert.deepEqual([...Buffer.from(br.structuredContent.result.body.data, "base64")], [0x1b, 0x02, 0x03, 0x04]);

  const binary = await host.call("get_snapshot", { archive_id: synthId, url: "https://example.test/data.bin" });
  assert.equal(binary.isError, false);
  assert.equal(binary.structuredContent.result.body.encoding, "base64");
  assert.deepEqual([...Buffer.from(binary.structuredContent.result.body.data, "base64")], [0, 1, 2, 3, 4, 5, 255]);
});

test("get_snapshot reports selector and lookup errors", async () => {
  const missingSnapshot = await host.call("get_snapshot", {
    archive_id: waczId,
    snapshot_id: "snap_00000000000000000000000000",
  });
  assert.equal(missingSnapshot.isError, true);
  assert.equal(missingSnapshot.structuredContent.error.code, "E_NOT_FOUND");
  assert.equal(missingSnapshot.structuredContent.error.details.resource, "snapshot");

  const missingUrl = await host.call("get_snapshot", {
    archive_id: waczId,
    url: "https://moonbit-archive.org/does-not-exist",
  });
  assert.equal(missingUrl.isError, true);
  assert.equal(missingUrl.structuredContent.error.code, "E_NOT_FOUND");

  const missingArchive = await host.call("get_snapshot", {
    archive_id: `arc_${"0".repeat(26)}`,
    url: "https://example.test/",
  });
  assert.equal(missingArchive.isError, true);
  assert.equal(missingArchive.structuredContent.error.code, "E_NOT_FOUND");

  const both = await host.call("get_snapshot", {
    archive_id: waczId,
    snapshot_id: "snap_00000000000000000000000000",
    url: "https://moonbit-archive.org/index.html",
  });
  assert.equal(both.isError, true);
  assert.equal(both.structuredContent.error.code, "E_INVALID_ARGUMENT");

  const neither = await host.call("get_snapshot", { archive_id: waczId });
  assert.equal(neither.isError, true);
  assert.equal(neither.structuredContent.error.code, "E_INVALID_ARGUMENT");

  const timestampWithId = await host.call("get_snapshot", {
    archive_id: waczId,
    snapshot_id: "snap_00000000000000000000000000",
    timestamp: "20260101",
  });
  assert.equal(timestampWithId.isError, true);
  assert.equal(timestampWithId.structuredContent.error.code, "E_INVALID_ARGUMENT");

  for (const args of [
    { archive_id: waczId, url: "https://example.test/", max_body_bytes: 0 },
    { archive_id: waczId, url: "https://example.test/", max_body_bytes: 262145 },
    { archive_id: waczId, url: "https://example.test/", body_encoding: "hex" },
  ]) {
    const res = await host.call("get_snapshot", args);
    assert.equal(res.isError, true);
    assert.match(res.content[0].text, /Input validation error/);
  }
});

test("compare_snapshots computes text diff, similarity, and metadata changes", async () => {
  const res = await host.call("compare_snapshots", {
    left: { archive_id: synthId, url: "https://example.test/page", timestamp: "20260101" },
    right: { archive_id: synthId, url: "https://example.test/page", timestamp: "20260601" },
  });
  assert.equal(res.isError, false);
  const sc = res.structuredContent;
  assert.equal(sc.ok, true);
  const report = sc.result;
  assert.equal(report.left.archive_id, synthId);
  assert.equal(report.right.archive_id, synthId);
  assert.equal(report.left.timestamp, "20260101000000000");
  assert.equal(report.right.timestamp, "20260601000000000");
  assert.equal(report.body.mode, "text");
  assert.equal(report.body.diff_mode, "myers");
  assert.equal(report.body.equal, false);
  assert.ok(report.body.similarity > 0 && report.body.similarity < 1);
  assert.equal(report.body.lines_added, 1);
  assert.equal(report.body.lines_removed, 1);
  assert.match(report.body.diff, /^--- left\n\+\+\+ right\n@@ /);
  assert.match(report.body.diff, /-<html><head><title>One<\/title>/);
  assert.match(report.body.diff, /\+<html><head><title>Two<\/title>/);
  assert.equal(report.body.diff_truncated, false);
  assert.equal(report.body.left_sha256, `sha256:${createHash("sha256").update(HTML_V1).digest("hex")}`);
  assert.equal(report.body.right_sha256, `sha256:${createHash("sha256").update(HTML_V2).digest("hex")}`);
  const changedFields = report.metadata_diff.changed.map((entry) => entry.field);
  assert.ok(changedFields.includes("timestamp"));
  assert.ok(changedFields.includes("body_bytes"));
  assert.ok(changedFields.includes("body_sha256"));
  assert.ok(report.metadata_diff.unchanged.includes("url"));
  assert.ok(report.metadata_diff.unchanged.includes("http_status"));
  assert.ok(report.metadata_diff.unchanged.includes("mime"));
  assert.ok(report.metadata_diff.unchanged.includes("content-type"));
  assert.ok(report.metadata_diff.unchanged.includes("content_encoding"));
  assert.ok(report.summary.length > 0 && report.summary.length <= 512);
  assert.deepEqual(sc.provenance.snapshot_ids, [report.left.snapshot_id, report.right.snapshot_id]);
  assert.equal(sc.provenance.archive_id, synthId);
  assert.equal(sc.provenance.archive_sha256, synthSha);
  assert.equal(sc.provenance.content_trust, "untrusted");
});

test("compare_snapshots handles identical captures, metadata mode, whitespace, and diff limits", async () => {
  const selector = { archive_id: synthId, url: "https://example.test/page", timestamp: "20260101" };
  const identical = await host.call("compare_snapshots", { left: selector, right: selector });
  assert.equal(identical.isError, false);
  const same = identical.structuredContent.result;
  assert.equal(same.body.equal, true);
  assert.equal(same.body.mode, "text");
  assert.equal(same.body.diff_mode, "myers");
  assert.equal(same.body.similarity, 1);
  assert.equal(same.body.lines_added, 0);
  assert.equal(same.body.lines_removed, 0);
  assert.equal(same.body.diff, null);
  assert.equal(same.body.diff_truncated, false);
  assert.deepEqual(same.metadata_diff.changed, []);

  const metadata = await host.call("compare_snapshots", {
    left: { archive_id: synthId, url: "https://example.test/page", timestamp: "20260101" },
    right: { archive_id: synthId, url: "https://example.test/page", timestamp: "20260601" },
    mode: "metadata",
  });
  assert.equal(metadata.isError, false);
  assert.equal(metadata.structuredContent.result.body.mode, "metadata");
  assert.equal(metadata.structuredContent.result.body.diff_mode, null);
  assert.equal(metadata.structuredContent.result.body.similarity, null);
  assert.equal(metadata.structuredContent.result.body.diff, null);
  assert.equal(metadata.structuredContent.result.body.equal, false);

  const binary = await host.call("compare_snapshots", {
    left: { archive_id: synthId, url: "https://example.test/data.bin" },
    right: { archive_id: synthId, url: "https://example.test/other.bin" },
  });
  assert.equal(binary.isError, false);
  assert.equal(binary.structuredContent.result.body.mode, "metadata");
  assert.equal(binary.structuredContent.result.body.diff_mode, null);
  assert.equal(binary.structuredContent.result.body.similarity, null);
  assert.equal(binary.structuredContent.result.body.equal, false);

  const binaryText = await host.call("compare_snapshots", {
    left: { archive_id: synthId, url: "https://example.test/data.bin" },
    right: { archive_id: synthId, url: "https://example.test/other.bin" },
    mode: "text",
  });
  assert.equal(binaryText.isError, true);
  assert.equal(binaryText.structuredContent.error.code, "E_INVALID_ARGUMENT");

  const truncated = await host.call("compare_snapshots", {
    left: { archive_id: synthId, url: "https://example.test/page", timestamp: "20260101" },
    right: { archive_id: synthId, url: "https://example.test/page", timestamp: "20260601" },
    max_diff_bytes: 20,
  });
  assert.equal(truncated.isError, false);
  assert.equal(truncated.structuredContent.result.body.diff_truncated, true);
  assert.ok(Buffer.byteLength(truncated.structuredContent.result.body.diff, "utf8") <= 20);

  const zeroDiff = await host.call("compare_snapshots", {
    left: { archive_id: synthId, url: "https://example.test/page", timestamp: "20260101" },
    right: { archive_id: synthId, url: "https://example.test/page", timestamp: "20260601" },
    max_diff_bytes: 0,
  });
  assert.equal(zeroDiff.isError, false);
  assert.equal(zeroDiff.structuredContent.result.body.diff, "");
  assert.equal(zeroDiff.structuredContent.result.body.diff_truncated, true);
});

test("compare_snapshots supports cross-archive comparison and whitespace-insensitive mode", async () => {
  const cross = await host.call("compare_snapshots", {
    left: { archive_id: waczId, url: "https://moonbit-archive.org/index.html", timestamp: "20261001" },
    right: { archive_id: warcId, url: "https://example.org/moonbit/warc.html" },
  });
  assert.equal(cross.isError, false);
  const sc = cross.structuredContent;
  assert.equal(sc.result.left.archive_id, waczId);
  assert.equal(sc.result.right.archive_id, warcId);
  assert.equal(sc.result.body.mode, "text");
  assert.equal(sc.provenance.archive_id, undefined);
  assert.equal(sc.provenance.archive_sha256, undefined);
  assert.deepEqual(sc.provenance.snapshot_ids, [sc.result.left.snapshot_id, sc.result.right.snapshot_id]);

  const wsFile = path.join(tmp.dir, "whitespace.warc");
  writeFileSync(
    wsFile,
    buildWarc([
      { type: "response", url: "https://example.test/ws", date: "2026-01-01T00:00:00Z", body: "<p>a   b</p>" },
      { type: "response", url: "https://example.test/ws", date: "2026-02-01T00:00:00Z", body: "<p>a b</p>" },
    ]),
  );
  const wsHost = await connectSdkHost();
  try {
    const record = await registerArchive(wsHost, wsFile);
    const strict = await wsHost.call("compare_snapshots", {
      left: { archive_id: record.archive_id, url: "https://example.test/ws", timestamp: "20260101" },
      right: { archive_id: record.archive_id, url: "https://example.test/ws", timestamp: "20260201" },
    });
    assert.equal(strict.isError, false);
    assert.equal(strict.structuredContent.result.body.equal, false);
    assert.ok(strict.structuredContent.result.body.lines_added > 0);

    const ignored = await wsHost.call("compare_snapshots", {
      left: { archive_id: record.archive_id, url: "https://example.test/ws", timestamp: "20260101" },
      right: { archive_id: record.archive_id, url: "https://example.test/ws", timestamp: "20260201" },
      ignore_whitespace: true,
    });
    assert.equal(ignored.isError, false);
    assert.equal(ignored.structuredContent.result.body.equal, false);
    assert.equal(ignored.structuredContent.result.body.lines_added, 0);
    assert.equal(ignored.structuredContent.result.body.lines_removed, 0);
    assert.equal(ignored.structuredContent.result.body.similarity, 1);
  } finally {
    await wsHost.close();
  }
});

test("compare_snapshots labels the linear diff fallback with diff_mode", async () => {
  const linesA = Array.from({ length: 1001 }, (_, index) => `left line ${index}`);
  const linesB = Array.from({ length: 1001 }, (_, index) => `right line ${index}`);
  const file = path.join(tmp.dir, "linear-diff.warc");
  writeFileSync(
    file,
    buildWarc([
      {
        type: "response",
        url: "https://example.test/linear",
        date: "2026-01-01T00:00:00Z",
        body: linesA.join("\n"),
        contentType: "text/plain",
      },
      {
        type: "response",
        url: "https://example.test/linear",
        date: "2026-02-01T00:00:00Z",
        body: linesB.join("\n"),
        contentType: "text/plain",
      },
    ]),
  );
  const linearHost = await connectSdkHost();
  try {
    const record = await registerArchive(linearHost, file);
    const res = await linearHost.call("compare_snapshots", {
      left: { archive_id: record.archive_id, url: "https://example.test/linear", timestamp: "20260101" },
      right: { archive_id: record.archive_id, url: "https://example.test/linear", timestamp: "20260201" },
    });
    assert.equal(res.isError, false, JSON.stringify(res.structuredContent));
    const body = res.structuredContent.result.body;
    assert.equal(body.mode, "text");
    assert.equal(body.diff_mode, "linear");
    assert.equal(body.lines_added, 1001);
    assert.equal(body.lines_removed, 1001);
    assert.ok(body.diff.includes("-left line 0"));
    assert.ok(body.diff.includes("+right line 0"));
  } finally {
    await linearHost.close();
  }
});

test("malformed WARC dates normalize to a 4-17 digit timestamp in search and snapshot results", async () => {
  const file = path.join(tmp.dir, "malformed-date.warc");
  writeFileSync(
    file,
    buildWarc([
      {
        type: "response",
        url: "https://example.test/bad-date",
        date: "2026-02-30T00:00:00Z",
        body: "<p>bad date</p>",
      },
      {
        type: "response",
        url: "https://example.test/undated",
        date: "not-a-date",
        body: "<p>undated</p>",
      },
    ]),
  );
  const malformedHost = await connectSdkHost();
  try {
    const record = await registerArchive(malformedHost, file);
    const search = await malformedHost.call("search_snapshots", { archive_id: record.archive_id });
    assert.equal(search.isError, false, JSON.stringify(search.structuredContent));
    assert.equal(search.structuredContent.result.items.length, 2);
    for (const item of search.structuredContent.result.items) {
      assert.match(item.timestamp, /^[0-9]{4,17}$/);
      assert.equal(item.timestamp, "00000000000000000");
    }
    for (const url of ["https://example.test/bad-date", "https://example.test/undated"]) {
      const detail = await malformedHost.call("get_snapshot", { archive_id: record.archive_id, url });
      assert.equal(detail.isError, false, JSON.stringify(detail.structuredContent));
      assert.match(detail.structuredContent.result.timestamp, /^[0-9]{4,17}$/);
      assert.equal(detail.structuredContent.result.timestamp, "00000000000000000");
    }
  } finally {
    await malformedHost.close();
  }
});

test("compare_snapshots reports selector errors and enforces MAX_COMPARE_BODY_BYTES", async () => {
  const missing = await host.call("compare_snapshots", {
    left: { archive_id: synthId, url: "https://example.test/nope" },
    right: { archive_id: synthId, url: "https://example.test/page" },
  });
  assert.equal(missing.isError, true);
  assert.equal(missing.structuredContent.error.code, "E_NOT_FOUND");

  const both = await host.call("compare_snapshots", {
    left: { archive_id: synthId, snapshot_id: "snap_00000000000000000000000000", url: "https://example.test/page" },
    right: { archive_id: synthId, url: "https://example.test/page" },
  });
  assert.equal(both.isError, true);
  assert.equal(both.structuredContent.error.code, "E_INVALID_ARGUMENT");

  for (const args of [
    { left: { archive_id: synthId, url: "https://example.test/page" }, right: { archive_id: synthId, url: "https://example.test/page" }, max_diff_bytes: 131073 },
    { left: { archive_id: synthId, url: "https://example.test/page" }, right: { archive_id: synthId, url: "https://example.test/page" }, context_lines: 11 },
  ]) {
    const res = await host.call("compare_snapshots", args);
    assert.equal(res.isError, true);
    assert.match(res.content[0].text, /Input validation error/);
  }

  const bigFile = path.join(tmp.dir, "big.warc");
  const bigBody = "x".repeat(9 * 1024 * 1024);
  writeFileSync(
    bigFile,
    buildWarc([
      { type: "response", url: "https://example.test/big", date: "2026-01-01T00:00:00Z", body: bigBody, contentType: "text/plain" },
    ]),
  );
  const bigHost = await connectSdkHost();
  try {
    const record = await registerArchive(bigHost, bigFile);
    const preview = await bigHost.call("get_snapshot", {
      archive_id: record.archive_id,
      url: "https://example.test/big",
      max_body_bytes: 100,
    });
    assert.equal(preview.isError, false);
    assert.equal(preview.structuredContent.result.body.bytes, 100);
    assert.equal(preview.structuredContent.result.body.total_bytes, bigBody.length);
    assert.equal(preview.structuredContent.result.body.truncated, true);

    const tooBig = await bigHost.call("compare_snapshots", {
      left: { archive_id: record.archive_id, url: "https://example.test/big" },
      right: { archive_id: record.archive_id, url: "https://example.test/big" },
    });
    assert.equal(tooBig.isError, true);
    assert.equal(tooBig.structuredContent.error.code, "E_LIMIT_EXCEEDED");
    assert.equal(tooBig.structuredContent.error.details.limit, "MAX_COMPARE_BODY_BYTES");
  } finally {
    await bigHost.close();
  }
});

test("get_snapshot keeps the inline envelope within MAX_INLINE_BYTES", async () => {
  const largeFile = path.join(tmp.dir, "large-preview.warc");
  const body = "abcdefghij".repeat(30_000);
  writeFileSync(
    largeFile,
    buildWarc([
      { type: "response", url: "https://example.test/large", date: "2026-01-01T00:00:00Z", body, contentType: "text/plain" },
    ]),
  );
  const fresh = await connectSdkHost();
  try {
    const record = await registerArchive(fresh, largeFile);
    for (const bodyEncoding of ["base64", "utf8"]) {
      const res = await fresh.call("get_snapshot", {
        archive_id: record.archive_id,
        url: "https://example.test/large",
        max_body_bytes: 262144,
        body_encoding: bodyEncoding,
      });
      assert.equal(res.isError, false);
      const serialized = Buffer.byteLength(JSON.stringify(res.structuredContent), "utf8");
      assert.ok(serialized <= 262144, `serialized ${serialized} exceeds MAX_INLINE_BYTES`);
      const preview = res.structuredContent.result.body;
      assert.equal(preview.encoding, bodyEncoding);
      assert.equal(preview.truncated, true);
      assert.ok(preview.bytes < preview.total_bytes);
      assert.equal(preview.total_bytes, body.length);
    }
  } finally {
    await fresh.close();
  }
});
