# Automatic PR reviews

With these turned on, the [PR review inbox](../pr-inbox/) runs an unattended first-pass review
on each new head commit of the PRs waiting on you. Each pass runs in its own review session and
worktree, like the ones you start yourself. A pass can post a comment review with its findings,
questions and notes, record that it found nothing to post, ask you in its session whether to
approve the PR, or leave its findings in its session for you.

Rex covers the scheduling, sessions, worktrees, holds and the board. You supply three pieces it
doesn't ship:

1. **An unattended review prompt.** A Claude Code skill or prompt that reviews a PR without asking
   anything.
2. **A posting command.** A small script, and the only thing the review is allowed to run to write
   to GitHub.
3. **A supervisor** (optional). A long-running Claude that checks each draft before it posts.

This page explains how those pieces fit together and what each one must do. The settings
themselves are documented in the [reviews README](README.md#unattended-reviews) and the
[PR review inbox README](../pr-inbox/README.md#first-pass-reviews).

## How a first pass runs

1. On each check, the inbox watcher lists the PRs waiting on you and reads each one's head commit.
   It skips drafts, PRs whose review session is already open, and heads that already have a
   result in the log.
2. Within the `auto_review` limits, it runs `claude_review auto=true` for each remaining PR. That
   opens a review session in a worktree and starts Claude with `auto_prompt`, `auto_flags` and
   `auto_env` (adjusted by `auto_env_rules`). Rex also sets `REX_PR_AUTO_LOG` and
   `REX_PR_HOLD_DIR` in the environment, plus `REX_PR_SUPERVISOR` and `REX_PR_SUPERVISE_DIR`
   when `supervisor` is set.
3. The review does its work. With a supervisor, it writes its draft, records that the draft is
   waiting, sends the supervisor a message, and waits for approval or pushback.
4. The review runs the posting command. Every outcome is recorded: posted, nothing to post,
   held, refused, dry run.
5. The watcher reads the log within 15 seconds and updates the PR's card. The PR stays on the
   board until you submit a review of your own, or the PR closes.

## 1. The unattended review prompt

`auto_prompt` is the first message, with `{url}` replaced by the PR link. In practice it's your
normal review skill with a flag, e.g. `/my-review {url} unattended`, and the skill has a section
for that mode. That section should say:

- **Ask nothing while reviewing.** Nobody may be there to answer for hours, so a question just
  leaves the session blocked, and the card shows "stuck: needs you in its session". Anything that
  would need a question goes in the review as a question for the author, or an open item.
- **Take current state from the default branch, not the worktree.** The worktree is the PR head.
  Files the PR doesn't change are as the default branch was when the PR branched off, and for a
  stacked PR that can be days old. Any claim about what runs now, a config or version value, or
  what the default branch does, comes from `git show origin/main:<path>`. Before the verdict,
  `git diff --stat $(git merge-base HEAD origin/main) origin/main -- <files it cites>` shows which
  of them changed since; re-read those.
- **Review the head you were started on, and post against it.** If the PR moves while the review
  runs, the posting command refuses, and the watcher starts a new pass for the new head.
- **Re-reviews.** Each new head gets its own pass. Have the prompt find earlier first passes
  (start their bodies with a marker such as 🤖) and post only findings that aren't already in a
  review thread.
- **What gets posted.** Findings you'd stand behind with nobody checking, questions for the
  author, and notes worth their time (what was verified, what the verdict waits on). A question
  states as fact only what was checked, and says so when its premise is unconfirmed. Nits and
  unverified findings stay in the verdict.
- **Use the posting command exactly as allowed.** Run it on its own, with no `cd` or `&&` in
  front, so it matches the `--allowedTools` rule. Never write to GitHub any other way.
- **What to do on each exit:** posted, nothing to post, held (finish as an attended review, with
  the findings ready for you), refused (say why in the verdict).
- **Ask, don't just stop.** Once the review is posted or recorded, a run that has more to do asks
  you in its session, after recording the question so the card says it needs you: "approve this?"
  when the verdict is a plain approve and posting is on, or "post this for real?" after a dry
  run. Ending with findings that nobody sees is the failure to avoid.
- **End with the verdict** and what was posted, so the session reads well when you open it later.

## 2. The posting command

Allow this one command in `auto_flags`, e.g.
`{ "--allowedTools", "Bash(~/bin/post-review.sh:*)" }`, never `gh` as a whole. The review can
then post without a permission prompt, but only through checks you control. It should:

- **Post comment reviews only.** Refuse any `event` other than `COMMENT`. Approving goes through
  a separate entry point (below), and nothing requests changes.
- **Check the head.** Refuse unless `commit_id` is the PR's current head.
- **Refuse when you have a pending review on the PR.** GitHub allows one pending review per user,
  and the bot posts as you.
- **Require the marker** at the start of the review body and every comment, so people can tell a
  first pass from your own review.
- **Respect holds.** If `$REX_PR_HOLD_DIR/<owner>__<repo>__<number>` (lower case) exists, post
  nothing, record `held`, and exit with a code the prompt recognizes. Claude: Hold Posting…
  creates and removes these files.
- **Wait for the supervisor** when `REX_PR_SUPERVISOR` is set: refuse to post or record anything
  until the draft is approved (below).
- **Support posting modes.** An environment variable such as `POST_MODE` picks what posting does:
  `post` posts the comment review; `draft` creates a pending review instead, which only you see
  until you submit it; `dry-run` runs every check and records what would have been posted,
  without posting. Set the default in `auto_env` and change it one repo at a time with
  `auto_env_rules`. A draft's body is replaced by whatever you type in GitHub's "Finish your
  review" dialog, so in draft mode the prompt should put every note and question in an inline
  comment, and the command can refuse a draft with notes in its body.
- **Record every outcome** in `$REX_PR_AUTO_LOG`, including refusals.

Its modes: post a review; record "nothing to post" with the verdict; with a supervisor, record
that a draft was submitted; record that the review is asking you something (`awaiting: "you"`),
and record your answer when it posts nothing more.

**Approving.** Approving under your account counts toward a PR's required reviews, so keep it out
of the pre-allowed command: give it its own entry point that isn't in `auto_flags`, so Claude
Code's permission check sees every call. Have it refuse unless the log's last record for that
head asked you to approve, the supervisor approved the draft, the PR isn't held, dry run is off,
the head hasn't moved, and nobody has reviewed or commented since the review last read the PR.
For that last check, have the review record which reviews and comments it has read (their IDs
and update times), and have both the "approve?" question and the approve step re-fetch them and
refuse, printing what's new. Teammates review while a pass runs, and your answer can take a
while: run the check right before the approval goes up, not only when the review starts. The review runs it only after you answer yes. In Claude Code's auto
mode, the permission check is a classifier that reads the session, including your answer, so the
prompt's "only after a yes" is what you rely on there.

### The log

`$REX_PR_AUTO_LOG` holds one JSON object per line, appended. The watcher keys each record by
repository, PR number and head commit. For each head, the last record wins.

| Field | Needed | |
|---|---|---|
| `repo` | always | `owner/repo` |
| `number` | always | the PR number |
| `head` | always | the full head commit sha |
| `at` | always | when, in UTC: `2026-01-31T17:05:00Z` |
| `posted` | always | `true` only when a review was posted |
| `node_id` | posted | the review's GraphQL node ID. GitHub lists the bot's review under your login, and this is how the watcher tells it from one you submit yourself. Leave it out and the PR leaves the board after the first pass. |
| `url` | posted | the review's link, opened from the card |
| `comments` | posted, dry run | how many comments were (or would have been) posted |
| `open` | optional | how many items the review left unverified; the card adds "N unverified" |
| `verdict` | nothing to post | the verdict line; the card shows its first sentence |
| `dry_run` | dry run | `true` |
| `draft` | draft | `true`: a pending review only you see; `url` opens it, `node_id` is its ID |
| `held` | held | `true` |
| `refused` | refused | `true` |
| `awaiting` | waiting | `"supervisor"`: the draft is with the supervisor, and the pass isn't finished yet. `"you"`: the pass posted or recorded its result and asks you something in its session; it holds no slot, and its result shows once the session closes |
| `ask` | asking you | what it asks: `"approve"` or `"post"` (post a dry run's review for real) |
| `approved` | approved | `true` once you said yes and the approval was posted; `node_id` is the approval's |
| `dismissed` | dismissed | `true` when an approval the pass posted was dismissed later; `answer` says why |

## 3. The supervisor (optional)

An unattended review can claim more than it checked. A supervisor is a second Claude that reads
each draft and its evidence before anything is posted. It doesn't re-review the PR. It sends the
draft back when a claim has no evidence behind it, or when the verdict is stronger than the
evidence supports. Set `supervisor` in the reviews block (see the
[reviews README](README.md#supervisor)). Rex starts it in its own session, named with
`claude -n`, the first time a pass needs it.

Rex supplies the name (`REX_PR_SUPERVISOR`) and a folder (`REX_PR_SUPERVISE_DIR`). How the two
sides talk is up to your prompts and scripts. A layout that works:

- **One folder per PR head** under `REX_PR_SUPERVISE_DIR`, e.g. `owner__repo__N__<sha>`. The review
  writes `draft.md` there (the verdict, each finding, question and note, and evidence for each: a
  command and its output, or the file:line it read and at which revision) and, when it means to
  post, `review.json`.
- **Check freshness first.** Evidence can be cited and still stale. Have the supervisor diff the
  files the draft cites between the PR's merge-base and `origin/main`, and push back on any claim
  that rests on a file that changed there, or on current state read from the worktree.
- **Submit.** The review runs the posting command's submit mode, which records `awaiting`. Then it
  sends the supervisor one line naming the folder, with Claude Code's `SendMessage` to
  `REX_PR_SUPERVISOR`, and ends its turn.
- **Approve or push back.** The supervisor answers the sender with either APPROVED or PUSHBACK and
  numbered items. To approve, it runs one allowed command that writes `approved` in the folder:
  a hash of `draft.md` and `review.json`. Allow that command in the supervisor's `flags`. Don't
  allow it in the reviews' `auto_flags`, so a review can't approve its own draft.
- **Post.** The posting command checks the hash before it posts or records anything. An edit
  after approval changes the hash, so the review has to submit again.
- **Bound the rounds.** Have the supervisor approve once the draft is honest about what it didn't
  check, even if not everything was verified, so a disagreement can't loop forever.

If the supervisor isn't running when a review tries to send to it, the review should post and
record nothing, and say so in its verdict. Its `awaiting` record keeps the card on "with the
supervisor" until you close the review session.

## Turning it on

1. Write the review prompt's unattended section and the posting command. Run the command by hand
   against one of your own PRs in dry-run mode first.
2. In the reviews block, set `auto_prompt`, `auto_flags` and `auto_env` with dry run on
   everywhere. Optionally set `supervisor`.
3. In the `pr_inbox` block, set `auto_review` with low limits, e.g.
   `{ max = 1, per_repo = { default = 1 } }`, and a `hold_key`.
4. `rex config reload`, then restart the watcher. It reads `auto_review` only when it starts.
5. `rex do claude_pr_auto_review dry_run=true` shows what a check would start, without starting
   anything.
6. Let it run, and read a few finished sessions next to their "dry run: would post N" cards.
7. When you trust it for a repository, add an `auto_env_rules` entry that turns dry run off there.
   That also lets its reviews ask you to approve. Raise the limits when you're ready.

To run one pass by hand: `rex do claude_review pr=OWNER/REPO#123 auto=true`.

## When a card looks wrong

| Card | What happened | Where to look |
|---|---|---|
| first pass queued | the limits are full | the running passes; `auto_review` limits |
| didn't start: … | `claude_review` failed, e.g. more than one checkout matched | the message; `project_roots` |
| needs your OK in its session: approve it? / post it for real? | the pass is done and asks you | the session: answer it |
| stuck: needs you in its session | Claude is waiting on a prompt it shouldn't have asked yet: a question mid-review, or a command that `auto_flags` doesn't allow | the session; the prompt's unattended section or `auto_flags` |
| approved with your OK | you said yes, and the approval was posted | the PR |
| approval dismissed: … | the approval was dismissed later, e.g. over a teammate's finding | the PR |
| draft review ready for you | draft mode created a pending review | the PR: submit it from "Finish your review", or edit it first |
| with the supervisor | a submitted draft is waiting | the supervisor's session |
| ended without a result | Claude stopped before the posting command recorded anything | the session; the log |
| closed before a result | the review session was closed mid-run | nothing posts for that head; run one by hand |
| post refused; see its session | the posting command refused: a new head, a pending review of yours, or bad JSON | the session |
| held: its comments wait in its session | you held the PR; the findings are ready in the session | the session |
| session open: no first pass of the new head | a review session for the PR was already open when a new head arrived | close it, and the next check starts one |

A pass that ended without a result isn't retried for the same head. Run one by hand, or wait for
a new push. The watcher's record of what it started is `pr-auto-review.json`, next to the log.
