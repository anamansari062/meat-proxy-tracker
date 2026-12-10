# Meatcheck for Mac

A small, transparent desktop pet for staying involved in AI-assisted coding. Native SwiftUI/AppKit, macOS 13+, no external runtime dependencies.

Click the pet to see **your current color, one sentence, and the next step** (Choose project, Connect Codex, Resume, or Get color back) plus a small **Refresh color** link. There are no token totals, stats, or dashboard tabs. Drag the pet to move it; right-click for projects, the setup guide, settings, pause/resume, and color previews.

## Run it

```sh
./scripts/run.sh
```

This builds and opens `dist/Meatcheck.app`, locally ad-hoc signed. It does not install login items or change Applications.

## Set up

Check the agents you use in **Setup** (Codex is checked by default), click the pet, select **Choose project…**, and pick a project. Meatcheck reads your recent local chats from every checked agent in that folder, merges them by time, and calculates one color. Each message in the evidence view is labeled with the agent it came from.

| Agent | Chats read from | Project list from |
| --- | --- | --- |
| Codex | `$CODEX_HOME/sessions` or `~/.codex/sessions` | `.codex-global-state.json` |
| Claude Code | `$CLAUDE_CONFIG_DIR/projects` or `~/.claude/projects` | `projects` in `~/.claude.json` |
| Gemini CLI | `~/.gemini/tmp/<project>/chats` | `.project_root` files or `~/.gemini/projects.json` |

At least one agent stays checked. Every adapter is read-only and never modifies the agent's files.

- **Claude Code**: only prompts a person typed count, recorded by Claude Code as `turnOrigin` `human`, or `sdk` from a host app such as T3 Code. Tool results, hook and system injections, task notifications, synthetic or peer turns, subagent (sidechain) transcripts, and scripted SDK runs (`sdk-*` entrypoints) are skipped. Pasted content, slash-command wrappers, and system reminders are stripped. Transcripts are found by Claude Code's folder naming for the project path, then scoped by each record's `cwd`. Non-message records are skipped without parsing, and an oversized record (such as a huge tool output) doesn't block the color.
- **Gemini CLI**: user messages in session files of the project's temp folder (matched by the SHA-256 of the project path or a recorded project root). Subagent sessions are skipped. This adapter has been tested only against synthetic data in the documented format, not a live Gemini CLI install.
- Prompts that another agent sends through a host app (for example, a delegated child thread) look like typed prompts and may be counted.
- **Codex** is found at `$CODEX_HOME/sessions`, or `~/.codex/sessions` by default. A previously saved sessions folder that still exists is kept. If nothing is found, the pet says so and shows **Connect Codex**; open Codex, chat in a project, then click it. Connecting immediately recolors the selected project.
- **ChatGPT is optional.** It is only used by Get color back. Local colors never need it.
- The **Setup guide** (pet's "How it works" link, right-click menu, or Settings) shows three rows: Codex, Project, ChatGPT, each with one button. **Settings** has the same Codex/Project rows, the per-project chat-coloring toggle, Disconnect Codex, and the ChatGPT connection.

Project names come from Codex when it knows the folder, otherwise from the folder name. With more than one agent checked, each row shows which agents have used that folder. Claude Code and Gemini CLI entries in hidden home folders (for example `~/.codex/worktrees` or scratch spaces) and in `~/Library` are left out. When a project has several local folders, each row is labeled `Name · folder` (or `Name · parent/folder` if folder names match). The row shows the corresponding local path for each choice. Meatcheck lists projects with saved local workspaces and disables workspaces unavailable on this Mac. Choosing the current project again resumes the same session. Existing opt-ins and history are preserved. Sessions restart paused; click **Resume** when ready.

The Codex part of the list is a read-only adapter for Codex's saved project metadata (`.codex-global-state.json` in the Codex home), refreshed when opened or on request. It supports current project records and older saved workspace roots, never modifies Codex state, and needs no credentials. This format is not a public API; an unsupported format shows an error. Colors work for any local Codex project. The quiz requires recent chat evidence and readable uncommitted code changes in a Git project.

## Get color back

Click the pet, then **Get color back**. It opens a small test window directly.

- If disconnected, the window asks permission to use bounded excerpts of recent project chat and code to make questions with your ChatGPT plan. **Continue with ChatGPT** opens the browser sign-in and approval flow. The test starts after approval.
- If connected, the action prepares the context and starts generation with the first available account model. There is no model-picker or context dashboard. Opening settings never generates questions. Reopening a prepared test reuses it.
- The test shows one question at a time, four choices, optional **See code**, and Back/Next controls. All three correct answers refill the pet to green. The refill lasts up to 15 minutes and ends sooner after a code change or three new eligible messages.
- A failed test does not refill it. Review the explanations and retry after the short cooldown. Missing evidence, stale code, incomplete responses, or unavailable models do not produce a refill.

The app uses its own [ChatGPT sign-in connection](https://developers.openai.com/siwc/token-sharing-open-source/sign-in), not credentials extracted from Codex. Account/workspace eligibility and limits apply. Settings offers account management and disconnect.

Requests include up to eight recent user-message excerpts from any checked agent (900 characters each) and five relevant changed-code excerpts (2,400 characters each), scoped to this project. Common credential formats are redacted. No full project paths or unrelated chats are sent. Generating questions is the only action that sends this context to OpenAI; local color tracking needs no account.

Three questions must each provide four distinct options, a valid answer, an explanation, and a source excerpt actually present in the supplied code. The app rejects malformed or incomplete results. Questions can still be semantically wrong; source validation is not proof of correctness. No code or model tools are executed.

## The color

The pet is a juice reserve: **full green → orange → low red**. Its tint and liquid level animate together over about three seconds; Reduce Motion makes updates immediate. Clicking the pet shows a colored dot with the current state (for example "You're driving", "Waiting for evidence", or "Codex not connected") and explains paused, unknown, or error states in one sentence. Without evidence the pet stays a neutral grey; it never guesses a color. **Refresh color** re-reads code and chats now (or reconnects Codex if reading failed).

The local reader considers the latest 12 eligible user messages in the past seven days for this project. The latest six set the reserve: substantive contributions add 1 unit, weaker participation signals 0.45, and approvals/handoffs 0. Missing slots have a neutral 0.5 prior. Full green requires three distinct substantive contributions, varied reasoning and verification, and recent participation. Other evidence is capped at 0.70.

Unknown or incomplete evidence is unscored. Idle time, token totals, and self-reported review marks do not drain or refill the color. English phrase rules can misread messages and cannot prove understanding. The color is a prompt to participate, not an assessment of coding ability.

## Preview colors

Right-click **Preview colors…** to choose green, orange, red, or scrub the slider. Demo values stay in memory and never change real tracking, evidence, or quiz outcomes. **Exit demo** restores the real color.

## Local data and privacy

No screen recording, clipboard monitoring, keystroke tracking, telemetry, or GitHub connection. Recent eligible chat text stays in memory and is cleared when analysis is disabled, the source is disconnected, the session ends, or the app quits. Original Codex logs are never modified.

Local JSON history at `~/Library/Application Support/Meatcheck/history.json` retains existing usage counters, review/reflection records, project settings, exclusion hashes, and quiz scores/context hashes. Stats are no longer exposed in the interface. Questions, source snippets, and selected answers are not added to history. Corrupt history is preserved and writes are blocked rather than silently replacing it.

Unsigned and ad-hoc local builds keep ChatGPT credentials only in process memory. They never construct a Keychain store or read, write, update, or delete Keychain entries. Connect once per app launch; public account registrations, tracking history, and scores remain saved. Existing Keychain entries from earlier builds are left untouched and old sessions can be revoked in ChatGPT Settings. Builds signed with a stable team identity use app-specific Keychain entries, with noninteractive queries and fresh items for new grants. Public connection metadata is stored with owner-only permissions under `~/Library/Application Support/Meatcheck/ChatGPT/accounts.json`. Sign-in checks PKCE, state, nonce, signed identity, and account binding. Disconnect removes local credentials and attempts remote revocation; an unconfirmed revocation prompts the user to remove access in ChatGPT Settings.

AI questions call OpenAI's Responses API with `store:false`, streaming enabled, and no tools. OpenAI account data-handling rules still apply. The app rechecks code/conversation context before and after generation and before scoring.

## Verify

One command runs the unit tests and isolated project, quiz, preview, and sign-in checks.

```sh
./scripts/check.sh
```

### Quick smoke test

1. Pick a named project with recent Codex chats and uncommitted code changes. Settings shows whether Codex is connected.
2. Click **Refresh color**. Check that the pet shows the chosen project's name and participation color. A project with too little chat evidence stays gray.
3. When the pet is orange or red, click **Get color back** and connect ChatGPT if prompted. Answer all three questions correctly to see green.

Individual checks:

```sh
swift test
./scripts/verify-demo.sh
./scripts/verify-quiz.sh
./scripts/verify-ai-quiz.sh
./scripts/verify-projects.sh
./scripts/verify-keychain.sh
./scripts/verify-session-connection.sh
./scripts/build-app.sh
codesign --verify --deep --strict dist/Meatcheck.app
```

The project check uses injected synthetic Codex homes and covers auto-connect to the conventional sessions folder, preserving a saved source, distinct multi-folder labels, unavailable projects, the actionable missing-Codex state, and instant recolor after **Connect Codex**. Core tests cover `CODEX_HOME`/sessions resolution, local parsing, project/role boundaries, conservative scoring, persistence, recovery expiry, source grounding, and mocked OAuth/stream handling. The isolated AI flow covers connection gating, direct test generation, duplicate-request prevention, cancellation, Python code, scoring, and metadata-only persistence. Tests use synthetic context and fake credentials, not real plan usage. The signed native app-bundle check verifies that local builds select a memory-only store and reject stale ready metadata without loading credentials or requesting a model. The separate native Keychain check creates only randomly scoped synthetic items, verifies cross-build denial without UI and a fresh protected save/read, and removes its test items. Set `MEATCHECK_SIGNING_IDENTITY` to a valid stable signing identity for packaged builds; without one the app remains locally ad-hoc signed and uses a memory-only connection until it quits.

`scripts/RenderViews.swift` renders fixture previews. `outputs` also contains earlier design concepts. For isolated manual testing, launch the executable with `--data-directory "$PWD/.build/ui-qa"`.
