# Issue tracker: beads

Issues and specs for this repo live in beads (`bd` CLI, local Dolt DB under `.beads/`). Run `bd prime` for full workflow context.

## Conventions

- **Create an issue**: `bd create "title" -d "body" -t task|bug|feature|epic -l label,label`. Long bodies: `bd create "title" --body-file -` with a heredoc. Use `--silent` to get only the ID.
- **Read an issue**: `bd show <id> --json`.
- **List issues**: `bd list --json`, filter with `-l <label>` (AND), `--label-any`, `-s open,in_progress`.
- **Parent / child**: `bd create --parent <id> ...`; list children with `bd children <id>`.
- **Blocking**: `bd dep <blocker-id> --blocks <blocked-id>` (or `bd dep add <blocked> <blocker>`). A ticket is startable when it has no open blockers: `bd ready --json` / `bd list --ready`.
- **Comment**: `bd comment <id> "..."`.
- **Apply / remove labels**: `bd label add <id> <label>` / `bd label remove <id> <label>` (or `bd update <id> --add-label/--remove-label`).
- **Close**: `bd comment <id> "<explanation>"`, then `bd close <id>`.
- IDs look like `quartermaster-a3f2dd`.

## Pull requests as a triage surface

**PRs as a request surface: no.** _(Set to `yes` if this repo treats external PRs as feature requests; `/triage` reads this flag.)_

## When a skill says "publish to the issue tracker"

Run `bd create`.

## When a skill says "fetch the relevant ticket"

Run `bd show <id> --json`.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a single epic with **child** beads as tickets.

- **Map**: `bd create "..." -t epic -l wayfinder:map`, holding the Notes / Decisions-so-far / Fog body.
- **Child ticket**: `bd create --parent <map> -l wayfinder:<type> ...` (`research`/`prototype`/`grilling`/`task`).
- **Blocking**: see **Blocking** above.
- **Frontier query**: `bd ready --json`, scoped to the map's children (`--parent <map>`), dropping any with an assignee; first in map order wins.
- **Claim**: `bd update <id> --claim`, the session's first write.
- **Resolve**: `bd comment <id> "<answer>"`, then `bd close <id>`, then append a context pointer (gist + link) to the map's Decisions-so-far.

## Syncing beads state

Issues live in the local Dolt DB, not in git branches. They sync through the git remote under `refs/dolt/data`, separate from code.

- **First clone / new machine**: `bd bootstrap` (auto-detects and clones from the remote's `refs/dolt/data`). Preview with `bd bootstrap --dry-run`.
- **Before starting work**: `bd dolt pull`.
- **After changing issues**: `bd dolt commit`, then `bd dolt push`.
- Don't treat `.beads/issues.jsonl` as the source of truth, and don't `bd import` during normal operation.
- Agents don't push unless asked (see `AGENTS.md`).
