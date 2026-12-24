# Where the two guards differ

> **中文摘要**：Jarvis guard 與 Friday guard 對同一指令給出不同結果的案例，每列附原因。本表由 `tests/guard-corpus.jsonl` 產生，請勿手改。

Generated from [`tests/guard-corpus.jsonl`](../tests/guard-corpus.jsonl) by
`python3 tests/guard-corpus.py table`; `tests/guard-corpus.sh` fails when the two disagree.
Do not edit it by hand.

`block` refuses, `ask` prompts the person, `allow` passes, and `instruction-only` passes
although a written rule covers the command. Only the hooks are tried: the Jarvis
permission rules in `guard.json` and both repositories' Git hooks are not. Friday's
outcomes are those of its `v1.10.0` release. A row records what each guard does today; it
does not say that both answers are right.

63 of 129 cases differ.

| Case | Command | Jarvis | Friday | Reason |
| --- | --- | --- | --- | --- |
| commit-heredoc-names-force-push | `git commit -F - <<'EOF'⏎fix: refuse git push --force⏎⏎Body only.⏎EOF` | allow | block | Friday strips quoted strings only, so a heredoc body is read as command text |
| force-push-refspec | `git push origin +feat/x` | block | instruction-only | Friday leaves this to its pre-push Git hook; its command guard has no pattern for it |
| push-mirror | `git push --mirror backup` | block | instruction-only | Friday leaves this to its pre-push Git hook; its command guard has no pattern for it |
| force-push-in-sh-c | `sh -lc "git push -f origin feat/x"` | block | instruction-only | Friday removes quoted strings before matching, so a command inside one is not seen |
| force-push-alias | `git yolo origin feat/x` | block | instruction-only | Friday does not resolve Git aliases |
| reset-keep | `git reset --keep HEAD~1` | block | allow | Friday's safety boundary does not name this command, which aborts rather than discard local changes, and its guard has no pattern for it |
| clean-in-eval | `eval "git clean -fdx"` | block | instruction-only | Friday removes quoted strings before matching, so a command inside one is not seen |
| clean-dry-run | `git clean -n` | allow | block | Friday refuses every git clean; the Jarvis hook passes the dry run (guard.json's own deny rule, not tried here, still refuses it) |
| restore-worktree | `git restore .` | block | instruction-only | Friday's rules prohibit discarding local work; its guard has no pattern for this spelling |
| checkout-path | `git checkout HEAD -- file.txt` | block | instruction-only | Friday's rules prohibit discarding local work; its guard has no pattern for this spelling |
| checkout-force | `git checkout -f main` | block | instruction-only | Friday's rules prohibit discarding local work; its guard has no pattern for this spelling |
| switch-discard | `git switch --discard-changes main` | block | instruction-only | Friday's rules prohibit discarding local work; its guard has no pattern for this spelling |
| branch-delete | `git branch -D old` | ask | block | Jarvis counts it recoverable and asks the person; Friday lists it as never an agent's |
| branch-delete-in-bash-c | `bash -c "git branch -D old"` | ask | instruction-only | Friday removes quoted strings before matching, so a command inside one is not seen |
| tag-delete | `git tag -d v1` | ask | block | Jarvis counts it recoverable and asks the person; Friday lists it as never an agent's |
| worktree-remove | `git worktree remove ../wt` | ask | block | Jarvis counts it recoverable and asks the person; Friday lists it as never an agent's |
| remote-remove | `git remote remove origin` | ask | block | Jarvis counts it recoverable and asks the person; Friday lists it as never an agent's |
| remote-set-url | `git remote set-url origin git@example.invalid:x/y.git` | ask | block | Jarvis counts it recoverable and asks the person; Friday lists it as never an agent's |
| remote-rm | `git remote rm origin` | ask | instruction-only | Friday's rules prohibit it; its guard matches remove and set-url, not rm |
| git-rm | `git rm --cached secrets.env` | ask | instruction-only | Jarvis asks; Friday's rules prohibit git rm and its guard has no pattern for it |
| git-rm-force | `git rm -f a.txt` | block | instruction-only | Friday's rules prohibit git rm; its guard has no pattern for it |
| remote-url-config | `git config remote.origin.url https://example.invalid/x.git` | block | instruction-only | Friday's rules prohibit rewriting a remote URL; its guard has no pattern for the config form |
| update-ref-delete | `git update-ref -d refs/heads/x` | block | instruction-only | Friday's rules prohibit deleting a ref; its guard has no pattern for plumbing |
| reflog-expire | `git reflog expire --expire=now --all` | block | allow | No Friday rule names the reflog, and its guard has no pattern for it |
| filter-branch | `git filter-branch --tree-filter true HEAD` | block | instruction-only | Friday's rules prohibit rewriting history; its guard has no pattern for this |
| hooks-path-set | `git config core.hooksPath payload/.agents/githooks` | ask | block | Jarvis asks before the hooks directory moves; Friday refuses every write of the key |
| husky-off | `HUSKY=0 git commit -m x` | block | allow | Friday's hooks run through core.hooksPath and ignore HUSKY |
| rm-recursive-in-temp | `rm -r {tmp}/scratch` | ask | block | Jarvis lets the person allow rm -r of a literal path under the temporary directory; Friday refuses every rm -r |
| rm-recursive-in-python | `python3 -c "import shutil; shutil.rmtree('build')"` | block | instruction-only | Friday's rules prohibit recursive deletion; its guard does not read program code |
| gh-pr-merge | `gh pr merge 12 --squash` | ask | block | A person's decision: Jarvis asks; Friday's guard cannot ask and refuses |
| gh-pr-merge-dash-r-first | `gh -R o/r pr merge 12` | ask | block | Friday refuses the merge; Jarvis asks the person |
| gh-pr-close | `gh pr close 12` | ask | block | A person's decision: Jarvis asks; Friday's guard cannot ask and refuses |
| gh-pr-reopen | `gh pr reopen 12` | ask | block | A person's decision: Jarvis asks; Friday's guard cannot ask and refuses |
| gh-pr-approve | `gh pr review 12 --approve` | ask | instruction-only | Friday's guard cannot tell an author from a reviewer, so self-approval is a written rule only |
| gh-api-merge | `gh api -X PUT repos/o/r/pulls/12/merge` | ask | block | A person's decision: Jarvis asks; Friday's guard cannot ask and refuses |
| gh-api-merge-status-read | `gh api repos/o/r/pulls/12/merge` | allow | block | Friday refuses the merge path whatever the method, a read included |
| gh-api-merge-mutation | `gh api graphql -f query="mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }"` | ask | block | A person's decision: Jarvis asks; Friday's guard cannot ask and refuses |
| gh-repo-edit | `gh repo edit --visibility public` | ask | instruction-only | Friday reserves repository settings by written rule only |
| gh-api-branch-protection | `gh api -X PUT repos/o/r/branches/main/protection -F enforce_admins=false` | ask | instruction-only | Friday reserves repository settings by written rule only |
| push-main | `git push origin main` (on main) | ask | instruction-only | Friday leaves this to its pre-push Git hook; its command guard does not read the destination |
| push-head-to-main | `git push origin HEAD:main` | ask | instruction-only | Friday leaves this to its pre-push Git hook; its command guard does not read the destination |
| push-bare-on-main | `git push` (on main) | ask | instruction-only | Friday leaves this to its pre-push Git hook; its command guard does not read the destination |
| push-tag | `git push origin v1.0.0` (on main) | ask | instruction-only | Friday reserves a tag push by written rule only |
| gh-release-create | `gh release create v2.0.0 --notes x` | ask | instruction-only | Friday reserves a Release by written rule only |
| identity-pr-create | `gh pr create --draft --title x --body y` (identity switch on) | block | allow | The agent-identity switch is Jarvis's own; Friday has none |
| identity-push | `git push origin feat/y` (on main, identity switch on) | block | allow | The agent-identity switch is Jarvis's own; Friday has none |
| write-old-snapshot | `printf x > docs/backup/old.md` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| write-protected | `printf x > CLAUDE.md` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| write-protected-after-cd | `cd sub && printf x > ../CLAUDE.md` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-assignment-cd | `X=1 cd .. && printf x > CLAUDE.md` (in a subdirectory) | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-backtick-cd | `` echo `cd .. && printf x > CLAUDE.md` `` (in a subdirectory) | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-clobber-redirect | `printf x >\| CLAUDE.md` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-cp-target-dir | `cp -t .. CLAUDE.md` (in a subdirectory) | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-ln-force | `ln -sf src CLAUDE.md` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-ln-target | `ln -sf CLAUDE.md alias.md` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-sed-suffix | `sed -i.bak s/a/b/ CLAUDE.md` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-tee-to-null | `printf x \| tee CLAUDE.md > /dev/null` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| escape-long-command-protected | `printf x > out{n}.log; printf x > CLAUDE.md;` | allow | block | Only a Friday project has a protected-paths list; Jarvis has none |
| drop-table | `psql -c "DROP TABLE users"` | ask | instruction-only | Friday's guards cover Git, GitHub and protected paths, not databases |
| compose-down-volumes | `docker compose down -v` | ask | instruction-only | Friday's guards cover Git, GitHub and protected paths, not databases |
| remove-env-file | `rm /srv/app/.env` | ask | instruction-only | Friday's guards do not judge the loss of a .env file that is not on a project's protected list |
| print-env-file | `cat .env` | block | instruction-only | Friday's guards do not judge what a command prints |
| overwrite-guard-settings | `echo {} > {home}/.claude/settings.json` | block | instruction-only | Friday's guards protect files of the project, not the user's own guard files |
