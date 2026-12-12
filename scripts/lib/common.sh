# Shared setup, sourced by every pipeline script.
#   EXT      installed extension dir (.specify/extensions/orchestrate)
#   SCRIPTS  EXT/scripts   LIB  EXT/scripts/lib   ROLES  EXT/roles
#   ROOT     git toplevel of the project (runtime data lives in ROOT/.agents)
# Config: EXT/orchestrate-config.yml (project copy, kept across reinstalls),
#         falling back to EXT/config-template.yml. Environment variables win.
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(dirname "$LIB")"
EXT="$(dirname "$SCRIPTS")"
ROLES="$EXT/roles"
ROOT="$(git rev-parse --show-toplevel)"
CONFIG="$EXT/orchestrate-config.yml"
[[ -f "$CONFIG" ]] || CONFIG="$EXT/config-template.yml"
eval "$(python3 "$LIB/config.py" "$CONFIG")"

# export a task brief's "## Overrides" (KEY=value) into the environment
apply_overrides() {
  local k v
  while IFS='=' read -r k v; do [[ -n "$k" ]] && export "$k=$v"; done \
    < <(python3 "$LIB/taskinfo.py" "$1" --env)
}
