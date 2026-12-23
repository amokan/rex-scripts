# PR review inbox

A watcher that keeps track of the pull requests waiting on your review, plus a picker for choosing
which ones to review. Needs the [reviews](../reviews/) workflow for the picker and cleanup.

- **The watcher** runs in its own Rex session (`PR review inbox`), or in the
  [inbox](../inbox/) session beside the support inbox when that's set up. Every few minutes it asks GitHub
  which open PRs request your review, or are assigned to you by someone else and not yet reviewed
  by you, and reports each as a status item, titled `repo#N` with the PR's title and author, so Rex
  shows the session as needing you. When a PR stops waiting on you
  (you reviewed it, or it merged or closed) its item goes away. On every check it also removes the
  review worktrees of PRs you've approved or that merged or closed, once their review session is
  closed and nothing's been changed in them.
  Its terminal shows a board, redrawn after each check: the PRs with their links, when it
  checks next, and in red any problem from the last 30 minutes that the cards don't show, such as
  a worktree that couldn't be made. When a PR's review session is open, its card says
  "▶ session open": click that to switch to the session.
- **Claude: Pick PR Reviews…** lists those PRs. Tick the ones you want, then choose:
  - **Start now:** each gets its review session with Claude reviewing.
  - **Stage them:** each gets its review session in the PR's worktree with the review command typed
    at the prompt but not run. The session shows as ready for you; press Return in it to start.
  PRs with no local checkout (under the reviews workflow's `project_roots`, with that origin) are
  marked in the list and on the watcher's board. Several reviews start one after another in the
  background, a few seconds each. Any review that doesn't start is listed afterwards
  with the reason, including the `gh repo clone` command to fix a missing checkout.
- **Claude: Show PR Review Inbox** switches to the watcher's session.

Both actions start the watcher if it isn't running.

## Setup

```sh
cp pr-inbox/pr_inbox.lua ~/.config/rex/
```

Add the `pr_inbox` block from [`init.example.lua`](../init.example.lua) to
`~/.config/rex/init.lua`, after the `review` block. `key` opens the picker, `watch_key` switches to
the watcher, `args` holds the watcher's arguments, below, and `auto_review` (optional) turns on
first-pass reviews. `hold_key` (optional) runs Claude: Hold Posting…, below.

Then `rex config reload`. To check what it would list: `rex do claude_pr_inbox dry_run=true`.

## First-pass reviews

With `auto_review` set, the watcher starts an unattended review (the reviews workflow's
`claude_review auto=true`, with its `auto_prompt`) of each new head commit of the PRs waiting on
you. [Automatic PR reviews](../reviews/AUTOMATIC-REVIEWS.md) covers setting them up, from the
review prompt and posting command to turning on posting one repository at a time. Each PR's card says where its first pass is: queued, running, posted, its verdict when it
posted nothing, held for you, with the supervisor (see the reviews workflow's `supervisor`),
waiting for your OK in its session (to approve, or to post a dry run for real), approved with
your OK (or dismissed later), a draft review ready for you to submit, or stuck waiting on you in
its session. A review waiting for your OK doesn't count
toward the limits. When a review records how many
things it left unverified (`open` in its record), the card adds "N unverified" in yellow, so a soft
verdict doesn't read like a solid one. A review's result shows within 15 seconds of being
recorded; the watcher doesn't wait for its next check.

- **Limits:** at most `max` run at once, and `per_repo["owner/repo"]` (or `per_repo.default`) per
  repository. The rest are queued until a check finds room, or has time: Rex stops an
  action after 30 seconds, so a check starts none after its first 12. A run counts while its Claude reports
  it's working, and for its first 10 minutes.
- **Which PRs:** the ones on the board, minus drafts. A PR whose review session is already open
  gets no new pass; the card says so.
- **New commits:** each new head gets its own pass, once. A pass that ended without recording a
  result isn't retried for the same head.
- **Posted reviews keep their PR on the board.** GitHub counts any review, a comment review
  included, as answering the review request, so the PR leaves GitHub's list. The watcher keeps it
  until you submit a review of your own or it closes.

**Holding a PR.** For a PR whose review you'd rather post yourself, run Claude: Hold Posting…
(`hold_key`, or `rex do claude_pr_hold pr=OWNER/REPO#123`). Run in a review session it holds that
session's PR; anywhere else it asks which. Its first pass still runs, but the posting command
refuses to post: the review finishes as an attended one in its session, with its findings waiting
there for you, and the card says "✋ held: you post". A hold catches a pass only if it lands
before the pass posts. Run it again on a held PR, from its key or the palette, to release it, or pass `release=true`. Holds are
files in `~/.local/state/rex-workflows/pr-holds/`, one per PR, and stay until you release them.

Only the newest watcher runs: starting another stops the earlier one at its next refresh.

The reviews record what they did in `~/.local/state/rex-workflows/pr-auto-reviews.jsonl` (see
the reviews workflow's README); the watcher keeps its own record of what it started in
`pr-auto-review.json` next to it. To see what a check would start: `rex do claude_pr_auto_review
dry_run=true`. The watcher reads `auto_review` when it starts, so restart it after adding it.

## Watcher arguments

| Argument | Default | |
|---|---|---|
| `every` | `300` | seconds between checks |
| `scope` | `me` | `me`: PRs that request you by name. `all`: also those that request one of your teams, which can be many times more |
| `bots` | `false` | include PRs opened by bots (dependabot and `[bot]` accounts) |
| `prepare` | `false` | create each new PR's review worktree as it arrives, so its review opens quickly |
| `cleanup` | `true` | on every check, remove the review worktrees of PRs you've approved or that merged or closed, once their review session is closed and they have no changes |
| `path` | none | folders searched for `gh` before Homebrew's, `/usr/local/bin`, `~/.local/bin` and `~/bin`: a list, or one string of folders separated by `:` |

The picker uses the same `scope`, `bots` and `path` settings. To run the watcher by hand instead:
`rex do ./pr_inbox.lua every=300`. It stops with Ctrl-C, when its terminal closes, or when the
Rex server restarts.

Requires `gh`, logged in.
