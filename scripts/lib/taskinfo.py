#!/usr/bin/env python3
"""Parse a task brief (roles/task-template.md format).

    taskinfo.py <task.md>             -> JSON {scope, test, depends, covers, overrides}
    taskinfo.py <task.md> --env       -> KEY=value lines for the Overrides section
"""
import json
import re
import sys

ALLOWED_OVERRIDES = {
    "GEN_MODEL", "GEN_AGENT", "GEN_TIMEOUT",
    "VERIFY_MODEL", "VERIFY_EFFORT", "VERIFY_TIMEOUT",
    "MAX_ROUNDS",
}


def parse(text):
    def block(tag):
        m = re.search(r"^```" + tag + r"[ \t]*\n(.*?)^```", text, re.S | re.M)
        return m.group(1) if m else None

    def section(name):
        m = re.search(r"^## " + name + r"\s*\n(.*?)(?=^## |\Z)", text, re.S | re.M)
        return m.group(1) if m else ""

    scope = [l.strip() for l in (block("scope") or "").splitlines()
             if l.strip() and not l.strip().startswith("#")]
    test = (block("test") or "").strip()
    depends = []
    for l in section("Depends on").splitlines():
        m = re.match(r"\s*-\s*([A-Za-z0-9._-]+)\s*$", l)
        if m and m.group(1).lower() != "none":
            depends.append(m.group(1))
    covers = sorted(set(re.findall(r"\bT\d{3,}\b", section("Covers"))))
    overrides = {}
    for l in section("Overrides").splitlines():
        m = re.match(r"\s*([A-Z_]+)=(\S+)\s*$", l)
        if m and m.group(1) in ALLOWED_OVERRIDES:
            overrides[m.group(1)] = m.group(2)
    return {"scope": scope, "test": test, "depends": depends, "covers": covers,
            "overrides": overrides}


if __name__ == "__main__":
    info = parse(open(sys.argv[1]).read())
    if "--env" in sys.argv[2:]:
        for k, v in info["overrides"].items():
            print(f"{k}={v}")
    else:
        print(json.dumps(info))
