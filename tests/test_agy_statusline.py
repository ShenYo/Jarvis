#!/usr/bin/env python3
import json
import os
import re
import statistics
import subprocess
import tempfile
import time
from datetime import datetime

REPO_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NEW_SCRIPT = os.path.join(REPO_DIR, "statusline", "agy-statusline.sh")
ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")


def strip_ansi(s):
    return ANSI_RE.sub("", s)


def run_script(script, payload, env_extra=None, fake_home=None):
    env = {
        "PATH": os.environ.get("PATH", "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"),
        "HOME": fake_home or tempfile.gettempdir(),
    }
    if env_extra:
        env.update(env_extra)
    t0 = time.perf_counter()
    res = subprocess.run(
        ["bash", script],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        env=env,
    )
    dt_ms = (time.perf_counter() - t0) * 1000.0
    assert res.returncode == 0, f"{script} exited {res.returncode}: {res.stderr}"
    assert res.stderr == "", f"{script} stderr not empty: {res.stderr!r}"
    return res.stdout, dt_ms


def write_jsonl(path, entries):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        for e in entries:
            f.write(json.dumps(e) + "\n")


def main():
    with tempfile.TemporaryDirectory(prefix="agy-sl-test-") as tmp:
        fake_home = os.path.join(tmp, "home")
        os.makedirs(fake_home, exist_ok=True)
        now = 1797415000  # fixed epoch (2026-12-16T09:56:40Z)

        # 1. Rendering normal agy payload & Claude Code rate_limits payload
        cdir_parity = os.path.join(tmp, "cache_parity")
        qcache = os.path.join(tmp, "agy-quota.json")
        with open(qcache, "w", encoding="utf-8") as f:
            json.dump([
                {
                    "name": "Gemini Models",
                    "buckets": [
                        {"id": "gemini-5h", "remaining_fraction": 0.59, "reset_time": "2026-12-16T10:12:54Z"},
                        {"id": "gemini-weekly", "remaining_fraction": 0.62, "reset_time": "2026-12-21T15:38:03Z"},
                    ],
                }
            ], f)
        os.utime(qcache, (now - 10, now - 10))

        plain_dir = os.path.join(tmp, "plain-proj")
        os.makedirs(plain_dir, exist_ok=True)
        with open(os.path.join(plain_dir, ".git"), "w", encoding="utf-8"):
            pass

        agy_payload = {
            "session_id": "parity-sess",
            "cwd": plain_dir,
            "workspace": {"current_dir": plain_dir},
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)", "effort": "high"},
            "context_window": {
                "used_percentage": 37.8,
                "context_window_size": 1048576,
                "total_input_tokens": 193724,
                "total_output_tokens": 21995,
            },
            "quota": {
                "gemini-5h": {"remaining_fraction": 0.59, "reset_time": "2026-12-16T10:12:54Z"},
                "gemini-weekly": {"remaining_fraction": 0.62, "reset_time": "2026-12-21T15:38:03Z"},
            },
            "vcs": {"branch": "feat/test"},
        }
        out_agy, _ = run_script(
            NEW_SCRIPT,
            agy_payload,
            {"SESSION_CTX_CACHE_DIR": cdir_parity, "HERDR_QUOTA_CACHE": qcache, "STATUSLINE_NOW": str(now)},
            fake_home=fake_home,
        )
        plain_agy = strip_ansi(out_agy)
        exp_5h_clock = datetime.fromtimestamp(
            int(datetime.fromisoformat("2026-12-16T10:12:54+00:00").timestamp())
        ).strftime("%H:%M")
        assert "Gemini 4 Neon (High)" in plain_agy and "(High) (high)" not in plain_agy, f"Model mismatch: {plain_agy!r}"
        assert f"5h 59% left (\uf021 {exp_5h_clock})" in plain_agy, f"5h quota mismatch: {plain_agy!r}"
        assert "7d 62% left (\uf021 " in plain_agy, f"7d quota mismatch: {plain_agy!r}"
        assert "Context 38%" in plain_agy and "216k tokens used" in plain_agy, f"Ctx mismatch: {plain_agy!r}"
        assert "\uf07b plain-proj" in plain_agy and "\uf418 feat/test" in plain_agy, f"Row2 mismatch: {plain_agy!r}"

        claude_payload = {
            "session_id": "claude-parity",
            "cwd": plain_dir,
            "model": {"id": "claude-sonnet-5-5", "display_name": "Sonnet 5.5"},
            "effort": {"level": "high"},
            "rate_limits": {
                "five_hour": {"used_percentage": 17, "resets_at": now + 3600},
                "seven_day": {"used_percentage": 26, "resets_at": now + 200000},
            },
            "context_window": {
                "used_percentage": 12.4,
                "context_window_size": 200000,
                "total_input_tokens": 24800,
                "total_output_tokens": 1200,
            },
            "vcs": {"branch": "main"},
        }
        out_claude, _ = run_script(
            NEW_SCRIPT,
            claude_payload,
            {"SESSION_CTX_CACHE_DIR": cdir_parity, "HERDR_QUOTA_CACHE": qcache, "STATUSLINE_NOW": str(now)},
            fake_home=fake_home,
        )
        plain_claude = strip_ansi(out_claude)
        assert "Sonnet 5.5 (high)" in plain_claude, f"Claude model mismatch: {plain_claude!r}"
        assert "5h 83% left (\uf021 " in plain_claude and "7d 74% left (\uf021 " in plain_claude, f"Claude limits mismatch: {plain_claude!r}"
        assert "Context 12%" in plain_claude and "26k tokens used" in plain_claude, f"Claude ctx mismatch: {plain_claude!r}"
        assert "\uf07b plain-proj" in plain_claude and "\uf418 main" in plain_claude, f"Claude row2 mismatch: {plain_claude!r}"
        print("PASS [1] Normal agy & Claude Code rendering")

        # Setup session transcript + cache for compact tests
        sid = "compact-sess-1"
        cdir = os.path.join(tmp, "ctx-cache")
        tr_path = os.path.join(tmp, "brain", sid, ".system_generated", "logs", "transcript.jsonl")
        env_c = {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": qcache, "STATUSLINE_NOW": str(now)}

        write_jsonl(tr_path, [
            {"type": "USER_INPUT", "created_at": "2026-12-16T07:00:00Z"},
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 20000, "cache_read_tokens": 400000, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
        ])
        pre_payload = {
            "session_id": sid,
            "transcript_path": tr_path,
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "context_window": {
                "used_percentage": 82.0,
                "context_window_size": 1048576,
                "total_input_tokens": 420000,
                "total_output_tokens": 30000,
            },
        }
        out_pre, _ = run_script(NEW_SCRIPT, pre_payload, env_c, fake_home=fake_home)
        assert "Context 82%" in strip_ansi(out_pre)

        write_jsonl(tr_path, [
            {"type": "USER_INPUT", "created_at": "2026-12-16T07:00:00Z"},
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 20000, "cache_read_tokens": 400000, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
        ])

        # 2. Post-compact Case A: stdin sends used_percentage: 0 (and null), in: 0, out: 0
        for val in (0, None):
            p = {**pre_payload, "context_window": {"used_percentage": val, "context_window_size": 1048576, "total_input_tokens": 0, "total_output_tokens": 0}}
            out, _ = run_script(NEW_SCRIPT, p, env_c, fake_home=fake_home)
            plain = strip_ansi(out)
            assert "Context 0%" in plain and "Context 82%" not in plain, f"Case A failed ({val}): {plain!r}"
            with open(os.path.join(cdir, f"{sid}.json"), "r", encoding="utf-8") as f:
                snap = json.load(f)
            assert snap["used_percentage"] == 0.0 and snap["compacted"] is True
        print("PASS [2] Post-compact Case A (0 / null with in=0, out=0)")

        # 3. Post-compact Case B: stdin sends used_percentage: null, in: 0, out: 30000
        sid_b = "compact-sess-b"
        tr_b = os.path.join(tmp, "brain", sid_b, ".system_generated", "logs", "transcript.jsonl")
        write_jsonl(tr_b, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 420000, "cache_read_tokens": 0, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
        ])
        pb = {**pre_payload, "session_id": sid_b, "transcript_path": tr_b}
        run_script(NEW_SCRIPT, pb, env_c, fake_home=fake_home)
        write_jsonl(tr_b, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 420000, "cache_read_tokens": 0, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
        ])
        pb_after = {**pb, "context_window": {"used_percentage": None, "context_window_size": 1048576, "total_input_tokens": 0, "total_output_tokens": 30000}}
        out_b, _ = run_script(NEW_SCRIPT, pb_after, env_c, fake_home=fake_home)
        plain_b = strip_ansi(out_b)
        assert "Context 0%" in plain_b and "30k tokens used" in plain_b, f"Case B failed: {plain_b!r}"
        print("PASS [3] Post-compact Case B (null pct, in=0, out=30000)")

        # 4. Post-compact Case C (stale stdin with cache AND without cache)
        sid_c = "compact-sess-c"
        tr_c = os.path.join(tmp, "brain", sid_c, ".system_generated", "logs", "transcript.jsonl")
        write_jsonl(tr_c, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 420000, "cache_read_tokens": 0, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
        ])
        pc = {**pre_payload, "session_id": sid_c, "transcript_path": tr_c}
        run_script(NEW_SCRIPT, pc, env_c, fake_home=fake_home)
        write_jsonl(tr_c, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 420000, "cache_read_tokens": 0, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
        ])
        out_c, _ = run_script(NEW_SCRIPT, pc, env_c, fake_home=fake_home)
        plain_c = strip_ansi(out_c)
        assert "Context 0%" in plain_c and "30k tokens used" in plain_c, f"Case C (cached) failed: {plain_c!r}"

        os.unlink(os.path.join(cdir, f"{sid_c}.json"))
        out_c_nocache, _ = run_script(NEW_SCRIPT, pc, env_c, fake_home=fake_home)
        plain_c_nc = strip_ansi(out_c_nocache)
        assert "Context 0%" in plain_c_nc and "30k tokens used" in plain_c_nc, f"Case C (no cache) failed: {plain_c_nc!r}"
        print("PASS [4] Post-compact Case C (stale pre-compact stdin with & without cache)")

        # 5. Post-compact Case D (agy already updated to lower post-compact %)
        sid_d = "compact-sess-d"
        tr_d = os.path.join(tmp, "brain", sid_d, ".system_generated", "logs", "transcript.jsonl")
        write_jsonl(tr_d, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 420000, "cache_read_tokens": 0, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
        ])
        pd = {**pre_payload, "session_id": sid_d, "transcript_path": tr_d}
        run_script(NEW_SCRIPT, pd, env_c, fake_home=fake_home)
        write_jsonl(tr_d, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 420000, "cache_read_tokens": 0, "output_tokens": 30000, "created_at": "2026-12-16T07:10:00Z" if False else "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
        ])
        pd_drop = {**pd, "context_window": {"used_percentage": 6.0, "context_window_size": 1048576, "total_input_tokens": 30000, "total_output_tokens": 30000}}
        out_d1, _ = run_script(NEW_SCRIPT, pd_drop, env_c, fake_home=fake_home)
        assert "Context 6%" in strip_ansi(out_d1) and "60k tokens used" in strip_ansi(out_d1), f"Case D failed: {strip_ansi(out_d1)!r}"
        write_jsonl(tr_d, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 420000, "cache_read_tokens": 0, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
            {"type": "USER_INPUT", "created_at": "2026-12-16T07:11:00Z"},
        ])
        out_d2, _ = run_script(NEW_SCRIPT, pd_drop, env_c, fake_home=fake_home)
        assert "Context 6%" in strip_ansi(out_d2) and "60k tokens used" in strip_ansi(out_d2), f"Case D repeat failed: {strip_ansi(out_d2)!r}"
        print("PASS [5] Post-compact Case D (post-compact 6% trusted & stable across appended USER_INPUT)")

        # 5b. Post-compact Case D when only in_tok dropped < 0.85*ref_in while raw_ctx_used stayed >= 0.85*ref_pct
        sid_d_tok = "compact-sess-d-tok"
        tr_d_tok = os.path.join(tmp, "brain", sid_d_tok, ".system_generated", "logs", "transcript.jsonl")
        write_jsonl(tr_d_tok, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 200000, "cache_read_tokens": 0, "output_tokens": 5000, "created_at": "2026-12-16T07:05:00Z"},
        ])
        pd_tok_pre = {
            **pre_payload,
            "session_id": sid_d_tok,
            "transcript_path": tr_d_tok,
            "context_window": {"used_percentage": 20.0, "context_window_size": 1048576, "total_input_tokens": 200000, "total_output_tokens": 5000},
        }
        run_script(NEW_SCRIPT, pd_tok_pre, env_c, fake_home=fake_home)
        write_jsonl(tr_d_tok, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 200000, "cache_read_tokens": 0, "output_tokens": 5000, "created_at": "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
        ])
        pd_tok_drop = {
            **pd_tok_pre,
            "context_window": {"used_percentage": 19.0, "context_window_size": 1048576, "total_input_tokens": 50000, "total_output_tokens": 5000},
        }
        out_d_tok, _ = run_script(NEW_SCRIPT, pd_tok_drop, env_c, fake_home=fake_home)
        assert "Context 19%" in strip_ansi(out_d_tok), f"Token-drop branch should trust post-compact 19%: {strip_ansi(out_d_tok)!r}"

        # 6. First turn after compact: new PLANNER_RESPONSE after CHECKPOINT
        write_jsonl(tr_d, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 420000, "cache_read_tokens": 0, "output_tokens": 30000, "created_at": "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
            {"type": "USER_INPUT", "created_at": "2026-12-16T07:11:00Z"},
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 46000, "cache_read_tokens": 0, "output_tokens": 1000, "created_at": "2026-12-16T07:11:10Z"},
        ])
        pd_turn = {**pd, "context_window": {"used_percentage": 9.0, "context_window_size": 1048576, "total_input_tokens": 46000, "total_output_tokens": 31000}}
        out_turn, _ = run_script(NEW_SCRIPT, pd_turn, env_c, fake_home=fake_home)
        assert "Context 9%" in strip_ansi(out_turn) and "77k tokens used" in strip_ansi(out_turn)
        with open(os.path.join(cdir, f"{sid_d}.json"), "r", encoding="utf-8") as f:
            snap_d = json.load(f)
        assert snap_d["compacted"] is False
        print("PASS [6] First turn after compact resets compacted=False and shows Context 9%")

        # 7. Wake-up / Resume (no compaction)
        sid_w = "wakeup-sess"
        tr_w = os.path.join(tmp, "brain", sid_w, ".system_generated", "logs", "transcript.jsonl")
        write_jsonl(tr_w, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 400000, "cache_read_tokens": 0, "output_tokens": 5000, "created_at": "2026-12-16T06:50:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T06:55:00Z"},
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 5000, "cache_read_tokens": 200000, "output_tokens": 4000, "created_at": "2026-12-16T07:00:00Z"},
        ])
        pw_live = {
            "session_id": sid_w,
            "transcript_path": tr_w,
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "context_window": {"used_percentage": 40.0, "context_window_size": 1048576, "total_input_tokens": 205000, "total_output_tokens": 4000},
        }
        run_script(NEW_SCRIPT, pw_live, env_c, fake_home=fake_home)
        pw_wake = {**pw_live, "context_window": {"used_percentage": None, "context_window_size": 1048576, "total_input_tokens": 0, "total_output_tokens": 0}}
        out_w1, _ = run_script(NEW_SCRIPT, pw_wake, env_c, fake_home=fake_home)
        assert "Context 40%" in strip_ansi(out_w1), f"Wakeup cached failed: {strip_ansi(out_w1)!r}"
        os.unlink(os.path.join(cdir, f"{sid_w}.json"))
        out_w2, _ = run_script(NEW_SCRIPT, pw_wake, env_c, fake_home=fake_home)
        plain_w2 = strip_ansi(out_w2)
        assert "Context 20%" in plain_w2 and "209k tokens used" in plain_w2, f"Wakeup transcript fallback failed: {plain_w2!r}"
        print("PASS [7] Wake-up / Resume (cached 40% & post-checkpoint transcript fallback 20%)")

        # 8. Explicit zero with live current_usage (no transcript readable)
        sid_z = "zero-sess"
        pz_seed = {
            "session_id": sid_z,
            "transcript_path": os.path.join(tmp, "missing-transcript.jsonl"),
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "context_window": {"used_percentage": 82.0, "context_window_size": 1048576, "total_input_tokens": 420000, "total_output_tokens": 10000},
        }
        run_script(NEW_SCRIPT, pz_seed, env_c, fake_home=fake_home)
        pz_zero = {
            **pz_seed,
            "context_window": {
                "used_percentage": 0,
                "context_window_size": 1048576,
                "total_input_tokens": 0,
                "total_output_tokens": 0,
                "current_usage": {"input_tokens": 0, "output_tokens": 0},
            },
        }
        out_z, _ = run_script(NEW_SCRIPT, pz_zero, env_c, fake_home=fake_home)
        assert "Context 0%" in strip_ansi(out_z) and "Context 82%" not in strip_ansi(out_z)
        print("PASS [8] Explicit 0 with current_usage does not restore stale 82%")

        # 8b. Non-existent stdin.transcript_path falls back to AGY_BRAIN_DIR, plus ~ expansion
        sid_fb = "fallback-tr-sess"
        brain_root = os.path.join(tmp, "brain")
        tr_fb = os.path.join(brain_root, sid_fb, ".system_generated", "logs", "transcript.jsonl")
        write_jsonl(tr_fb, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 350000, "cache_read_tokens": 0, "output_tokens": 12000, "created_at": "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
        ])
        env_fb = {**env_c, "AGY_BRAIN_DIR": brain_root}
        p_fb = {
            "session_id": sid_fb,
            "transcript_path": os.path.join(tmp, "nonexistent", "transcript.jsonl"),
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "context_window": {"used_percentage": 68.0, "context_window_size": 1048576, "total_input_tokens": 350000, "total_output_tokens": 12000},
        }
        out_fb, _ = run_script(NEW_SCRIPT, p_fb, env_fb, fake_home=fake_home)
        assert "Context 0%" in strip_ansi(out_fb), f"Fallback brain dir failed: {strip_ansi(out_fb)!r}"
        with open(os.path.join(cdir, f"{sid_fb}.json"), "r", encoding="utf-8") as f:
            snap_fb = json.load(f)
        assert snap_fb["transcript_size"] > 0 and snap_fb["transcript_path"] == tr_fb and snap_fb.get("raw_transcript_path") == p_fb["transcript_path"]

        sid_tilde = "tilde-tr-sess"
        tilde_home = os.path.join(tmp, "tildehome")
        tr_tilde = os.path.join(tilde_home, "logs", "transcript.jsonl")
        write_jsonl(tr_tilde, [
            {"type": "PLANNER_RESPONSE", "model": "gemini-4-neon-high", "input_tokens": 300000, "cache_read_tokens": 0, "output_tokens": 5000, "created_at": "2026-12-16T07:05:00Z"},
            {"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"},
        ])
        p_tilde = {**p_fb, "session_id": sid_tilde, "transcript_path": "~/logs/transcript.jsonl"}
        out_tilde, _ = run_script(NEW_SCRIPT, p_tilde, env_fb, fake_home=tilde_home)
        assert "Context 0%" in strip_ansi(out_tilde), f"Tilde expansion failed: {strip_ansi(out_tilde)!r}"
        with open(os.path.join(cdir, f"{sid_tilde}.json"), "r", encoding="utf-8") as f:
            snap_tilde = json.load(f)
        assert snap_tilde["transcript_size"] > 0 and snap_tilde["transcript_path"] == tr_tilde
        print("PASS [8b] Non-existent transcript_path fallback & ~ expansion detect CHECKPOINT")

        # 9. Quota merge, 1p/3p pool selection, rolled window, non-UTC ISO timestamp
        pq = {
            "session_id": "quota-sess",
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "quota": {
                "gemini-5h": {"remaining_fraction": 0.42, "reset_time": "2026-12-16T08:00:00+08:00"},
                "gemini-weekly": {"remaining_fraction": 0.70, "reset_time": "2026-12-20T08:00:00+08:00"},
                "3p-5h": {"remaining_fraction": 0.99, "reset_time": "2026-12-16T20:00:00+08:00"},
            },
        }
        empty_qc = os.path.join(tmp, "empty-q.json")
        out_q, _ = run_script(NEW_SCRIPT, pq, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": empty_qc, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q = strip_ansi(out_q)
        assert "5h 100% left" in plain_q and "7d 70% left" in plain_q, f"Quota rolled/1p failed: {plain_q!r}"
        assert "5h 100% left (" not in plain_q, f"Rolled window should drop stale clock: {plain_q!r}"
        print("PASS [9] Quota 1p/3p selection, rolled window -> 100% left, non-UTC ISO parsing")

        # 9b. Quota edge cases: stdin beats expired cache, cache reset_in_seconds uses cache mtime,
        # Claude rate_limits rollover, and dynamic want_pool from cache description
        qc_9b1 = os.path.join(tmp, "q9b1.json")
        with open(qc_9b1, "w", encoding="utf-8") as f:
            json.dump([
                {
                    "name": "Gemini Models",
                    "description": "Models within this group: Gemini 4 Neon, Krypton 2",
                    "buckets": [
                        {"id": "gemini-5h", "remaining_fraction": 0.20, "reset_time": "2026-12-16T08:00:00Z"},
                    ],
                }
            ], f)
        os.utime(qc_9b1, (now - 10, now - 10))
        pq_stdin_win = {
            "session_id": "q9b-stdin",
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "quota": {
                "gemini-5h": {"remaining_fraction": 0.72},
            },
        }
        out_q9b1, _ = run_script(NEW_SCRIPT, pq_stdin_win, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": qc_9b1, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q9b1 = strip_ansi(out_q9b1)
        assert "5h 72% left" in plain_q9b1 and "100% left" not in plain_q9b1, f"stdin should beat expired cache: {plain_q9b1!r}"

        qc_9b2 = os.path.join(tmp, "q9b2.json")
        with open(qc_9b2, "w", encoding="utf-8") as f:
            json.dump([
                {
                    "name": "Gemini Models",
                    "buckets": [
                        {"id": "gemini-5h", "remaining_fraction": 0.55, "reset_in_seconds": 300},
                    ],
                }
            ], f)
        pq_cache_only = {
            "session_id": "q9b-secs",
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
        }
        os.utime(qc_9b2, (now - 600, now - 600))
        out_q9b2a, _ = run_script(NEW_SCRIPT, pq_cache_only, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": qc_9b2, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q9b2a = strip_ansi(out_q9b2a)
        assert "5h 100% left" in plain_q9b2a and "5h 100% left (" not in plain_q9b2a, f"Expired reset_in_seconds should roll: {plain_q9b2a!r}"
        mtime_active = now - 100
        os.utime(qc_9b2, (mtime_active, mtime_active))
        out_q9b2b, _ = run_script(NEW_SCRIPT, pq_cache_only, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": qc_9b2, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q9b2b = strip_ansi(out_q9b2b)
        expected_hhmm = datetime.fromtimestamp(mtime_active + 300).strftime("%H:%M")
        wrong_hhmm = datetime.fromtimestamp(now + 300).strftime("%H:%M")
        assert f"5h 55% left (\uf021 {expected_hhmm})" in plain_q9b2b and wrong_hhmm not in plain_q9b2b, f"reset_in_seconds should anchor to mtime ({expected_hhmm}), got: {plain_q9b2b!r}"

        p_rl = {
            "session_id": "q9b-rl",
            "cwd": plain_dir,
            "model": {"id": "claude-sonnet-5-5", "display_name": "Sonnet 5.5"},
            "rate_limits": {
                "five_hour": {"used_percentage": 45, "resets_at": now - 60},
                "seven_day": {"used_percentage": 26, "resets_at": now + 200000},
            },
        }
        out_q9b3, _ = run_script(NEW_SCRIPT, p_rl, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": empty_qc, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q9b3 = strip_ansi(out_q9b3)
        assert "5h 100% left" in plain_q9b3 and "5h 100% left (" not in plain_q9b3 and "7d 74% left (\uf021 " in plain_q9b3, f"rate_limits rollover failed: {plain_q9b3!r}"

        qc_9b4 = os.path.join(tmp, "q9b4.json")
        with open(qc_9b4, "w", encoding="utf-8") as f:
            json.dump([
                {
                    "name": "Gemini Models",
                    "description": "Models within this group: Gemini 4 Neon, Krypton 2",
                    "buckets": [
                        {"id": "gemini-5h", "remaining_fraction": 0.61, "reset_time": "2026-12-16T20:00:00+08:00"},
                    ],
                },
                {
                    "name": "Claude and GPT models",
                    "description": "Models within this group: Claude Sonnet 5.5",
                    "buckets": [
                        {"id": "3p-5h", "remaining_fraction": 0.88, "reset_time": "2026-12-16T20:00:00+08:00"},
                    ],
                },
            ], f)
        os.utime(qc_9b4, (now - 10, now - 10))
        p_krypton = {
            "session_id": "q9b-krypton",
            "cwd": plain_dir,
            "model": {"id": "krypton-2-high", "display_name": "Krypton 2 (High)"},
        }
        out_q9b4, _ = run_script(NEW_SCRIPT, p_krypton, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": qc_9b4, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q9b4 = strip_ansi(out_q9b4)
        assert "5h 61% left" in plain_q9b4 and "88% left" not in plain_q9b4, f"Dynamic want_pool failed: {plain_q9b4!r}"

        # 9c. Exact reset_time == now boundary & non-active stdin precedence over non-active cache
        pq_eq = {
            "session_id": "q9c-eq",
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "quota": {
                "gemini-5h": {"remaining_fraction": 0.42, "reset_time": "2026-12-16T09:56:40Z"},
            },
        }
        out_q9c1, _ = run_script(NEW_SCRIPT, pq_eq, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": empty_qc, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q9c1 = strip_ansi(out_q9c1)
        assert "5h 100% left" in plain_q9c1 and "5h 100% left (" not in plain_q9c1, f"Exact now boundary should roll: {plain_q9c1!r}"

        qc_9c = os.path.join(tmp, "q9c.json")
        with open(qc_9c, "w", encoding="utf-8") as f:
            json.dump([{"name": "Gemini Models", "buckets": [{"id": "gemini-5h", "remaining_fraction": 0.25}]}], f)
        os.utime(qc_9c, (now - 10, now - 10))
        pq_nonactive_stdin = {
            "session_id": "q9c-nonactive",
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "quota": {"gemini-5h": {"remaining_fraction": 0.77}},
        }
        out_q9c2, _ = run_script(NEW_SCRIPT, pq_nonactive_stdin, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": qc_9c, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q9c2 = strip_ansi(out_q9c2)
        assert "5h 77% left" in plain_q9c2 and "25%" not in plain_q9c2, f"Non-active stdin should beat non-active cache: {plain_q9c2!r}"

        pq_rolled_stdin = {
            "session_id": "q9c-rolled-stdin",
            "cwd": plain_dir,
            "model": {"id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)"},
            "quota": {"gemini-5h": {"remaining_fraction": 0.15, "reset_time": "2026-12-16T08:00:00Z"}},
        }
        out_q9c3, _ = run_script(NEW_SCRIPT, pq_rolled_stdin, {"SESSION_CTX_CACHE_DIR": cdir, "HERDR_QUOTA_CACHE": qc_9c, "STATUSLINE_NOW": str(now)}, fake_home=fake_home)
        plain_q9c3 = strip_ansi(out_q9c3)
        assert "5h 100% left" in plain_q9c3 and "25%" not in plain_q9c3, f"Rolled stdin should beat unrolled non-active cache: {plain_q9c3!r}"
        print("PASS [9b] Quota fixes (stdin precedence, mtime anchor, rate_limits rollover, dynamic pool)")

        # 10. Real-time git branch (repo + worktree) overriding stale vcs.branch
        repo = os.path.join(tmp, "git-repo")
        os.makedirs(repo, exist_ok=True)
        subprocess.run(["git", "init", "-b", "feat/realtime-branch", repo], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["git", "-C", repo, "config", "user.email", "t@example.com"], check=True)
        subprocess.run(["git", "-C", repo, "config", "user.name", "T"], check=True)
        with open(os.path.join(repo, "f.txt"), "w") as f:
            f.write("hi\n")
        subprocess.run(["git", "-C", repo, "add", "f.txt"], check=True)
        subprocess.run(["git", "-C", repo, "commit", "-m", "init"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        wt = os.path.join(tmp, "git-wt")
        subprocess.run(["git", "-C", repo, "worktree", "add", "-b", "wt/branch-two", wt], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

        out_g1, _ = run_script(NEW_SCRIPT, {"cwd": repo, "vcs": {"branch": "stale-branch"}}, env_c, fake_home=fake_home)
        assert "feat/realtime-branch" in strip_ansi(out_g1) and "stale-branch" not in strip_ansi(out_g1)
        out_g2, _ = run_script(NEW_SCRIPT, {"cwd": wt, "vcs": {"branch": "stale-branch"}}, env_c, fake_home=fake_home)
        assert "wt/branch-two" in strip_ansi(out_g2) and "stale-branch" not in strip_ansi(out_g2)
        print("PASS [10] Real-time git branch overrides stale vcs.branch (repo + worktree)")

        # 11. Orphan .tmp.* cleanup
        stale_tmp = os.path.join(cdir, f"{sid}.json.tmp.99999")
        fresh_tmp = os.path.join(cdir, f"{sid}.json.tmp.88888")
        with open(stale_tmp, "w") as f:
            f.write("{}")
        with open(fresh_tmp, "w") as f:
            f.write("{}")
        os.utime(stale_tmp, (now - 120, now - 120))
        os.utime(fresh_tmp, (now - 5, now - 5))
        run_script(NEW_SCRIPT, {**pre_payload, "context_window": {"used_percentage": 10.0, "context_window_size": 1048576, "total_input_tokens": 50000, "total_output_tokens": 1000}}, env_c, fake_home=fake_home)
        assert not os.path.exists(stale_tmp), "Stale tmp file (>60s) should be cleaned up"
        assert os.path.exists(fresh_tmp), "Fresh tmp file (<60s) should not be removed"
        print("PASS [11] Orphan .tmp.* cleanup (>60s removed, <60s preserved)")

        # 12. Performance benchmark: normal payload + 5 MB synthetic transcript
        big_tr = os.path.join(tmp, "big-transcript.jsonl")
        line_payload = json.dumps({"type": "GENERIC", "text": "x" * 900, "created_at": "2026-12-16T07:00:00Z"}) + "\n"
        with open(big_tr, "w", encoding="utf-8") as f:
            for _ in range(5500):
                f.write(line_payload)
            f.write(json.dumps({"type": "PLANNER_RESPONSE", "input_tokens": 100000, "cache_read_tokens": 0, "output_tokens": 1000, "created_at": "2026-12-16T07:05:00Z"}) + "\n")
            f.write(json.dumps({"type": "CHECKPOINT", "created_at": "2026-12-16T07:10:00Z"}) + "\n")

        new_times = [run_script(NEW_SCRIPT, agy_payload, {"SESSION_CTX_CACHE_DIR": cdir_parity, "HERDR_QUOTA_CACHE": qcache}, fake_home=fake_home)[1] for _ in range(5)]
        big_payload = {**agy_payload, "session_id": "big-tr-sess", "transcript_path": big_tr}
        big_times = [run_script(NEW_SCRIPT, big_payload, {"SESSION_CTX_CACHE_DIR": cdir_parity, "HERDR_QUOTA_CACHE": qcache}, fake_home=fake_home)[1] for _ in range(5)]

        med_new = statistics.median(new_times)
        med_big = statistics.median(big_times)
        print(f"PASS [12] Benchmark median ms — normal: {med_new:.1f}ms, 5MB transcript: {med_big:.1f}ms")
        assert med_new < 500.0, f"Script too slow: {med_new:.1f}ms"
        assert med_big < 500.0, f"Script with 5MB transcript too slow: {med_big:.1f}ms"

    print("ALL TESTS PASSED")


if __name__ == "__main__":
    main()
