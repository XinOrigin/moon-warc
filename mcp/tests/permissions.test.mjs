import assert from "node:assert/strict";
import { test } from "node:test";
import { permissionProbeAvailable, runPermissionProbe } from "../scripts/permission-probe.mjs";

test(
  "permission denied is reported as PERMISSION_DENIED when running as an unprivileged user",
  { skip: permissionProbeAvailable() ? false : "requires root, /usr/bin/setpriv, and a built moon-warc native binary" },
  async () => {
    const probe = await runPermissionProbe();
    const byCase = new Map(probe.rows.map((row) => [`${row.tool}:${row.case}`, row]));

    const readable = byCase.get("inspect_archive:readable file (mode 644)");
    assert.ok(readable);
    assert.equal(readable.isError, false);
    assert.equal(readable.status, "ok");
    assert.equal(readable.engine_version, "0.8.7");

    const deniedInspect = byCase.get("inspect_archive:file without read permission (mode 000)");
    assert.ok(deniedInspect);
    assert.equal(deniedInspect.isError, true);
    assert.equal(deniedInspect.status, "error");
    assert.equal(deniedInspect.error_code, "PERMISSION_DENIED");
    assert.equal(deniedInspect.error_source, "mcp");

    const deniedValidate = byCase.get("validate_archive:file without read permission (mode 000)");
    assert.ok(deniedValidate);
    assert.equal(deniedValidate.isError, true);
    assert.equal(deniedValidate.error_code, "PERMISSION_DENIED");

    const deniedDir = byCase.get("inspect_archive:file inside directory without execute permission (mode 000)");
    assert.ok(deniedDir);
    assert.equal(deniedDir.isError, true);
    assert.equal(deniedDir.error_code, "PERMISSION_DENIED");
  },
);
