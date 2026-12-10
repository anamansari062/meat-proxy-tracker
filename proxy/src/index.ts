import { claudeGenerator, type Generate } from "./claude";
import { isUsableQuiz, LIMITS, parseQuizRequest } from "./quiz";

interface Limiter { limit(options: { key: string }): Promise<{ success: boolean }> }

export interface Env {
  ANTHROPIC_API_KEY: string;
  /** Shared token built into the app. It deters casual use; the rate limiter and a Console spend limit are the real guards. */
  APP_TOKEN?: string;
  QUIZ_LIMITER?: Limiter;
}

const json = (status: number, body: unknown, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store", ...headers } });
const error = (status: number, code: string, headers?: Record<string, string>) => json(status, { error: code }, headers);

/** Constant-time comparison so the token can't be guessed byte by byte from response timing. */
function sameToken(given: string, expected: string): boolean {
  const a = new TextEncoder().encode(given), b = new TextEncoder().encode(expected);
  let diff = a.length ^ b.length;
  for (let i = 0; i < Math.max(a.length, b.length); i++) diff |= (a[i] ?? 0) ^ (b[i] ?? 0);
  return diff === 0;
}

export async function handle(request: Request, env: Env, generate: Generate): Promise<Response> {
  const url = new URL(request.url);
  if (url.pathname === "/health") return json(200, { ok: true });
  if (url.pathname !== "/v1/quiz") return error(404, "not_found");
  if (request.method !== "POST") return error(405, "method_not_allowed", { allow: "POST" });
  if (env.APP_TOKEN) {
    const header = request.headers.get("authorization") ?? "";
    if (!header.startsWith("Bearer ") || !sameToken(header.slice(7), env.APP_TOKEN)) return error(401, "unauthorized");
  }
  if (env.QUIZ_LIMITER) {
    const key = request.headers.get("cf-connecting-ip") ?? "unknown";
    if (!(await env.QUIZ_LIMITER.limit({ key })).success) return error(429, "rate_limited", { "retry-after": "60" });
  }
  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > LIMITS.bodyBytes) return error(413, "too_large");
  const text = await request.text();
  if (new TextEncoder().encode(text).length > LIMITS.bodyBytes) return error(413, "too_large");
  let body: unknown;
  try { body = JSON.parse(text); } catch { return error(400, "invalid_request"); }
  const quizRequest = parseQuizRequest(body);
  if (!quizRequest) return error(400, "invalid_request");

  const result = await generate(quizRequest);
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
    if (!env.ANTHROPIC_API_KEY) return error(500, "not_configured");
    return handle(request, env, claudeGenerator(env.ANTHROPIC_API_KEY));
  },
};
