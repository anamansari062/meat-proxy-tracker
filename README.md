# Meatcheck for Mac

A small, transparent desktop pet for staying involved in AI-assisted coding. Native SwiftUI/AppKit, macOS 13+, no external runtime dependencies.

Click the pet to see **your current color, one sentence, and the next step** (usually nothing, or Get color back) plus a small **Refresh color** link. There are no token totals, stats, or dashboard tabs. Drag the pet to move it; right-click to follow or pin a project, open the setup guide or settings, pause/resume, and preview colors.

## Install

Needs macOS 13 or later (Apple silicon or Intel).

1. Download `Meatcheck-<version>.dmg` from the [latest release](https://github.com/anamansari062/meat-proxy-tracker/releases/latest).
2. Open the DMG and drag **Meatcheck** into **Applications**.
3. Open Meatcheck from Applications. It isn't notarized by Apple yet, so macOS blocks the first launch:
   - **macOS 15 or later:** click **Done** on the warning, open **System Settings → Privacy & Security**, scroll down to "Meatcheck was blocked…", click **Open Anyway**, and confirm.
   - **macOS 13–14:** right-click (or Control-click) Meatcheck in Applications, choose **Open**, then **Open** again.

   Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/Meatcheck.app`
4. The pet appears on your desktop; there's no Dock icon. Right-click it for the menu. To quit, right-click → **Quit Meatcheck**.

The color works right away with Codex, Claude Code, or Gemini CLI chats on this Mac. **Get color back** quizzes need your own Claude API key ([console.anthropic.com](https://console.anthropic.com/settings/keys)), added in Settings.

To update, download the new DMG and replace the app in Applications. macOS may ask once more to allow Keychain access for the API key.

## Run from source

```sh
./scripts/run.sh
```

This builds and opens `dist/Meatcheck.app`, locally ad-hoc signed. It does not install login items or change Applications.

## Set up

There is nothing to set up or connect. Meatcheck finds every supported agent on the Mac, follows the project you last chatted in with any of them, and starts tracking right away. It reads your recent local chats from every agent in that folder, merges them by time, and calculates one color. Each message in the evidence view is labeled with the agent it came from.

| Agent | Chats read from | Project list from |
| --- | --- | --- |
| Codex | `$CODEX_HOME/sessions` or `~/.codex/sessions` | `.codex-global-state.json` |
| Claude Code | `$CLAUDE_CONFIG_DIR/projects` or `~/.claude/projects` | `projects` in `~/.claude.json` |
| Gemini CLI | `~/.gemini/tmp/<project>/chats` | `.project_root` files or `~/.gemini/projects.json` |

Every agent whose folder exists is read; one installed later is picked up within about 30 seconds. Every adapter is read-only and never modifies the agent's files.

**Following the latest project.** About every 30 seconds Meatcheck checks file dates in the folders above, opens a small slice of the few newest transcripts to learn their working folder, and switches to that project. A chat in a subfolder maps to the saved project containing it, else to its Git repository. Chats in the agents' own folders (such as `~/.codex/worktrees`), in hidden scratch folders that aren't Git repositories, in `~/Library`, older than a week, or from subagents are ignored. A paused pet doesn't switch. Returning to a project picks its earlier session back up. **Pin a project…** (right-click, or "Pin a project" on the pet) chooses one by hand and stops following; **Follow latest project** turns it back on. Gemini CLI folders are named by a hash of the path, so they can only be followed when Gemini CLI recorded the project root.

- **Claude Code**: only prompts a person typed count, recorded by Claude Code as `turnOrigin` `human`, or `sdk` from a host app such as T3 Code. Tool results, hook and system injections, task notifications, synthetic or peer turns, subagent (sidechain) transcripts, and scripted SDK runs (`sdk-*` entrypoints) are skipped. Pasted content, slash-command wrappers, and system reminders are stripped. Transcripts are found by Claude Code's folder naming for the project path, then scoped by each record's `cwd`. Non-message records are skipped without parsing, and an oversized record (such as a huge tool output) doesn't block the color.
- **Gemini CLI**: user messages in session files of the project's temp folder (matched by the SHA-256 of the project path or a recorded project root). Subagent sessions are skipped. This adapter has been tested only against synthetic data in the documented format, not a live Gemini CLI install.
- Prompts that another agent sends through a host app (for example, a delegated child thread) look like typed prompts and may be counted.
- **Codex** is found at `$CODEX_HOME/sessions`, or `~/.codex/sessions` by default. A previously saved sessions folder that still exists is kept. If nothing is found yet, Codex is simply not used until its sessions folder appears.
- **No account is needed.** Local colors never leave the Mac. Meatcheck runs no servers. Its only network request is Get color back, which goes straight to Anthropic with your own API key, and only after you allow it.
- The **Setup guide** (pet's "How it works" link, right-click menu, or Settings) shows which agents were found and which project is tracked. **Settings** has the same rows, the per-project chat-coloring toggle, and the **Get color back** sharing toggle.

The project list combines the agents' saved project lists with every folder you chatted in during the past week (so folders no agent saved, such as T3 Code projects, still appear), most recently used first. Inside hidden home folders like `~/.t3/scratch`, only Git repositories are listed; the agents' own folders (`~/.codex`, `~/.claude`, `~/.gemini`, including Codex worktrees) never are. Project names come from Codex when it knows the folder, otherwise from the folder name. With more than one agent found, each row in the project list shows which agents have used that folder. When a project has several local folders, each row is labeled `Name · folder` (or `Name · parent/folder` if folder names match). The row shows the corresponding local path for each choice. Meatcheck lists projects with saved local workspaces and disables workspaces unavailable on this Mac. Choosing the current project again resumes the same session. Existing opt-ins and history are preserved. Tracking resumes on launch and after the Mac wakes; Pause from the right-click menu stays paused until you resume.

The Codex part of the list is a read-only adapter for Codex's saved project metadata (`.codex-global-state.json` in the Codex home), refreshed when opened or on request. It supports current project records and older saved workspace roots, never modifies Codex state, and needs no credentials. This format is not a public API; an unsupported format shows an error. Colors work for any local Codex project. The quiz requires recent chat evidence and readable uncommitted code changes in a Git project.

## Get color back

Click the pet, then **Get color back**. It opens a small test window directly.

- Tests use **your own Claude API key**, added once in **Settings**. Without one, Get color back explains what's needed and sends nothing.
- The first time, the window asks permission to send bounded excerpts of recent project chat and code to Anthropic. **Allow and start test** saves that choice and starts the test. You can turn it off any time in Settings; turning it off cancels any test in progress.
- Once allowed, the action prepares the context and starts generation. There is no model picker or context dashboard. Opening settings never generates questions. Reopening a prepared test reuses it.
- The test shows one question at a time, four choices, optional **See code**, and Back/Next controls. All three correct answers refill the pet to green. The refill lasts up to 15 minutes and ends sooner after a code change or three new eligible messages.
- A failed test does not refill it. Review the explanations and retry after the short cooldown. Missing evidence, stale code, incomplete responses, or unavailable models do not produce a refill.

### Questions fit the kind of project

The test focuses on what matters for the project:

| Project type | Questions focus on |
| --- | --- |
| **Production app** (full-stack or backend app for real users) | Security (auth and access checks, input validation, secrets), scaling (work per request, unbounded queries, races) and failure handling (errors, retries, timeouts, data integrity) |
| **Research** (experiments, notebooks, analysis, models) | What is actually computed, assumptions, data splits and leakage, reproducibility, and how results change with inputs |
| **Quick app** (vibe-coded app, prototype, demo) | Main features and how they behave, plus easy-to-ship security mistakes |

Meatcheck guesses the type on this Mac from file names (for example a Dockerfile, deploy config, migrations or auth code point to a production app; notebooks, experiment folders or LaTeX point to research) and words in recent chats. Anything without strong signals counts as a quick app. The type and focus show under the project name in the test window; click it to see why it was chosen or to pick another type for this project. A hand-picked type is saved per project, and an unanswered test is remade with the new focus. Focus never loosens grounding: every answer must still come from the supplied code. Only the type name (`production`, `research` or `prototype`) is added to the request; the file list used to guess it stays on the Mac.

Questions come directly from Anthropic's API (`claude-sonnet-5-5`), called from this Mac with your own Claude API key. Meatcheck has no server in between, so there is no daily limit; usage is billed to your Anthropic account. The prompt, output schema, and request sizes are fixed by the app.

Requests include the project name, the project type, up to eight recent user-message excerpts from any agent (900 characters each), and five relevant changed-code excerpts (2,400 characters each), scoped to this project. Common credential formats are redacted. No full project paths or unrelated chats are sent. Generating questions is the only action that sends this context off the Mac; Anthropic's API data-handling rules apply to it.

Three questions must each provide four distinct options, a valid answer, an explanation, and a source excerpt actually present in the supplied code. The app checks this and reject malformed or incomplete results. Questions can still be semantically wrong; source validation is not proof of correctness. No code or model tools are executed.

## The color

The pet is a juice reserve: **full green → orange → low red**. Its tint and liquid level animate together over about three seconds; Reduce Motion makes updates immediate. Clicking the pet shows a colored dot with the current state (for example "You're driving", "Waiting for evidence", or "No agent chats found") and explains paused, unknown, or error states in one sentence. Without evidence the pet stays a neutral grey; it never guesses a color. **Refresh color** re-reads code and chats now (or looks for agent folders again if reading failed).

The local reader considers the latest 12 eligible user messages in the past seven days for this project. The latest six set the reserve: substantive contributions add 1 unit, weaker participation signals 0.45, and approvals/handoffs 0. Missing slots have a neutral 0.5 prior. Full green requires three distinct substantive contributions, varied reasoning and verification, and recent participation. Other evidence is capped at 0.70.

Unknown or incomplete evidence is unscored. Idle time, token totals, and self-reported review marks do not drain or refill the color. English phrase rules can misread messages and cannot prove understanding. The color is a prompt to participate, not an assessment of coding ability.

## Preview colors

Right-click **Preview colors…** to choose green, orange, red, or scrub the slider. Demo values stay in memory and never change real tracking, evidence, or quiz outcomes. **Exit demo** restores the real color.

## Local data and privacy

No screen recording, clipboard monitoring, keystroke tracking, telemetry, or GitHub connection. Recent eligible chat text stays in memory and is cleared when analysis is disabled, the source is disconnected, the session ends, or the app quits. Original Codex logs are never modified.

Local JSON history at `~/Library/Application Support/Meatcheck/history.json` retains existing usage counters, review/reflection records, project settings, exclusion hashes, and quiz scores/context hashes. Stats are no longer exposed in the interface. Questions, source snippets, and selected answers are not added to history. Corrupt history is preserved and writes are blocked rather than silently replacing it.

The app ships no AI credentials. If you optionally add your own Claude API key in Settings, it is stored encrypted in the macOS login Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), never written to `history.json`, and sent only to `https://api.anthropic.com/v1/messages`. It rechecks code/conversation context before and after generation and before scoring.

## Verify

One command runs the unit tests, the isolated project, quiz, and preview checks, and the typecheck and tests of the unused `proxy/` service (needs Node.js).

```sh
./scripts/check.sh
```

### Quick smoke test

1. Pick a named project with recent Codex chats and uncommitted code changes. Settings shows whether Codex is connected.
2. Click **Refresh color**. Check that the pet shows the chosen project's name and participation color. A project with too little chat evidence stays gray.
3. When the pet is orange or red, click **Get color back** and allow sharing if asked (add your Claude API key in Settings first). Answer all three questions correctly to see green.

Individual checks:

```sh
swift test
./scripts/verify-demo.sh
./scripts/verify-quiz.sh
./scripts/verify-ai-quiz.sh
./scripts/verify-projects.sh
(cd proxy && npm ci && npm run typecheck && npm test)
./scripts/build-app.sh
codesign --verify --deep --strict dist/Meatcheck.app
```

The project check uses injected synthetic Codex and Claude Code homes and covers auto-detecting agents, preserving a saved source, distinct multi-folder labels, unavailable projects, the missing-chats state, automatic recolor when chats appear, and following the latest project (switching both ways, session reuse, throttling, pause, pin/unpin). The fixture scripts pass `--agent-home` so they never read real agent folders. Core tests cover `CODEX_HOME`/sessions resolution, local parsing, project/role boundaries, conservative scoring, persistence, recovery expiry, source grounding, and the Anthropic client (request shape, status handling, HTTPS-only key sending) against a stubbed network. A shared fixture, written by the Swift tests at the largest allowed request size, is replayed by the service's tests so the app and service limits can't drift apart. The isolated AI flow covers needing a key (no key, no request), the key never reaching history and being removable, the sharing consent gate, revoking consent, direct test generation, duplicate-request prevention, cancellation, a busy Anthropic response, Python code, scoring, and metadata-only persistence. Tests use synthetic context and a fake Anthropic; none call Claude. Set `MEATCHECK_SIGNING_IDENTITY` to a valid stable signing identity for packaged builds; without one the app is locally ad-hoc signed.

## Release

```sh
./scripts/check.sh
./scripts/release.sh 0.9.0
gh release create v0.9.0 dist/Meatcheck-0.9.0.dmg --title "Meatcheck 0.9.0" --notes-file <notes>
```

`release.sh` builds a universal app (Apple silicon + Intel) and wraps it in `dist/Meatcheck-<version>.dmg` with an Applications shortcut, plus a SHA-256 file. The build number defaults to the commit count. Releases are ad-hoc signed until a Developer ID is set up; set `MEATCHECK_SIGNING_IDENTITY` and notarize with `xcrun notarytool` to remove the first-launch warning.

`scripts/RenderViews.swift` renders fixture previews. `outputs` also contains earlier design concepts. For isolated manual testing, launch the executable with `--data-directory "$PWD/.build/ui-qa"`; add `--agent-home <folder>` to read agent chats from a stand-in home folder instead of yours.
