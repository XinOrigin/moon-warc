const PATTERN_DEFS = [
  {
    name: "api_key_prefix",
    source: "\\bsk-[A-Za-z0-9_-]+",
    flags: "g",
    replacement: "[redacted]",
  },
  {
    name: "bearer_token",
    source: "\\bBearer\\s+[A-Za-z0-9._~+/=-]+",
    flags: "gi",
    replacement: "Bearer [redacted]",
  },
  {
    name: "env_assignment",
    source: "\\bPIRTEN_API_KEY\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s]+)",
    flags: "g",
    replacement: "PIRTEN_API_KEY=[redacted]",
  },
  {
    name: "cli_key_flag",
    source: "(^|\\s)-k(?:\\s+|=)[^\\s]+",
    flags: "g",
    replacement: "$1-k [redacted]",
  },
  {
    name: "private_key_block",
    source: "-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----",
    flags: "g",
    replacement: "[redacted private key]",
  },
  {
    name: "private_key_begin",
    source: "-----BEGIN [^\\n]*",
    flags: "g",
    replacement: "[redacted private key]",
  },
  {
    name: "password_assignment",
    source: "\\b(password|passwd|pwd)\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s]+)",
    flags: "gi",
    replacement: "$1=[redacted]",
  },
];

export function scanAndRedactText(input) {
  let text = String(input ?? "");
  const patterns = {};
  let total = 0;
  for (const def of PATTERN_DEFS) {
    const probe = new RegExp(def.source, def.flags);
    const matches = text.match(probe);
    if (matches && matches.length > 0) {
      patterns[def.name] = (patterns[def.name] ?? 0) + matches.length;
      total += matches.length;
      text = text.replace(new RegExp(def.source, def.flags), def.replacement);
    }
  }
  return { text, hits: total, patterns };
}

export function scanAndRedact(value) {
  const patterns = {};
  let total = 0;
  const merge = (result) => {
    for (const [name, count] of Object.entries(result.patterns)) {
      patterns[name] = (patterns[name] ?? 0) + count;
    }
    total += result.hits;
  };
  const walk = (item) => {
    if (typeof item === "string") {
      const result = scanAndRedactText(item);
      merge(result);
      return result.text;
    }
    if (Array.isArray(item)) return item.map(walk);
    if (item !== null && typeof item === "object") {
      const out = {};
      for (const [key, value] of Object.entries(item)) out[key] = walk(value);
      return out;
    }
    return item;
  };
  const redacted = walk(value);
  return { value: redacted, hits: total, patterns };
}

export function mergeSecurityHits(...items) {
  const patterns = {};
  let total = 0;
  for (const item of items) {
    if (!item) continue;
    if (typeof item === "number") {
      total += item;
      continue;
    }
    let counted = 0;
    if (item.patterns && typeof item.patterns === "object") {
      for (const [name, count] of Object.entries(item.patterns)) {
        if (typeof count === "number" && count > 0) {
          patterns[name] = (patterns[name] ?? 0) + count;
          counted += count;
        }
      }
    }
    if (counted > 0) total += counted;
    else if (typeof item.hits === "number") total += item.hits;
  }
  return { hits: total, patterns };
}

export function securityPatternNames() {
  return PATTERN_DEFS.map((def) => def.name);
}
