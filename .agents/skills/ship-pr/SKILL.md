---
name: ship-pr
description: Checklist for taking a pull request through the owner's review loop, from opening the draft to the closing comment. Use when you open a pull request in the owner's repositories, or the owner asks you to review or finish one ("review #N").
---

# Ship a PR

The review loop is
[`docs/dispatch/review-loop.md`](../../../docs/dispatch/review-loop.md). It is
the rule; this list only fixes the order. Each step names its section: read that
section for the detail, and follow the document where this list is shorter. A
step is done when its "Done" line holds. Never write a step's result from memory:
read the PR first.

## 1. Check who you are posting as

Section: [Never as the owner](../../../docs/dispatch/review-loop.md#never-as-the-owner).
Done when `gh api user -q .login` printed the machine account, or you stopped
and told the owner.

## 2. Decide whether the loop applies

Section: [When it runs](../../../docs/dispatch/review-loop.md#when-it-runs) and
the last paragraph of
[Open it as a draft](../../../docs/dispatch/review-loop.md#open-it-as-a-draft).
Done when you know which of three cases this is: the loop (every PR an agent
opens, and any PR the owner asks you to review), an exempt PR (a release PR, or
one the owner named to skip), or a PR no agent opened, where you only comment.

## 3. Open it as a draft

Section: [Open it as a draft](../../../docs/dispatch/review-loop.md#open-it-as-a-draft).
Done when the PR is a draft, or carries the WIP mark where GitHub refuses
drafts, and the Sourcery comment is posted where that section asks for it.

## 4. Dispatch a fresh reviewer

Sections: [When it runs](../../../docs/dispatch/review-loop.md#when-it-runs)
(the review's size, and the repository's own rules) and
[Who reviews](../../../docs/dispatch/review-loop.md#who-reviews) (tier,
runtime, round inputs). The brief is
[`prompt-templates.md` section 5](../../../docs/dispatch/prompt-templates.md#5-review-a-fresh-verifier-never-the-author).
Done when a fresh agent, not a fork, has the brief and the tier's reason is in
it.

## 5. Post its report

Section: [How it reports](../../../docs/dispatch/review-loop.md#how-it-reports).
Done when the report is one PR comment, verbatim, posted as the machine
account, and your replies are in a separate comment.

## 6. Answer every finding

Section:
[How the coding agent responds](../../../docs/dispatch/review-loop.md#how-the-coding-agent-responds).
Done when every blocker and concern has "Fixed in `<commit>`" or "Not taking
this", every nit has a line, each bot finding has a severity and an answer, and
every thread is resolved except the owner's own and those left for the owner.

## 7. Run the next round, or stop

Sections: the end of
[How the coding agent responds](../../../docs/dispatch/review-loop.md#how-the-coding-agent-responds)
and the last paragraph of
[How it ends](../../../docs/dispatch/review-loop.md#how-it-ends). With a
blocker, push the fixes and go back to step 4 for the next round; with none, go
on. Done when the last round had no blocker, or round 3 (or a round the owner
asked for) still did and you stopped: then post "Stopped", ask the owner about
another round, and arm nothing.

## 8. Close it

Section: [How it ends](../../../docs/dispatch/review-loop.md#how-it-ends).
Run its numbered steps in its order, and its **After ready** rules when a push,
a failed check or a head change comes up after the PR is ready: wait for the
checks, list the threads again, keep the draft or mark it ready, wait for the
checks that start on ready, post the closing comment, then arm auto-merge last,
only where it says to. On a PR no agent opened, leave out every state change.
Done when the closing comment's `Head` is the PR's head, or the owner has been
told why the PR stays a draft.

## 9. Tell the owner

Section: step 6 of [How it ends](../../../docs/dispatch/review-loop.md#how-it-ends).
Done when the owner has been told in the session that the PR is ready, or what
they must decide.
