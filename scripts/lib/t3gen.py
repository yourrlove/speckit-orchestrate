#!/usr/bin/env python3
"""One generator round in a T3 Code thread (gen_backend: t3). Called by generate.sh.

    t3gen.py <task-id> <round> <prompt-file> <base-sha>

One thread per task. Round 1 starts it in a new T3 worktree on branch agent/<id> and
links .agents/worktrees/<id> to that worktree; later rounds send to the same thread.
.agents/runs/<id>/t3.json records what was sent, so a rerun of the same round waits
for the thread instead of sending the prompt again.

While the worker waits for an answer, the task state is "needs_input". That, a timeout
and each finished round ("generated") are appended to .agents/events.log for the
orchestrator to act on.

Exit: 0 ok · 1 setup error · 2 the run failed (safe to retry)
      4 thread may still be running (do not retry; interrupt it first)
"""
import json
import os
import pathlib
import subprocess
import sys
import time

FAILED = {"failed", "error", "interrupted", "cancelled", "canceled"}
POLL = float(os.environ.get("T3_POLL", "5"))
T3 = os.environ.get("T3_CMD", "t3")

ID, ROUND = sys.argv[1], int(sys.argv[2])
PROMPT = pathlib.Path(sys.argv[3]).read_text()
BASE = sys.argv[4]


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


ROOT = pathlib.Path(git("rev-parse", "--show-toplevel"))
RUN = ROOT / ".agents" / "runs" / ID
WT = ROOT / ".agents" / "worktrees" / ID
STATE = RUN / "t3.json"


def die(code, msg):
    print(msg, file=sys.stderr, flush=True)
    sys.exit(code)


def t3(*args, stdin=None):
    try:
        r = subprocess.run([T3, "thread", *args], input=stdin, text=True,
                           capture_output=True, timeout=120)
        if r.returncode == 0:
            return json.loads(r.stdout), ""
        return None, (r.stderr or r.stdout).strip()
    except (OSError, ValueError, subprocess.TimeoutExpired) as e:
        return None, str(e)


def show(thread):
    return t3("show", "--json", "--messages", "50", thread)


def save(state):
    STATE.write_text(json.dumps(state) + "\n")


def event(kind, thread):
    with open(ROOT / ".agents" / "events.log", "a") as f:
        f.write(f"{kind} {ID} {thread}\n")


def set_status(state, reason):
    path = RUN / "status"
    st = json.loads(path.read_text()) if path.exists() else {"round": ROUND, "last_verdict": ""}
    st.update(state=state, reason=reason,
              updated=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    path.write_text(json.dumps(st) + "\n")


def send():
    """Start the thread, or send this round to it. Returns the saved state."""
    state = json.loads(STATE.read_text()) if STATE.exists() else None
    if state is None:
        if WT.exists():
            die(1, f"{WT} exists but has no T3 thread (backend changed?); run reset.sh {ID}")
        opts = []
        model, _, variant = os.environ["GEN_MODEL"].partition("#")
        if variant:
            opts = ["--option", f"variant={variant}"]
        # the T3 project is the main checkout, also when ROOT is itself a worktree
        main = git("worktree", "list", "--porcelain").splitlines()[0].split(" ", 1)[1]
        out, err = t3("start", "--json", "--title", f"gen {ID}", "--provider", "opencode",
                      "--model", model, *opts, "--worktree", BASE, "--branch", f"agent/{ID}",
                      main, "-", stdin=PROMPT)
        if out is None:
            die(2, f"t3 thread start failed: {err}")
        state = {"thread": out["threadId"], "round": ROUND, "runs": 1}
        save(state)
    elif state["round"] < ROUND:
        out, err = show(state["thread"])
        if out is None:
            die(2, f"t3 thread show failed: {err}")
        runs = out["thread"]["runCount"] + 1
        out, err = t3("send", "--json", state["thread"], "-", stdin=PROMPT)
        if out is None:
            die(2, f"t3 thread send failed: {err}")
        state.update(round=ROUND, runs=runs)
        save(state)
    return state


def link_worktree(path):
    if not WT.exists() and path and pathlib.Path(path).is_dir():
        WT.parent.mkdir(parents=True, exist_ok=True)
        if WT.is_symlink():
            WT.unlink()
        WT.symlink_to(path)


def wait(state):
    thread = state["thread"]
    limit = float(os.environ.get("GEN_TIMEOUT", "1800"))
    spent = {False: 0.0, True: 0.0}  # seconds working / waiting for an answer
    waiting, errors, last = False, 0, time.monotonic()

    def give_up(why):
        event("attention", thread)
        die(4, f"{why}; thread {thread} may still be running — interrupt it, then reset.sh {ID}")

    while True:
        out, err = show(thread)
        now = time.monotonic()
        spent[waiting] += now - last
        last = now
        if out is None:
            errors += 1
            if errors >= 10:
                give_up(f"lost contact with T3 Code: {err}")
        else:
            errors = 0
            info = out["thread"]
            link_worktree(info.get("worktreePath"))
            status = info["status"]
            if info["runCount"] >= state["runs"]:
                if status == "completed":
                    if waiting:
                        set_status("running", "generating")
                    return out
                if status in FAILED:
                    state["round"] = ROUND - 1  # so that a retry sends the prompt again
                    save(state)
                    die(2, f"thread {thread} {status}: {out.get('error')}")
            # `show` can report "running" while a question is pending
            asking = status == "waiting" or info.get("pendingRequestCount", 0) > 0
            if asking != waiting:
                waiting = asking
                if waiting:
                    set_status("needs_input", f"generator is waiting for an answer: {thread}")
                    event("needs_input", thread)
                    print(f"waiting for an answer in thread {thread}", file=sys.stderr, flush=True)
                else:
                    set_status("running", "generating")
        if spent[False] > limit:
            give_up(f"generator ran longer than {limit:.0f}s")
        if spent[True] > limit:
            give_up(f"question unanswered for {limit:.0f}s")
        time.sleep(POLL)


state = send()
result = wait(state)
if not WT.is_dir():
    die(4, f"thread {state['thread']} has no worktree to commit from")
run_id = result["thread"]["latestRunId"]
(RUN / f"gen-{ROUND}.md").write_text("\n".join(
    m["text"] for m in result.get("messages", [])
    if m["role"] == "assistant" and m.get("runId") == run_id) + "\n")
event("generated", state["thread"])
