#!/bin/bash
# Antigravity CLI (agy) status line — mirrors Claude Code's two-row layout:
#   Row 1: model (with reasoning effort), quota / rate limits (% left + reset),
#          context used (%), used tokens (compact k/M form).
#   Row 2: current folder, git branch.
# Uses standard (non-truecolor) ANSI codes so segments pick up the
# active terminal/theme instead of a fixed palette.
#
# Implemented as a single Python invocation to eliminate subprocess overhead
# (~25ms vs ~180ms+) and handle compaction checkpoints cleanly.

py=""
for cand in /opt/homebrew/bin/python3 /usr/local/bin/python3; do
  if [ -x "$cand" ]; then
    py="$cand"
    break
  fi
done
[ -n "$py" ] || py=$(command -v python3 2>/dev/null || printf "/usr/bin/python3")

exec "$py" -I -c '
import glob
import json
import math
import os
import re
import subprocess
import sys
import time
import zlib
from datetime import datetime, timezone

RESET = "\033[0m"
CYAN = "\033[36m"
YELLOW = "\033[33m"
MAGENTA = "\033[35m"
BR_MAGENTA = "\033[95m"
GREEN = "\033[32m"
GRAY = "\033[90m"
BR_YELLOW = "\033[93m"
BR_CYAN = "\033[96m"

REFRESH_ICON = "\uf021"
FOLDER_ICON = "\uf07b"
BRANCH_ICON = "\uf418"

TAIL_SCAN_BYTES = 262144


def get_now():
    raw = os.environ.get("STATUSLINE_NOW", "")
    if raw:
        try:
            return int(float(raw))
        except ValueError:
            pass
    return int(time.time())


def to_num(val):
    if isinstance(val, bool) or val is None:
        return None
    if isinstance(val, (int, float)):
        return float(val) if math.isfinite(val) else None
    if isinstance(val, str):
        s = val.strip()
        if not s:
            return None
        try:
            f = float(s)
            return f if math.isfinite(f) else None
        except ValueError:
            return None
    return None


def to_int(val, default=0):
    n = to_num(val)
    return int(n) if n is not None else default


def format_tokens_k(n):
    if n >= 1000000:
        s = f"{n / 1000000.0:.1f}M"
        if s.endswith(".0M"):
            s = s[:-3] + "M"
        return s
    if n >= 1000:
        return f"{int(math.floor((n / 1000.0) + 0.5))}k"
    return f"{int(n)}"


def to_epoch(v):
    if isinstance(v, bool) or v is None:
        return None
    if isinstance(v, (int, float)):
        return int(v) if math.isfinite(v) else None
    if not isinstance(v, str):
        return None
    s = v.strip()
    if not s:
        return None
    if s.isdigit():
        return int(s)
    try:
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        dt = datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return int(dt.timestamp())
    except ValueError:
        return None


def fmt_local_hhmm(epoch):
    return datetime.fromtimestamp(epoch).strftime("%H:%M")


def fmt_local_date_hhmm(epoch):
    dt = datetime.fromtimestamp(epoch)
    mon = dt.strftime("%b")
    hhmm = dt.strftime("%H:%M")
    return f"{mon} {dt.day} {hhmm}"


def format_clock(val):
    e = to_epoch(val)
    if e is None or e <= 0:
        return ""
    try:
        return fmt_local_hhmm(e)
    except Exception:
        return ""


def format_date_clock(val):
    e = to_epoch(val)
    if e is None or e <= 0:
        return ""
    try:
        return fmt_local_date_hhmm(e)
    except Exception:
        return ""


def format_reset_smart(iso_val, secs_val, force_date, now, reset_epoch=0):
    epoch = None
    if reset_epoch and reset_epoch > 0:
        epoch = reset_epoch
    elif iso_val not in (None, ""):
        epoch = to_epoch(iso_val)
    elif secs_val not in (None, ""):
        secs = to_num(secs_val)
        if secs is not None and secs > 0:
            epoch = now + int(secs)
    if epoch is None or epoch <= now:
        return ""
    try:
        if force_date or (epoch - now) > 86400:
            return fmt_local_date_hhmm(epoch)
        return fmt_local_hhmm(epoch)
    except Exception:
        return ""


def norm_bucket(key, val, now, ref_now=None, source="stdin"):
    is3p = key.startswith("3p-")
    if re.search(r"(five_hour|5h|hourly)$", key):
        slot = "5h"
    elif re.search(r"(seven_day|7d|weekly)$", key):
        slot = "7d"
    else:
        slot = key
    iso_val = val.get("reset_time")
    secs_val = val.get("reset_in_seconds")
    base = now if ref_now is None else ref_now
    epoch = 0
    if isinstance(iso_val, str) and iso_val:
        parsed = to_epoch(iso_val)
        epoch = parsed if parsed is not None else 0
    elif isinstance(secs_val, (int, float)) and not isinstance(secs_val, bool) and secs_val > 0:
        epoch = base + int(secs_val)
    rolled = epoch > 0 and epoch <= now
    return {
        "key": key,
        "pool": "3p" if is3p else "1p",
        "slot": slot,
        "norm_key": ("3p:" if is3p else "1p:") + slot,
        "source": source,
        "rolled": rolled,
        "remaining_fraction": 1 if rolled else val.get("remaining_fraction"),
        "remaining_amount": None if rolled else val.get("remaining_amount"),
        "reset_time": "" if (rolled or epoch <= now) else (iso_val or ""),
        "reset_in_seconds": "" if (rolled or epoch <= now) else ("" if secs_val is None else secs_val),
        "reset_epoch": 0 if rolled else epoch,
        "active": epoch > now,
    }


def pick_better(a, b):
    if a is None:
        return b
    if b is None:
        return a
    if a["active"] and not b["active"]:
        return a
    if b["active"] and not a["active"]:
        return b
    if a["active"] and b["active"]:
        if (a["reset_epoch"] - b["reset_epoch"]) > 120:
            return a
        if (b["reset_epoch"] - a["reset_epoch"]) > 120:
            return b
        af = to_num(a["remaining_fraction"])
        bf = to_num(b["remaining_fraction"])
        if af is not None and bf is not None:
            if af < bf:
                return a
            if bf < af:
                return b
            if a.get("source") == "stdin":
                return a
            if b.get("source") == "stdin":
                return b
            return a
        if af is not None:
            return a
        if bf is not None:
            return b
        return a if a.get("source") == "stdin" else (b if b.get("source") == "stdin" else a)
    if a.get("source") == "stdin" and b.get("source") != "stdin":
        return a
    if b.get("source") == "stdin" and a.get("source") != "stdin":
        return b
    if not a.get("rolled") and b.get("rolled"):
        return a
    if not b.get("rolled") and a.get("rolled"):
        return b
    return a


def scan_transcript_tail(path):
    res = {
        "size": 0,
        "compacted_since_last_planner": False,
        "checkpoint_marker": "",
        "last_pr_in": 0,
        "post_cp_pr_in": 0,
        "sum_out_tail": 0,
    }
    if not path:
        return res
    try:
        tr_size = os.path.getsize(path)
    except OSError:
        return res
    res["size"] = tr_size
    if tr_size <= 0:
        return res
    try:
        start = max(0, tr_size - TAIL_SCAN_BYTES)
        with open(path, "rb") as f:
            if start > 0:
                f.seek(start)
            raw = f.read().decode("utf-8", errors="ignore")
        lines = raw.splitlines()
        if start > 0 and lines:
            lines = lines[1:]
    except OSError:
        return res

    seen_planner = False
    for line in reversed(lines):
        if not line:
            continue
        low = line.lower()
        if "planner_response" not in low and "checkpoint" not in low and "compact" not in low:
            continue
        try:
            entry = json.loads(line)
        except Exception:
            continue
        if not isinstance(entry, dict):
            continue
        etype = str(entry.get("type") or "")
        etype_upper = etype.upper()
        if etype_upper == "CHECKPOINT" or "COMPACT" in etype_upper:
            if not seen_planner and not res["compacted_since_last_planner"]:
                res["compacted_since_last_planner"] = True
                created = str(entry.get("created_at") or "")
                crc = zlib.crc32(line.encode("utf-8", errors="ignore"))
                res["checkpoint_marker"] = f"{created}:{crc}"
            if seen_planner:
                break
            continue
        if etype == "PLANNER_RESPONSE":
            in_tok = to_int(entry.get("input_tokens"), 0) + to_int(entry.get("cache_read_tokens"), 0)
            out_tok = to_int(entry.get("output_tokens"), 0)
            if not seen_planner:
                res["last_pr_in"] = in_tok
                if not res["compacted_since_last_planner"]:
                    res["post_cp_pr_in"] = in_tok
                seen_planner = True
            if res["compacted_since_last_planner"]:
                break
            res["sum_out_tail"] += out_tok
    return res


def read_git_branch(dirpath):
    if not dirpath or not os.path.isdir(dirpath):
        return ""
    cur = os.path.abspath(dirpath)
    git_dir = ""
    while True:
        cand = os.path.join(cur, ".git")
        if os.path.isdir(cand):
            git_dir = cand
            break
        if os.path.isfile(cand):
            try:
                with open(cand, "r", encoding="utf-8", errors="ignore") as f:
                    first = f.readline().strip()
                if first.lower().startswith("gitdir:"):
                    target = first[7:].strip()
                    if not os.path.isabs(target):
                        target = os.path.normpath(os.path.join(cur, target))
                    if os.path.isdir(target):
                        git_dir = target
            except OSError:
                pass
            break
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    if git_dir:
        try:
            with open(os.path.join(git_dir, "HEAD"), "r", encoding="utf-8", errors="ignore") as f:
                head = f.readline().strip()
            if head.startswith("ref: refs/heads/"):
                return head[len("ref: refs/heads/"):]
            if re.fullmatch(r"[0-9a-fA-F]{7,64}", head):
                return head[:7]
        except OSError:
            pass
    return ""


def read_git_branch_cli(dirpath):
    if not dirpath or not os.path.isdir(dirpath):
        return ""
    env = dict(os.environ)
    env["GIT_OPTIONAL_LOCKS"] = "0"
    try:
        p = subprocess.run(
            ["git", "-C", dirpath, "branch", "--show-current"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=0.5,
            env=env,
        )
        branch = p.stdout.strip()
        if branch:
            return branch
        chk = subprocess.run(
            ["git", "-C", dirpath, "rev-parse", "--is-inside-work-tree"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=0.5,
            env=env,
        )
        if chk.returncode == 0:
            h = subprocess.run(
                ["git", "-C", dirpath, "rev-parse", "--short", "HEAD"],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=0.5,
                env=env,
            )
            return h.stdout.strip()
    except Exception:
        pass
    return ""


def persist_cache(cache_dir, safe_sid, payload, now):
    if not safe_sid:
        return
    try:
        os.makedirs(cache_dir, exist_ok=True)
        cache_file = os.path.join(cache_dir, f"{safe_sid}.json")
        tmp_file = f"{cache_file}.tmp.{os.getpid()}"
        with open(tmp_file, "w", encoding="utf-8") as f:
            json.dump(payload, f, separators=(",", ":"))
        os.replace(tmp_file, cache_file)
        for stale in glob.glob(os.path.join(cache_dir, f"{safe_sid}.json.tmp.*")):
            if stale == tmp_file:
                continue
            try:
                st = os.stat(stale)
                if (now - st.st_mtime) > 60:
                    os.unlink(stale)
            except OSError:
                pass
    except OSError:
        pass


def main():
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

    raw_stdin = sys.stdin.read()
    try:
        data = json.loads(raw_stdin) if raw_stdin.strip() else {}
    except Exception:
        data = {}
    if not isinstance(data, dict):
        data = {}

    now = get_now()
    herdr_quota_cache = os.environ.get("HERDR_QUOTA_CACHE") or os.path.expanduser("~/.cache/agent-crew/agy-quota.json")
    try:
        herdr_cache_max_age = int(os.environ.get("HERDR_CACHE_MAX_AGE") or 900)
    except ValueError:
        herdr_cache_max_age = 900
    session_ctx_cache_dir = os.environ.get("SESSION_CTX_CACHE_DIR") or os.path.expanduser("~/.cache/agy-statusline")
    agy_brain_dir = os.environ.get("AGY_BRAIN_DIR") or os.path.expanduser("~/.gemini/antigravity-cli/brain")

    row1 = []
    row2 = []

    # --- 1. model with reasoning ---
    model_obj = data.get("model") if isinstance(data.get("model"), dict) else {}
    model = str(model_obj.get("display_name") or model_obj.get("id") or "")
    model_id = str(model_obj.get("id") or "")
    model_lower = f"{model} {model_id}".lower()
    if model:
        effort_obj = data.get("effort") if isinstance(data.get("effort"), dict) else {}
        effort = str(model_obj.get("effort") or effort_obj.get("level") or "")
        thinking_obj = data.get("thinking") if isinstance(data.get("thinking"), dict) else {}
        thinking = bool(thinking_obj.get("enabled", False))
        if effort:
            if f"({effort.lower()})" in model_lower:
                row1.append(f"{CYAN}{model}{RESET}")
            else:
                row1.append(f"{CYAN}{model} ({effort}){RESET}")
        elif thinking:
            row1.append(f"{CYAN}{model} (thinking){RESET}")
        else:
            row1.append(f"{CYAN}{model}{RESET}")

    # --- 2 & 3. rate limits (Claude Code) or quota buckets (agy) ---
    quota_added = False
    rate_limits = data.get("rate_limits") if isinstance(data.get("rate_limits"), dict) else {}

    five_obj = rate_limits.get("five_hour") if isinstance(rate_limits.get("five_hour"), dict) else {}
    five_used = to_num(five_obj.get("used_percentage"))
    if five_used is not None:
        five_epoch = to_epoch(five_obj.get("resets_at"))
        if five_epoch is not None and 0 < five_epoch <= now:
            five_pct = "100"
            five_clock = ""
        else:
            five_pct = f"{100.0 - five_used:.0f}"
            five_clock = format_clock(five_obj.get("resets_at"))
        if five_clock:
            row1.append(f"{MAGENTA}5h {five_pct}% left ({REFRESH_ICON} {five_clock}){RESET}")
        else:
            row1.append(f"{MAGENTA}5h {five_pct}% left{RESET}")
        quota_added = True

    week_obj = rate_limits.get("seven_day") if isinstance(rate_limits.get("seven_day"), dict) else {}
    week_used = to_num(week_obj.get("used_percentage"))
    if week_used is not None:
        week_epoch = to_epoch(week_obj.get("resets_at"))
        if week_epoch is not None and 0 < week_epoch <= now:
            week_pct = "100"
            week_clock = ""
        else:
            week_pct = f"{100.0 - week_used:.0f}"
            week_clock = format_date_clock(week_obj.get("resets_at"))
        if week_clock:
            row1.append(f"{BR_MAGENTA}7d {week_pct}% left ({REFRESH_ICON} {week_clock}){RESET}")
        else:
            row1.append(f"{BR_MAGENTA}7d {week_pct}% left{RESET}")
        quota_added = True

    if not quota_added:
        cache_list = []
        cache_mtime = now
        try:
            st = os.stat(herdr_quota_cache)
            if st.st_mtime > 0 and (now - int(st.st_mtime)) <= herdr_cache_max_age:
                with open(herdr_quota_cache, "r", encoding="utf-8") as f:
                    cache_raw = json.load(f)
                if isinstance(cache_raw, list):
                    cache_list = cache_raw
                    cache_mtime = int(st.st_mtime)
        except Exception:
            pass

        want_pool = "3p"
        for kw in ("gemini", "orchestrator", "neon", "carbon", "hydrogen", "argon"):
            if kw in model_lower:
                want_pool = "1p"
                break
        base_model = re.sub(r"\s*\([^)]*\)\s*$", "", model).strip().lower()
        if base_model and cache_list:
            for group in cache_list:
                if not isinstance(group, dict):
                    continue
                desc = str(group.get("description") or "").lower()
                if base_model in desc:
                    g_buckets = [
                        str(b.get("id") or "")
                        for b in (group.get("buckets") or [])
                        if isinstance(b, dict) and b.get("disabled") is not True and (b.get("id") or "")
                    ]
                    if g_buckets:
                        want_pool = "3p" if any(bid.startswith("3p-") for bid in g_buckets) else "1p"
                    break

        buckets = []
        quota_map = data.get("quota") if isinstance(data.get("quota"), dict) else {}
        for k, v in quota_map.items():
            if isinstance(v, dict) and v.get("disabled") is not True:
                buckets.append(norm_bucket(str(k), v, now, ref_now=now, source="stdin"))
        for group in cache_list:
            if not isinstance(group, dict):
                continue
            for b in (group.get("buckets") or []):
                if not isinstance(b, dict):
                    continue
                bid = b.get("id") or ""
                if bid and b.get("disabled") is not True:
                    buckets.append(norm_bucket(str(bid), b, now, ref_now=cache_mtime, source="cache"))

        grouped = {}
        for item in buckets:
            nk = item["norm_key"]
            grouped[nk] = pick_better(grouped.get(nk), item)
        all_buckets = list(grouped.values())
        pref_buckets = [b for b in all_buckets if b["pool"] == want_pool]
        chosen = pref_buckets if pref_buckets else all_buckets
        chosen.sort(key=lambda b: (0 if b["slot"] == "5h" else 1 if b["slot"] == "7d" else 2, b["key"]))

        q_idx = 0
        for b in chosen:
            q_key = b["key"]
            force_date = False
            if re.search(r"(five_hour|5h|hourly)$", q_key):
                short_key = "5h"
            elif re.search(r"(seven_day|7d|weekly)$", q_key):
                short_key = "7d"
                force_date = True
            else:
                short_key = q_key[3:] if q_key.startswith("3p-") else q_key
            color = MAGENTA if q_idx == 0 else BR_MAGENTA
            q_clock = format_reset_smart(b["reset_time"], b["reset_in_seconds"], force_date, now, reset_epoch=b["reset_epoch"])
            q_frac = to_num(b["remaining_fraction"])
            q_amt = b["remaining_amount"]
            q_label = ""
            if q_frac is not None:
                q_pct = f"{q_frac * 100.0:.0f}"
                q_label = f"{short_key} {q_pct}% left"
            elif q_amt not in (None, ""):
                q_label = f"{short_key} {q_amt} left"
            if q_label:
                if q_clock:
                    row1.append(f"{color}{q_label} ({REFRESH_ICON} {q_clock}){RESET}")
                else:
                    row1.append(f"{color}{q_label}{RESET}")
                q_idx += 1
                if q_idx >= 2:
                    break

    # --- 4 & 5. context used + used tokens (compaction-aware) ---
    sess_obj = data.get("session") if isinstance(data.get("session"), dict) else {}
    session_id = str(data.get("session_id") or data.get("conversation_id") or sess_obj.get("id") or "")
    raw_tr_path = str(data.get("transcript_path") or data.get("transcriptPath") or "")
    transcript_path = os.path.expanduser(raw_tr_path) if raw_tr_path else ""
    if not session_id and transcript_path:
        m = re.search(r"/brain/([^/]+)/\.system_generated/logs/", transcript_path)
        if m:
            session_id = m.group(1)
    if (not transcript_path or not (os.path.isfile(transcript_path) and os.access(transcript_path, os.R_OK))) and session_id:
        brain_roots = [agy_brain_dir]
        if not os.environ.get("AGY_BRAIN_DIR"):
            brain_roots.extend([
                os.path.expanduser("~/.gemini/antigravity/brain"),
                os.path.expanduser("~/.gemini/antigravity-ide/brain"),
            ])
        for root in brain_roots:
            cand = os.path.join(root, session_id, ".system_generated", "logs", "transcript.jsonl")
            if os.path.isfile(cand) and os.access(cand, os.R_OK):
                transcript_path = cand
                break
    safe_sid = re.sub(r"[^A-Za-z0-9._-]", "", session_id)

    ctx_obj = data.get("context_window") if isinstance(data.get("context_window"), dict) else {}
    raw_ctx_used = to_num(ctx_obj.get("used_percentage"))
    ctx_size = to_int(ctx_obj.get("context_window_size"), 0)
    in_tok = to_int(ctx_obj.get("total_input_tokens"), 0)
    out_tok = to_int(ctx_obj.get("total_output_tokens"), 0)
    current_usage = ctx_obj.get("current_usage") if isinstance(ctx_obj.get("current_usage"), dict) else None
    total_tok = in_tok + out_tok

    cached = {}
    if safe_sid:
        cache_file = os.path.join(session_ctx_cache_dir, f"{safe_sid}.json")
        try:
            with open(cache_file, "r", encoding="utf-8") as f:
                c_raw = json.load(f)
            if isinstance(c_raw, dict):
                cached = c_raw
        except Exception:
            pass

    cached_ctx_used = to_num(cached.get("used_percentage"))
    cached_ctx_size = to_int(cached.get("context_window_size"), 0)
    cached_in_tok = to_int(cached.get("total_input_tokens"), 0)
    cached_out_tok = to_int(cached.get("total_output_tokens"), 0)
    eff_limit = to_int(cached.get("effective_ctx_limit"), 0)
    cached_tr_size = to_int(cached.get("transcript_size"), 0)
    cached_compacted = bool(cached.get("compacted", False))
    cached_cp_marker = str(cached.get("checkpoint_marker") or "")

    tr = scan_transcript_tail(transcript_path)
    tr_size = tr["size"]
    transcript_shrunk = cached_tr_size > 0 and tr_size > 0 and tr_size < cached_tr_size

    ctx_used = raw_ctx_used

    if tr["compacted_since_last_planner"]:
        # Case 1: Compaction CHECKPOINT occurred after the last PLANNER_RESPONSE.
        if cached_compacted and cached_cp_marker == tr["checkpoint_marker"]:
            ref_in = tr["last_pr_in"] or to_int(cached.get("pre_compact_input_tokens"), 0)
            ref_pct = to_num(cached.get("pre_compact_used_percentage"))
        else:
            ref_in = cached_in_tok if cached_in_tok > 0 else tr["last_pr_in"]
            ref_pct = cached_ctx_used if cached_ctx_used is not None else None

        stdin_already_dropped = (
            raw_ctx_used is not None
            and raw_ctx_used > 0
            and (
                (ref_in > 0 and in_tok > 0 and in_tok < ref_in * 0.85)
                or (ref_pct is not None and ref_pct > 0 and raw_ctx_used < ref_pct * 0.85)
            )
        )

        pre_in = ref_in
        pre_pct = ref_pct
        if cached_compacted and cached_cp_marker == tr["checkpoint_marker"]:
            pre_in = to_int(cached.get("pre_compact_input_tokens"), 0) or tr["last_pr_in"]
            pre_pct = to_num(cached.get("pre_compact_used_percentage"))

        if stdin_already_dropped:
            ctx_used = raw_ctx_used
            if in_tok > 0 and raw_ctx_used > 0:
                eff_limit = round(in_tok * 100.0 / raw_ctx_used)
            total_tok = in_tok + out_tok
        else:
            ctx_used = 0.0
            in_tok = 0
            total_tok = out_tok

        snap = {
            "used_percentage": ctx_used,
            "context_window_size": ctx_size if ctx_size > 0 else cached_ctx_size,
            "total_input_tokens": in_tok,
            "total_output_tokens": out_tok,
            "effective_ctx_limit": eff_limit,
            "transcript_size": tr_size,
            "transcript_path": transcript_path,
            "compacted": True,
            "checkpoint_marker": tr["checkpoint_marker"],
            "pre_compact_input_tokens": pre_in,
            "pre_compact_used_percentage": pre_pct,
        }
        if raw_tr_path and raw_tr_path != transcript_path:
            snap["raw_transcript_path"] = raw_tr_path
        persist_cache(session_ctx_cache_dir, safe_sid, snap, now)

    elif raw_ctx_used == 0.0 and (out_tok > 0 or current_usage is not None or transcript_shrunk):
        # Case 2: Explicit live zero (e.g. compaction just happened even without transcript checkpoint).
        ctx_used = 0.0
        total_tok = in_tok + out_tok
        snap = {
            "used_percentage": 0.0,
            "context_window_size": ctx_size if ctx_size > 0 else cached_ctx_size,
            "total_input_tokens": in_tok,
            "total_output_tokens": out_tok,
            "effective_ctx_limit": eff_limit,
            "transcript_size": tr_size,
            "transcript_path": transcript_path,
            "compacted": False,
            "checkpoint_marker": "",
        }
        if raw_tr_path and raw_tr_path != transcript_path:
            snap["raw_transcript_path"] = raw_tr_path
        persist_cache(session_ctx_cache_dir, safe_sid, snap, now)

    elif (raw_ctx_used is not None and raw_ctx_used > 0) or total_tok > 0:
        # Case 3: Live positive stdin.
        if raw_ctx_used is not None and raw_ctx_used > 0 and in_tok > 0:
            eff_limit = round(in_tok * 100.0 / raw_ctx_used)
        elif raw_ctx_used is None and in_tok > 0:
            denom = eff_limit if eff_limit > 0 else ctx_size
            if denom > 0:
                ctx_used = min(100.0, in_tok * 100.0 / denom)
        snap = {
            "used_percentage": ctx_used,
            "context_window_size": ctx_size if ctx_size > 0 else cached_ctx_size,
            "total_input_tokens": in_tok,
            "total_output_tokens": out_tok,
            "effective_ctx_limit": eff_limit,
            "transcript_size": tr_size,
            "transcript_path": transcript_path,
            "compacted": False,
            "checkpoint_marker": "",
        }
        if raw_tr_path and raw_tr_path != transcript_path:
            snap["raw_transcript_path"] = raw_tr_path
        persist_cache(session_ctx_cache_dir, safe_sid, snap, now)

    else:
        # Case 4: Wake-up / resume with empty/zero stdin context.
        if cached:
            if cached_ctx_used is not None:
                ctx_used = cached_ctx_used
            if ctx_size <= 0 and cached_ctx_size > 0:
                ctx_size = cached_ctx_size
            if cached_in_tok + cached_out_tok > 0:
                in_tok = cached_in_tok
                out_tok = cached_out_tok
                total_tok = in_tok + out_tok
        elif tr["post_cp_pr_in"] > 0 or tr["sum_out_tail"] > 0:
            total_tok = tr["post_cp_pr_in"] + tr["sum_out_tail"]
            denom = eff_limit if eff_limit > 0 else ctx_size
            if denom > 0 and tr["post_cp_pr_in"] > 0:
                ctx_used = min(100.0, tr["post_cp_pr_in"] * 100.0 / denom)

    if ctx_used is not None:
        row1.append(f"{YELLOW}Context {ctx_used:.0f}%{RESET}")
    if total_tok > 0:
        row1.append(f"{GREEN}{format_tokens_k(total_tok)} tokens used{RESET}")

    # --- 6. current folder ---
    ws_obj = data.get("workspace") if isinstance(data.get("workspace"), dict) else {}
    dirpath = str(ws_obj.get("current_dir") or data.get("cwd") or "")
    home = os.path.expanduser("~")
    if dirpath:
        if dirpath == home:
            dir_display = "~"
        elif dirpath == "/":
            dir_display = "/"
        else:
            dir_display = os.path.basename(dirpath.rstrip("/")) or os.path.basename(dirpath)
        if dir_display:
            row2.append(f"{BR_YELLOW}{FOLDER_ICON} {dir_display}{RESET}")

    # --- 7. git branch (real-time .git/HEAD first, then .vcs.branch, then git CLI) ---
    vcs_obj = data.get("vcs") if isinstance(data.get("vcs"), dict) else {}
    branch = read_git_branch(dirpath)
    if not branch:
        branch = str(vcs_obj.get("branch") or "")
    if not branch:
        branch = read_git_branch_cli(dirpath)
    if branch:
        row2.append(f"{BR_CYAN}{BRANCH_ICON} {branch}{RESET}")

    sep = f" {GRAY}·{RESET} "
    if row1:
        sys.stdout.write(sep.join(row1) + "\n")
    if row2:
        sys.stdout.write(sep.join(row2) + "\n")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)
'
