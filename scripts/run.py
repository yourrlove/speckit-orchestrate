#!/usr/bin/env python3
"""Feature scheduler: runs task loops in dependency order and merges passing work.

    run.py <feature> [--prepare]

Manifest: .agents/features/<feature>/feature.json
    {
      "feature": "<name>",
      "base": "main",                 # ref the integration branch starts from
      "test": "<shell command>",      # feature-wide test, run after every merge
      "tasks": ["<id>", ...],         # briefs in .agents/runs/<id>/task.md
      "tasks_md": "specs/<feature>/tasks.md"   # optional: spec-kit task list to tick
    }

--prepare only creates integ/<feature> and its worktree, then exits, so the
orchestrator can commit project setup (e.g. ignore files) there before tasks start.

Each task's "## Depends on" list (in its brief) defines the DAG. A task starts once
all its dependencies are merged into integ/<feature>; it branches from that branch's
current HEAD. Up to MAX_PARALLEL loops run at once.

When a loop passes, the task branch is merged (--no-ff) into integ/<feature> in the
integration worktree .agents/worktrees/_integ-<feature>, then the feature test runs.
  merge conflict      -> merge aborted,  task state "merge_conflict"
  feature test fails  -> merge undone,   task state "integration_failed"
  ok                  -> .agents/runs/<id>/merged holds the merge commit, the
                         brief's "## Covers" IDs are marked [X] in tasks_md, and the
                         task's worktree is removed (its agent/<id> branch stays)
Dependents of a task that did not merge are not started.

Resumable: merged tasks are skipped, other tasks resume their loop.
Exit: 0 all tasks merged · 3 some task blocked (orchestrator must act) · 1 setup error
"""
import json
import os
import pathlib
import re
import subprocess
import sys
import time

ROOT = pathlib.Path(subprocess.check_output(
    ["git", "rev-parse", "--show-toplevel"], text=True).strip())
SCRIPTS = pathlib.Path(__file__).resolve().parent
EXT = SCRIPTS.parent
RUNS = ROOT / ".agents" / "runs"
IDENT = ["-c", "user.name=orchestrator", "-c", "user.email=orchestrator@agents.local"]
BLOCKED_STATES = {"escalated", "task_problem", "error", "merge_conflict", "integration_failed"}


def cfg(name):
    return subprocess.check_output(
        ["bash", "-c", f'source "{SCRIPTS}/lib/common.sh"; printf %s "${name}"'], text=True)


def git(*args, cwd=ROOT, check=True):
    return subprocess.run(["git", *args], cwd=cwd, text=True,
                          capture_output=True, check=check)


class Feature:
    def __init__(self, name):
        self.dir = ROOT / ".agents" / "features" / name
        self.manifest = json.loads((self.dir / "feature.json").read_text())
        self.name = self.manifest["feature"]
        self.branch = f"integ/{self.name}"
        self.wt = ROOT / ".agents" / "worktrees" / f"_integ-{self.name}"
        self.test = self.manifest["test"]
        self.tasks = self.manifest["tasks"]
        self.logf = open(self.dir / "run.log", "a")
        self.deps, self.covers = {}, {}
        for t in self.tasks:
            brief = RUNS / t / "task.md"
            if not brief.is_file():
                sys.exit(f"missing {brief}")
            info = json.loads(subprocess.check_output(
                ["python3", str(SCRIPTS / "lib" / "taskinfo.py"), str(brief)], text=True))
            self.deps[t] = info["depends"]
            self.covers[t] = info["covers"]
        self._validate()

    def log(self, msg):
        line = f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} [{self.name}] {msg}"
        print(line, file=sys.stderr, flush=True)
        self.logf.write(line + "\n")
        self.logf.flush()

    def _validate(self):
        for t, ds in self.deps.items():
            for d in ds:
                if d not in self.deps:
                    sys.exit(f"{t} depends on unknown task {d}")
        seen, stack = set(), set()

        def visit(t):
            if t in stack:
                sys.exit(f"dependency cycle through {t}")
            if t in seen:
                return
            stack.add(t)
            for d in self.deps[t]:
                visit(d)
            stack.discard(t)
            seen.add(t)
        for t in self.tasks:
            visit(t)

    # --- task state ---------------------------------------------------------
    def state(self, t):
        if (RUNS / t / "merged").exists():
            return "merged"
        s = RUNS / t / "status"
        return json.loads(s.read_text())["state"] if s.exists() else "pending"

    def set_state(self, t, state, reason):
        s = RUNS / t / "status"
        st = json.loads(s.read_text()) if s.exists() else {"round": 0, "last_verdict": ""}
        st.update(state=state, reason=reason,
                  updated=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
        s.write_text(json.dumps(st) + "\n")

    # --- integration ----------------------------------------------------------
    def ensure_integ(self):
        if git("rev-parse", "--verify", "-q", self.branch, check=False).returncode != 0:
            git("branch", self.branch, self.manifest.get("base", "HEAD"))
            self.log(f"created {self.branch} from {self.manifest.get('base', 'HEAD')}")
        if not self.wt.exists():
            git("worktree", "add", "-q", str(self.wt), self.branch)

    def run_feature_test(self, logpath):
        with open(logpath, "w") as out:
            rc = subprocess.run(["bash", "-c", self.test], cwd=self.wt, stdout=out,
                                stderr=subprocess.STDOUT, timeout=int(cfg("VERIFY_TIMEOUT"))
                                ).returncode
        git("clean", "-fdxq", cwd=self.wt)  # drop test artifacts; worktree is harness-owned
        return rc

    def merge(self, t):
        pre = git("rev-parse", "HEAD", cwd=self.wt).stdout.strip()
        r = git(*IDENT, "merge", "--no-ff", "--no-edit", "-m", f"merge {t}",
                f"agent/{t}", cwd=self.wt, check=False)
        if r.returncode != 0:
            conflicts = git("diff", "--name-only", "--diff-filter=U", cwd=self.wt,
                            check=False).stdout.split()
            git("merge", "--abort", cwd=self.wt, check=False)
            self.set_state(t, "merge_conflict",
                           f"conflicts with {self.branch} in: {', '.join(conflicts) or '?'}")
            self.log(f"{t}: merge conflict ({', '.join(conflicts)})")
            return False
        logpath = RUNS / t / "integ.log"
        rc = self.run_feature_test(logpath)
        if rc != 0:
            git("reset", "-q", "--hard", pre, cwd=self.wt)
            self.set_state(t, "integration_failed",
                           f"feature test exited {rc} after merging; see {logpath}")
            self.log(f"{t}: feature test failed after merge (exit {rc}); merge undone")
            return False
        sha = git("rev-parse", "HEAD", cwd=self.wt).stdout.strip()
        (RUNS / t / "merged").write_text(sha + "\n")
        self.set_state(t, "merged", f"merged into {self.branch} @ {sha[:7]}")
        self.log(f"{t}: merged @ {sha[:7]}, feature test ok")
        self.tick_tasks_md(t)
        self.remove_worktree(t)
        return True

    def remove_worktree(self, t):
        """Remove a merged task's worktree unless it still holds uncommitted work."""
        link = ROOT / ".agents" / "worktrees" / t
        if link.exists():
            # build and test artifacts (commit-exclude, gitignore) do not count as work
            exclude = f"core.excludesFile={SCRIPTS / 'commit-exclude'}"
            status = git("-c", exclude, "status", "--porcelain", cwd=link, check=False)
            if status.returncode != 0 or status.stdout.strip():
                self.log(f"{t}: worktree kept, it has uncommitted changes")
                return
            # with the t3 backend the link points at a worktree under ~/.t3/worktrees
            r = git("worktree", "remove", "--force", str(link.resolve()), check=False)
            if r.returncode != 0:
                self.log(f"{t}: worktree kept: {r.stderr.strip()}")
                return
            self.log(f"{t}: worktree removed")
        if link.is_symlink():
            link.unlink()

    def tick_tasks_md(self, t):
        rel = self.manifest.get("tasks_md")
        if not rel or not self.covers[t]:
            return
        path = ROOT / rel
        if not path.is_file():
            self.log(f"{t}: tasks_md {rel} not found; nothing ticked")
            return
        text, ticked = path.read_text(), []
        for tid in self.covers[t]:
            new = re.sub(r"^(\s*[-*] )\[ \]( " + tid + r"\b)", r"\1[X]\2", text, count=1, flags=re.M)
            if new != text:
                ticked.append(tid)
                text = new
        path.write_text(text)
        missing = sorted(set(self.covers[t]) - set(ticked))
        self.log(f"{t}: ticked {', '.join(ticked) or 'nothing'} in {rel}"
                 + (f" (not found unticked: {', '.join(missing)})" if missing else ""))

    # --- scheduler --------------------------------------------------------------
    def run(self):
        self.ensure_integ()
        cap = int(cfg("MAX_PARALLEL"))
        running = {}  # id -> Popen
        done = set()  # finished this run, merged or blocked
        for t in self.tasks:
            if self.state(t) == "merged" or self.state(t) in BLOCKED_STATES:
                done.add(t)
            if self.state(t) == "merged":
                self.remove_worktree(t)  # merged earlier, e.g. by an older version
        self.log(f"start: {len(self.tasks)} tasks, {len(done)} already settled, cap {cap}")
        try:
            while True:
                for t in self.tasks:
                    if t in done or t in running or len(running) >= cap:
                        continue
                    if all(self.state(d) == "merged" for d in self.deps[t]):
                        env = dict(os.environ, BASE=self.branch)
                        out = open(RUNS / t / "loop.out", "a")
                        running[t] = subprocess.Popen([str(SCRIPTS / "loop.sh"), t], cwd=ROOT,
                                                      env=env, stdout=out, stderr=out)
                        self.log(f"{t}: started (deps: {', '.join(self.deps[t]) or 'none'})")
                if not running:
                    break
                time.sleep(3)
                for t, p in list(running.items()):
                    rc = p.poll()
                    if rc is None:
                        continue
                    del running[t]
                    done.add(t)
                    if rc == 0:
                        self.merge(t)
                    else:
                        self.log(f"{t}: loop exit {rc} → {self.state(t)}")
        finally:
            for p in running.values():
                p.terminate()
        return self.summary()

    def summary(self):
        rows, blocked = [], False
        for t in self.tasks:
            st = self.state(t)
            if st != "merged":
                blocked = True
                if st == "pending":
                    waiting = [d for d in self.deps[t] if self.state(d) != "merged"]
                    st = f"not started (waiting on {', '.join(waiting)})"
            rows.append({"task": t, "state": st})
        (self.dir / "summary.json").write_text(json.dumps(rows, indent=2) + "\n")
        for r in rows:
            self.log(f"  {r['task']}: {r['state']}")
        return 3 if blocked else 0


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--prepare"]
    if len(args) != 1:
        sys.exit("usage: run.py <feature> [--prepare]")
    f = Feature(args[0])
    if "--prepare" in sys.argv:
        f.ensure_integ()
        print(f.wt)
        sys.exit(0)
    sys.exit(f.run())
