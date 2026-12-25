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
    const current = this.now();
    const cutoff = current - this.windowMs;
    const previous = this.hits.get(key) ?? [];
    const active = previous.filter((timestamp) => timestamp > cutoff);
    if (active.length >= this.limit) {
      this.hits.set(key, active);
      const oldest = active[0] ?? current;
      return { allowed: false, retryAfterMs: Math.max(1, oldest + this.windowMs - current) };
    }
    active.push(current);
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
