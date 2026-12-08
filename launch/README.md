# Open a Claude session for a link, ticket or investigation

Two [Rex](https://www.superlogical.com/rex/docs) actions that open a Claude Code session in the right
folder with the right first message, in its own Rex session. Opening the same item again switches
back to its session.

- **Claude: Open from Clipboard…** (`claude_open`) reads the clipboard, matches it against your
  routes, and opens what the matching route describes. A route can hand the match to another action
  (for example a PR link to `claude_review` from the reviews workflow), open a workspace with a
  prompt, or let you pick one of several prompts first. If nothing on the clipboard matches, it asks.
- **Claude: Start Investigation…** (`claude_investigate`) lists your investigation templates. Pick
  one, answer its questions (a project ref, a time window, what you saw), and it opens a session
  with the filled-in prompt. Time windows are offered as choices, such as "the last hour", and
  written out with the start time in each of your `timezones`.

The first message is typed into the session once Claude (or [pi](#using-pi)) reports it's ready.
That works with a workspace command such as `mise run claude`, which can't take a prompt on its
command line. If the command has to log in or update first, the message waits (up to 15 minutes).

## Setup

```sh
cp launch/launch.lua ~/.config/rex/
```

Add a `require("launch").setup{ ... }` block to `~/.config/rex/init.lua`; see
[`init.example.lua`](../init.example.lua). Then:

```sh
rex config reload
rex do claude_open text="TICKET-123" dry_run=true
rex do claude_investigate template=1 dry_run=true
```

Dry runs print the workspace, session name and prompt without opening anything.

## Settings

| Setting | |
|---|---|
| `open_key`, `investigate_key` | key bindings |
| `workspaces` | `name = { dir = "...", command = "..." }`: where a session starts and the command typed there |
| `routes` | clipboard rules, tried in order; see [`init.example.lua`](../init.example.lua) |
| `investigations` | templates: `title`, `workspace`, `inputs`, `label`, `prompt` |
| `timezones` | `{ name, hours from UTC }` pairs for time windows; default UTC only |
| `windows` | `{ id, seconds, words }` time windows a `window` input offers, e.g. `{ "1h", 3600, "the last hour" }`; default 15 minutes, 1 hour, 6 hours, 24 hours and 7 days |
| `clipboard` | the command that prints the clipboard; default `{ "pbpaste" }` (macOS), e.g. `{ "wl-paste" }` on Linux |
| `path` | extra folders for finding commands. Rex runs actions with only the system folders on PATH; Homebrew, `/usr/local/bin`, `~/.local/bin` and `~/bin` are always added |
| `rex` | path to the `rex` command, if it isn't in the Rex app or one of those folders |
| `agent_apps` | the programs whose `idle` status means the agent is ready for its first message; default `{ "claude-code", "pi" }` |

Patterns are [Lua patterns](https://www.lua.org/manual/5.1/manual.html#5.4.1), not regular
expressions: escape `.` and `-` as `%.` and `%-`. In prompts and labels, `{0}` is the whole match,
`{1}`, `{2}`... are its captures, and an investigation's inputs are `{name}`.

Requires: Rex, Claude Code or [pi](https://github.com/earendil-works/pi) 1.8 or later, and a
command that prints the clipboard (`pbpaste` on macOS).

## Using pi

A workspace's `command` can start pi instead of Claude, for example
`{ dir = "~/code/api", command = "pi --model sonnet" }`. pi reports its status to Rex
([OSC 7501](https://www.superlogical.com/rex/docs/build/program-status)) as `app=pi`, so the first
message is typed once pi is ready, as with Claude. Any other agent that reports program status works
too once its app name is in `agent_apps`.
