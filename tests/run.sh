#!/bin/bash
# Runs all fast tests. Nothing is installed or changed on this computer or on a server.
#   tests/run.sh                      everything
#   tests/run.sh dashboard scripts    only these: dashboard, node, scripts, ansible, repo
cd "$(dirname "$0")/.." || exit 1
IMAGE=veriscope-test-tools

need() { command -v "$1" > /dev/null || { echo "$1 is not installed"; return 1; }; }

dashboard() {
    need php && php -r 'exit(PHP_VERSION_ID < 80401 ? 1 : 0);' || { echo "PHP 8.4.1 or later is needed"; return 1; }
    cd veriscope_ta_dashboard || return 1
    [ -d vendor ] || composer install --no-interaction --no-progress -q || return 1
    php -d error_reporting=8191 vendor/bin/phpunit --do-not-cache-result --testdox
}
node_tests() {
    need node || return 1
    cd veriscope_ta_node || return 1
    [ -d node_modules ] || npm ci --ignore-scripts --no-audit --no-fund --silent || return 1
    node --test --test-reporter=spec test/*.test.js
}
repo() { need node && node --test --test-reporter=spec tests/repo/*.test.js; }
in_container() { docker run --rm --network none -e VERISCOPE_TEST_CONTAINER=1 -v "$PWD":/repo:ro "$IMAGE" "$@"; }
scripts() {
    local status=0 t
    for t in tests/scripts/*.test.sh; do in_container bash "/repo/$t" || status=1; done
    return $status
}
ansible() {
    # The playbooks read the group settings next to them, so check a copy inside the container.
    # Roles from the internet are replaced by empty ones.
    in_container bash -c '
        cp -r /repo/infra /tmp/infra && cd /tmp/infra/configure || exit 1
        export ANSIBLE_ROLES_PATH=/tmp/roles
        for r in $(sed -n "s/.*name: *//p" playbooks/requirements.yaml); do mkdir -p "/tmp/roles/$r/tasks"; done
        check() {
            if out=$(ansible-playbook --syntax-check -i localhost, "$1" 2>&1); then echo " ✔ $1"
            else echo " ✘ $1"; tail -8 <<< "$out"; return 1; fi
        }
        export -f check
        ls playbooks/*.yaml | grep -v requirements.yaml | xargs -P 6 -I{} bash -c "check {}"'
}

suites=("$@"); [ $# -gt 0 ] || suites=(dashboard node scripts ansible repo)
for s in "${suites[@]}"; do case "$s" in dashboard|node|scripts|ansible|repo) ;; *) echo "Unknown: $s"; exit 2 ;; esac; done

if [[ " ${suites[*]} " == *" scripts "* || " ${suites[*]} " == *" ansible "* ]]; then
    need docker || exit 1
    echo "Preparing the test tools (a few minutes the first time)..."
    docker build -q -t "$IMAGE" tests/scripts > /dev/null || exit 1
fi

out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
for s in "${suites[@]}"; do
    run=$s; [ "$s" = node ] && run=node_tests
    (start=$SECONDS; $run > "$out/$s" 2>&1; echo "$? $((SECONDS - start))" > "$out/$s.status") &
done
wait

failed=0
for s in "${suites[@]}"; do echo; echo "===== $s"; cat "$out/$s"; done
echo; echo "===== result"
for s in "${suites[@]}"; do
    read -r code time < "$out/$s.status"
    if [ "$code" = 0 ]; then echo "PASS  $s (${time}s)"; else echo "FAIL  $s (${time}s)"; failed=1; fi
done
exit $failed
