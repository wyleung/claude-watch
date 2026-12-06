# Plan 005 — Local models apart from Claude, priced "as if" hosted (CW-1)

Written at review, after the implementation: the repository's rule is a plan before the work,
and this one came late. It records what was built and why, for the next change to counting.

## Goal

Some sessions run on local models served on this Mac (Splash), not on Claude. Before this
change the app counted them wrongly twice over:

- **Counted per line.** Claude Code writes a message as several lines and repeats its usage on
  each. The old de-duplication key was `message.id:requestId`, and local servers send no
  request id, so a local message's lines were never de-duplicated.
- **Priced as spend.** A model the price table didn't know fell back to Sonnet's rates, so
  local work, which costs nothing, showed as real dollars.

Wanted: local work shown with its tokens, priced "as if" on a hosted model the person picks,
as an estimate beside spend and never added to it; Claude against local per day and per
session (turns, output, tokens except cache reads, cache reads); sessions grouped by
repository and named by their session name.

## Counting rules

- **One message, once:** the key is `message.id` alone. Across this Mac's logs, no Claude
  message id carries two request ids, so Claude's totals don't move.
- **Local by name:** a model whose name doesn't start with `claude` is local, so its cost is 0.
  A missing name (`unknown`) and a provider's id for a Claude model are local too.
- **Turns:** one per message, per model, per session and per day.
- **Subagents** carry their parent's session id, so they count in it. A subagent's own
  `custom-title` doesn't rename its parent.

## Pricing "as if"

- `Resources/hosted.json` is a word-for-word copy of tokenbank's `prices/hosted.json` (TB-9).
  Rows are dated (`validFrom`) and never changed; a new price is a new row.
- Each local request is priced at ingest on *every* model in the table, using the row valid on
  its day. The long-prompt tier (`above`) applies per request, when its whole prompt (input,
  cache write, cache read) is past `promptTokens`.
- Fresh input (input plus cache write) is priced as a 5-minute cache write where the model has
  that price, otherwise as input. Cached input is priced as a cache read. This is the source's
  own formula.
- Results are stored per model id, so the reference picker (detail window's toolbar, default
  Sonnet 5.5) switches without re-reading anything. A model the table gains later has no
  stored price: bump the ingest version with the copy, and days whose logs are gone show "n/a".

## Storage (SwiftData, lightweight migration, every new field defaulted)

- `ModelUsage`: `turns`, `asIfCosts`.
- `SessionUsage`: `projectFolder`, `title`, `turns`, `localTurns`, `localInputTokens`,
  `localOutputTokens`, `localCacheCreationTokens`, `localCacheReadTokens`, `asIfCosts`. Claude's
  part of a session is its totals less its local part.
- `ParsedFileCursor.ingestVersion`, read as 0 on a store from before.
- Backups carry the new fields as optionals, so a backup from before still restores.

## The recount on upgrade

`ParsedFileCursor.currentIngestVersion` is 1. A cursor below it makes the next poll a full
parse: every log is re-read from byte 0 **with no cursors** (passing the old ones would read
nothing and leave the next pass to double the store). Afterwards every cursor carries the
current version, and polls are incremental again.

A rebuild never lowers a stored day: logs get removed, and then the store is the only record.
There is one exception, because the over-count being corrected made those days too high. A day
may come out lower only when both hold:

1. it has a local row counted per line (local, with `turns == 0`, so stored before this change);
2. its recounted Claude part is at least what was stored, so the logs still hold all of
   Claude's work and what the recount removes is the over-count alone.

A day whose Claude logs are partly gone is kept as stored, local over-count included. A stored
row with tokens and no turns shows turns as "–", not 0.

## Display

- **Popover:** a grid of "Claude : local" for today and the last 7 days, plus the local part as
  if on the reference model (`~$`). Cells stay on one line at 280pt.
- **Day card:** the same grid for the day, the estimate beside spend, and the price table's read date.
- **Sessions:** grouped by repository (`ProjectRepository`):
  - a `.git` folder is a repository, and a worktree's `.git` file names its repository;
  - a worktree removed since, or recorded on another Mac, is matched by name to a sibling
    (`shop-ult16`, `shop-worktrees/w1`, `shop/.claude/worktrees/w1`) that is a repository on
    disk or a directory other sessions ran in;
  - never to a parent: a name can't tell `~/code` from a repository.

  Each session keeps its row, with a Claude line, a local line, and the estimate beside spend.
- Days are local days, as they always were.

## Verification

- Unit tests: `LocalModelTests`, `ProjectRepositoryTests`.
- `RealDataChecks`, run by hand:
  - the app's split of the real logs against an independent count, on whole UTC days, with
    `TZ=UTC`;
  - the upgrade on a `sqlite3 .backup` copy of the real store: no day lost, Claude's part never
    lower, local work no longer spend, a second pass moving nothing, and the views rendered off
    screen.

## Not in this change

- The split in CSV and XLSX export (CW-2).
