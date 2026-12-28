# Template: the overview

Fill in what is between `<` and `>`. Write in the owner's language, headings,
column names and bold labels included. Everything after the block is for you and
stays out of the reply.

```markdown
# <Project>

<What it is and who uses it: one or two sentences.>

**Why it exists:** <the problem it solves, one sentence.>

## How it fits together

| Part | What it does | Where |
| --- | --- | --- |
| <part> | <one sentence> | <link to the folder or document> |

## Big items

| Item | What it is about, and where it stands | Look here when | Dig in |
| --- | --- | --- | --- |
| <item> | <one or two sentences> | <the situation that sends you here> | <GitHub document, issue or pull request>; <vault epic or story> |

## In progress

- <What is being done now, in plain words> (<link>)

## Coming up

- <date>: <what is to be decided or checked> (<link>)

## Watch out for

- <A trap that still applies, and what to do> (<link>)

**Sources:** <GitHub, checked today; the vault, or "no vault on this machine">. <Each disagreement between them, or what could not be checked.>
```

## Limits

| Section | At most |
| --- | --- |
| How it fits together | 7 rows |
| Big items | 6 rows: open ones first, then the most recently changed; leave out the rest |
| In progress | 5 lines; group related pull requests in one, and mark paused work as paused |
| Coming up | the 4 nearest, only what has a date or a named condition |
| Watch out for | 3 lines, from the vault's `lessons.md` or the repository's documents |

## Filling it in

- **Big items** are the vault's epics, each story in `overview.md` that belongs
  to none, and each epic issue on GitHub that these do not cover. Where the
  vault gives no epics, also group the documents, issues and merged pull
  requests that are left over, and mark each row you grouped "(inferred)".
- **An item's name** is the goal it serves, not an issue's title. Stories and
  issues with one goal share a row.
- **Dig in** puts the GitHub link first, since it opens on any machine. A vault
  link is the note's absolute path on this machine.
- **Figures** stay out, except one that is the point of the item.
- **A draft** from the vault is marked as a draft.

## Checklist

- The reply is this template, filled in, with no section added.
- No section is over its limit, and no table cell is over two sentences.
- Every item in "Big items" and "In progress" has a link you have seen in a
  source, not one you made up.
- The state of each issue and pull request comes from `gh` in this run, or the
  sources line says it is unchecked.
- Someone who has never seen the project could say what it is for after the
  first two lines.
