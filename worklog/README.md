# Work log

A markdown file per day of what you did, filled in by a headless Claude that sweeps your tools
(GitHub, chat, tickets, issues, notes) on a schedule. You get a record to look back on, for a
weekly update, a 1:1 or a review, without writing it as you go.

```markdown
# Thursday, December 10, 2026

## Pull requests

- Merged [acme/api#4488](https://github.com/acme/api/pull/4488) (port query improvements to the release branch) <!-- gh-pr:acme/api#4488:merged -->

## Reviews

- Reviewed [acme/api#4330](https://github.com/acme/api/pull/4330) (scale idle pipelines to zero) by sam: approved <!-- gh-review:acme/api#4330:APPROVED -->

## Support

- Replied to [TKT-123](https://acme.frontapp.com/open/cnv_abc123) (log export): sent the export links <!-- front:TKT-123 -->
```

## How it works

- **The watcher** runs in its own Rex session (`work log`). Every hour within `hours` on weekdays
  it runs a headless Claude with your `prompt` and only the `tools` you allow, and asks for
  everything you did today as a list of entries: a kind (the section), one line of text with the
  item's reference as a markdown link to it, the link, and a key naming the item. When the text
  holds no link to it, the link is added at the end. Each entry goes into its section of `<dir>/YYYY/YYYY-MM/YYYY-MM-DD.md`, under a
  `## <kind>` heading placed in the order of `kinds`. The key is kept in an HTML comment at the
  end of the line, so a sweep only adds items whose key isn't in the file yet: lines you edit or
  add yourself stay as they are.
- **The previous workday** gets one more sweep after its `hours` end, to catch what happened late.
  With `backfill`, recent workdays that were never swept, because the watcher wasn't running, get
  a whole-day sweep each.
- **After a day's first sweep**, each one covers only the time since the last one began, with
  10 minutes of overlap, which keeps sweeps small and cheap.
- **Its terminal** shows today's entries, each reference a link you can click; when it swept
  last, what that cost, and how many items each source gave; and when it sweeps next. A failed sweep shows its error and waits 15 minutes before an automatic retry.
- **Claude: Sweep Work Log Now** (`claude_worklog_sweep`) sweeps today at once (since the last
  sweep, or the whole day with `full=true`), or the whole of `date=YYYY-MM-DD` to fill in a past
  day. **Claude: Show Work Log** (`claude_worklog_watch`) switches to the
  watcher, starting it if needed.
- **Summaries** aren't part of the module: they're a Claude session reading the files, for
  example a [launch](../launch/) template with a span to pick (see `init.example.lua`).

What to collect, and how, is up to your prompt. A skill works well: `/worklog sweep {date}`, with
the skill saying which sources to read and how to word and key each entry. The module adds the
window and the entry format to the prompt, and checks the answer against a JSON schema. The
answer also lists each source the sweep checked, with its item count and any error, so a source
that's failing or being skipped shows on the board.

## Setup

```lua
require("worklog").setup{
  watch_key = "ctrl+space>shift+l",
  dir = "~/Documents/worklog",
  prompt = "/worklog sweep {date}",
  kinds = { "Pull requests", "Reviews", "Support", "Chat", "Issues", "Other" },
  tools = { "Bash(gh search prs:*)", "mcp__claude_ai_Slack__slack_search_public_and_private" },
  args = { every = 3600, hours = "8-18" },
}
```

| Option | Default | |
|---|---|---|
| `key` | none | binds Claude: Sweep Work Log Now |
| `watch_key` | none | binds Claude: Show Work Log |
| `dir` | `~/Documents/worklog` | where the day files go |
| `prompt` | (required) | what the sweep collects; `{date}` is the day, `{start}` and `{end}` its window in UTC |
| `tools` | none | the tools the sweep may use, as `--allowedTools` takes them. Every other tool is denied, except any your own Claude Code settings allow. Keep them read-only: for a CLI that can also write, allow a script of yours that only reads |
| `kinds` | none | section names, in the order they appear; the sweep is told to pick from them |
| `label` | `work log` | the watcher session's name |
| `args` | | the watcher's arguments, below |

| Watcher argument | Default | |
|---|---|---|
| `every` | `3600` | seconds between sweeps of today |
| `hours` | `8-18` | local hours to sweep in, `start-end` |
| `weekends` | `false` | sweep on weekends too |
| `backfill` | `0` | how many recent workdays to check for days never swept (the watcher wasn't running); each gets a whole-day sweep, oldest first |
| `model` | `sonnet` | the model for sweeps |
| `path` | none | folders searched for `claude` and your CLIs before the usual ones: a list, or one string separated by `:` |

The watcher keeps when it last swept each day in `~/.local/state/rex-workflows/worklog.json`. It
stops with Ctrl-C, when a newer watcher starts, when its terminal closes, or when the Rex server restarts.
