# Meatcheck question service

A Cloudflare Worker that turns the app's bounded project excerpts into three Get color back questions using Claude. It holds the Anthropic API key so the app never ships one and users never sign in.

- `POST /v1/quiz`: the app's request (`project`, `user_messages`, `code`), returns `{ "quiz": …, "model": … }`.
- `GET /health`: returns `ok`.

The service fixes the prompt, output schema, and model (`claude-opus-5-5`, medium effort, structured output). It rejects requests over the app's own size limits, checks each question's source excerpt against the code it was sent, and limits each IP address to 6 generations a minute. It logs no request or response content.

## Deploy

Needs Node.js and the [Wrangler CLI](https://developers.cloudflare.com/workers/wrangler/) (`npm i -g wrangler`, or prefix commands with `npx`).

```sh
cd proxy
npm ci
wrangler login
wrangler secret put ANTHROPIC_API_KEY          # paste the key when prompted
openssl rand -hex 24 | wrangler secret put APP_TOKEN
npm run deploy
```

`wrangler deploy` prints the address, for example `https://meatcheck-quiz.<account>.workers.dev`. Build the app against it with the same token:

```sh
MEATCHECK_QUIZ_URL=https://meatcheck-quiz.<account>.workers.dev/v1/quiz \
MEATCHECK_QUIZ_TOKEN=<the APP_TOKEN value> \
./scripts/build-app.sh
```

Keep the token somewhere private (a password manager); Wrangler can't show a secret again. To rotate it, put a new `APP_TOKEN` and rebuild the app. `APP_TOKEN` is optional: without it the service accepts any caller, still subject to the rate limit.

Never commit the key or token. `.dev.vars` is ignored by Git.

## Run locally

```sh
cd proxy
printf 'ANTHROPIC_API_KEY=%s\n' "<key>" > .dev.vars   # optional: add APP_TOKEN=…
npm run dev
```

Then launch the app with `MEATCHECK_QUIZ_URL=http://127.0.0.1:8787/v1/quiz` (and `MEATCHECK_QUIZ_TOKEN` if you set one). Local runs call Claude and are billed.

## Test

```sh
npm run typecheck
npm test
```

The tests use a fake generator and never call Claude. One test replays `test/fixtures/app-request.json`, the largest request the Swift app can build. Regenerate it after changing the app's limits:

```sh
MEATCHECK_WRITE_CONTRACT=1 swift test --filter testMaximumRequestMatchesProxyContract
```

## Cost and abuse

Each generation is one Claude Opus 5.5 request with up to about 22,000 characters of input. As a rough estimate, expect around $0.10 or less per test; check current pricing.

The app token is embedded in the app, so anyone with a copy can extract it. It stops casual use of the address, not a determined caller. The real limits are the per-IP rate limit, the fixed prompt and schema, and the input caps. Also set a monthly spend limit for the key's workspace in the Anthropic Console.

## Errors

| Status | Meaning | App shows |
| --- | --- | --- |
| 200 with no questions | Not enough grounded context | Need more context |
| 400, 413, 422 | Malformed, too large, or declined | Need more context |
| 401 | Missing or wrong app token | Can't reach the question service |
| 429, 503 | Rate limited or Claude busy (`retry-after`) | Busy, try again shortly |
| 502 `invalid_questions` | Questions failed the source check | Couldn't make valid questions |
| 500 `not_configured`, other 502 | Missing key or upstream error | Interrupted |
