# Claude PR reviews in Rex

A [Rex](https://www.superlogical.com/rex/docs) action that opens a pull request review in its own
Rex session: press a key, pick a PR, and Claude Code starts reviewing it in a git worktree at the
PR's head. Your own checkout, branch and uncommitted work are never touched.

## What it does

1. Shows a picker with the PR link on your clipboard first, then the open PRs that request your
   review (by name, or with `scope = "all"` also through your teams). You can also paste any link
   or type `owner/repo#123`.
2. Finds your checkout of that repository under `project_roots`: the one whose `origin` is the
   repository. A fork's checkout doesn't count.
3. Fetches the PR head into `<checkout>/.claude/worktrees/pr-<N>`. If the repository doesn't
   already ignore that folder, the action adds it to `.git/info/exclude`, which stays local.
4. Opens a session named `<repo>#<N> · <PR title>`. In it, the repository's optional setup
   command runs in your checkout, then Claude starts in the worktree with your review prompt.
5. Running it again for the same PR switches back to that session.

Claude Code reports when it's working or waiting on you, so the Rex sidebar shows the review's
state without any hooks.

## Requirements

- Rex, with its config at `~/.config/rex/init.lua`
- [Claude Code](https://code.claude.com) (`claude` on your PATH). For side sessions, also run
  `rex skill setup` so Claude knows how to use the `rex` command.
- [`gh`](https://cli.github.com), logged in (`gh auth status`)
- `git`
- a command that prints the clipboard, for the clipboard shortcut: macOS `pbpaste` by default,
  or set `clipboard` (optional; without it, use the picker or paste)

## Setup

From the repository root:

```sh
cp reviews/review.lua ~/.config/rex/
```

Copy rather than link: Rex is in beta and its Lua API still changes, so update your copy only
after checking a new version against your Rex.

Add the `require("review").setup{ ... }` block from [`init.example.lua`](../init.example.lua) to
`~/.config/rex/init.lua`, and change `project_roots`, `key` and `prompt` to suit you. Then:

```sh
rex config reload
rex do claude_review pr=https://github.com/OWNER/REPO/pull/123 dry_run=true
```

The dry run prints the checkout it found and the command it would type into the pane, without
creating anything.

## Use

- Press your `key`, or run **Claude: Review PR…** from the command palette (⌘⇧P).
- `prepare=true` only creates or updates the worktree. `stage=true` opens the review session with
  the review command typed at the prompt but not run; press Return in it to start. The
  [PR review inbox](../pr-inbox/) uses both.
- From a shell or script: `rex do claude_review pr=OWNER/REPO#123`. From the command line, Rex
  doesn't switch the app to the new session; pick it in the sidebar.

## Settings

| Setting | Default | |
|---|---|---|
| `key` | none | key binding for the action |
| `project_roots` | none | folders searched for checkouts, 4 levels deep (`project_depth` changes that) |
| `model` | Claude's default | passed as `--model` |
| `flags` | none | more `claude` flags, e.g. `"--effort high"` |
| `prompt` | `Review the pull request {url}` | Claude's first message; `{url}` is the PR link |
| `prompts` | none | `{ "owner/repo-glob", "prompt" }` rules that replace `prompt` for matching repos |
| `worktree_note` | a note that Claude is in a worktree and mustn't change your checkout | added after the prompt; `{checkout}` is the checkout's folder; `false` leaves it out |
| `scope` | `me` | the picker's PRs: `me` lists those that request you by name, `all` also those that request one of your teams |
| `clipboard` | `{ "pbpaste" }` | the command that prints the clipboard, e.g. `{ "wl-paste" }` on Linux |
| `setup` | none | `{ "owner/repo-glob", "command" }` rules run in the checkout before Claude starts |
| `side_sessions` | none | named helpers for `claude_side`; see below |
| `command` | `claude` | the program started, if you use a wrapper; `pi` also works, as it takes `--model` and the prompt the same way |
| `path` | none | extra folders for finding commands. Rex runs actions with only the system folders on PATH; Homebrew, `/usr/local/bin`, `~/.local/bin` and `~/bin` are always added |

Setup commands run in the checkout, not the worktree. Tools such as `docker compose` name their
project after the folder, so running them in the worktree would start a second copy of everything.
Claude starts even if the setup command fails, and its output stays in the pane.

## Side sessions

`rex do claude_side name=data` opens the `data` entry from `side_sessions` in its own tab of
the current Rex session, without switching to it. A reviewing Claude can run this itself to get
a helper, for example one with production data access, and brief it with Claude Code's
`SendMessage`. The helper appears in `ListAgents` named after its folder (`data-tools-<xx>`).
Running it again reuses the open tab.

## Cleanup

Worktrees stay until something removes them. The [PR review inbox](../pr-inbox/) watcher does it on
every check: once you've approved a PR, or it merged or closed, and its review session is closed,
its worktree goes, as long as nothing's been changed in it.

To do it yourself, run **Claude: Clean Up Review Worktrees…** from the command palette. It lists
every `.claude/worktrees/pr-<N>` in your checkouts with the PR's state, and ticks those of approved,
merged and closed PRs. Worktrees with changes or an open review session are marked.

From a shell or a scheduled job, `rex do claude_review_cleanup closed=true` removes the ones the
watcher would, without asking. `dry_run=true` only lists them.
