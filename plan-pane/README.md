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
- `- [ ]` and `- [x]` items, nested by indent, with the first open item marked as the current one;
- other headings, and other lines dimmed.

Claude only keeps the file if you tell it to. For example, in `~/.claude/CLAUDE.md`:

```markdown
- Plans: for work of three or more steps in a Rex terminal (`$REX_BLOCK` set), keep a plan at
  `~/.local/state/rex-workflows/plans/${REX_BLOCK#block:}.md`: a `# title`, then `- [ ]` items.
  Tick each one (`- [x]`) as it finishes, and edit the list when the plan changes.
```

Without a plan file the pane says so and shows only the activity.

A Claude can open the pane beside itself, for example after writing a plan:

```sh
rex do claude_plan_pane show=true block="$REX_BLOCK"
```

`show=true` only shows the pane, leaving one that's already open alone, and `show=false` only hides
it. Without `show` the action toggles.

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

The pane closes itself when the terminal it follows closes. Plan files stay in the folder until
you remove them.
