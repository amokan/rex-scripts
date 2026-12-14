# Inbox

The [PR review inbox](../pr-inbox/) and the [support inbox](../support-inbox/) in one Rex
session: the PR board on top, the ticket board below it, each with its own checks and counts.
One picker lists the PRs waiting on your review and the support tickets together.

- **Claude: Show Inbox** (`claude_inbox_watch`) switches to the `inbox` session, starting it if
  needed. A watcher already running in its own session is closed and started again here. Both
  keep their state in files, so nothing is lost.
- **The two inboxes' own actions** (their pickers, and Claude: Show PR Review Inbox and Show
  Support Inbox) start and show this session instead of a session of their own. Their
  `watch_key` bindings aren't needed; their pickers' keys work as before.
- **Claude: Pick From Inbox…** (`claude_inbox`) lists tickets that need you, then PRs, then the
  other open and waiting tickets. Tick any mix. For tickets, pick one of the support inbox's prompts. Then
  start or stage a session for each, as the two inboxes' own pickers do.

## Setup

```sh
cp inbox/inbox.lua ~/.config/rex/
```

Both inboxes need to be set up first: their blocks go before this one in `~/.config/rex/init.lua`.
Then add the `inbox` block from [`init.example.lua`](../init.example.lua) and run
`rex config reload`.

| Setting | Default | |
|---|---|---|
| `key` | none | key binding for Claude: Pick From Inbox… |
| `watch_key` | none | key binding for Claude: Show Inbox |
| `label` | `inbox` | the session's name |
| `ratio` | `0.5` | the PR board's share of the height |

To check what the picker would list: `rex do claude_inbox dry_run=true`.
