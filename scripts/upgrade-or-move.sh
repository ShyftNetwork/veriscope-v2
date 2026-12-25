#!/bin/bash
# Bare metal: explain how to upgrade a node or move it to a new server, and start the
# export if asked. Both setup-vasp.sh menus open this.
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

echo "How do you want to upgrade this node?"
echo "  1) Move it to a new server. This one is not changed, so you can go back."
echo "     Best for most nodes, and needed on Ubuntu 20.04. The new one uses Docker."
echo "  2) Upgrade it here."
echo "  Enter) Back"
read -rp "Select an option: " choice || exit 0

case "$choice" in
    1)
        echo
        echo "Prepare the new server first. There, run:"
        echo "  git clone https://github.com/ShyftNetwork/veriscope-v2.git && cd veriscope-v2"
        echo "  ./docker-scripts/setup-docker.sh"
        echo "and choose to move an existing node. Export only when its chain is synced."
        echo "The export STOPS the dashboard and the signing node here and leaves them stopped."
        read -rp "Is the new server synced, and do you want to export now? Type yes: " answer || exit 0
        if [ "$answer" = yes ]; then exec "$DIR/scripts/migrate-export.sh" export --dir "$DIR" --out /root; fi
        echo "Nothing was changed."
        ;;
    2)
        echo
        echo "Follow 'Upgrade in place' in $DIR/UPGRADE.md, starting with the backup."
        echo "Do not use the install options of this menu for it."
        ;;
esac
