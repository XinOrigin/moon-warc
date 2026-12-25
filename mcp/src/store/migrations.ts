export interface Migration {
  version: number;
  name: string;
  sql: string;
}

export const MIGRATIONS: Migration[] = [
  {
    version: 1,
    name: "initial_metadata_schema",
    sql: `
CREATE TABLE tenants (
  tenant_id TEXT PRIMARY KEY,
  display_name TEXT,
  quota_bytes INTEGER NOT NULL DEFAULT 10737418240,
  created_at TEXT NOT NULL
);

CREATE TABLE agents (
  tenant_id TEXT NOT NULL REFERENCES tenants(tenant_id) ON DELETE CASCADE,
  agent_id TEXT NOT NULL,
  display_name TEXT,
  quota_bytes INTEGER NOT NULL DEFAULT 4294967296,
  created_at TEXT NOT NULL,
  PRIMARY KEY (tenant_id, agent_id)
);

CREATE TABLE tokens (
  token_id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  scopes TEXT NOT NULL,
  created_at TEXT NOT NULL,
  expires_at TEXT,
  revoked_at TEXT,
  last_used_at TEXT,
  FOREIGN KEY (tenant_id, agent_id) REFERENCES agents(tenant_id, agent_id) ON DELETE CASCADE
);
CREATE INDEX idx_tokens_tenant ON tokens(tenant_id, agent_id);

CREATE TABLE archives (
  archive_id TEXT PRIMARY KEY,
  tenant_id TEXT NOT NULL REFERENCES tenants(tenant_id) ON DELETE CASCADE,
  owner_agent_id TEXT NOT NULL,
  visibility TEXT NOT NULL CHECK (visibility IN ('private', 'tenant')),
  sha256 TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  format TEXT NOT NULL CHECK (format IN ('warc', 'warc.gz', 'wacz')),
  source_kind TEXT NOT NULL CHECK (source_kind IN ('path', 'url')),
  source_json TEXT NOT NULL,
  title TEXT,
  metadata_json TEXT NOT NULL DEFAULT '{}',
  indexed_at TEXT,
  indexed_sha256 TEXT,
  indexed_records INTEGER,
  created_at TEXT NOT NULL,
  deleted_at TEXT,
  UNIQUE (tenant_id, owner_agent_id, sha256, size_bytes),
  FOREIGN KEY (tenant_id, owner_agent_id) REFERENCES agents(tenant_id, agent_id)
);
CREATE INDEX idx_archives_tenant ON archives(tenant_id, owner_agent_id, created_at);
CREATE INDEX idx_archives_sha ON archives(tenant_id, sha256);

CREATE TABLE blobs (
  tenant_id TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  refcount INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  PRIMARY KEY (tenant_id, sha256)
);

CREATE TABLE snapshots (
  archive_id TEXT NOT NULL REFERENCES archives(archive_id) ON DELETE CASCADE,
  snapshot_id TEXT NOT NULL,
  surt TEXT NOT NULL,
  url TEXT NOT NULL,
  timestamp TEXT NOT NULL,
  record_type TEXT NOT NULL,
  http_status INTEGER,
  mime TEXT,
  digest TEXT,
  offset INTEGER NOT NULL,
  length INTEGER NOT NULL,
  record_id TEXT,
  PRIMARY KEY (archive_id, snapshot_id)
);
CREATE INDEX idx_snapshots_surt ON snapshots(archive_id, surt, timestamp);
CREATE INDEX idx_snapshots_time ON snapshots(archive_id, timestamp, surt);
CREATE INDEX idx_snapshots_url ON snapshots(archive_id, url, timestamp);

CREATE TABLE jobs (
  job_id TEXT PRIMARY KEY,
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  tool_name TEXT NOT NULL,
  archive_id TEXT,
  state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'cancelling', 'interrupted', 'succeeded', 'failed', 'cancelled')),
  attempt INTEGER NOT NULL DEFAULT 0,
  max_attempts INTEGER NOT NULL DEFAULT 3,
  priority INTEGER NOT NULL DEFAULT 0,
  progress_json TEXT NOT NULL DEFAULT '{}',
  request_json TEXT NOT NULL,
  request_hash TEXT NOT NULL,
  idempotency_key TEXT,
  checkpoint_json TEXT,
  result_json TEXT,
  error_json TEXT,
  cancel_requested_at TEXT,
  cancel_reason TEXT,
  lease_owner TEXT,
  lease_expires_at TEXT,
  heartbeat_at TEXT,
  created_at TEXT NOT NULL,
  started_at TEXT,
  updated_at TEXT NOT NULL,
  finished_at TEXT,
  FOREIGN KEY (tenant_id, agent_id) REFERENCES agents(tenant_id, agent_id),
  FOREIGN KEY (archive_id) REFERENCES archives(archive_id)
);
CREATE INDEX idx_jobs_queue ON jobs(state, priority DESC, created_at, job_id);
CREATE INDEX idx_jobs_tenant ON jobs(tenant_id, agent_id, created_at);
CREATE INDEX idx_jobs_idem ON jobs(tenant_id, agent_id, tool_name, idempotency_key);
CREATE INDEX idx_jobs_lease ON jobs(state, lease_expires_at);

CREATE TABLE job_attempts (
  job_id TEXT NOT NULL REFERENCES jobs(job_id) ON DELETE CASCADE,
  attempt INTEGER NOT NULL,
  state TEXT NOT NULL,
  worker_id TEXT,
  started_at TEXT NOT NULL,
  finished_at TEXT,
  error_json TEXT,
  PRIMARY KEY (job_id, attempt)
);

CREATE TABLE artifacts (
  artifact_id TEXT PRIMARY KEY,
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  job_id TEXT REFERENCES jobs(job_id) ON DELETE SET NULL,
  archive_id TEXT REFERENCES archives(archive_id) ON DELETE SET NULL,
  kind TEXT NOT NULL,
  media_type TEXT NOT NULL,
  encoding TEXT NOT NULL DEFAULT 'identity' CHECK (encoding IN ('identity', 'gzip')),
  filename TEXT NOT NULL,
  storage_key TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  sha256 TEXT NOT NULL,
  retention_class TEXT NOT NULL CHECK (retention_class IN ('ephemeral', 'standard', 'pinned')),
  visibility TEXT NOT NULL DEFAULT 'private' CHECK (visibility IN ('private', 'tenant')),
  partial INTEGER NOT NULL DEFAULT 0,
  provenance_json TEXT NOT NULL,
  created_at TEXT NOT NULL,
  expires_at TEXT,
  deleted_at TEXT,
  FOREIGN KEY (tenant_id, agent_id) REFERENCES agents(tenant_id, agent_id)
);
CREATE INDEX idx_artifacts_job ON artifacts(job_id);
CREATE INDEX idx_artifacts_archive ON artifacts(archive_id);
CREATE INDEX idx_artifacts_expiry ON artifacts(expires_at) WHERE deleted_at IS NULL;
CREATE INDEX idx_artifacts_tenant ON artifacts(tenant_id, agent_id, created_at);

CREATE TABLE idempotency_keys (
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  tool_name TEXT NOT NULL,
  idempotency_key TEXT NOT NULL,
  request_hash TEXT NOT NULL,
  job_id TEXT,
  response_json TEXT,
  created_at TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  PRIMARY KEY (tenant_id, agent_id, tool_name, idempotency_key)
);
CREATE INDEX idx_idem_expiry ON idempotency_keys(expires_at);

CREATE TABLE audit_events (
  event_id TEXT PRIMARY KEY,
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  request_id TEXT,
  tool_name TEXT,
  action TEXT NOT NULL,
  target_type TEXT,
  target_id TEXT,
  outcome TEXT NOT NULL,
  error_code TEXT,
  detail_json TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX idx_audit_tenant_time ON audit_events(tenant_id, created_at);
`,
  },
];
