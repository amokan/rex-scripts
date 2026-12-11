# Rex workflows

Workflows for [Rex](https://www.superlogical.com/rex/docs) that speed up everyday work with
Claude Code. Each one is a Lua module you `require` from your Rex config: it adds
[custom actions](https://www.superlogical.com/rex/docs/customize/actions) you can bind to keys,
and some also run a [Lua script](https://www.superlogical.com/rex/docs/automate/lua-scripts)
(`rex do`) that keeps watching in its own session.

| Workflow | What it does |
|---|---|
| [reviews](reviews/) | Press a key, pick a GitHub PR, and Claude reviews it in its own Rex session and a git worktree at the PR head, leaving your checkout alone. |
| [launch](launch/) | Open the right Claude session for a link or ticket on the clipboard, or for an investigation picked from your templates. The first message is typed in once Claude is ready. |
| [pr-inbox](pr-inbox/) | Keeps track of the PRs waiting on your review, and a picker to start or stage review sessions for the ones you choose. |
| [support-inbox](support-inbox/) | Keeps track of open and waiting Front tickets in a shared inbox, and a picker to start or stage a Claude session for the ones you choose. |
| [plan-pane](plan-pane/) | A pane beside a Claude showing the plan it keeps, ticked off as it goes, and what it's doing now. One key shows or hides it. |
| [inbox](inbox/) | The PR review inbox and the support inbox in one session, PRs on top and tickets below, with one picker for both. |
| [worklog](worklog/) | A markdown file per day of what you did, filled in by a headless Claude that sweeps your tools every hour. Summaries are a launch template. |
| [dashboard](dashboard/) | Every Rex session as a card showing what its terminals (Claudes, watchers) are doing; click or press a number to go there. |

## Installing a workflow

Each workflow is one Lua module that works on its own, plus a README.
[`init.example.lua`](init.example.lua) has a `setup{}` block for each workflow, in an order
that works and with no two keys the same.

1. Copy the module into Rex's config folder, for example
   `cp reviews/review.lua ~/.config/rex/`. Rex is in beta and its Lua API still changes, so
   copy rather than link: a `git pull` then can't swap in a version your Rex can't run. To
   update, check the workflow's changes against your Rex version and copy it again.
2. Copy its `require("…").setup{ … }` block from [`init.example.lua`](init.example.lua) into
   `~/.config/rex/init.lua` and change the settings to suit you.
3. Run `rex config reload`.

Rex reads `~/.config/rex/init.lua` (or `$XDG_CONFIG_HOME/rex/init.lua`), and `require` finds
modules in the same folder. See the workflow's README for what it needs and how to try it safely.

## Adding a workflow

- Put it in its own folder, with one module that depends only on Rex and the tools its README
  lists.
- Take every personal value (paths, keys, models, commands) as a `setup{}` option, with an
  example block in `init.example.lua` that uses keys no other block does. Nothing in the module
  should name a person, a machine, or a path outside the user's own settings.
- Reject unknown `setup{}` options, so a typo fails at `rex config reload` instead of being
  ignored.
- Give actions that change things a `dry_run` argument where it helps, so people can check the
  plan before anything is created.
