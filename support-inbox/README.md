# Support inbox

A watcher that keeps track of the open and waiting [Front](https://front.com) tickets in a shared
inbox, plus a picker for opening a Claude session on the ones you choose. Needs the
[launch](../launch/) workflow, whose `claude_launch` action opens the sessions.

- **The watcher** runs in its own Rex session (`support inbox`), or in the
  [inbox](../inbox/) session beside the PR review inbox when that's set up. Every 15 minutes (see
  `every`) it lists the
  inbox's tickets whose status is still open or waiting, and reports each as a status item titled
  with its ticket ID. A ticket **needs you** when its status category is open, it's assigned to
  you, or to nobody while you're on call (always, without on-call settings; see below), and nothing is under way on it: no session open for it and no export running.
  Rex shows those as waiting on you. Sessions and exports are checked every 30 seconds, so a
  ticket you start on moves to "Working on" without waiting for the next check. When a ticket's
  session closes or its export ends, the watcher checks Front at once, so a ticket you finished
  leaves the board within seconds. It hears session and pane closes through Rex events, which is
  why it runs as `rex do --all`. Each check also
  reads the newest messages of the tickets you're working on: when the customer wrote after the
  team's last reply and after you started on it, the ticket needs you again, with "↩ customer replied" on its card. The rest are
  listed for reference.
  Its terminal shows a board: the tickets that need you, then the ones you're working on, then
  the other open tickets, each with its Front link and, when a session is open for it,
  a "▶ session open" link that switches to that session, plus when it checks next, what the last check cost, and
  in red any problem from the last 30 minutes, such as a failed on-call lookup. Tickets waiting on the customer are only counted in the header: they need
  nothing until the customer replies, which opens them again. The picker still lists them.
- **Claude: Pick Support Tickets…** lists the tickets from the watcher's last check, those that
  need you first. Tick some, pick a prompt (for example "look into it" or "draft a reply"), then
  start a Claude session for each, or stage them with the prompt typed and waiting for Return.
  Each ticket gets its own session in your chosen workspace; a ticket that already has one goes
  back to it.
- **Claude: Show Support Inbox** switches to the watcher's session.
- **Claude: Check Support Inbox Now** has the watcher check Front at once, starting it if needed.

## How it reads Front

Rex can't call MCP servers, so each check runs a headless Claude (`claude -p`) with only Front's
`get_my_identity`, `search_statuses` and `search_conversations` tools allowed, plus `read_conversation` while
you're working on a ticket (to see whether the customer replied), using your Front MCP
connector. By default those are the claude.ai connector's tools (`mcp__claude_ai_Front_MCP__…`);
for a Front MCP server you added yourself, set `front_mcp` to its name. Every other tool is denied (`--permission-mode dontAsk`), except any your own Claude Code
settings allow. The check doesn't save a transcript or run hooks, and asks for structured output, so
the result is plain data.

Each check searches the inbox once per open or waiting ticket status. That finds every such
ticket however old, including the ones Front rules archived, so the check replaces the saved list
(`~/.local/state/rex-workflows/support-inbox.json`): a ticket that's resolved or moved to another
inbox drops out at the next check. With Haiku, a check takes under a minute and costs about $0.01.

## Setup

Check the Front connector first: in Claude Code, ask it to call Front's `get_my_identity`.

```sh
cp support-inbox/support_inbox.lua ~/.config/rex/
```

Add the `support_inbox` block from [`init.example.lua`](../init.example.lua) to `~/.config/rex/init.lua` (after the
`launch` block, whose workspace it uses), then `rex config reload`. Find your inbox's ID with
Front's `search_inboxes` tool. After the first check, `rex do claude_support_inbox dry_run=true`
prints what the picker would list.

| Setting | |
|---|---|
| `key`, `watch_key`, `check_key` | key bindings for the picker, the watcher and checking now |
| `inbox` | the Front inbox ID (`inb_…`) |
| `workspace` | the `launch` workspace ticket sessions open in (required) |
| `prompts` | `{ title, prompt }` choices; `{ticket}`, `{conversation}`, `{subject}` and `{status}` are filled in |
| `args` | the watcher's arguments, below |

| Watcher argument | Default | |
|---|---|---|
| `every` | `900` | seconds between checks |
| `on_call_every` | `every` | seconds between checks while you're on call; see below |
| `working_every` | `on_call_every` | seconds between checks while a ticket has a session open or an export running, so a customer reply shows up soon |
| `on_call` | `false` | `true` reads your on-call shifts from incident.io |
| `on_call_hours` | none | local hours you're on call, `"start-end"`, such as `"10-16"`; used without `on_call`, or when its lookup fails |
| `on_call_days` | `"mon-fri"` | the days for `on_call_hours`: a range or a list of day names, such as `"sat,sun"` |
| `incident_mcp` | `claude_ai_incident_io` | the incident.io MCP server's name in Claude Code's tool names; the default is the claude.ai connector |
| `model` | `haiku` | the model for the checks |
| `front_host` | `app.frontapp.com` | the host in ticket links; your workspace's, such as `acme.frontapp.com`, opens it directly |
| `front_mcp` | `claude_ai_Front_MCP` | the Front MCP server's name in Claude Code's tool names (`mcp__<name>__<tool>`); the default is the claude.ai connector |
| `highlight` | none | a [Lua pattern](https://www.lua.org/manual/5.1/manual.html#5.4.1); ticket statuses whose lower-case name matches get their own color, e.g. `"fix"` |
| `export_command` | none | the program that runs a ticket's export, such as `"export.sh"`; see below |
| `path` | none | folders searched for `claude` before Homebrew's, `/usr/local/bin`, `~/.local/bin` and `~/bin`: a list, or one string of folders separated by `:` |

The watcher stops with Ctrl-C, when its terminal closes, or when the Rex server restarts.

### Checking more often on call

Set `on_call_every` to check more often while you're on call, and `every` to check less often the
rest of the time. With `on_call = true`, a headless Claude reads your current and next shift on
every incident.io schedule you're on, with only incident.io's `schedule_list` allowed. It looks
again every 6 hours and when a known shift ends, so overrides and weekend shifts count. Without
`on_call`, or when the lookup fails (it retries hourly), `on_call_hours` on `on_call_days` decide.
The header says "on call" while the shorter interval applies, and going on call shortens the wait
for the next check at once.

### Running exports

With `export_command` set, the watcher looks every 30 seconds for running processes of that
program whose command line holds a ticket's ID, for example
`bash ./export.sh --manifest runs/TKT-123.tsv`. The program has to be the command
itself, or the script an interpreter such as `bash` runs: a command that only mentions it, such as
`grep export.sh`, doesn't count. The ticket's card then says
"⇣ export running" and for how long. When the process writes to a file, such as a log it was
started with `nohup … > TKT-123.log`, the card adds that file's last line. A ticket ID only
matches whole: `TKT-12` doesn't match `TKT-123`. The PR review inbox and this one can also share
one session; see [inbox](../inbox/).
