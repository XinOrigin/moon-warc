import { randomBytes, timingSafeEqual } from "node:crypto";
import type { ServerConfig } from "../config.js";
import { AppError } from "../errors.js";
import { newTokenId, sha256Hex, TENANT_ID_PATTERN } from "../ids.js";
import type { Logger } from "../log.js";
import type { Scope } from "../services/types.js";
import type { SqliteMetadataStore, TokenRow } from "../store/sqlite.js";

export const TOKEN_PREFIX = "mwc_";
export const VALID_SCOPES: Scope[] = ["read", "write", "run", "cancel", "admin"];

export interface IssuedToken {
  token: string;
  record: TokenRow;
}

export interface TokenClaims {
  token_id: string;
  tenant_id: string;
  agent_id: string;
  scopes: Scope[];
  expires_at: string | null;
}

export interface IssueTokenInput {
  tenant_id: string;
  agent_id: string;
  scopes: Scope[];
  expires_at?: string | null;
  now?: string;
  tenantQuotaBytes?: number;
  agentQuotaBytes?: number;
}

export function hashToken(raw: string): string {
  return `sha256:${sha256Hex(raw)}`;
}

export function generateToken(): string {
  return `${TOKEN_PREFIX}${randomBytes(32).toString("base64url")}`;
}

export function isScope(value: string): value is Scope {
  return (VALID_SCOPES as string[]).includes(value);
}

export function parseScopes(raw: unknown): Scope[] {
  let values: unknown;
  if (typeof raw === "string") {
    try {
      values = JSON.parse(raw);
    } catch {
      values = raw.split(",").map((entry) => entry.trim());
    }
  } else if (Array.isArray(raw)) {
    values = raw;
  } else {
    values = [];
  }
  if (!Array.isArray(values)) {
    return [];
  }
  const scopes: Scope[] = [];
  for (const entry of values) {
    if (typeof entry === "string" && isScope(entry) && !scopes.includes(entry)) {
      scopes.push(entry);
    }
  }
  return scopes;
}

export function validateIdentity(tenantId: string, agentId: string): void {
  if (!TENANT_ID_PATTERN.test(tenantId)) {
    throw new AppError("E_INVALID_ARGUMENT", "tenant_id does not match ^[a-z0-9][a-z0-9_-]{1,63}$.", {
      details: { field: "tenant_id" },
    });
  }
  if (!TENANT_ID_PATTERN.test(agentId)) {
    throw new AppError("E_INVALID_ARGUMENT", "agent_id does not match ^[a-z0-9][a-z0-9_-]{1,63}$.", {
      details: { field: "agent_id" },
    });
  }
}

export function issueToken(store: SqliteMetadataStore, input: IssueTokenInput): IssuedToken {
  validateIdentity(input.tenant_id, input.agent_id);
  const scopes = input.scopes.filter((scope, index, list) => isScope(scope) && list.indexOf(scope) === index);
  if (scopes.length === 0) {
    throw new AppError("E_INVALID_ARGUMENT", "At least one valid scope is required.", {
      details: { field: "scopes" },
    });
  }
  let expiresAt: string | null = null;
  if (input.expires_at !== undefined && input.expires_at !== null) {
    const parsed = Date.parse(input.expires_at);
    if (!Number.isFinite(parsed)) {
      throw new AppError("E_INVALID_ARGUMENT", "expires_at must be an ISO 8601 timestamp.", {
        details: { field: "expires_at" },
      });
    }
    expiresAt = new Date(parsed).toISOString();
  }
  const now = input.now ?? new Date().toISOString();
  store.ensureAgent(input.tenant_id, input.agent_id, now, {
    tenantQuotaBytes: input.tenantQuotaBytes,
    agentQuotaBytes: input.agentQuotaBytes,
  });
  const token = generateToken();
  const record: TokenRow = {
    token_id: newTokenId(),
    token_hash: hashToken(token),
    tenant_id: input.tenant_id,
    agent_id: input.agent_id,
    scopes: JSON.stringify(scopes),
    created_at: now,
    expires_at: expiresAt,
    revoked_at: null,
    last_used_at: null,
  };
  store.insertToken(record);
  return { token, record };
}

export function bootstrapToken(store: SqliteMetadataStore, config: ServerConfig, logger: Logger): TokenRow | null {
  const raw = config.httpToken;
  if (raw === null || raw === "") {
    return null;
  }
  if (raw.length < 16) {
    throw new AppError("E_INVALID_ARGUMENT", "MOON_WARC_HTTP_TOKEN must be at least 16 characters.");
  }
  const hash = hashToken(raw);
  const existing = store.getTokenByHash(hash);
  if (existing) {
    if (existing.revoked_at !== null) {
      throw new AppError(
        "E_INVALID_ARGUMENT",
        "MOON_WARC_HTTP_TOKEN refers to a revoked token; issue a new token with `moon-warc-mcp token create` or remove the token from the configuration.",
      );
    }
    const expectedScopes = config.scopesExplicit ? JSON.stringify(config.scopes) : existing.scopes;
    const expectedTenant = config.tenantIdExplicit ? config.tenantId : existing.tenant_id;
    const expectedAgent = config.agentIdExplicit ? config.agentId : existing.agent_id;
    if (
      existing.tenant_id !== expectedTenant ||
      existing.agent_id !== expectedAgent ||
      existing.scopes !== expectedScopes
    ) {
      store.ensureAgent(expectedTenant, expectedAgent, new Date().toISOString(), {
        tenantQuotaBytes: config.tenantQuotaBytes,
        agentQuotaBytes: config.agentQuotaBytes,
      });
      store.updateTokenBinding(existing.token_id, expectedTenant, expectedAgent, expectedScopes);
      logger.warn("http bootstrap token binding updated to match current configuration", {
        token_id: existing.token_id,
        tenant_id: expectedTenant,
        agent_id: expectedAgent,
      });
      return {
        ...existing,
        tenant_id: expectedTenant,
        agent_id: expectedAgent,
        scopes: expectedScopes,
      };
    }
    logger.info("http bootstrap token already registered", {
      token_id: existing.token_id,
      tenant_id: existing.tenant_id,
      agent_id: existing.agent_id,
    });
    return existing;
  }
  const now = new Date().toISOString();
  store.ensureAgent(config.tenantId, config.agentId, now, {
    tenantQuotaBytes: config.tenantQuotaBytes,
    agentQuotaBytes: config.agentQuotaBytes,
  });
  const record: TokenRow = {
    token_id: newTokenId(),
    token_hash: hash,
    tenant_id: config.tenantId,
    agent_id: config.agentId,
    scopes: JSON.stringify(config.scopes),
    created_at: now,
    expires_at: null,
    revoked_at: null,
    last_used_at: null,
  };
  store.insertToken(record);
  logger.info("http bootstrap token registered", {
    token_id: record.token_id,
    tenant_id: record.tenant_id,
    agent_id: record.agent_id,
  });
  return record;
}

export function verifyBearerToken(
  store: SqliteMetadataStore,
  authorization: string | undefined,
  now: string,
): TokenClaims {
  if (authorization === undefined || authorization.trim() === "") {
    throw new AppError("E_UNAUTHENTICATED", "Missing bearer token.", {
      details: { reason: "missing_token" },
    });
  }
  const match = /^Bearer[ \t]+(\S+)$/i.exec(authorization.trim());
  if (!match) {
    throw new AppError("E_UNAUTHENTICATED", "Malformed Authorization header.", {
      details: { reason: "malformed_token" },
    });
  }
  const raw = match[1] as string;
  if (!raw.startsWith(TOKEN_PREFIX) || raw.length > 256) {
    throw new AppError("E_UNAUTHENTICATED", "Invalid bearer token.", {
      details: { reason: "invalid_token" },
    });
  }
  const hash = hashToken(raw);
  const row = store.getTokenByHash(hash);
  if (!row) {
    throw new AppError("E_UNAUTHENTICATED", "Invalid bearer token.", {
      details: { reason: "invalid_token" },
    });
  }
  const expected = Buffer.from(row.token_hash, "utf8");
  const actual = Buffer.from(hash, "utf8");
  if (expected.length !== actual.length || !timingSafeEqual(expected, actual)) {
    throw new AppError("E_UNAUTHENTICATED", "Invalid bearer token.", {
      details: { reason: "invalid_token" },
    });
  }
  if (row.revoked_at !== null) {
    throw new AppError("E_UNAUTHENTICATED", "Bearer token has been revoked.", {
      details: { reason: "revoked_token" },
    });
  }
  if (row.expires_at !== null && row.expires_at <= now) {
    throw new AppError("E_UNAUTHENTICATED", "Bearer token has expired.", {
      details: { reason: "expired_token" },
    });
  }
  const scopes = parseScopes(row.scopes);
  if (scopes.length === 0) {
    throw new AppError("E_UNAUTHENTICATED", "Bearer token has no valid scopes.", {
      details: { reason: "invalid_token" },
    });
  }
  store.touchToken(row.token_id, now);
  return {
    token_id: row.token_id,
    tenant_id: row.tenant_id,
    agent_id: row.agent_id,
    scopes,
    expires_at: row.expires_at,
  };
}

export function publicTokenRecord(row: TokenRow): Record<string, unknown> {
  return {
    token_id: row.token_id,
    tenant_id: row.tenant_id,
    agent_id: row.agent_id,
    scopes: parseScopes(row.scopes),
    created_at: row.created_at,
    expires_at: row.expires_at,
    revoked_at: row.revoked_at,
    last_used_at: row.last_used_at,
  };
}
