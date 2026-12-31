import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { test } from "node:test";
import { CONTROL_FIELDS, canonicalJson, requestHash, stripControlFields } from "../dist/canonical.js";
import { connectSdkHost, SAMPLE_WACZ } from "./helpers.mjs";

function sha256Prefixed(text) {
  return `sha256:${createHash("sha256").update(text, "utf8").digest("hex")}`;
}

test("canonicalJson sorts top-level and nested object keys lexicographically", () => {
  assert.equal(canonicalJson({ b: 1, a: 2 }), '{"a":2,"b":1}');
  assert.equal(
    canonicalJson({ z: { b: 1, a: 2 }, a: { d: 4, c: { f: 6, e: 5 } } }),
    '{"a":{"c":{"e":5,"f":6},"d":4},"z":{"a":2,"b":1}}',
  );
  assert.equal(canonicalJson({ "10": 1, "2": 2, "1": 3 }), '{"1":3,"10":1,"2":2}');
  assert.equal(canonicalJson({ "é": 1, a: 2, Z: 3 }), '{"Z":3,"a":2,"é":1}');
});

test("canonicalJson preserves array order and canonicalizes objects inside arrays", () => {
  assert.equal(canonicalJson([3, 1, 2]), "[3,1,2]");
  assert.equal(
    canonicalJson({ list: [{ b: 1, a: 2 }, { d: 4, c: 3 }] }),
    '{"list":[{"a":2,"b":1},{"c":3,"d":4}]}',
  );
  assert.equal(canonicalJson([1, undefined, 2]), "[1,null,2]");
  assert.equal(canonicalJson([{ b: undefined, a: 1 }]), '[{"a":1}]');
});

test("canonicalJson drops undefined properties and preserves primitive types", () => {
  assert.equal(canonicalJson({ b: undefined, a: 1 }), '{"a":1}');
  assert.equal(canonicalJson({ nested: { drop: undefined, keep: null } }), '{"nested":{"keep":null}}');
  assert.equal(
    canonicalJson({ n: null, t: true, f: false, i: 42, neg: -1.5, s: "x" }),
    '{"f":false,"i":42,"n":null,"neg":-1.5,"s":"x","t":true}',
  );
  assert.equal(canonicalJson({ zero: -0, nan: Number.NaN, inf: Infinity }), '{"inf":null,"nan":null,"zero":0}');
});

test("canonicalJson handles empty objects and arrays", () => {
  assert.equal(canonicalJson({}), "{}");
  assert.equal(canonicalJson([]), "[]");
  assert.equal(canonicalJson({ a: {}, b: [] }), '{"a":{},"b":[]}');
});

test("canonicalJson handles Unicode keys and values", () => {
  assert.equal(
    canonicalJson({ "é": "café", a: "😀", Z: "line\nbreak" }),
    '{"Z":"line\\nbreak","a":"😀","é":"café"}',
  );
  assert.equal(canonicalJson({ "😀": 1, a: 2 }), '{"a":2,"😀":1}');
  assert.equal(canonicalJson({ s: "\ud800" }), '{"s":"\\ud800"}');
});

test("canonicalJson preserves own __proto__ keys without prototype pollution", () => {
  const parsed = JSON.parse('{"__proto__":{"polluted":true},"a":1}');
  assert.equal(canonicalJson(parsed), '{"__proto__":{"polluted":true},"a":1}');
  assert.equal(canonicalJson({ b: 1, a: 2 }), '{"a":2,"b":1}');
  assert.equal({}.polluted, undefined);
});

test("stripControlFields removes only the four control fields and preserves the rest", () => {
  assert.deepEqual([...CONTROL_FIELDS].sort(), ["async", "idempotency_key", "resume", "wait_seconds"]);
  const args = {
    idempotency_key: "key-1",
    async: true,
    wait_seconds: 30,
    resume: false,
    archive_id: "arc_x",
    nested: { idempotency_key: "keep-me", async: false },
    list: [1, 2],
    flag: null,
  };
  const stripped = stripControlFields(args);
  assert.deepEqual(
    { ...stripped },
    {
      archive_id: "arc_x",
      nested: { idempotency_key: "keep-me", async: false },
      list: [1, 2],
      flag: null,
    },
  );
  assert.equal("idempotency_key" in stripped, false);
  assert.equal("async" in stripped, false);
  assert.equal("wait_seconds" in stripped, false);
  assert.equal("resume" in stripped, false);
});

test("stripControlFields drops undefined values and does not mutate the input", () => {
  const args = { b: 2, a: 1, idempotency_key: "k", drop: undefined };
  const snapshot = { ...args };
  const stripped = stripControlFields(args);
  assert.deepEqual({ ...stripped }, { a: 1, b: 2 });
  assert.deepEqual(args, snapshot);
  assert.equal("idempotency_key" in args, true);
  assert.equal("drop" in args, true);
});

test("stripControlFields preserves own __proto__ keys", () => {
  const args = JSON.parse('{"__proto__":{"x":1},"idempotency_key":"k","a":1}');
  const stripped = stripControlFields(args);
  assert.equal(Object.prototype.hasOwnProperty.call(stripped, "__proto__"), true);
  assert.equal(canonicalJson(stripped), '{"__proto__":{"x":1},"a":1}');
  assert.equal({}.x, undefined);
});

test("requestHash returns a sha256-prefixed canonical hash", () => {
  const hash = requestHash({ b: 1, a: 2 });
  assert.match(hash, /^sha256:[0-9a-f]{64}$/);
  assert.equal(hash, sha256Prefixed('{"a":2,"b":1}'));
  assert.equal(requestHash({}), sha256Prefixed("{}"));
});

test("requestHash is independent of key order at all nesting levels", () => {
  assert.equal(
    requestHash({ b: { y: 2, x: 1 }, a: [{ d: 4, c: 3 }] }),
    requestHash({ a: [{ c: 3, d: 4 }], b: { x: 1, y: 2 } }),
  );
  assert.equal(requestHash({ "10": 1, "2": 2 }), requestHash({ "2": 2, "10": 1 }));
});

test("requestHash changes when semantic values change", () => {
  const base = { archive_id: "arc_1", mode: "strict", limit: 10, flag: true, extra: null };
  const baseHash = requestHash(base);
  const variants = [
    { ...base, archive_id: "arc_2" },
    { ...base, mode: "compat" },
    { ...base, limit: 11 },
    { ...base, flag: false },
    { ...base, extra: "null" },
    { ...base, added: 1 },
    { archive_id: "arc_1", mode: "strict", limit: 10, flag: true },
  ];
  for (const variant of variants) {
    assert.notEqual(requestHash(variant), baseHash, JSON.stringify(variant));
  }
  assert.notEqual(requestHash({ list: [1, 2] }), requestHash({ list: [2, 1] }));
  assert.notEqual(requestHash({ v: 1 }), requestHash({ v: "1" }));
  assert.equal(requestHash({ ...base, ignored: undefined }), baseHash);
});

test("requestHash is unchanged when only control fields change", () => {
  const semantic = { archive_id: "arc_1", mode: "strict" };
  const expected = requestHash(semantic);
  const controlVariants = [
    { idempotency_key: "k1" },
    { async: true },
    { wait_seconds: 30 },
    { resume: true },
    { idempotency_key: "k2", async: false, wait_seconds: 0, resume: false },
  ];
  for (const control of controlVariants) {
    assert.equal(requestHash(stripControlFields({ ...semantic, ...control })), expected, JSON.stringify(control));
  }
});

test("tool provenance.inputs_hash matches requestHash(stripControlFields(args))", async () => {
  const host = await connectSdkHost();
  try {
    const registerArgs = {
      source: { kind: "path", path: SAMPLE_WACZ },
      metadata: { "10": "ten", "2": "two" },
      idempotency_key: "canonical-hash-0001",
    };
    const first = await host.call("register_archive", registerArgs);
    assert.equal(first.isError, false);
    const prov = first.structuredContent.provenance;
    assert.equal(prov.inputs_hash, requestHash(stripControlFields(registerArgs)));
    assert.equal(
      prov.inputs_hash,
      requestHash({ source: { kind: "path", path: SAMPLE_WACZ }, metadata: { "10": "ten", "2": "two" } }),
    );

    const replay = await host.call("register_archive", registerArgs);
    assert.equal(replay.isError, false);
    assert.equal(replay.structuredContent.provenance.idempotency_replayed, true);
    assert.equal(replay.structuredContent.provenance.inputs_hash, prov.inputs_hash);
    assert.equal(replay.structuredContent.result.archive_id, first.structuredContent.result.archive_id);

    const archiveId = first.structuredContent.result.archive_id;
    const validateArgs = {
      archive_id: archiveId,
      idempotency_key: "canonical-hash-val-0001",
      async: true,
      wait_seconds: 0,
      resume: false,
    };
    const validate = await host.call("validate_archive", validateArgs);
    assert.equal(validate.isError, false);
    assert.equal(
      validate.structuredContent.provenance.inputs_hash,
      requestHash(stripControlFields(validateArgs)),
    );
    assert.equal(validate.structuredContent.provenance.inputs_hash, requestHash({ archive_id: archiveId }));
  } finally {
    await host.close();
  }
});
