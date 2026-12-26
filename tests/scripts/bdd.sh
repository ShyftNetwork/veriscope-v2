# Minimal Given/When/Then for bash. Source it, then use scenario, check and finish.
[ "${VERISCOPE_TEST_CONTAINER:-}" = 1 ] || { echo "Run this through tests/run.sh: it changes files in /etc" >&2; exit 2; }
REPO=${REPO:-/repo}
passed=0; failed=0

# Every scenario is a function that runs in its own shell and its own empty folder
scenario() { # scenario "Given .. when .. then .." function
    local dir out
    dir=$(mktemp -d)
    if out=$(cd "$dir" && DIR_TEST=$dir bash -c 'set -uo pipefail; source "$1"; "$2"' _ "$0" "$2" 2>&1); then
        echo " ✔ $1"; passed=$((passed + 1))
    else
        echo " ✘ $1"; sed 's/^/     /' <<< "$out" | tail -20; failed=$((failed + 1))
    fi
    rm -rf "$dir"
}
die() { echo "FAILED: $*"; exit 1; }
equal() { [ "$1" = "$2" ] || die "$3: expected '$2', got '$1'"; }           # equal <got> <expected> <what>
has() { grep -qF -- "$2" <<< "$1" || die "'$2' is missing in: $1"; }         # has <text> <part>
lacks() { ! grep -qF -- "$2" <<< "$1" || die "'$2' should not be in: $1"; }
finish() { echo "$passed passed, $failed failed"; [ "$failed" = 0 ]; }
