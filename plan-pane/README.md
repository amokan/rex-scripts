# Plan pane

A pane beside a Claude Code terminal that shows the plan Claude keeps for its work, with each item
ticked off as it finishes, and what Claude is doing now: its latest message, your last prompt, and
its recent tool calls. Press the key in a Claude's pane to show it; press it again, in either
pane, to hide it.

```
Plan side pane                                   3/7 ▰▰▰▱▱▱▱

✓ Check where Claude's task list lives
✓ Find how to map a pane to its Claude
✓ Write the module
▶ Load it in init.lua with a key, check config, reload
○ Open the pane beside this session and test it here
○ README

── api-refactor · working ───────────────────────────────────
you   add the plan pane to the README
› Loading the pane in your config:

 2:19pm Bash  Load the plan pane, reload, open it beside this session
 2:19pm Write plan-pane/plan_pane.lua
 2:18pm Read  pr-inbox/pr_inbox.lua
```

## The plan

The plan is a markdown file that Claude writes and keeps up to date, one per Rex terminal:

```
~/.local/state/rex-workflows/plans/<terminal>.md
```

`<terminal>` is the terminal's `$REX_BLOCK` without its `block:` prefix, so a Claude running in
Rex finds its own path with `${REX_BLOCK#block:}`. The pane shows:

- the first heading, as the title, with how many items are done;
- `- [ ]` and `- [x]` items, nested by indent, with the first open item marked as the current one, and, when
  it has items nested in it, the first open one of those too;
- other headings, and other lines dimmed.

Claude only keeps the file if you tell it to. For example, in `~/.claude/CLAUDE.md`:

```markdown
- Plans: for work of three or more steps in a Rex terminal (`$REX_BLOCK` set), keep a plan at
  `~/.local/state/rex-workflows/plans/${REX_BLOCK#block:}.md`: a `# title`, then `- [ ]` items.
  Tick each one (`- [x]`) as it finishes, and edit the list when the plan changes.
```

Without a plan file the pane says so and shows only the activity.

### Long plans

A plan too long for the pane keeps the current item in view, and its last row says how many rows
are above and below: `↑ 243  ↓ 684  scroll for more`. To look around, focus the pane and use:

| Key | |
|---|---|
| mouse wheel, `↑` `↓`, `k` `j` | a row at a time |
| Page Up, Page Down, `b`, space | a page |
| `g`, `G` | the start, the end |
| `f` | back to following the current item |

It stays where you scrolled to until you press `f`. The checklist below scrolls the same way.

A Claude can open the pane beside itself, for example after writing a plan:

```sh
rex do claude_plan_pane show=true block="$REX_BLOCK"
```

`show=true` only shows the pane, leaving one that's already open alone, and `show=false` only hides
it. Without `show` the action toggles.

## Checklist

A second action, Claude: Show or Hide Plan Checklist, shows the same plan file below the Claude
terminal instead, across its full width and without the activity:

```
14:50–17:00 Arizona: 2h10m free                                         1/4 ▰▰▱▱▱▱▱▱

1 ✓ 14:50 [40m] Reply on the exports thread as promised
    ↗ Slack thread  https://example.slack.com/archives/C0123/p1700000000000100
2 ▶ 15:30 [20m] Triage ENG-110 and ENG-107: both wait on the same answer
    ↗ ENG-110  https://linear.app/acme/issue/ENG-110
    ↗ ENG-107  https://linear.app/acme/issue/ENG-107
3 ○ 15:50 [35m] Re-review acme/api#3974
    ↗ acme/api#3974  https://github.com/acme/api/pull/3974

Tell Claude "done 3" to tick item 3.
```

Items are numbered in file order, and each link in an item, a markdown link or a bare URL, gets a
row of its own with its full address. Links are terminal hyperlinks, so one cut short to fit the
width still opens the whole address. The checklist is read-only: tell Claude which item is done,
by number or by name, and it ticks it in the file. A Claude opens it below itself with:

```sh
rex do claude_plan_checklist show=true block="$REX_BLOCK"
```

`show` works as it does for the pane. Both views can be open at once.

The side pane shows links as hyperlinks too, with short labels such as `acme/api#3974`, so a long
address never wraps into pieces the terminal can't open.

## Activity

The activity comes from Claude Code's transcript of the session. The pane finds it from the
terminal's foreground process: Claude Code keeps a file for each running session,
`~/.claude/sessions/<pid>.json` (or under `$CLAUDE_CONFIG_DIR`), naming the session, and the
transcript is `~/.claude/projects/*/<session>.jsonl`. It reads the transcript as it grows, every
2 seconds. Subagents' work isn't shown. These are Claude Code's own files, not a documented
interface, so a Claude Code update can change them.

## Setup

```sh
cp plan-pane/plan_pane.lua ~/.config/rex/
```

Add the `plan_pane` block from [`init.example.lua`](../init.example.lua) to
`~/.config/rex/init.lua`, then `rex config reload`.

| Setting | Default | |
|---|---|---|
| `key` | none | key binding for Claude: Show or Hide Plan Pane |
| `width` | `0.38` | the pane's share of the width, beside the terminal it follows |
| `checklist_key` | none | key binding for Claude: Show or Hide Plan Checklist |
| `checklist_height` | `0.4` | the checklist's share of the height, below the terminal it follows |

The pane closes itself when the terminal it follows closes. Plan files stay in the folder until
you remove them.
