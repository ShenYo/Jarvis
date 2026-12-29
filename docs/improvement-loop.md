# Improvement loop

> **中文摘要**：讓工作流程從每一輪的結果學習。小問題和個案修好就好，不展開檢討；重複發生或後果嚴重時才往下做。值得追蹤的優化，在 issue 寫下現在的數字、目標和檢視日期，時間到就決定保留、調整或移除。同一個錯再發生，或後果嚴重時，先想能不能拿掉步驟或寫成 script，最後才加規則。實際怎麼做由負責的 agent 判斷。

The workflow should learn from its own results: what a round shows changes how
the next one is done. The agent in charge of the work decides how much of this
page a case needs.

## Keep it in proportion

Most cases end here: fix it, say so in the pull request or the reply, and go on.
A small slip, a one-off or a cheap mistake needs no issue, no rule and no look
at the whole workflow.

Go further only when one of these holds:

- it happened before, or will clearly happen again;
- it cost much, or could have: lost work, a safety boundary, a blocked project;
- the change was made for an effect that only shows later.

## An improvement whose effect shows later

1. **Before the change**, write in one issue: the figure now, the target, how it
   is measured, and the date to look again. Without a figure, write what you will
   look at. An issue that exists already will do.
2. Give the issue the label `review-due`, which you create where it is missing,
   and put the date in its title:
   `(review 2027-01-25)`.
3. **On the date**, decide: keep, adjust or remove. Write the figures and the
   decision there. Too early to tell: set one new date. Still unclear then:
   prefer the simpler side, which is often to remove it or to stop watching.

List what is due, in each repository you work in:

```sh
gh issue list -R <owner/repo> --label review-due
```

Look at the list when a round of work ends, and when the owner asks what is open
or what comes next. A reminder in a session is lost with it; the issue is the record.

## A mistake

1. Fix it.
2. Look briefly where it would have left a trace: the lessons, the issues, the
   pull request. Minutes, not an audit.
3. A one-off that was not serious: stop. Record a lesson only if it would save someone time.
4. It repeats, or it was serious: change the process, with the first of these
   that is enough:
   1. drop the step that goes wrong;
   2. make it a script, or let a tool that exists do it;
   3. add a check that fails when it goes wrong;
   4. propose a rule, in the home that
      [Where a note goes](./session-notes.md#where-a-note-goes) gives it.

A new rule, check or script costs something in every session after it. If a case
does not clearly pay for that, leave the process as it is.
