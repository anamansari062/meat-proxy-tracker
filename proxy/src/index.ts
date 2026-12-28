import { claudeGenerator, type Generate } from "./claude";
import { durableQuotaStore, hashClientIP, QuotaGuard, type QuotaStore } from "./quota";
import { isUsableQuiz, LIMITS, parseQuizRequest } from "./quiz";

export { QuotaGuard };

interface Limiter { limit(options: { key: string }): Promise<{ success: boolean }> }

export interface Env {
  ANTHROPIC_API_KEY: string;
  /** Required shared token built into the app. Deters casual scanners; daily quotas + Console spend cap are the hard guards. */
  APP_TOKEN: string;
  QUIZ_LIMITER?: Limiter;
  QUOTA_GUARD?: DurableObjectNamespace;
  /** Override model without redeploying code (defaults to claude-sonnet-5-5). */
  CLAUDE_MODEL?: string;
  /** Per-IP daily hosted test limit (defaults to 1). */
  DAILY_IP_LIMIT?: string;
  /** Global daily circuit breaker across all hosted demo users (defaults to 100). */
  DAILY_GLOBAL_LIMIT?: string;
}

const SECURITY_HEADERS: Record<string, string> = {
  "content-type": "application/json",
  "cache-control": "no-store",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
};

const json = (status: number, body: unknown, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), { status, headers: { ...SECURITY_HEADERS, ...headers } });
const error = (status: number, code: string, headers?: Record<string, string>, extra: Record<string, unknown> = {}) =>
  json(status, { error: code, ...extra }, headers);

/** Constant-time comparison so the token can't be guessed byte by byte from response timing. */
function sameToken(given: string, expected: string): boolean {
  const a = new TextEncoder().encode(given), b = new TextEncoder().encode(expected);
  let diff = a.length ^ b.length;
  for (let i = 0; i < Math.max(a.length, b.length); i++) diff |= (a[i] ?? 0) ^ (b[i] ?? 0);
  return diff === 0;
}

function isLocalhost(hostname: string): boolean {
  return hostname === "127.0.0.1" || hostname === "localhost" || hostname === "::1";
}

function resolveClientIP(request: Request, url: URL): string | null {
  const cfIP = request.headers.get("cf-connecting-ip")?.trim();
  if (cfIP) return cfIP;
  if (isLocalhost(url.hostname)) return "127.0.0.1";
  return null;
}

export async function handle(
  request: Request,
  env: Env,
  generate: Generate,
  quota?: QuotaStore,
): Promise<Response> {
  const url = new URL(request.url);
  if (url.pathname === "/health") return json(200, { ok: true });
  if (url.pathname !== "/v1/quiz") return error(404, "not_found");
  if (request.method !== "POST") return error(405, "method_not_allowed", { allow: "POST" });

  // Fail closed if APP_TOKEN is missing or wrong.
  if (!env.APP_TOKEN) return error(500, "not_configured");
  const header = request.headers.get("authorization") ?? "";
  if (!header.startsWith("Bearer ") || !sameToken(header.slice(7), env.APP_TOKEN)) {
    return error(401, "unauthorized");
  }

  const clientIP = resolveClientIP(request, url);
  if (!clientIP && (env.QUIZ_LIMITER || quota || env.QUOTA_GUARD)) {
    return error(403, "missing_client_ip");
  }

  // Short-window burst limiter runs before body parsing or Durable Object work.
  if (env.QUIZ_LIMITER) {
    const key = clientIP ?? "unknown";
    if (!(await env.QUIZ_LIMITER.limit({ key })).success) {
      return error(429, "rate_limited", { "retry-after": "60" });
    }
  }

  const contentType = (request.headers.get("content-type") ?? "").toLowerCase();
  if (!contentType.startsWith("application/json")) return error(415, "unsupported_media_type");

  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > LIMITS.bodyBytes) return error(413, "too_large");
  const text = await request.text();
  if (new TextEncoder().encode(text).length > LIMITS.bodyBytes) return error(413, "too_large");
  let body: unknown;
  try { body = JSON.parse(text); } catch { return error(400, "invalid_request"); }
  const quizRequest = parseQuizRequest(body);
  if (!quizRequest) return error(400, "invalid_request");

  // Atomic per-IP daily quota + global daily circuit breaker.
  const quotaStore = quota ?? (env.QUOTA_GUARD ? durableQuotaStore(env.QUOTA_GUARD) : undefined);
  let ipHash: string | undefined;
  if (quotaStore) {
    ipHash = await hashClientIP(clientIP!, env.APP_TOKEN);
    const check = await quotaStore.reserve(ipHash);
    if (!check.allowed) {
      return error(
        429,
        check.reason ?? "daily_limit_reached",
        { "retry-after": String(check.retryAfterSeconds) },
        { reset_at: check.resetAt },
      );
    }
  }

  const result = await generate(quizRequest);
  // Refund only if Anthropic returned a transient busy/overload error before answering.
  if (result.kind === "busy" && quotaStore && ipHash) {
    try { await quotaStore.refund(ipHash); } catch { /* best-effort refund */ }
  }

  switch (result.kind) {
    case "quiz":
      // No request or response content is logged.
      if (result.output.insufficient_context) return json(200, { ...result.output, questions: [], model: result.model });
      if (!isUsableQuiz(result.output, quizRequest)) return error(502, "invalid_questions");
      return json(200, { ...result.output, model: result.model });
    case "refused": return error(422, "refused");
    case "incomplete": return error(502, "incomplete");
    case "busy": return error(503, "busy", { "retry-after": result.retryAfter ?? "30" });
    case "failed": return error(502, "upstream_error");
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    // /health answers even before secrets are set, so a fresh deploy can be checked.
    if (new URL(request.url).pathname === "/health") return json(200, { ok: true });
    if (!env.ANTHROPIC_API_KEY || !env.APP_TOKEN) return error(500, "not_configured");
    return handle(request, env, claudeGenerator(env.ANTHROPIC_API_KEY, env.CLAUDE_MODEL));
  },
};
