#!/bin/bash
# Without its static nodes a node finds no peers, so the old list stays unless there is a new one.

set -eo pipefail

echo "Refreshing static nodes from ethstats..."

DEST=$NM_ROOT/static-nodes.json
NEW=$(mktemp)
trap 'rm -f "$NEW"' EXIT

timeout 60 wscat -x '{"emit":["ready"]}' --connect "$ETHSTATS_GET_ENODES" | grep enode | jq '.emit[1].nodes' \
    | grep -oP '"enode://.*?"' | jq -s 'unique' > "$NEW" || true

if ! jq -e 'length > 0' "$NEW" > /dev/null 2>&1; then
    echo "No nodes received from ethstats. $DEST is unchanged."
    exit 0
fi

# Not mv: the file keeps its owner and mode
cat "$NEW" > "$DEST"
cat "$DEST"
