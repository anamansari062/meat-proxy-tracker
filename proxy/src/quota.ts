export interface QuotaCheckResult {
  allowed: boolean;
  reason?: "daily_limit_reached" | "demo_budget_reached";
  retryAfterSeconds: number;
  resetAt: string;
}

export interface QuotaStore {
  reserve(ipHash: string, now?: Date): Promise<QuotaCheckResult>;
  refund(ipHash: string, now?: Date): Promise<void>;
}

/** UTC calendar day (YYYY-MM-DD) and seconds remaining until the next UTC midnight. */
export function utcDayWindow(now: Date = new Date()): { day: string; retryAfterSeconds: number; resetAt: string } {
  const year = now.getUTCFullYear();
  const month = String(now.getUTCMonth() + 1).padStart(2, "0");
  const date = String(now.getUTCDate()).padStart(2, "0");
  const day = `${year}-${month}-${date}`;
  const nextMidnight = new Date(Date.UTC(year, now.getUTCMonth(), now.getUTCDate() + 1, 0, 0, 0));
  const retryAfterSeconds = Math.max(1, Math.ceil((nextMidnight.getTime() - now.getTime()) / 1000));
  return { day, retryAfterSeconds, resetAt: nextMidnight.toISOString() };
}

/** Salted SHA-256 hash so raw client IP addresses are never stored or logged. */
export async function hashClientIP(ip: string, salt: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${salt}:${ip}`));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

export function parsePositiveInt(value: string | undefined, fallback: number): number {
  const parsed = Number.parseInt(value ?? "", 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

export interface QuotaEnv {
  DAILY_IP_LIMIT?: string;
  DAILY_GLOBAL_LIMIT?: string;
}

/**
 * Strongly consistent SQLite Durable Object enforcing:
 *   1. Per-IP daily quota (default: 1 hosted test per UTC day)
 *   2. Global daily circuit breaker across all users (default: 100 hosted tests per UTC day)
 *
 * All checks and increments run inside a single synchronous SQLite transaction so
 * concurrent requests from a script cannot race past the cap.
 */
export class QuotaGuard {
  private readonly state: DurableObjectState;
  private readonly env: QuotaEnv;
  private readonly sql: SqlStorage;

  constructor(state: DurableObjectState, env: QuotaEnv) {
    this.state = state;
    this.env = env;
    this.sql = state.storage.sql;
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS daily_usage (
        day TEXT NOT NULL,
        scope TEXT NOT NULL,
        key TEXT NOT NULL,
        count INTEGER NOT NULL,
        PRIMARY KEY (day, scope, key)
      )
    `);
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    if (request.method !== "POST") return new Response("Method Not Allowed", { status: 405 });
    const payload = (await request.json()) as { ipHash?: string; nowMs?: number };
    const ipHash = payload.ipHash ?? "";
    const nowMs = typeof payload.nowMs === "number" ? payload.nowMs : Date.now();

    if (url.pathname === "/reserve") {
      const result = this.reserve(ipHash, nowMs);
      return new Response(JSON.stringify(result), { headers: { "content-type": "application/json" } });
    }
    if (url.pathname === "/refund") {
      this.refund(ipHash, nowMs);
      return new Response(JSON.stringify({ ok: true }), { headers: { "content-type": "application/json" } });
    }
    return new Response("Not Found", { status: 404 });
  }

  reserve(ipHash: string, nowMs: number = Date.now()): QuotaCheckResult {
    const ipLimit = parsePositiveInt(this.env.DAILY_IP_LIMIT, 1);
    const globalLimit = parsePositiveInt(this.env.DAILY_GLOBAL_LIMIT, 100);
    const { day, retryAfterSeconds, resetAt } = utcDayWindow(new Date(nowMs));

    return this.state.storage.transactionSync(() => {
      // Prune older days so hashed IPs aren't retained past the current UTC day.
      this.sql.exec("DELETE FROM daily_usage WHERE day <> ?", day);

      const globalCount = this.readCount(day, "global", "all");
      if (globalCount >= globalLimit) {
        return { allowed: false, reason: "demo_budget_reached", retryAfterSeconds, resetAt };
      }

      const ipCount = this.readCount(day, "ip", ipHash);
      if (ipCount >= ipLimit) {
        return { allowed: false, reason: "daily_limit_reached", retryAfterSeconds, resetAt };
      }

      this.increment(day, "global", "all");
      this.increment(day, "ip", ipHash);
      return { allowed: true, retryAfterSeconds, resetAt };
    });
  }

  refund(ipHash: string, nowMs: number = Date.now()): void {
    const { day } = utcDayWindow(new Date(nowMs));
    this.state.storage.transactionSync(() => {
      this.decrement(day, "global", "all");
      this.decrement(day, "ip", ipHash);
    });
  }

  private readCount(day: string, scope: string, key: string): number {
    const rows = this.sql
      .exec<{ count: number }>("SELECT count FROM daily_usage WHERE day = ? AND scope = ? AND key = ?", day, scope, key)
      .toArray();
    return rows[0]?.count ?? 0;
  }

  private increment(day: string, scope: string, key: string): void {
    this.sql.exec(
      `INSERT INTO daily_usage (day, scope, key, count) VALUES (?, ?, ?, 1)
       ON CONFLICT(day, scope, key) DO UPDATE SET count = count + 1`,
      day,
      scope,
      key,
    );
  }

  private decrement(day: string, scope: string, key: string): void {
    this.sql.exec(
      "UPDATE daily_usage SET count = MAX(0, count - 1) WHERE day = ? AND scope = ? AND key = ?",
      day,
      scope,
      key,
    );
  }
}

export function durableQuotaStore(namespace: DurableObjectNamespace): QuotaStore {
  const stub = namespace.get(namespace.idFromName("global"));
  return {
    async reserve(ipHash, now) {
      const response = await stub.fetch("https://quota.internal/reserve", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ ipHash, nowMs: now?.getTime() }),
      });
      if (!response.ok) throw new Error(`Quota reserve failed (${response.status})`);
      return (await response.json()) as QuotaCheckResult;
    },
    async refund(ipHash, now) {
      await stub.fetch("https://quota.internal/refund", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ ipHash, nowMs: now?.getTime() }),
      });
    },
  };
}
