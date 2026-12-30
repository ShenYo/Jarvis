# 讓機器保持最新

[English](./keep-machine-current.md) · **繁體中文**

> **中文摘要**：Jarvis 更新之後，讓每一台已經導入的機器跟上最新狀態。先找出符合你狀況的情境，再照該情境的步驟做，每一步都附有檢查方式。
>
> guard 是複製進去的，不是 symlink，所以每次更新都要重跑 apply 腳本。Codex 只在 hook 定義改變時才需要重新信任。這台機器的身分設定檔 `config-local` 不會被更新動到。

這份文件適用於已經完成[新機器設定](./setup-new-machine.zh-TW.md)的機器。先找出符合你狀況的情境，再照它的步驟做。每個指令都在一般的終端機執行，不要在 Claude Code 或 Codex 裡用 `!` 執行。

Jarvis 安裝的東西分成兩類。個人規則和每個 Skill 都是連結，`~/.Jarvis` 更新後就會跟著更新。Claude Code、Codex 和 agy 的 guard 以及 statusline 腳本與設定則是複製或合併進去的，要重跑它的腳本才會更新。agent 身分的設定檔 `~/.Jarvis/config-local/agent-identity` 屬於這台機器，任何更新都不會動到它。

## 你是哪一種情境？

| 情境 | 前往 |
| --- | --- |
| Jarvis 的 `main` 有新變動：merge 了 pull request，或發了新的 release | [A. 例行更新](#a-例行更新) |
| release 說明裡寫了這台機器要做的步驟 | [B. release 要求額外步驟](#b-release-要求額外步驟) |
| 更新之後 `--check` 或 `--trust` 回報問題 | [C. 更新後檢查失敗](#c-更新後檢查失敗) |
| 新增或移除了 Skill | [D. 新增或移除 Skill](#d-新增或移除-skill) |
| 不確定這台機器是不是最新的 | [E. 這台機器是最新的嗎？](#e-這台機器是最新的嗎) |
| GitHub 停權或恢復了 agent 的機器帳號 | [F. 機器帳號停權或恢復](#f-機器帳號停權或恢復) |

## A. 例行更新

Jarvis 的 `main` 有變動後，每台機器都做一次。每一步重複執行都沒關係。

簡短做法：`bash ~/.Jarvis/scripts/update.sh` 會 pull、只套用過期的部分，再執行 `doctor.sh`；遇到只有你能做的步驟（例如 trust Codex hook）會停下來。你可以在自己的終端機執行，也可以在 Claude Code 用 `/jarvis-update`，你在確認視窗允許後由 agent 執行；確認視窗也能在手機的 Claude app 上回答。由 agent 執行時，只會安裝 `origin/main` 的內容。在 Codex 裡，`/jarvis-update` 會請你自己執行。之後再做下面的步驟 5 與 6。逐步做法：

1. 更新 clone：

   ```sh
   git -C ~/.Jarvis switch main
   git -C ~/.Jarvis pull --ff-only
   ```

   檢查：`git -C ~/.Jarvis status -sb` 顯示 `## main...origin/main`，沒有 ahead 也沒有 behind。如果 `pull --ff-only` 拒絕執行，代表這個 clone 有本機的 commit 或修改，請先看過它們再繼續。
2. 重跑 bridge：

   ```sh
   ~/.Jarvis/sync-personal-skills.sh
   ```

   檢查：最後一行以 `checks passed:` 開頭。
3. 重跑 guard 與 statusline 腳本。它們會把目前的 guard 與 statusline 複製／合併進去，agent-identity 開關與其他個人設定維持原狀：

   ```sh
   bash ~/.Jarvis/scripts/apply-claude-guard.sh
   bash ~/.Jarvis/scripts/apply-codex-guard.sh
   bash ~/.Jarvis/scripts/apply-agy-guard.sh   # ~/.gemini/config 存在時
   bash ~/.Jarvis/scripts/apply-statusline.sh
   ```

   檢查：Codex 那次的最後一行是 `trust: OK - Codex trusts the Jarvis guard entry …`。如果顯示 `UNTRUSTED` 或 `DISABLED`，代表 hook 的定義變了，請前往 [C](#c-更新後檢查失敗)。
4. 檢查兩個 runtime 的 agent 身分：

   ```sh
   bash ~/.Jarvis/scripts/apply-agent-identity.sh --check
   bash ~/.Jarvis/scripts/apply-agent-identity.sh --check --codex
   ```

   檢查：兩個都顯示 `state: applied`。如果開關是打開的，兩個也都會顯示 `agent-identity switch: Claude Code on, Codex on`。`bash ~/.Jarvis/scripts/doctor.sh` 會一次跑這兩個和其他檢查，而且什麼都不修；它只有在 `state:` 是 `applied` 時才把 identity 算成 `ok`。
5. 開一個新的 Claude Code session，並重新啟動 Codex，讓兩邊都載入新的 guard。
6. 看這次改了什麼。打開 [`CHANGELOG.md`](../CHANGELOG.md)（它連到每個大版號的檔案），讀完比這台機器原本版本更新的每一則條目。如果有條目寫了這台機器要做的事，請前往 [B](#b-release-要求額外步驟)。

## B. release 要求額外步驟

changelog（由 [`CHANGELOG.md`](../CHANGELOG.md) 連結）裡每一則 MINOR 或 MAJOR 條目的最後，都會寫 owner 在這台機器上要做什麼。先做 [A](#a-例行更新) 的第 1 到 4 步，再依 release 的順序、從最舊的開始，做那則條目自己的步驟。常見的有：

- **重跑 apply 腳本。** A 已經包含這一步。
- **到 `/hooks` 重新信任 Codex hook。** 只有 hook 的定義改變時才需要。`bash ~/.Jarvis/scripts/apply-codex-guard.sh --trust` 會告訴你它有沒有改變。
- **打開某個功能**，例如 `--require`。請照條目連到的文件做，例如[打開開關](./guard.md#turning-the-switch-on)。

檢查：再跑一次 A 的第 3、4 步，每項檢查都沒有問題。

## C. 更新後檢查失敗

| 你看到的 | 該怎麼做 |
| --- | --- |
| `apply-codex-guard.sh` 顯示 `trust: UNTRUSTED` 或 `DISABLED` | 打開 Codex，執行 `/hooks`，選 **Codex guard: checking the command**，把它設為信任；如果是 `DISABLED`，就把它啟用。之後 `bash ~/.Jarvis/scripts/apply-codex-guard.sh --trust` 會顯示 `trust: OK`。在這之前，Codex 會跳過這個 guard。 |
| `apply-agent-identity.sh --check` 顯示 `MISSING`、`WRONG` 或 `CONFLICT` | 照它的 `fix:` 那一行做，再照它的 `Next:` 那一行做，然後重跑 `--check`。細節在 [Agent identity](./agent-identity.md)。 |
| 顯示 `state: ready`，不是 `applied` | 身分需要重新寫入，例如加了新的 key 之後。執行 `bash ~/.Jarvis/scripts/apply-agent-identity.sh`，或加上 `--codex` 再跑一次。 |
| `sync-personal-skills.sh` 以非零結束 | 看它印出的訊息。[Maintenance](./maintenance.md) 有復原步驟，例如 [Recover a `~/.agents` conflict](./maintenance.md#recover-a-agents-conflict)。 |
| 更新後 guard 擋下所有 GitHub 寫入 | 開關是打開的，但這個 runtime 的身分沒有套用。照上面檢查的輸出修好身分設定。修好之前要先關掉開關的話，執行 `bash ~/.Jarvis/scripts/apply-agent-identity.sh --unrequire`。 |

## D. 新增或移除 Skill

Skill 是連結，所以只改了 Skill 本身的內容時，`git pull` 就會帶到每台機器。新增或移除 Skill 會改變連結的集合，所以要做 [A](#a-例行更新) 的第 1、2 步：先 `git pull --ff-only`，再跑 `sync-personal-skills.sh`。然後開一個新的 session，讓 runtime 看到新的那一組 Skill。

檢查：bridge 印出 `checks passed:`。新的 Skill 出現在 `~/.claude/skills/<名稱>`；有安裝 Codex 的話，也出現在 `~/.codex/skills/<名稱>`。移除的 Skill 兩邊都不見了。

## E. 這台機器是最新的嗎？

```sh
git -C ~/.Jarvis fetch -q && git -C ~/.Jarvis status -sb | head -1
git -C ~/.Jarvis describe --tags --abbrev=0
bash ~/.Jarvis/scripts/doctor.sh
```

三項都成立，這台機器就是最新的：

- 第一行沒有 `behind`；
- tag 是 [Releases](https://github.com/ShenYo/Jarvis/releases) 上最新的那一個；
- `doctor.sh` 以 0 結束，也就是沒有印出任何 `PROBLEM` 或 `ERROR` 行。它會跑各個 guard 的 `--check`、bridge 檢查和 identity 檢查，而且什麼都不修（identity 檢查的 SSH probe 可能一次性地把 `github.com` 加進 `~/.ssh/known_hosts`）。以 0 結束仍然允許有 `UNVERIFIED` 行：每一條都要讀。`codex-guard` 的 `UNVERIFIED` 代表讀不到 Codex 的 trust：`PATH` 上的 `python3` 沒有 `tomllib` 模組。`identity-codex` 的 `UNVERIFIED` 代表同樣缺少 `tomllib`（`config.toml` 裡的 identity 沒被檢查），或是警告說有東西沒檢查到，例如 ruleset 讀不到、網路連不上；`identity` 的 `UNVERIFIED` 是第二種。不論哪一種，都讓 `python3` 有 `tomllib` 模組，或處理那些警告，再跑一次。開關在一個 runtime 開著、另一個關著，或開關的 record 過期，是 `PROBLEM`，不是 `UNVERIFIED`。`live-callback` 那一行永遠是 `UNVERIFIED`，只有在新 session 裡實際試一次才能確認。`dup-skills` 或 `dup-codex` 的 `UNVERIFIED` 會列出被一個以上 provider 提供的 Skill 名稱（personal Skills、已啟用的 plugin、Anthropic 同步下來的 Skills；Codex 則是 `.system` Skills）：同一個名稱的兩份描述會多花 context，也可能讓錯的那份被觸發。留一份就好：停用該 plugin 或 bundle，或移除該 vendored Skill（透過經過 review 的 Git 變更，見 [Remove](./maintenance.md#remove)）並重跑 `sync-personal-skills.sh`（一般執行會自動 prune 指向 `.agents/skills/` 的失效 bridge link，`--check` 只回報不刪除）；不要編輯 vendored Skill。這項檢查只讀磁碟上有的東西，不讀 project Skills、project 自己 settings 啟用的 plugin，也不讀 `~/.codex/plugins` 底下的 Codex plugin Skills。它會計入磁碟上的每個檔案：停用已同步的 plugin 或 bundle 可能仍留下檔案，所以那一行可能不會消失；請把它當作已知事項。`settings.json` 或 `installed_plugins.json` 不是 JSON（或缺少 `jq`）時，該行是 `UNVERIFIED`，並說明 plugin Skills 沒被檢查。`dup-agy` 的 `UNVERIFIED` 會列出 agy 同時原生從 `~/.agents/skills/` 與從 `~/.gemini/config/skills/` 或 `~/.gemini/config/plugins/*/skills/` 取得的 Skill 名稱。agy 不需要 Skill bridge，因此留一份就好（移除多餘的 link 或 plugin），或把已知重疊（例如 Orca 的 links）當作已知事項。

否則請做 [A](#a-例行更新)。

## F. 機器帳號停權或恢復

GitHub 停權 agent 的機器帳號期間，agent 改用這台機器的 operator 身分操作，也就是這台機器自己的 `gh` 登入和 SSH key 所屬的帳號。這裡不寫死任何帳號，因為每台機器有各自的 operator。在一般終端機執行 `gh api user -q .login` 就知道是誰。

agent 的 `gh api user` 回 `HTTP 403`、訊息是 "Your account was suspended"，而且它開過的 pull request 都回 404，就表示帳號被停權了。`bash ~/.Jarvis/scripts/apply-agent-identity.sh --check` 全部通過，也就是 SSH 回 `Hi <login>!`、`gh` 登入的是身分設定檔裡的 `login`，就表示帳號恢復了。

### 哪些照常運作

| 帳號停權期間 | 狀態 | 改由誰做 |
| --- | --- | --- |
| 編輯、測試、本機 commit | 照常 | |
| Git hook 與 guard | 照常：都在這台機器上執行，不需要帳號 | |
| agent 與 subagent，包括 fresh reviewer | 照常 | |
| 還沒切換的 session 讀取 GitHub | 失敗，回 `403` | 完成下面的切換後，用 operator 的帳號 |
| push、開 pull request、寫入 issue | 無法以 agent 身分進行。`--require` 開著、身分又已移除時，guard 會拒絕 | 完成下面的切換後，用 operator 的帳號 |
| 該帳號開過的 pull request | 恢復之前都回 `404` | agent 從同一個 branch 開一個新的 |
| review 留言與結尾留言 | 不張貼 | agent 寫進 pull request 的說明 |
| 預約 auto-merge | 會被拒絕：檢查要求登入的帳號不能繞過 ruleset | owner 手動 merge |
| Approve | GitHub 不接受作者 approve 自己的 pull request | owner 以 ruleset 的 bypass actor 身分 merge。別人擁有的 repository，則由另一位 code owner approve |
| [對停權提出申訴](https://docs.github.com/en/site-policy/acceptable-use-policies/github-appeal-and-reinstatement) | 六個月內可以提出 | owner，以機器帳號登入；無法登入時透過 GitHub Support |

### 切換到 operator 帳號

每台套用過身分的機器都做：

```sh
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unrequire
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unapply
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unapply --codex
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unapply --agy
```

1. agy 從沒套用過身分的話，略過 `--agy` 那一行。先關掉開關：開關打開、身分卻沒套用時，guard 會擋下所有 GitHub 寫入。
2. 開關會改變 Codex hook 的 command，所以要在 Codex `/hooks` 重新信任 guard（見 [C](#c-更新後檢查失敗)）。
3. 開新的 Claude Code、Codex 和 agy session。正在跑的 session 會保留 agent 的環境變數，背景 session 也會，直到背景 daemon 重新啟動（見 [Agent identity](./agent-identity.md#what-a-run-writes)）。
4. 在新 session 檢查：`gh api user -q .login` 印出 operator 的帳號，和一般終端機印的一樣；`git var GIT_AUTHOR_IDENT` 是 operator 的名字。
5. 告訴每個 session 機器帳號已停權。之後的 review 照 review loop 的 [When nothing can be posted as the agent](./dispatch/review-loop.md#when-nothing-can-be-posted-as-the-agent) 段落進行，不需要先改任何檔案。

### 切換回機器帳號

`--check` 通過之後，每台機器都做：

```sh
bash ~/.Jarvis/scripts/apply-agent-identity.sh
bash ~/.Jarvis/scripts/apply-agent-identity.sh --codex
bash ~/.Jarvis/scripts/apply-agent-identity.sh --agy
bash ~/.Jarvis/scripts/apply-agent-identity.sh --require
```

1. 停權前 agy 沒有套用身分的話，跳過 `--agy`；Codex 沒有 unapply 過的話，跳過 `--codex`；這時 `--check --codex` 會顯示 `state: applied`。
2. 和上面第 2 步一樣，在 Codex `/hooks` 重新信任 guard。Codex 不信任 guard 時 `--require` 會拒絕執行，所以 `--check --codex` 顯示 `UNTRUSTED` 的話，先信任一次，`--require` 之後再信任一次。
3. 和上面第 3 步一樣，開新的 session。
4. 在新 session 檢查：`gh api user -q .login` 印出身分設定檔的 `login`，一般終端機則仍然印出 operator 的帳號。`--check --codex` 顯示 `agent-identity switch: Claude Code on, Codex on`。
5. 告訴每個 session 帳號已恢復。用 operator 帳號開的 pull request，作者不會改變，照原本的方式做完。也檢查每個專案的 agent memory（`~/.claude/projects/*/memory/`）裡有沒有停權相關的紀錄，有的話一併移除。
