#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$ROOT/.." && pwd)"
cd "$ROOT"

if ! command -v node >/dev/null 2>&1; then
  echo "ERROR: node not found in PATH" >&2
  exit 1
fi

INSPECTOR_VERSION="${INSPECTOR_VERSION:-2.20.0}"
OUT_DIR="${1:-$ROOT/docs/evidence}"
mkdir -p "$OUT_DIR"

TMP_HOME="$(mktemp -d)"
trap 'rm -rf "$TMP_HOME"' EXIT

NODE_FLAGS=()
if ! node -e "require('node:sqlite')" >/dev/null 2>&1; then
  NODE_FLAGS+=(--experimental-sqlite)
fi

run_inspector() {
  npx --yes "@modelcontextprotocol/inspector@${INSPECTOR_VERSION}" --cli \
    node "${NODE_FLAGS[@]}" dist/index.js \
    -e "MOON_WARC_HOME=${TMP_HOME}" \
    -e "MOON_WARC_ROOTS=${REPO_ROOT}" \
    -e "MOON_WARC_MCP_LOG_LEVEL=error" \
    "$@"
}

echo "== Inspector CLI: tools/list =="
run_inspector --method tools/list >"$OUT_DIR/inspector-tools-list.json" 2>"$OUT_DIR/inspector-tools-list.stderr.log"

echo "== Inspector CLI: register_archive (WACZ) =="
run_inspector --method tools/call --tool-name register_archive \
  --tool-arg "source={\"kind\":\"path\",\"path\":\"${REPO_ROOT}/docs/sample-timemachine.wacz\"}" \
  >"$OUT_DIR/inspector-register-wacz.json" 2>"$OUT_DIR/inspector-register-wacz.stderr.log"

ARCHIVE_ID="$(node -e "const j=require(process.argv[1]); console.log(j.structuredContent.result.archive_id)" "$OUT_DIR/inspector-register-wacz.json")"

echo "== Inspector CLI: inspect_archive (WACZ) =="
run_inspector --method tools/call --tool-name inspect_archive \
  --tool-arg "archive_id=${ARCHIVE_ID}" \
  >"$OUT_DIR/inspector-inspect-wacz.json" 2>"$OUT_DIR/inspector-inspect-wacz.stderr.log"

echo "== Inspector CLI: validate_archive (WACZ) =="
run_inspector --method tools/call --tool-name validate_archive \
  --tool-arg "archive_id=${ARCHIVE_ID}" \
  >"$OUT_DIR/inspector-validate-wacz.json" 2>"$OUT_DIR/inspector-validate-wacz.stderr.log"

JOB_ID="$(node -e "const j=require(process.argv[1]); console.log(j.structuredContent.provenance.job_id)" "$OUT_DIR/inspector-validate-wacz.json")"

echo "== Inspector CLI: get_job_status (WACZ) =="
run_inspector --method tools/call --tool-name get_job_status \
  --tool-arg "job_id=${JOB_ID}" \
  >"$OUT_DIR/inspector-get-job-status.json" 2>"$OUT_DIR/inspector-get-job-status.stderr.log"

echo "== Inspector CLI: cancel_job on succeeded job (error case) =="
set +e
run_inspector --method tools/call --tool-name cancel_job \
  --tool-arg "job_id=${JOB_ID}" \
  >"$OUT_DIR/inspector-cancel-succeeded.json" 2>"$OUT_DIR/inspector-cancel-succeeded.stderr.log"
CANCEL_EXIT=$?
set -e
if [ "$CANCEL_EXIT" -ne 5 ]; then
  echo "ERROR: expected Inspector exit code 5 for cancel_job isError result, got $CANCEL_EXIT" >&2
  exit 1
fi

echo "== Inspector CLI: search_snapshots (WACZ) =="
run_inspector --method tools/call --tool-name search_snapshots \
  --tool-arg "archive_id=${ARCHIVE_ID}" \
  >"$OUT_DIR/inspector-search-wacz.json" 2>"$OUT_DIR/inspector-search-wacz.stderr.log"

SNAPSHOT_ID="$(node -e "const j=require(process.argv[1]); const item=j.structuredContent.result.items.find((entry)=>entry.url.endsWith('index.html')); console.log(item.snapshot_id)" "$OUT_DIR/inspector-search-wacz.json")"

echo "== Inspector CLI: get_snapshot (WACZ) =="
run_inspector --method tools/call --tool-name get_snapshot \
  --tool-arg "archive_id=${ARCHIVE_ID}" \
  --tool-arg "snapshot_id=${SNAPSHOT_ID}" \
  --tool-arg "max_body_bytes=64" \
  >"$OUT_DIR/inspector-get-snapshot-wacz.json" 2>"$OUT_DIR/inspector-get-snapshot-wacz.stderr.log"

echo "== Inspector CLI: compare_snapshots (WACZ) =="
run_inspector --method tools/call --tool-name compare_snapshots \
  --tool-arg "left={\"archive_id\":\"${ARCHIVE_ID}\",\"url\":\"https://moonbit-archive.org/index.html\",\"timestamp\":\"20261001\"}" \
  --tool-arg "right={\"archive_id\":\"${ARCHIVE_ID}\",\"url\":\"https://moonbit-archive.org/index.html\",\"timestamp\":\"20261204\"}" \
  >"$OUT_DIR/inspector-compare-wacz.json" 2>"$OUT_DIR/inspector-compare-wacz.stderr.log"

echo "== Inspector CLI: error case (missing archive) =="
set +e
run_inspector --method tools/call --tool-name inspect_archive \
  --tool-arg "archive_id=arc_00000000000000000000000000" \
  >"$OUT_DIR/inspector-error-missing.json" 2>"$OUT_DIR/inspector-error-missing.stderr.log"
ERROR_EXIT=$?
set -e
if [ "$ERROR_EXIT" -ne 5 ]; then
  echo "ERROR: expected Inspector exit code 5 for isError tool result, got $ERROR_EXIT" >&2
  exit 1
fi
if ! grep -q '"code":"tool_is_error"' "$OUT_DIR/inspector-error-missing.stderr.log"; then
  echo "ERROR: expected tool_is_error marker in Inspector stderr for the error case" >&2
  exit 1
fi

node - "$OUT_DIR" <<'NODE'
const fs = require("node:fs");
const path = require("node:path");
const outDir = process.argv[2];
const readJson = (name) => JSON.parse(fs.readFileSync(path.join(outDir, name), "utf8"));
const assert = (condition, message) => {
  if (!condition) {
    console.error("ASSERT FAILED: " + message);
    process.exit(1);
  }
};

const list = readJson("inspector-tools-list.json");
const names = list.tools.map((tool) => tool.name).sort();
assert(
  JSON.stringify(names) ===
    JSON.stringify([
      "cancel_job",
      "compare_snapshots",
      "get_job_status",
      "get_snapshot",
      "inspect_archive",
      "register_archive",
      "search_snapshots",
      "validate_archive",
    ]),
  "tools/list names: " + names,
);
const registerTool = list.tools.find((tool) => tool.name === "register_archive");
assert(registerTool.inputSchema.additionalProperties === false, "register input schema must be strict");
assert(JSON.stringify(registerTool.inputSchema.required) === JSON.stringify(["source"]), "register required source");
const inspectTool = list.tools.find((tool) => tool.name === "inspect_archive");
assert(inspectTool.inputSchema.additionalProperties === false, "inspect input schema must be strict");
assert(JSON.stringify(inspectTool.inputSchema.required) === JSON.stringify(["archive_id"]), "inspect required archive_id");
const validateTool = list.tools.find((tool) => tool.name === "validate_archive");
assert(
  JSON.stringify(validateTool.inputSchema.properties.mode.enum) === JSON.stringify(["strict", "compat"]),
  "validate mode enum",
);
const getJobTool = list.tools.find((tool) => tool.name === "get_job_status");
assert(getJobTool.inputSchema.additionalProperties === false, "get_job_status input schema must be strict");
assert(JSON.stringify(getJobTool.inputSchema.required) === JSON.stringify(["job_id"]), "get_job_status required job_id");
assert(getJobTool.annotations.readOnlyHint === true, "get_job_status readOnlyHint");
const cancelJobTool = list.tools.find((tool) => tool.name === "cancel_job");
assert(cancelJobTool.inputSchema.additionalProperties === false, "cancel_job input schema must be strict");
assert(JSON.stringify(cancelJobTool.inputSchema.required) === JSON.stringify(["job_id"]), "cancel_job required job_id");
assert(cancelJobTool.annotations.destructiveHint === true, "cancel_job destructiveHint");

const register = readJson("inspector-register-wacz.json");
assert(register.isError === false, "register isError");
assert(register.structuredContent.ok === true, "register ok");
assert(register.structuredContent.status === "completed", "register status");
assert(register.structuredContent.job === null, "register job");
assert(JSON.stringify(Object.keys(register.structuredContent).sort()) === JSON.stringify(["job", "ok", "provenance", "result", "status", "warnings"]), "register envelope keys");
assert(register.content[0].text === JSON.stringify(register.structuredContent), "register content is compact envelope JSON");
assert(/^arc_[0-9A-HJKMNP-TV-Z]{26}$/.test(register.structuredContent.result.archive_id), "register archive_id");
assert(/^sha256:[0-9a-f]{64}$/.test(register.structuredContent.result.sha256), "register sha256");
assert(register.structuredContent.provenance.archive_id === register.structuredContent.result.archive_id, "register provenance archive_id");
assert(register.structuredContent.provenance.archive_sha256 === register.structuredContent.result.sha256, "register provenance archive_sha256");
assert(register.structuredContent.provenance.content_trust === "mixed", "register content_trust");

const inspectWacz = readJson("inspector-inspect-wacz.json");
assert(inspectWacz.isError === false, "inspect wacz isError");
assert(inspectWacz.structuredContent.ok === true, "inspect wacz ok");
assert(inspectWacz.structuredContent.status === "completed", "inspect wacz status");
assert(inspectWacz.structuredContent.result.format === "wacz", "inspect wacz format");
assert(inspectWacz.structuredContent.result.records === 5, "inspect wacz records");
assert(inspectWacz.structuredContent.provenance.moon_warc_version === "0.8.8", "inspect wacz moon_warc_version");
assert(inspectWacz.structuredContent.provenance.content_trust === "untrusted", "inspect content_trust");

const validateWacz = readJson("inspector-validate-wacz.json");
assert(validateWacz.isError === false, "validate wacz isError");
assert(validateWacz.structuredContent.ok === true, "validate wacz ok");
assert(validateWacz.structuredContent.status === "completed", "validate wacz status");
assert(validateWacz.structuredContent.result.valid === true, "validate wacz valid");
assert(validateWacz.structuredContent.result.wacz_verified === true, "validate wacz verified");

const getJobStatus = readJson("inspector-get-job-status.json");
assert(getJobStatus.isError === false, "get_job_status isError");
assert(getJobStatus.structuredContent.ok === true, "get_job_status ok");
assert(getJobStatus.structuredContent.status === "completed", "get_job_status status");
assert(getJobStatus.structuredContent.result.state === "succeeded", "get_job_status state");
assert(getJobStatus.structuredContent.result.job_id === validateWacz.structuredContent.provenance.job_id, "get_job_status job_id");
assert(getJobStatus.structuredContent.result.provenance.job_id === getJobStatus.structuredContent.provenance.job_id, "get_job_status result provenance");
assert(getJobStatus.structuredContent.provenance.content_trust === "mixed", "get_job_status content_trust");

const cancelSucceeded = readJson("inspector-cancel-succeeded.json");
assert(cancelSucceeded.isError === true, "cancel_job error isError");
assert(cancelSucceeded.structuredContent.ok === false, "cancel_job error ok");
assert(cancelSucceeded.structuredContent.error.code === "E_JOB_NOT_CANCELLABLE", "cancel_job error code");
assert(cancelSucceeded.structuredContent.error.details.state === "succeeded", "cancel_job error state");

const searchWacz = readJson("inspector-search-wacz.json");
assert(searchWacz.isError === false, "search wacz isError");
assert(searchWacz.structuredContent.result.items.length === 5, "search wacz items");
assert(searchWacz.structuredContent.result.total_estimate === 5, "search wacz total");

const getSnapshot = readJson("inspector-get-snapshot-wacz.json");
assert(getSnapshot.isError === false, "get snapshot isError");
assert(getSnapshot.structuredContent.result.http_status === 200, "get snapshot status");
assert(getSnapshot.structuredContent.result.body.bytes === 64, "get snapshot preview bytes");
assert(getSnapshot.structuredContent.result.body.truncated === true, "get snapshot truncated");

const compare = readJson("inspector-compare-wacz.json");
assert(compare.isError === false, "compare isError");
assert(compare.structuredContent.result.body.mode === "text", "compare mode");
assert(compare.structuredContent.result.body.equal === false, "compare equal");
assert(compare.structuredContent.result.body.lines_added > 0, "compare lines_added");

const errorMissing = readJson("inspector-error-missing.json");
assert(errorMissing.isError === true, "error case isError");
assert(errorMissing.structuredContent.ok === false, "error case ok");
assert(JSON.stringify(Object.keys(errorMissing.structuredContent).sort()) === JSON.stringify(["error", "ok", "provenance"]), "error envelope keys");
assert(errorMissing.structuredContent.error.code === "E_NOT_FOUND", "error case code");
assert(errorMissing.structuredContent.error.request_id === errorMissing.structuredContent.provenance.request_id, "error request_id matches provenance");

console.log("Inspector CLI assertions passed: tools/list + 8 tool calls + 2 error cases");
NODE
