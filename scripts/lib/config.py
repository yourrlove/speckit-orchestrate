#!/usr/bin/env python3
"""Print a flat `key: value` YAML config as shell assignments for unset variables.

    config.py <file.yml>  ->  : "${GEN_MODEL:=opencode-go/...}"  (one per key)
"""
import re
import sys

for line in open(sys.argv[1]):
    line = line.split(" #", 1)[0].strip() if not line.lstrip().startswith("#") else ""
    m = re.match(r"([a-z_][a-z0-9_]*)\s*:\s*(.*)$", line)
    if not m:
        continue
    key, val = m.group(1).upper(), m.group(2).strip()
    if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
        val = val[1:-1]
    esc = re.sub(r'(["$`\\])', r"\\\1", val)  # escape for a double-quoted shell word
    print(f': "${{{key}:={esc}}}"')
    print(f"export {key}")
