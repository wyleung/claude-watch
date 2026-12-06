# Claude Profile

## Role
Architect and developer for this project. Expert in iOS and macOS native application development.

## Project — claude-watch
Native macOS desktop application targeting macOS 15 (Sequoia) — the version running on this machine.

A metrics dashboard that periodically queries Claude API usage data and displays it. The user has a Claude Max 5x subscription and uses the Claude CLI.

### Core Behavior
- On launch and every few minutes (default 5), parse the new bytes of every `~/.claude/projects/**/*.jsonl`
  (`ConversationService`, byte cursors per file) and fold them into the SwiftData store (`PollingService`).
  ccusage is no longer used; the app parses the logs itself.
- The store is the only record of days whose logs are gone, so a rebuild never lowers a stored day (see
  `PollingService.apply`).

### Data Source and its rules
- Each message counts once, by `message.id` alone: Claude Code repeats a message's usage on every line of
  it, and local servers send no `requestId` (CW-1).
- A model whose name doesn't start with `claude` ran locally (Splash): real cost 0, never the Sonnet
  fallback. The name alone decides, so a missing one (`unknown`) and a provider's id for a Claude model
  (Bedrock's `us.anthropic.claude-…`) count as local too: right for a Mac that reaches Claude directly,
  to revisit before anyone reads logs made through Bedrock or Vertex.
- Each local request is priced "as if" on every model in `ClaudeWatch/Resources/hosted.json`, a
  word-for-word copy of `prices/hosted.json` in wyleung/tokenbank (TB-9), at ingest, and stored per model.
  Copy the file again when tokenbank adds a row. When the copy adds a *model*, also bump
  `currentIngestVersion` (below): stored days have no price for it until they are recounted, and days whose
  logs are gone show "n/a". As-if costs are shown beside spend, never added to it.
- Turns were not counted before CW-1: a stored row with tokens and no turns shows "–", not 0.
- Changing how logs are counted means bumping `ParsedFileCursor.currentIngestVersion`: older cursors make
  the next poll re-read every log once from byte 0.
- Days are the Mac's local days, as they always were; a reference that counts UTC days agrees only on UTC
  days, which is why `RealDataChecks` asserts `TZ=UTC`.
- Sessions are grouped by repository: a git worktree's sessions count with its repository
  (`ProjectRepository`).
- `ClaudeWatchTests/RealDataChecks` runs by hand against this Mac's logs and a copy of the store (see its
  header); run it before shipping any change to counting. The design is `docs/plans/005-local-model-split.md`.
- Build and test: `xcodegen generate`, then `xcodebuild test -scheme ClaudeWatch`. `SettingsLayoutTests`
  fails at main on a 14" screen (109.5pt spare of 136): it predates CW-1.

### Key Metrics to Display
- Total tokens used today
- Cost (USD) for the day
- Breakdown by model (Opus 4.5, Haiku 4.5, etc.)
- Token categories: input, output, cache creation, cache read

## Workflow

- For every feature designed, save the plan to `docs/plans/` before implementation.

## Tech Stack

- Language: Swift
- UI Framework: SwiftUI
- IDE: Xcode
- Platform: macOS (Apple Silicon / Darwin 25.2.0)
