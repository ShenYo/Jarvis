# Review loop: a fresh reviewer before the owner's final check

> **中文摘要**：coding agent 開出 PR，或 owner 要求 review 時，先派一個沒參與實作、也沒繼承作者對話的 fresh reviewer agent 做初步 review。結果以機器帳號留成 PR comment，從不 Approve，也絕不以 owner 的帳號張貼。
>
> finding 分 blocker、concern、nit 三級，bot 的 finding 也照同樣三級分類；只有 blocker 擋共識，concern 須修或說明不修。某一輪沒有 blocker 就提早結束（重審的輪次以 `strong` 報告為準），最多 3 輪，round 2 起只看上一輪的 blocker、之後修掉的 bot blocker、回覆與新的 diff。第 3 輪仍有 blocker 就問 owner 是否再跑一輪。這套流程是最低要求：repository 自己的規則可以再多要求，但不能取消它。
>
> agent 開的 PR 一律先開成 draft，review、回覆與 bot comment 都在 draft 期間處理（Sourcery 預設跳過 draft，要留 `@sourcery-ai review`）。loop 結束後先等 head commit 的 check 跑完（最久 90 分鐘，repository 文件可另訂），再列一次 thread：共識且全過就轉正式，再 arm auto-merge；需要 owner 決定時轉正式但不 arm；有 check 失敗就留在 draft（repository 文件列為 known-flaky 的除外）。轉正式後才出現 check 失敗或要修的 blocker，解除已 arm 的 auto-merge、退回 draft，並張貼或將結尾留言改為 Stopped；若是不採納的 bot blocker，解除已 arm 的 auto-merge、維持正式狀態，並更新結尾留言請 owner 決定。GitHub 不給開 draft 時，改用 title 上的 `WIP: ` 之類標記代替。不是 agent 開的 PR 只留言，不改它的狀態。
>
> 預設由 `strong` tier 審查；先過機械排除（全為 `*.md`、≤ 100 行，且不碰
> 指示檔、Skill、Friday `payload/`、`docs/dispatch/`、`docs/git-guideline/` 或
> changelog），再由 Commander 判斷不改動任何規則或行為（理由寫入 brief、
> reviewer 標題與結尾留言），才改用 `default` tier；
> 不確定、owner 事前要求或 PR 自述改變行為時直接用 `strong`。`default`
> reviewer 回報不確定的 blocker 或 owner 於流程中要求時，將 `default` 報告與
> 作者回覆一併交由 `strong` 重審該輪並裁決各 blocker，以 `strong` 報告為準，
> 之後各輪維持 `strong`。

This loop runs when an agent opens a pull request, and when the owner asks an
agent to review one ("review #N"). It applies in every repository, in Claude
Code and in Codex. The design is in
[ShenYo/Jarvis#58](https://github.com/ShenYo/Jarvis/issues/58).

It is a floor. A repository's own rules may ask for more review, for example
an independent review before the PR opens, but they cannot remove this one.

The owner's approval stays the decision. Only the owner approves, as the code
owner. The reviewer's job is to make sure that, by the time the owner looks,
the obvious problems are already found and either fixed or argued.

## Never as the owner

Every comment in this loop is posted through the machine account, never the
owner's. Before you post anything, run `gh api user -q .login`. If it prints
anything but the machine account's login, which is `$JARVIS_AGENT_IDENTITY` in
the agent's environment (for example `ShenYo-Coding-Agent`), or if it fails (a Codex sandbox has no
network, for example), stop. Post nothing, and tell the owner. Comments posted under the
owner's account would be indistinguishable from the owner's own words.

## Open it as a draft

An agent opens every pull request as a draft (`gh pr create --draft`). The
review, the author's replies and the bots' threads all happen while it is a
draft, so that a ready PR tells the owner their turn has come. It stays a draft
until [How it ends](#how-it-ends) says to mark it ready. A Skill step that
marks the PR ready earlier, such as `implement-spec` step 8, does not apply.

This covers the PRs an agent opens. On a PR no agent opened, the owner's own
included, draft or ready, the loop never changes its state: do not mark it
ready or return it to draft, edit its title, or arm auto-merge. Only comment.
A PR exempt from the review ([When it runs](#when-it-runs)) opens as a draft
too: wait for its checks, and count them, as in [How it ends](#how-it-ends).
Unless one failed, or a required one is held back by the draft, mark it ready,
with no closing comment; otherwise it stays a draft and you tell the owner.

- **Sourcery** skips drafts unless its "Review draft pull requests" setting is
  on ([its docs](https://docs.sourcery.ai/reviews/configure/)). Where it reviews
  the repository, comment `@sourcery-ai review` on the draft once it is open,
  which asks for
  [a review on demand](https://docs.sourcery.ai/Code-Review/Code-Reviews-on-Pull-Requests/Interacting-with-Sourcery/).
  On [#160](https://github.com/ShenYo/Jarvis/pull/160) it reviewed the draft
  after that comment. If no review has come when the loop ends, list that under
  "Not verified".
- **Where GitHub refuses `--draft`,** mark the title as work in progress
  instead: the repository's own convention, or `WIP: ` before the title.
  Wherever this document says to mark the PR ready, remove the mark instead, and
  never arm auto-merge while it is there. Wherever it says to return the PR to
  draft, add the mark back (`--title "WIP: $title"`). Never write an existing
  title into command text, where it can run as code: read it into a variable in
  the same command,

  ```sh
  title=$(gh pr view <n> -R <owner/repo> --json title -q .title) &&
    gh pr edit <n> -R <owner/repo> --title "${title#"WIP: "}"
  ```

  with the repository's own mark in place of `WIP: ` where it has one, kept in
  its quotes (unquoted, `[WIP] ` matches nothing). A title lint that fails only on the mark is no reason to leave it out, and does not
  count as a failed check. Try `--draft` first:
  [GitHub's docs](https://docs.github.com/en/rest/pulls/pulls#create-a-pull-request)
  limit drafts in private repositories to Team and Enterprise Cloud plans, but a
  private repository on a free personal plan has accepted one.

## When it runs

Run it for every pull request an agent opens, and whenever the owner asks for
a review. When the owner asks, the session dispatches a fresh reviewer, even for
a PR it did not write; it does not review the PR itself. Two kinds of PR are exempt:

- **A release PR** that only renames `## Unreleased` to a version.
- **A PR the owner asks to skip.** The owner names the PR.

Size the review to what the PR changes:

| The PR changes | The review includes |
| --- | --- |
| Code that runs: a guard, a hook, a script | Run the tests. Write mutants of the new code and report the ones that survive. Reproduce each risky scenario in a sandbox. |
| Only documentation | Every command and flag checked against its source. Every link and anchor resolved. Both language versions in parity where the repository has pairs. Nothing lost from moved text. |
| Configuration or rules | The change checked against every rule it touches. |

Whatever the row, check the PR against the repository's own rules: its
`AGENTS.md` and `docs/git-guideline/`, and in a Friday consumer also the rules
Friday installs (`.agents/docs/`, among them the Git safety boundary).

## Who reviews

The reviewer must be a fresh agent. It must not have written the change, and it
must not inherit the author's conversation.

Reviews run on the `strong` tier of [`model-routing.md`](./model-routing.md),
except that an eligible small docs-only PR uses a fresh `default`-tier agent
(same vendor, report form, loop and rounds). A PR is eligible only when it
passes these mechanical exclusions, which need no judgment and which the
author cannot argue past, and then the Commander's judgment below:

- every changed file is `*.md`;
- `gh pr view <n> --json additions,deletions,files` shows at most 100 changed
  lines (`additions + deletions <= 100`);
- no changed file is an instruction file loaded by location (any `AGENTS.md`,
  `CLAUDE.md` or `GEMINI.md` at any level and in any letter case, or anything
  under `.agents/`, `.claude/`, `.codex/`, `.gemini/` or `.github/`), a Skill
  (`SKILL.md`, a Skill's directory, or anything under `skills/`), a Friday
  `payload/` file, anything under `docs/dispatch/` or `docs/git-guideline/`,
  or a release changelog (`CHANGELOG.md`, `docs/changelog/**`). A renamed
  file is judged by both its old and new paths
  (`git diff --name-status --no-renames <base>...<head>` shows both).

Within those limits, the Commander judges that the PR changes no rule, procedure
or behaviour that agents or people follow (for example prose clarity, typos,
examples or links), and writes that judgment and its reason in the review brief,
the reviewer's report header (for example `default tier: README typo`) and the
closing comment (Ready or Stopped). The Commander is the PR's author, which is
why the exclusions above come first. On the `default` tier, that judgment is a
claim for the reviewer to check; if the PR changes a rule, procedure or
behaviour, the reviewer lists it under `Unsure blockers:`, which triggers the
`strong` re-review. A file that documents rules agents follow (for example
`docs/guard.md`, `docs/agent-identity.md` or `docs/session-notes.md`) is never
judged eligible.
When unsure, use `strong`.

When the owner asks up front, or the PR's own text says it changes behaviour,
review runs on `strong` from the start. When a `default`-tier reviewer lists
anything under `Unsure blockers:` (or the owner asks for `strong` mid-loop),
the `default` report is still posted and the author answers its findings like
any other. The Commander then runs that round again on `strong` at the PR's
head when dispatched (including any fixes pushed in reply to the `default`
report), with that round's inputs (round 1: the whole PR; later rounds: the
earlier blockers, the author's replies and the new diff), plus the `default`
report and the author's answers to it as claims to check. The `strong` reviewer
rules on each `default` blocker (upheld or not, with a reason) and lists any
upheld blocker that is not yet fixed in its findings table, so the verdict
reflects it. Its report is posted as `round <n> (strong re-review)` and governs
that round: a `default` blocker holds consensus until the `strong` re-review
rules on it, and one the `strong` report does not uphold no longer holds
consensus. The next round's diff starts from that re-review's head, round
numbers do not change, and every later round stays on `strong`. When the owner
asks for `strong` after the loop has ended (a Ready or Stopped comment is
posted), that is a round the owner asks for ([How it ends](#how-it-ends)); if
every earlier round ran on `default`, it reviews the whole PR as in round 1
and also gets the last round's blockers and the author's replies as claims to
check, ruling on each under `Rulings on default blockers:` and listing any
upheld, unfixed blocker in its findings table as in a re-review.

- **A PR opened from Claude Code:** dispatch a subagent on the `strong` tier
  (or `default` for an eligible PR) of
  [`model-routing.md`](./model-routing.md), not a fork, with the review
  brief in
  [`prompt-templates.md`](./prompt-templates.md#5-review-a-fresh-verifier-never-the-author).
- **A PR opened from Codex:** on Codex's `strong` tier (or `default` for an
  eligible PR) in [`model-routing.md`](./model-routing.md), dispatch a pure
  inspection review as a native child with `fork_turns: "none"` and a
  self-contained brief, or
  as `codex exec --ephemeral --sandbox read-only -m <model> -c
  model_reasoning_effort=<effort>`. When the review runs tests or writes
  mutants, dispatch it like a writer in its own worktree or `git archive`
  copy, integrating nothing: `codex exec -C <copy> --skip-git-repo-check
  --sandbox workspace-write -m <model> -c model_reasoning_effort=<effort>`
  (`--skip-git-repo-check` is required on a `git archive` copy because it is
  not a Git repository; writers in a real worktree omit it; see
  [`codex.md`](./codex.md)). Because `codex exec` runs with no network (`gh`
  fails), the Commander puts the PR's CI state and diff (or the commit range
  in `<copy>`) into the brief. You can also ask the owner to have Claude Code
  review it.
- **A PR opened from agy:** on agy's `strong` tier (or `default` for an
  eligible PR), run a fresh headless agy
  with the review brief: `agy --model '<display name>' --mode plan
  -p="$(cat <brief>)"` for inspection only, or `cd <copy> && mkdir -p .tmp &&
  TMPDIR="$PWD/.tmp" agy --model '<display name>' --mode auto
  -p="$(cat <brief>)"` in a throwaway copy when the review runs tests or
  mutants (per Antigravity's headless docs, `default` mode soft-denies shell
  commands and outside-workspace writes are soft-denied even in `auto` mode,
  so `TMPDIR` must stay inside the copy for `mktemp`; commands not
  auto-approved need `permissions.allow` in
  `~/.gemini/antigravity-cli/settings.json`). It is UNVERIFIED whether `agy`
  forwards `TMPDIR` to the shell that runs commands (a long-lived `agy --hub`
  may run them), so the brief must also tell the agent to `export
  TMPDIR=<copy>/.tmp` itself before running tests. You can also ask the owner
  to have Claude Code review it.

The reviewer is always the one named here. A Skill whose description claims
review requests, such as `orchestration` ("Have Codex (or Claude) review this
and report back" means an Orca worker), does not apply to this loop.

In round 1 the reviewer gets the PR, its description and the issue, and nothing
of the author's reasoning, and reviews the whole PR. From round 2 on it reviews
only the previous round's blockers and any bot blocker fixed since, the
author's replies to them, as claims to check, not as evidence, and the diff of
the commits pushed since that round. A
defect it finds in that diff is a finding like any other.

The reviewer never writes to the shared working tree. It runs tests, mutants
and probes in a throwaway copy that the brief names, for example a
`git archive` of the PR's head commit. It restores nothing because it changed
nothing, and leaves no process running.

## How it reports

The reviewer never approves and never requests changes. That holds even where a
repository's own rules would let a reviewing agent approve, because only the
owner's approval counts here. The coding agent posts each reviewer report
**verbatim**, as one PR comment per report (a re-reviewed round has two),
through the machine account. It puts its own replies in a separate comment,
never under the reviewer's label.

Each finding has one severity:

| Severity | The reviewer gives it when | Effect |
| --- | --- | --- |
| `blocker` | It can name a concrete scenario in which the change gives a wrong outcome: wrong behaviour, a broken repository rule or safety boundary, a contradiction of the spec or the owner's decisions, a failing test, a security hole. With no such scenario, the finding is not a blocker. | Blocks consensus until fixed, or declined with a reason the next round (or a `strong` re-review, or the owner for a bot finding) accepts |
| `concern` | It has a reasoned improvement but no such scenario: an incomplete explanation, a missing edge-case test, an inconsistency that would lead nobody to act wrongly. | Each one is fixed or declined with a reason; none blocks consensus |
| `nit` | It is a style preference: wording, wrapping, naming. | The author's call; answer in one line (fixed, or left as is) |

The verdict is `NEEDS WORK` when the report has a blocker, and `NO BLOCKERS`
otherwise. The report looks like this:

```markdown
**Reviewer: fresh <runtime and model>, <tier> tier (did not write this change)**: round <n> of 3 | round <n> (strong re-review) | round <n> (asked by the owner)

Verdict: NO BLOCKERS | NEEDS WORK

| Severity | Where | Why (a blocker: scenario → wrong outcome) | Fix |
| --- | --- | --- | --- |
| blocker / concern / nit | `path:line` | … | … |

Unsure blockers: none | <list> (default tier only)
Rulings on default blockers: <blocker, by its where/why> upheld: <reason> | not upheld: <reason>
Surviving mutants: … (code changes only)
Not checked: … (why)
```

Name the tier actually used in the Reviewer header so the owner can see it,
for example:
`fresh <runtime and model>, default tier: README typo (did not write this
change)` or
`fresh <runtime and model>, strong tier (did not write this change)`.
An unsure blocker is still listed in the findings table as a `blocker` and
holds consensus until the `strong` re-review rules on it; `Unsure blockers:`
is only an escalation flag for the Commander, not a fourth severity. Include
`Rulings on default blockers:` only on a `strong` re-review or an owner-asked
`strong` round after a `default`-only loop; list any upheld, unfixed `default`
blocker as a `blocker` in the findings table so the verdict reflects it.

## How the coding agent responds

For every blocker and concern, reply in the PR with one of these:

- **Fixed in `<commit>`**, with what changed, and the test or check that now
  fails without the fix.
- **Not taking this**, with the reason.

Answer a nit in one line: fixed, or left as is.

When the round had a blocker and the loop has not hit its stop rule
([How it ends](#how-it-ends)), push the fixes, then run the next round, giving
the reviewer what [Who reviews](#who-reviews) says. When it had none, the loop
has ended ([How it ends](#how-it-ends)).

Findings from other review bots, such as Sourcery, get one of the same three
severities, which the coding agent gives them by the definitions above,
whatever the bot's own label, and answered in their review threads as above.
A bot's blocker does not start a round by itself: if another round follows,
that round checks its fix; if not, the fix is a commit after the last round
([How it ends](#how-it-ends)). If you decline a bot's blocker, do not resolve
the thread: mention the owner (`@<owner>`) for their decision, and list it
under "Open disagreements". Until the owner decides, it is not consensus and
auto-merge is not armed ([How it ends](#how-it-ends)).

Then resolve every other bot or reviewer thread yourself, whether fixed or
declined with a reason. A thread the owner opened is the owner's to resolve:
answer it, and leave it. Leave a bot or reviewer thread open only when it
needs the owner's decision, as a declined bot blocker does, and then mention
the owner in it (`@<owner>`) and say what has to be decided. The owner reads an
open thread as "this needs me".

## How it ends

A round whose report has no blocker ends the reviewer rounds, in any round up
to the third, or in a round the owner asked for. It is consensus unless a
declined bot blocker is still open for the owner. The coding agent then
answers that round's concerns and nits, and any remaining bot findings,
without another round, and lists every commit pushed after that round
(whether it fixes a concern, a nit or a bot finding) in the "Ready" comment,
since no reviewer has seen them.

Then do these in order, before any closing comment.

**First, wait for the checks.** If commits were pushed after Sourcery's last
review, comment `@sourcery-ai review` again before you wait, so that its check
is part of the wait. A bot's review can be a check itself, as `Sourcery review`
is, so its findings may arrive only now.

Read the repository's `.github/workflows` for `draft` conditions and
`ready_for_review` triggers, and compare with the checks the base branch
requires (`gh api repos/<owner>/<repo>/rules/branches/<base>`, or its branch
protection): a check that cannot run on a draft may show in no list of results.
Where the required checks cannot be read, as on a private repository on a free
plan (HTTP 403), treat every check as required.

Wait no longer than the bound: 90 minutes from the last push, unless the
repository's docs set another. Poll in a background task where the CLI has one
(`run_in_background` in Claude Code), never with one foreground `--watch`, which
a tool's own time limit cuts off; macOS has no `timeout`. After a step that
starts a new check on a head whose earlier checks already finished (commenting
`@sourcery-ai review`, or running `gh pr ready` for a ready-only check), the
wait must not end before that check appears; put its name in `<check>`
(`Sourcery review`, or the required check's name; add one `and` clause per
check if more than one is expected, and omit the `and` half when waiting after
a push with no extra check to appear). Set `end` earlier by
the minutes already gone since the push:

```sh
end=$(($(date +%s) + 90 * 60))
until [ "$(gh pr checks <n> -R <owner/repo> --json name,bucket -q '(map(select(.bucket == "pending")) | length) == 0 and (map(select(.name == "<check>")) | length) > 0')" = true ] ||
  [ "$(date +%s)" -ge "$end" ]
do sleep 180; done
gh pr checks <n> -R <owner/repo> --json name,bucket
```

A check still `pending` at the bound counts as failed, as does a `fail` or
`cancel` one, and a required or expected check that never appears by the bound
(not started). A skipped one (`skipping`) counts as passed. The one exception
is a required check that is skipped, or not started, because the PR is a draft:
it keeps the draft (below). A repository with no checks has nothing to wait for.

**Second, list the PR's review threads again,** since a bot may have commented
in the meantime:

```sh
gh api graphql -f query='query{repository(owner:"<owner>",name:"<repo>"){pullRequest(number:<pr>){reviewThreads(first:100){pageInfo{hasNextPage endCursor} nodes{isResolved path comments(first:1){nodes{author{login} url body}}}}}}}'
```

Answer any new finding as in
[How the coding agent responds](#how-the-coding-agent-responds); after a push,
wait for the checks again. Every thread must be resolved except the owner's own
and those left open for the owner's decision. If `hasNextPage` is true, repeat
the query with `reviewThreads(first:100,after:"<endCursor>")` until it is false.
A ruleset that requires conversation resolution blocks the merge, and an armed
auto-merge with it, until every thread is resolved.

**Third, find the ending.** How the loop and the checks ended decides the PR's
state:

| Ended with | The PR | Auto-merge |
| --- | --- | --- |
| Consensus, every check passed or known-flaky, nothing for the owner to decide beyond a known-flaky required check | Mark it ready | Arm it where allowed, if every required check passed |
| Anything that needs the owner: a stopped loop, a declined bot blocker, an open question | Mark it ready | Do not arm it |
| A failed check the repository's docs do not name known-flaky, or a required check held back by the draft, however the loop ended | Leave it a draft | Do not arm it |

**With such a check,** post no Ready comment. Tell the owner, in the PR and in
the session, which check failed or is held back, and why a failure looks related
to the change or not; a stopped loop also posts its Stopped comment. The owner
decides: fix it, run it again, or name it a known-flaky check for that
repository. After a fix or a re-run, wait for the checks again and find the ending again; a fix goes under
"Fixed after the last round, not re-reviewed". A check the owner names counts as
named from then on, for this PR too; an agent writes the entry in that
repository's docs in a separate PR, unless the owner commits it. For a check
held back by the draft, the owner can also have you mark the PR ready so that it
runs: step 4 below then applies (expecting that required check in the wait
loop). Once it passes, go on from step 2, unless a Stopped comment was already
posted, in which case update it and go to step 5.

**Otherwise,** in this order (a failed check the repository's docs name
known-flaky counts as passed, and the closing comment lists it):

1. Mark the PR ready: `gh pr ready <n> -R <owner/repo>`. If that fails, post
   the closing comment under the "Stopped" heading with the error, arm nothing,
   and tell the owner: the comment never claims a state the PR is not in.
2. Post the closing comment, below. If a known-flaky required check failed,
   list "run it again or merge" under "The owner must decide".
3. Arm auto-merge when nothing needs the owner and every required check passed.
   A known-flaky required check that failed still blocks GitHub's merge, so
   leave auto-merge unarmed.
4. Wait for any check that marking it ready, or a fix you push for a new
   finding, starts, within the same bound, using the wait loop above with that
   check's name (`Sourcery review` after `@sourcery-ai review`, or the
   ready-only required check's name after `gh pr ready`). Then list the threads
   again and answer new findings:
   - **A late blocker you will fix, or a new check (not known-flaky) that fails
     or is still running at the bound:** disarm if armed
     (`gh pr merge <n> --disable-auto -R <owner/repo>`), return the PR to draft
     (`gh pr ready <n> --undo -R <owner/repo>`, or restore the WIP mark), and
     post, or update, the closing comment under the "Stopped" heading with the
     reason. Push the fix (or resolve the failed check), then wait and find the
     ending again, which arms auto-merge again where allowed.
   - **A late bot blocker you decline:** disarm if armed
     (`gh pr merge <n> --disable-auto -R <owner/repo>`), keep the PR ready, and
     post, or update, the closing comment so the declined blocker appears under
     "Remaining blockers", "The owner must decide", "Open disagreements", and
     "Threads left open for the owner", as the second row of the table above
     does, and go to step 5.
5. Tell the owner, in the session too, that the PR is ready for their review, or
   what they have to decide.

On a PR no agent opened, leave out every change of state above and only
comment.

A push the owner asks for after the PR is ready keeps it ready. Wait for the
new head's checks, within the same bound, list the threads again, answer them,
and tell the owner the result, naming every check that failed or has not
finished. With such a check that is not known-flaky, or a new blocker, disarm
auto-merge.

The closing comment:

```markdown
**Ready for the owner's final check** | **Stopped after round <n>: needs the owner**

- Remaining blockers, a declined bot blocker included: none | <list>.
- The owner must decide: nothing | <list>.
- Known-flaky checks that failed: none | <list>.
- Rounds: <n>. Fixed: <list>. Declined, with the reasons in the threads: <list>.
- Reviewer tier: strong | default (eligibility: <reason>).
- Fixed after the last round, not re-reviewed: none | <commits>.
- Open disagreements: none | <list>. A disagreement from a review thread is also
  listed below; one from the reviewer's round comment links that comment.
- Threads left open for the owner, the owner's own included: none | <comment urls>.
- Not verified, and why: <list>.
```

**Arming auto-merge** comes after `gh pr ready`, since
[a draft cannot be merged](https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/proposing-changes-to-your-work-with-pull-requests/about-pull-requests).
Where the repository's own Git rules allow it, or
[`docs/git-guideline/safety-boundary.md`](../git-guideline/safety-boundary.md)
where the repository has none, the coding agent arms it with
`gh pr merge <n> --auto --squash -R <owner/repo>`. That is only where the base
branch requires the code owner's approval; the guard verifies it. The
repository's own rules decide whether the agent arms it. A Friday consumer's
shipped safety boundary still makes enabling auto-merge a person's checkpoint,
so there it never does until its installed Friday release includes the check
from [ShenYo/Friday#96](https://github.com/ShenYo/Friday/issues/96); after
that, only where that check passes.
Do not arm it while anything needs the owner's decision. A thread the owner
opened, which you have answered and which leaves nothing to decide, does not
count: arm it, and the merge waits until the owner resolves that thread.

**If round 3, or a round the owner asked for, still reports a blocker,** stop
the loop. Fix or answer it as above, then end as above, with the closing
comment under the "Stopped" heading and the remaining blockers listed, and ask
the owner whether to run another round. Do not arm auto-merge. A round the
owner asks for is reviewed like round 2 (except after a `default`-only loop, where
[Who reviews](#who-reviews) gives the whole-PR scope), and it ends the loop
when its report has no blocker.

## What the owner does

The owner reads the closing comment (Ready or Stopped) and the PR, then approves as **ShenYo** in a
browser signed in as ShenYo.

- If the coding agent armed auto-merge, the approval merges the PR once its
  checks pass ([ShenYo/Jarvis#56](https://github.com/ShenYo/Jarvis/issues/56)).
- Otherwise, the owner merges too.
