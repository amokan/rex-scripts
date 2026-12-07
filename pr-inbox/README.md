# PR review inbox

A watcher that keeps track of the pull requests waiting on your review, plus a picker for choosing
which ones to review. Needs the [reviews](../reviews/) workflow for the picker and cleanup.

- **The watcher** runs in its own Rex session (`PR review inbox`). Every few minutes it asks GitHub
  which open PRs request your review, or are assigned to you by someone else and not yet reviewed
  by you, and reports each as a status item, titled `repo#N` with the PR's title and author, so Rex
  shows the session as needing you. When a PR stops waiting on you
  (you reviewed it, or it merged or closed) its item goes away. On every check it also removes the
  review worktrees of PRs you've approved or that merged or closed, once their review session is
  closed and nothing's been changed in them.
  Its terminal shows a board, redrawn after each check: the PRs with their links (marked when a
  review session is open), when it checks next, and the last few changes.
- **Claude: Pick PR Reviews…** lists those PRs. Tick the ones you want, then choose:
  - **Start now:** each gets its review session with Claude reviewing.
  - **Stage them:** each gets its review session in the PR's worktree with the review command typed
    at the prompt but not run. The session shows as ready for you; press Return in it to start.
  PRs with no local checkout (under the reviews workflow's `project_roots`, with that origin) are
  marked in the list and on the watcher's board. Any review that doesn't start is listed afterwards
  with the reason, including the `gh repo clone` command to fix a missing checkout.
- **Claude: Show PR Review Inbox** switches to the watcher's session.

Both actions start the watcher if it isn't running.

## Setup

```sh
cp pr-inbox/pr_inbox.lua ~/.config/rex/
```

Add the `pr_inbox` block from [`init.example.lua`](../init.example.lua) to
`~/.config/rex/init.lua`, after the `review` block. `key` opens the picker, `watch_key` switches to
the watcher, and `args` holds the watcher's arguments, below.

Then `rex config reload`. To check what it would list: `rex do claude_pr_inbox dry_run=true`.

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
