import assert from "node:assert/strict";
import { test } from "node:test";
import { permissionProbeAvailable, runPermissionProbe } from "../scripts/permission-probe.mjs";

test(
  "permission denied is reported as E_FORBIDDEN when running as an unprivileged user",
  { skip: permissionProbeAvailable() ? false : "requires root, /usr/bin/setpriv, and a built moon-warc native binary" },
  async () => {
    const probe = await runPermissionProbe();
    const byCase = new Map(probe.rows.map((row) => [`${row.tool}:${row.case}`, row]));

    const readable = byCase.get("register_archive:register readable file (mode 644)");
    assert.ok(readable);
    assert.equal(readable.isError, false);
    assert.equal(readable.ok, true);
    assert.equal(readable.engine_version, "0.9.0");

    const inspectReadable = byCase.get("inspect_archive:inspect readable archive");
    assert.ok(inspectReadable);
    assert.equal(inspectReadable.isError, false);
    assert.equal(inspectReadable.ok, true);

    const validateReadable = byCase.get("validate_archive:validate readable archive");
    assert.ok(validateReadable);
    assert.equal(validateReadable.isError, false);
    assert.equal(validateReadable.ok, true);

    const noperm = byCase.get("register_archive:register file without read permission (mode 000)");
    assert.ok(noperm);
    assert.equal(noperm.isError, true);
    assert.equal(noperm.ok, false);
    assert.equal(noperm.error_code, "E_FORBIDDEN");
    assert.equal(noperm.error_source, "mcp");

    const locked = byCase.get("register_archive:register file inside directory without execute permission (mode 000)");
    assert.ok(locked);
    assert.equal(locked.isError, true);
    assert.equal(locked.error_code, "E_FORBIDDEN");

    const inspectUnreadable = byCase.get("inspect_archive:inspect archive with unreadable blob (mode 000)");
    assert.ok(inspectUnreadable);
    assert.equal(inspectUnreadable.isError, true);
    assert.equal(inspectUnreadable.error_code, "E_FORBIDDEN");
    assert.equal(inspectUnreadable.error_source, "cli");

    const validateUnreadable = byCase.get("validate_archive:validate archive with unreadable blob (mode 000)");
    assert.ok(validateUnreadable);
    assert.equal(validateUnreadable.isError, true);
    assert.equal(validateUnreadable.error_code, "E_FORBIDDEN");
  },
);
