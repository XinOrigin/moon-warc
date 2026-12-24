import { createHash, randomBytes } from "node:crypto";

const CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

export function encodeCrockfordBase32(bytes: Uint8Array): string {
  let value = 0n;
  for (const byte of bytes) {
    value = (value << 8n) | BigInt(byte);
  }
  const shifted = value << 2n;
  let out = "";
  for (let i = 0; i < 26; i += 1) {
    const shift = BigInt(125 - 5 * i);
    const index = Number((shifted >> shift) & 31n);
    out += CROCKFORD[index] ?? "0";
  }
  return out;
}

export function ulid(nowMs: number = Date.now()): string {
  const bytes = new Uint8Array(16);
  let time = BigInt(nowMs);
  for (let i = 5; i >= 0; i -= 1) {
    bytes[i] = Number(time & 0xffn);
    time >>= 8n;
  }
  bytes.set(randomBytes(10), 6);
  return encodeCrockfordBase32(bytes);
}

export function newArchiveId(nowMs?: number): string {
  return `arc_${ulid(nowMs)}`;
}

export function newJobId(nowMs?: number): string {
  return `job_${ulid(nowMs)}`;
}

export function newArtifactId(nowMs?: number): string {
  return `art_${ulid(nowMs)}`;
}

export function newRequestId(nowMs?: number): string {
  return `req_${ulid(nowMs)}`;
}

export function newEventId(nowMs?: number): string {
  return `evt_${ulid(nowMs)}`;
}

export function sha256Hex(data: string | Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

export function sha256Prefixed(data: string | Uint8Array): string {
  return `sha256:${sha256Hex(data)}`;
}

export function snapshotIdFor(archiveId: string, offset: number, length: number): string {
  const digest = createHash("sha256")
    .update(`${archiveId}\0${offset}\0${length}`, "utf8")
    .digest();
  return `snap_${encodeCrockfordBase32(digest.subarray(0, 16))}`;
}

export function clusterIdFor(keptRecordId: string): string {
  const digest = createHash("sha256").update(keptRecordId, "utf8").digest();
  return `clu_${encodeCrockfordBase32(digest.subarray(0, 16))}`;
}

export const ARCHIVE_ID_PATTERN = /^arc_[0-9A-HJKMNP-TV-Z]{26}$/;
export const SNAPSHOT_ID_PATTERN = /^snap_[0-9A-HJKMNP-TV-Z]{26}$/;
export const JOB_ID_PATTERN = /^job_[0-9A-HJKMNP-TV-Z]{26}$/;
export const ARTIFACT_ID_PATTERN = /^art_[0-9A-HJKMNP-TV-Z]{26}$/;
export const REQUEST_ID_PATTERN = /^req_[0-9A-HJKMNP-TV-Z]{26}$/;
export const TENANT_ID_PATTERN = /^[a-z0-9][a-z0-9_-]{1,63}$/;

export function isArchiveId(value: string): boolean {
  return ARCHIVE_ID_PATTERN.test(value);
}

export function isSnapshotId(value: string): boolean {
  return SNAPSHOT_ID_PATTERN.test(value);
}
