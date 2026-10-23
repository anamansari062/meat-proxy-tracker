# Meatcheck for Mac

A small, transparent desktop pet for staying involved in AI-assisted coding. Native SwiftUI/AppKit, macOS 13+, no accounts or external dependencies. The 120 × 132 point floating window shows the character and a status dot. Click for usage and **Why this color?**, drag to move, or right-click for controls.

## Run it

Build with Xcode or its Command Line Tools, then open `dist/Meatcheck.app`:

```sh
./scripts/run.sh
```

The app is locally ad-hoc signed, not a notarized distribution release. It runs from this project without changing Applications or login items.

1. Start a project session and choose a Git project.
2. Connect your local Codex sessions folder, normally `~/.codex/sessions`. Numeric usage starts from connection/resume; old token totals are not imported.
3. Open **Why this color? → Chat evidence** and enable **Analyze this project locally**. This is a separate, per-project choice, off by default. It imports recent conversation evidence immediately, including while paused when you explicitly enable or refresh it.
4. Inspect the messages and explanations behind the color. **Exclude message** removes a misread message from the evidence window; only its hash is saved. Exclusions can be restored.
5. Review current Git changes or record a thinking check when useful. These remain separate evidence and do not change the pet’s body color.

The body has six states. Its gentle breathing respects Reduce Motion. The small status dot is separate: gray when paused/inactive, green while capturing, yellow for a pending check, orange for a source/storage error. The menu bar brain icon shows/hides the pet. Full evidence views open only when requested.

## What determines the color

The local reader looks at the latest **12 eligible user messages in the past 7 days**, across Codex chats started in this project or a subdirectory. English phrase rules look for hypotheses, how/why questions, constraints, reasoned decisions, challenges/corrections, and verification or edge cases. Messages without a match are shown without treating them as negative evidence.

| Color | Label | Rule |
| --- | --- | --- |
| Mint | You’re driving | At least two messages show participation; at least three signal types appear, including a hypothesis, reasoned decision, challenge, or verification. |
| Honey | Some thinking signals | At least two eligible messages, with some participation signals, but the mint threshold is not met. |
| Coral | Quick approvals | The latest four or more eligible messages in a row are exact brief approvals after assistant replies, such as “yes” or “go ahead.” |
| Pale blue | Getting context | Analysis is off, missing, incomplete, or has insufficient evidence. |
| Blue-gray | Taking a breather | Capture is paused. The evidence view can still show the last analyzed result. |
| Lavender | Ready when you are | No active project session. |

Token totals, elapsed time, Git changes, and review marks never determine these colors. A large AI request or a quiet work session does not make the pet coral. A few brief approvals are normal. Missing evidence stays neutral.

These are inspectable heuristics, not a validated thinking score or proof of understanding, authorship, or code quality. English rules can misread prose; pasted AI text can look human. Quoted Markdown and fenced code are excluded, but there is no reliable way to infer who authored arbitrary prose. Non-English conversations and work outside Codex may be missed. The app does not evaluate the correctness of explanations or tests. You can inspect the evidence, exclude messages, or turn analysis off.

## Local data and scope

**No network calls, accounts, telemetry, screen recording, accessibility permission, clipboard monitoring, or keystroke tracking. GitHub is disconnected and deferred to a later version.**

- Chat analysis reads local session JSONL incrementally about every 30 seconds while running. It checks project metadata first and skips unrelated sessions and helper/subagent sessions. Only user text is classified. Assistant replies establish context for brief approvals; their prose, tool output, reasoning records, system/developer instructions, and known injected context wrappers are excluded from the evidence.
- Recent eligible user text is held in bounded memory only. Turning analysis off, disconnecting the source, ending the project session, or quitting clears it. Chat excerpts, classifications, and assistant text are never copied to app history. Original Codex files are never modified.
- The parser accepts `session_meta`, user `response_item/message` records, older `event_msg/user_message`, turn/context records, and public assistant reply markers. Duplicate event/response messages are deduplicated. Reads are bounded; incomplete or damaged scans stay neutral. This is a local file adapter, not a guaranteed public API. Archived/deleted chats and sessions that started outside the selected project are not imported.
- Numeric usage reads new `event_msg/token_count` cumulative counters and `task_started` events. Input already includes cached input; output already includes reasoning output. Those subsets are not added twice. Resets become a baseline. Pause/resume attribution of in-flight requests is approximate.
- Git review covers staged, unstaged, and untracked changes compared with HEAD. A review stores a content fingerprint; any edit invalidates it. Confirming rechecks the version. The first 200 files are shown, large previews are truncated, and symlinks are read as links. Committed changes are outside current review coverage. No AI attribution is claimed for individual lines.
- Thinking checks are optional, self-reported notes. Quiet reminders default to about 20 minutes with changes present and wait when chat evidence already shows varied participation. The timer measures running-session time, not active reading or thought.
- Pause stops background capture and refresh. Explicit Refresh or review confirmation still reads the relevant local source. The app pauses on sleep/quit and restores open sessions paused.

History uses an atomic JSON file with owner-only permissions:

```text
~/Library/Application Support/Meatcheck/history.json
```

It saves project paths, usage totals, review fingerprints/timestamps, deliberately saved reflection notes, project opt-ins, and excluded-message hashes. It is local and unencrypted. Existing history migrates with chat analysis disabled. Corrupt history is preserved and writes are blocked rather than silently replacing it. Settings can open the folder.

## Build and verify

```sh
swift test
./scripts/build-app.sh
codesign --verify --deep --strict dist/Meatcheck.app
```

Core tests cover project/role/subagent boundaries, injected context, phrase rules, conservative color thresholds, approval context across turns, deduplication, partial records, exclusions, retention, damaged/replaced files, history migration, token accounting, review invalidation, reminders, and real Git repositories. Native smoke verification covers the compact transparent panel, review/reflection persistence, chat opt-in/exclusion, and paused restoration.

For isolated testing:

```sh
dist/Meatcheck.app/Contents/MacOS/Meatcheck --data-directory "$PWD/.build/ui-qa"
```

`Sources/Meatcheck` contains the floating panel and interface; `Sources/MeatcheckCore` contains local readers, evidence rules, Git snapshots, and persistence. `scripts/RenderViews.swift` renders synthetic fixture views without capturing the desktop. `outputs` contains previews and earlier design concepts.
