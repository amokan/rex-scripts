# Dashboard

A full-screen view of every Rex session as a card in a grid. Each card lists the terminals in that
session that report a status (Claude Code does on its own; so do the PR and support inbox watchers
and anything using Rex's program status protocol), with what each is doing. Cards that need you
are outlined in yellow. Click a card, or press its number, to switch Rex to that session, with its
most urgent terminal focused.

```
REX SESSIONS  ● 1 needs you  ✓ 1 done  ⟳ 1 working                click or 1–9 to go · q to quit

╭─ [1] api-refactor ─────────────── ⟳ working ╮ ╭─ [2] PR review inbox ─────────── ● needs you ╮
│ ⟳ api  Running the migration tests          │ │ ● pr-review-inbox (3) 3 PRs waiting on your… │
╰─────────────────────────────────────────────╯ ╰──────────────────────────────────────────────╯
```

The view updates as statuses change, and every 10 seconds.

## Setup

```sh
cp dashboard/dashboard.lua ~/.config/rex/
```

Add the `dashboard` block from [`init.example.lua`](../init.example.lua) to
`~/.config/rex/init.lua`. `key` opens the dashboard. `number_keys` is a key, such as `ctrl+space`,
that you press before 1–9 to go to that card; it has to be a whole key, not just modifiers.

`kinds` labels the sessions the [launch](../launch/) workflow opens, from the item each was opened
for (its route's or investigation's `label`, such as `TKT-123` or `inv abc`). Each rule is
`{ Lua pattern, kind }`, and the first match wins. `ticket`, `investigation`, `slack` and `linear`
have their own symbol; any other kind is shown by its name. PR reviews and the inbox watchers are
recognized without rules, and other sessions show as plain sessions. The view reads `kinds` when it
starts, so restart it (`q`, then the key) after changing them.

Then `rex config reload` and press the key. It opens a `dashboard` session running the view, or
switches to it when it's already running.

## Switching sessions

- **Number keys** (`number_keys` then 1–9) work from any pane, always.
- **Clicking a card**, or pressing 1–9 in the dashboard, asks the Rex app to switch. A script is
  a separate client of the Rex server, and the app only takes actions from other clients with
  **Remote Control** on (Rex Settings › General › Client Info). Without it, the dashboard shows the
  error and, when `number_keys` is set, which keys to press instead.

`q` (or Ctrl-C) in the dashboard quits and restores the terminal.
