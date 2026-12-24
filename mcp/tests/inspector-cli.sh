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

run_inspector() {
  npx --yes "@modelcontextprotocol/inspector@${INSPECTOR_VERSION}" --cli node dist/index.js "$@"
}

echo "== Inspector CLI: tools/list =="
run_inspector --method tools/list >"$OUT_DIR/inspector-tools-list.json" 2>"$OUT_DIR/inspector-tools-list.stderr.log"

echo "== Inspector CLI: inspect_archive (WACZ) =="
run_inspector --method tools/call --tool-name inspect_archive \
  --tool-arg "path=$REPO_ROOT/docs/sample-timemachine.wacz" \
  >"$OUT_DIR/inspector-inspect-wacz.json" 2>"$OUT_DIR/inspector-inspect-wacz.stderr.log"

echo "== Inspector CLI: validate_archive (WACZ) =="
run_inspector --method tools/call --tool-name validate_archive \
  --tool-arg "path=$REPO_ROOT/docs/sample-timemachine.wacz" \
  >"$OUT_DIR/inspector-validate-wacz.json" 2>"$OUT_DIR/inspector-validate-wacz.stderr.log"

echo "== Inspector CLI: inspect_archive (WARC) =="
run_inspector --method tools/call --tool-name inspect_archive \
  --tool-arg "path=$REPO_ROOT/docs/sample-cli.warc" \
  >"$OUT_DIR/inspector-inspect-warc.json" 2>"$OUT_DIR/inspector-inspect-warc.stderr.log"

echo "== Inspector CLI: error case (missing file) =="
set +e
run_inspector --method tools/call --tool-name inspect_archive \
  --tool-arg "path=/nonexistent/moon-warc-missing.wacz" \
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
assert(JSON.stringify(names) === JSON.stringify(["inspect_archive", "validate_archive"]), "tools/list names: " + names);
const inspectTool = list.tools.find((tool) => tool.name === "inspect_archive");
assert(inspectTool.inputSchema.additionalProperties === false, "inspect input schema must be strict");
assert(JSON.stringify(inspectTool.inputSchema.required) === JSON.stringify(["path"]), "inspect required path");
const validateTool = list.tools.find((tool) => tool.name === "validate_archive");
assert(
  JSON.stringify(validateTool.inputSchema.properties.mode.enum) === JSON.stringify(["strict", "compat"]),
  "validate mode enum",
);

const inspectWacz = readJson("inspector-inspect-wacz.json");
assert(inspectWacz.isError === false, "inspect wacz isError");
assert(inspectWacz.structuredContent.status === "ok", "inspect wacz status");
assert(inspectWacz.structuredContent.data.format === "wacz", "inspect wacz format");
assert(inspectWacz.structuredContent.data.records === 5, "inspect wacz records");
assert(inspectWacz.structuredContent.provenance.engine_version === "0.8.8", "inspect wacz engine_version");
assert(inspectWacz.structuredContent.provenance.client_name.length > 0, "inspect wacz client_name");
assert(inspectWacz.structuredContent.provenance.archive_id.startsWith("sha256:"), "inspect wacz archive_id");

const validateWacz = readJson("inspector-validate-wacz.json");
assert(validateWacz.isError === false, "validate wacz isError");
assert(validateWacz.structuredContent.status === "valid", "validate wacz status");
assert(validateWacz.structuredContent.data.valid === true, "validate wacz valid");
assert(validateWacz.structuredContent.data.wacz_verified === true, "validate wacz verified");
assert(validateWacz.structuredContent.provenance.exit_code === 0, "validate wacz exit_code");

const inspectWarc = readJson("inspector-inspect-warc.json");
assert(inspectWarc.structuredContent.status === "ok", "inspect warc status");
assert(inspectWarc.structuredContent.data.format === "warc", "inspect warc format");
assert(inspectWarc.structuredContent.data.records === 4, "inspect warc records");

const errorMissing = readJson("inspector-error-missing.json");
assert(errorMissing.isError === true, "error case isError");
assert(errorMissing.structuredContent.errors[0].code === "FILE_NOT_FOUND", "error case code");

console.log("Inspector CLI assertions passed: tools/list + 3 calls + 1 error case");
NODE
