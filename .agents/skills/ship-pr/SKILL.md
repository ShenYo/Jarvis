---
name: ship-pr
description: "Checklist for taking a pull request through the owner's review loop, from opening the draft to the closing comment. Use when you open a pull request, when the owner asks you to review or finish one ('review #12'), or when you resume one."
---

# Ship a PR

The review loop is `~/.Jarvis/docs/dispatch/review-loop.md`: open it at that
path. It is the rule; this list only fixes the order. Each step names the
sections to read there for the detail, and where this list is shorter, the
document holds. A step is done when its "Done" line holds.

While the owner has said that nothing can be posted as the agent, read "When
nothing can be posted as the agent" first. On a PR an agent opened, wherever this
list posts or looks for a comment, use the "Independent review" section of the
description; on any other PR, keep the review in the session. In step 1 expect
the operator's login; for Sourcery and bot threads follow that section's "Bots"
rule instead of steps 3 and 6; in step 8 arm nothing.

Resuming a PR: do steps 1 and 2. Unless it is exempt, read the PR and its
comments, and start at the first row that fits:

| The PR shows | Start at |
| --- | --- |
| A closing comment, and no round asked for since | Step 8, from the resuming paragraph of "How it ends" |
| No reviewer report, or a round the owner asked for that has no report yet | Step 4 |
| A last report with a finding not answered, or a fix not pushed | Step 6 |
| A last report fully answered | Step 7 |

## 1. Check who you are posting as

Read: "Never as the owner".

Done when `gh api user -q .login` printed the machine account, or you stopped
and told the owner.

## 2. Pick the route

Read: "When it runs", "Open it as a draft".

Take the first row that fits:

| The PR | Route |
| --- | --- |
| No agent opened it, the owner's own included | Steps 4 to 9, only commenting: never change its draft state or `draft` label, its title or its auto-merge. Skip step 3. |
| Exempt: a release PR that only renames `## Unreleased`, or one the owner named to skip | Step 3, then wait for its checks and count them as "How it ends" says. Mark it ready with no closing comment, or keep the draft and tell the owner, as "Open it as a draft" says. Skip steps 4 to 8; arm nothing. |
| Any other PR an agent opened | Every step. |

Done when you have named the row.

## 3. Open it as a draft

Read: "Open it as a draft".

Skip this step for a PR that already exists: it keeps its state.

For the second PR of one piece of work: where the vault the personal instructions
name exists, see that the work has a story there, and open one if not.

Done when the PR is a draft, or carries the `draft` label where GitHub refuses
drafts, and the Sourcery comment is posted where that section asks for it.

## 4. Dispatch a fresh reviewer

Read: "When it runs" (the review's size, and the repository's own rules) and
"Who reviews" (tier, runtime, and what each round's reviewer gets). The brief
is section 5 of `~/.Jarvis/docs/dispatch/prompt-templates.md`. No other review
Skill replaces this reviewer.

Done when a fresh agent, not a fork, has the brief, with the reason in it when
the tier is `default`, and its `Class: <class>, round <n> of <max>` line stands
in the prompt or message itself, not only in a brief file it points to.

## 5. Post its report

Read: "How it reports".

Done when the report is one PR comment, verbatim, posted as the machine
account.

## 6. Answer every finding

Read: "How the coding agent responds".

Done when, in a comment separate from the report, every blocker and concern has
"Fixed in `<commit>`" or "Not taking this" with its reason, and every nit has a
line; each bot finding has a severity and an answer in its thread; and every
thread is resolved except the owner's own and those left for the owner. Every
fix is pushed; on a PR already marked ready, follow **After ready** in "How it
ends" before you push.

## 7. Run another round, or go to the ending

Read: "Who reviews", "How many rounds", "How the coding agent responds", and the
last three paragraphs of "How it ends".

Take the first row that fits:

| The round just answered | Next |
| --- | --- |
| A `default` report, with anything under `Unsure blockers:` or the owner asking for `strong` during the loop | Step 4: the same round again, on `strong`. |
| No blocker, or only blockers whose fix the document says needs no further round | Step 8, with the "Ready" heading. |
| A blocker, with no round left that the document allows without asking, or in a round the owner asked for | Step 8, with the "Stopped" heading: do the round check in "How many rounds", show its three answers and its recommendation (close, by default) when you ask whether to run another round, and arm nothing. |
| Any other blocker | Step 4, for the next round. |

Done when you have named the row.

## 8. Close it

Read: "How it ends", all of it.

Run its numbered steps in its order. They list the threads three times: on the
draft, after the PR is ready, and just before arming auto-merge, which comes
last and only where step 6 there allows it. Once the PR is ready, its **After
ready** rules apply to a push, a failed check, a head change, and a late bot
blocker you decline.

Done when the closing comment's heading and `Head` match the PR as it is now,
and auto-merge is armed or you can say which rule keeps it off; or the PR stays
a draft and the owner has been told why.

## 9. Tell the owner

Read: "How it ends", step 6.

Done when the owner has been told in the session that the PR is ready, or what
they must decide.
