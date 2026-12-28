# Meatcheck question service

> **Not used by the app right now.** The free hosted test was removed: Meatcheck calls Anthropic directly with each user's own API key and runs no servers. This service is kept for a possible future free tier.

A hardened Cloudflare Worker that powers the **1 free test per day** public demo for Get color back using Claude. It holds the demo Anthropic API key so people trying Meatcheck don't need to sign in. Anyone who wants unlimited tests can paste their own Claude API key in Meatcheck Settings, which calls Anthropic directly from their Mac without touching this service.

- `POST /v1/quiz`: the app's request (`project`, `user_messages`, `code`), returns `{ "quiz": …, "model": … }`.
- `GET /health`: returns `{"ok":true}`, even before secrets are set.

## Security & spend protection

1. **Atomic 1/day per-IP quota (`QuotaGuard` SQLite Durable Object):** Each IP gets at most `DAILY_IP_LIMIT` (default `1`) hosted test per UTC day. Checks and increments run inside a single synchronous SQLite transaction so concurrent requests cannot race past the limit. Raw IPs are never stored — only a salted SHA-256 hash, pruned automatically on the next UTC day.
2. **Global daily circuit breaker (`DAILY_GLOBAL_LIMIT`):** Hard daily cap across *all* users combined (default `100` tests/day). Even if a post goes viral or someone rotates IPs, the Worker stops calling Claude once the daily global cap is hit.
3. **Burst rate limiter (`QUIZ_LIMITER`):** Caps each IP to 2 requests/minute before body parsing or Durable Object work.
4. **Fail-closed auth & strict input validation:** Both `ANTHROPIC_API_KEY` and `APP_TOKEN` are required (`500 not_configured` if either is missing). Requests must use `Content-Type: application/json`, include `cf-connecting-ip` in production, stay under 64 KB / 22,000 chars, and match the strict schema.
5. **Locked-down model & task:** Prompt, structured JSON output schema, `max_tokens: 8192`, and model (`claude-sonnet-5-5`, overridable via `CLAUDE_MODEL`) are owned by the server. Every generated question is verified against the supplied code excerpts before returning.
6. **Zero content logging & security headers:** No request/response content or raw IPs are logged; responses carry `cache-control: no-store`, `x-content-type-options: nosniff`, and `referrer-policy: no-referrer`.
7. **Billing backstop:** Always set a hard **monthly spend limit** on the dedicated workspace/API key in the Anthropic Console as a second independent safeguard.

## Deploy

Needs Node.js. [Wrangler](https://developers.cloudflare.com/workers/wrangler/) is pinned in `package.json`, so `npm ci` installs it; run it with `npx wrangler` rather than a global copy.

```sh
cd proxy
npm ci
npx wrangler login
npx wrangler secret put ANTHROPIC_API_KEY      # paste the key when prompted
openssl rand -hex 24 | tee /dev/tty | npx wrangler secret put APP_TOKEN   # save the printed token
npm run deploy
curl https://meatcheck-quiz.<account>.workers.dev/health   # {"ok":true}
```

Adjust `DAILY_IP_LIMIT`, `DAILY_GLOBAL_LIMIT`, or `CLAUDE_MODEL` in `wrangler.toml` before deploying if you want a higher or lower daily demo budget.

Build the app against the deployed Worker with the same token:

```sh
MEATCHECK_QUIZ_URL=https://meatcheck-quiz.<account>.workers.dev/v1/quiz \
MEATCHECK_QUIZ_TOKEN=<the APP_TOKEN value> \
./scripts/build-app.sh
```

Keep the token somewhere private (a password manager); Wrangler can't show a secret again. To rotate it, put a new `APP_TOKEN` and rebuild the app. Never commit the key or token; `.dev.vars` is ignored by Git.

## Run locally

```sh
cd proxy
printf 'ANTHROPIC_API_KEY=%s\nAPP_TOKEN=%s\n' "<key>" "<token>" > .dev.vars
npm run dev
```

Then launch the app with `MEATCHECK_QUIZ_URL=http://127.0.0.1:8787/v1/quiz` and `MEATCHECK_QUIZ_TOKEN=<token>`. Local runs call Claude and are billed.

## Test

```sh
npm run typecheck
npm test
```

The tests use a fake generator and an in-memory quota store and never call Claude. One test replays `test/fixtures/app-request.json`, the largest request the Swift app can build. Regenerate it after changing the app's limits:

```sh
MEATCHECK_WRITE_CONTRACT=1 swift test --filter testMaximumRequestMatchesProxyContract
```

## Errors

| Status | Error code | Meaning | App shows |
| --- | --- | --- | --- |
| 200 (no questions) | — | Not enough grounded context | Need more context |
| 400, 413, 415, 422 | `invalid_request` / `too_large` / `unsupported_media_type` / `refused` | Malformed, wrong content type, too large, or declined | Need more context |
| 401, 403 | `unauthorized` / `missing_client_ip` | Missing/wrong app token or missing client IP | Update Meatcheck or add your own API key |
| 429 | `daily_limit_reached` | IP used its 1 free test today (`reset_at` in body) | Today's free test is used → Add your own API key |
| 429 | `demo_budget_reached` | Shared daily demo budget reached | Shared demo limit reached → Add your own API key |
| 429, 503 | `rate_limited` / `busy` | Burst limit or Claude busy (`retry-after`) | Busy, try again shortly (busy refunds daily slot) |
| 502 | `invalid_questions` | Questions failed the source check | Couldn't make valid questions |
| 500, other 502 | `not_configured` / `upstream_error` | Missing secrets or upstream error | Interrupted |
