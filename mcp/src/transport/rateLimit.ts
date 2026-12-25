export interface RateLimitDecision {
  allowed: boolean;
  retryAfterMs: number;
}

export class SlidingWindowLimiter {
  private readonly hits = new Map<string, number[]>();

  constructor(
    private readonly limit: number,
    private readonly windowMs: number,
    private readonly now: () => number = Date.now,
  ) {}

  check(key: string): RateLimitDecision {
    return this.checkMany(key, 1);
  }

  peek(key: string): RateLimitDecision {
    const current = this.now();
    const cutoff = current - this.windowMs;
    const active = (this.hits.get(key) ?? []).filter((timestamp) => timestamp > cutoff);
    if (active.length < this.limit) {
      return { allowed: true, retryAfterMs: 0 };
    }
    const oldest = active[0] ?? current;
    return { allowed: false, retryAfterMs: Math.max(1, oldest + this.windowMs - current) };
  }

  checkMany(key: string, count: number): RateLimitDecision {
    const amount = Math.max(1, Math.floor(count));
    const current = this.now();
    const cutoff = current - this.windowMs;
    const previous = this.hits.get(key) ?? [];
    const active = previous.filter((timestamp) => timestamp > cutoff);
    if (active.length + amount > this.limit) {
      this.hits.set(key, active);
      const oldest = active[0] ?? current;
      const retryAfterMs = active.length === 0 ? this.windowMs : Math.max(1, oldest + this.windowMs - current);
      return { allowed: false, retryAfterMs };
    }
    for (let i = 0; i < amount; i += 1) {
      active.push(current);
    }
    this.hits.set(key, active);
    if (this.hits.size > 10_000) {
      for (const [entryKey, timestamps] of this.hits) {
        if (timestamps.every((timestamp) => timestamp <= cutoff)) {
          this.hits.delete(entryKey);
        }
      }
    }
    return { allowed: true, retryAfterMs: 0 };
  }

  reset(): void {
    this.hits.clear();
  }
}
