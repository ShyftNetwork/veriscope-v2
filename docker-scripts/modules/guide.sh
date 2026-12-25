#!/bin/bash
# Veriscope Docker Scripts - Ask what to do, depending on what is on this server
#
# start_guide only asks questions. It leaves the answer in GUIDE_ACTION, which
# run_guide_action carries out. Nothing changes before a clear answer.

GUIDE_ACTION=menu
GUIDE_ARGS=()

# ask <variable> <question>. Fails when there is no more input
ask() {
    # Named so that it cannot hide the caller's variable
    local _ask_reply
    echo -n "$2 " >&2
    read -r _ask_reply || { echo "" >&2; return 1; }
    printf -v "$1" '%s' "$_ask_reply"
}

ask_network_and_host() { # sets NETWORK and HOST
    local choice
    echo "Which network?"
    echo "  1) fed_mainnet"
    echo "  2) fed_testnet"
    echo "  3) veriscope_testnet"
    ask choice "Select 1, 2 or 3:" || return 1
    case "$choice" in
        1) NETWORK=fed_mainnet ;;
        2) NETWORK=fed_testnet ;;
        3) NETWORK=veriscope_testnet ;;
        *) echo_warn "No network chosen"; return 1 ;;
    esac
    ask HOST "$1" || return 1
    if ! [[ "$HOST" =~ ^[A-Za-z0-9.-]+$ ]]; then echo_warn "Not a host name"; return 1; fi
}

ask_import_file() {
    local file
    echo "Give the export file (veriscope-export-<date>.enc) you copied to this server,"
    ask file "or press Enter for the normal menu:" || return 0
    if [ -z "$file" ]; then return 0; fi
    file="${file/#\~/$HOME}"
    if [ ! -f "$file" ]; then echo_warn "File not found: $file"; return 0; fi
    GUIDE_ACTION=import
    GUIDE_ARGS=("$file")
}

explain_export() {
    echo "On the OLD server, copy scripts/migrate-export.sh from here and run:"
    echo "  sudo ./migrate-export.sh export --dir /opt/veriscope --out /root"
    echo "It stops the dashboard and the signing node there, and writes one encrypted file."
    echo "Copy that file to this server."
}

# empty | installed | prepared | failed
server_state() {
    local project volume
    if [ -f "$IMPORT_MARKER" ]; then echo failed; return; fi
    project=$(get_project_name)
    for volume in app_data postgres17_data postgres_data; do
        if docker volume inspect "${project}_${volume}" >/dev/null 2>&1; then echo installed; return; fi
    done
    if [ -f "$PREPARED_MARKER" ]; then echo prepared; else echo empty; fi
}

start_guide() {
    local choice answer NETWORK HOST
    GUIDE_ACTION=menu
    GUIDE_ARGS=()
    if ! docker info >/dev/null 2>&1 || ! command -v jq >/dev/null; then return 0; fi # the menu checks these

    echo ""
    case "$(server_state)" in
        empty)
            echo "There is no Veriscope node on this server yet. What do you want to do?"
            echo "  1) Set up a new node"
            echo "  2) Move an existing node to this server (Docker, bare metal or Ansible)"
            echo "  Enter) Normal menu"
            ask choice "Select an option:" || return 0
            case "$choice" in
                1)
                    ask_network_and_host "DNS name of this server, or localhost:" || return 0
                    ask answer "Common name of your organization, without Inc or Ltd:" || return 0
                    if [ -z "$answer" ] || [[ "$answer" == *[\"\$\`\\]* ]]; then echo_warn "Not a usable name"; return 0; fi
                    GUIDE_ACTION=install
                    GUIDE_ARGS=("$NETWORK" "$HOST" "$answer")
                    ;;
                2)
                    ask_network_and_host "Host name the old node uses now:" || return 0
                    echo ""
                    echo "This builds the images and syncs the chain. The old server keeps running."
                    ask answer "Start now? Type yes:" || return 0
                    if [ "$answer" = yes ]; then GUIDE_ACTION=prepare; GUIDE_ARGS=("$NETWORK" "$HOST"); fi
                    ;;
            esac
            ;;
        prepared)
            echo "This server is prepared for a node that moves here."
            if chain_status; then
                explain_export
                ask_import_file
            else
                echo "Leave the old server running until the chain here is synced, then start this again."
                ask answer "Press Enter for the normal menu:" || return 0
            fi
            ;;
        failed)
            echo_warn "An earlier import did not finish. Running it again starts it from the beginning."
            ask_import_file
            ;;
        installed)
            echo "There is a Veriscope node on this server. What do you want to do?"
            echo "  1) Upgrade it here to this version of the code"
            echo "  2) Move it to a new server (best if this one may have been attacked)"
            echo "  Enter) Normal menu"
            ask choice "Select an option:" || return 0
            case "$choice" in
                1)
                    echo ""
                    echo "First back up as in step 1 of UPGRADE.md, or you cannot go back."
                    echo "The dashboard and the signing node stop for a while during the upgrade."
                    ask answer "Is the backup done, and do you want to upgrade now? Type yes:" || return 0
                    if [ "$answer" = yes ]; then GUIDE_ACTION=upgrade; fi
                    ;;
                2)
                    echo ""
                    echo "Prepare the new server first: get this repository there, run"
                    echo "  ./docker-scripts/setup-docker.sh"
                    echo "and choose to move an existing node. Export only when its chain is synced."
                    echo "The export STOPS the dashboard and the signing node here and leaves them stopped."
                    ask answer "Is the new server synced, and do you want to export now? Type yes:" || return 0
                    if [ "$answer" = yes ]; then GUIDE_ACTION=export; fi
                    ;;
            esac
            ;;
    esac
    return 0
}

run_guide_action() {
    case "$GUIDE_ACTION" in
        install)
            touch .env
            set_env_value .env VERISCOPE_TARGET "${GUIDE_ARGS[0]}"
            set_env_value .env VERISCOPE_SERVICE_HOST "${GUIDE_ARGS[1]}"
            set_env_value .env VERISCOPE_COMMON_NAME "\"${GUIDE_ARGS[2]}\""
            load_env_file .env
            perform_full_install "true"
            ;;
        prepare) prepare_import "${GUIDE_ARGS[@]}" ;;
        import) import_server "${GUIDE_ARGS[@]}" ;;
        upgrade)
            upgrade_services
            echo_info "Now continue with step 3 of UPGRADE.md: stored private keys, secrets and old logs"
            ;;
        export) "$PROJECT_ROOT/scripts/migrate-export.sh" export --dir "$PROJECT_ROOT" --out "$HOME" ;;
        *) menu ;;
    esac
}
