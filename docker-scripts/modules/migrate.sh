#!/bin/bash
# Veriscope Docker Scripts - Move an existing install to this server
#
# prepare-import   build the images and sync the chain, while the old server still runs
# import           load a file made by scripts/migrate-export.sh on the old server
# chain-status     show how far the chain has synced

# Left in place until all data is loaded, so a failed import can simply be run again
IMPORT_MARKER=".import-incomplete"
# This server waits for an import
PREPARED_MARKER=".import-prepared"

# Write KEY=value to a .env file, whatever characters the value contains
set_env_value() {
    local file="$1" tmp
    tmp=$(mktemp) || return 1
    KEY="$2" VALUE="$3" awk '
        index($0, ENVIRON["KEY"] "=") == 1 { if (!done) print ENVIRON["KEY"] "=" ENVIRON["VALUE"]; done = 1; next }
        { print }
        END { if (!done) print ENVIRON["KEY"] "=" ENVIRON["VALUE"] }
    ' "$file" > "$tmp" && cat "$tmp" > "$file" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

# Value of a key in a .env file, without quotes
read_env_value() {
    grep -E "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '\r' | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}

# Refuse to touch a server that already holds a dashboard or a database
require_empty_server() {
    local project volume tries found=""
    project=$(get_project_name)
    for volume in app_data postgres17_data postgres_data redis_data; do
        if docker volume inspect "${project}_${volume}" >/dev/null 2>&1; then found="$found ${project}_${volume}"; fi
    done
    if [ -z "$found" ]; then return 0; fi

    if [ -f "$IMPORT_MARKER" ]; then
        echo_info "Removing what an earlier import that failed left behind..."
        docker compose -f "$COMPOSE_FILE" rm -sf nginx app ta-node redis postgres >/dev/null 2>&1 || return 1
        for volume in $found; do
            # An interrupted import can leave a helper container behind
            docker ps -aq --filter "volume=$volume" | xargs -r docker rm -f >/dev/null || return 1
            # Docker can need a while to let go of a volume it was still filling
            tries=0
            until docker volume rm "$volume" >/dev/null 2>&1; do
                tries=$((tries + 1))
                if [ "$tries" -ge 60 ]; then
                    echo_error "Docker still holds the volume $volume of the interrupted import."
                    echo_error "Restart Docker (sudo systemctl restart docker), then run this again."
                    return 1
                fi
                sleep 2
            done
        done
        return 0
    fi

    echo_error "This server already has an install:$found"
    echo_error "Import only works on a new server. To upgrade in place, run: $0 upgrade"
    return 1
}

# Settings, passwords and images for a server that has no data yet
prepare_server() {
    local network="$1" host="$2"

    if [ ! -d "chains/$network" ]; then
        echo_error "Unknown network: $network (veriscope_testnet, fed_testnet or fed_mainnet)"
        return 1
    fi
    if ! [[ "$host" =~ ^[A-Za-z0-9.-]+$ ]]; then
        echo_error "Not a host name: $host"
        return 1
    fi

    touch .env || return 1
    set_env_value .env VERISCOPE_TARGET "$network" || return 1
    set_env_value .env VERISCOPE_SERVICE_HOST "$host" || return 1
    load_env_file .env || return 1
    generate_postgres_credentials || return 1
    generate_redis_credentials || return 1
    # The old server still reports to the network stats page under this host name
    configure_nethermind "$network" || return 1
    set_env_value .env NETHERMIND_ETHSTATS_ENABLED false || return 1
    load_env_file .env || return 1
    build_images || return 1
}

prepare_import() {
    if [ $# -ne 2 ]; then
        echo "Usage: $0 prepare-import <network> <host name>"
        echo "Example: $0 prepare-import fed_mainnet veriscope.example.com"
        return 1
    fi
    check_host_dependencies || return 1
    check_docker || return 1
    require_empty_server || return 1
    if docker volume inspect "$(get_project_name)_nethermind_data" >/dev/null 2>&1 \
            && [ "$(read_env_value .env VERISCOPE_TARGET)" != "$1" ]; then
        echo_error "This server already has chain data of another network: $(read_env_value .env VERISCOPE_TARGET)"
        return 1
    fi
    prepare_server "$1" "$2" || return 1

    docker compose -f "$COMPOSE_FILE" up -d nethermind || return 1

    touch "$PREPARED_MARKER" || return 1
    echo_info "Ready. The chain is syncing; the old server is not affected."
    echo_info "Follow it with: $0 chain-status"
    echo_info "When it is synced, run migrate-export.sh on the old server."
}

chain_rpc() { # chain_rpc <method> [params]
    docker run --rm --network "$(get_project_name)_veriscope" alpine:3.20 wget -qO- -T 5 \
        --header 'Content-Type: application/json' \
        --post-data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":${2:-[]}}" \
        http://nethermind:8545 2>/dev/null
}

# Returns 0 only when the chain is synced. eth_syncing can say false long before that,
# so this looks at the age of the newest block.
chain_status() {
    local latest number made peers age
    latest=$(chain_rpc eth_getBlockByNumber '["latest",false]' | jq -r '.result | "\(.number) \(.timestamp)"' 2>/dev/null) || true
    read -r number made <<< "$latest" || true
    if [[ "$number" != 0x* ]] || [[ "$made" != 0x* ]]; then
        echo_warn "Nethermind does not answer yet"
        return 1
    fi
    peers=$(chain_rpc net_peerCount | jq -r '.result // "0x0"' 2>/dev/null) || true
    age=$(( $(date +%s) - $((made)) ))
    echo_info "Block $((number)), $((${peers:-0})) peer(s)"
    if [ "$age" -lt 900 ]; then
        echo_info "✓ The chain is synced"
        return 0
    fi
    echo_warn "The chain is still syncing: the newest block here is $((age / 86400)) day(s) and $((age % 86400 / 3600)) hour(s) old"
    return 1
}

# Turn the .env files of the old server into ones that work in Docker
import_settings() {
    local work="$1" key value dashboard=veriscope_ta_dashboard/.env node=veriscope_ta_node/.env

    if [ -f "$work/root.env" ]; then
        while IFS= read -r key; do
            case "$key" in
                POSTGRES_*|REDIS_PASSWORD|VERISCOPE_TARGET|NETHERMIND_ETHSTATS_SERVER|NETHERMIND_ETHSTATS_SECRET) ;;
                *) set_env_value .env "$key" "$(grep -E "^$key=" "$work/root.env" | tail -1 | cut -d= -f2-)" || return 1 ;;
            esac
        done < <(grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' "$work/root.env" | tr -d '=' | sort -u)
    fi

    if [ ! -f "$work/root.env" ]; then
        value=$(read_env_value "$work/node.env" TRUST_ANCHOR_PREFNAME)
        if [ -n "$value" ]; then set_env_value .env VERISCOPE_COMMON_NAME "\"$value\"" || return 1; fi
    fi

    # The page scripts were built with these, so they stay as shipped
    cp "$dashboard" "$work/shipped.env" || return 1
    # A connection URL would override the DB_ and REDIS_ values below
    grep -vE '^(DATABASE_URL|REDIS_URL)=' "$work/dashboard.env" > "$dashboard" || return 1
    while IFS= read -r key; do
        set_env_value "$dashboard" "$key" "$(grep -E "^$key=" "$work/shipped.env" | tail -1 | cut -d= -f2-)" || return 1
    done < <(grep -oE '^(MIX_)?PUSHER_[A-Z_]*=' "$work/shipped.env" | tr -d '=' | sort -u)
    set_env_value "$dashboard" DB_CONNECTION pgsql || return 1
    set_env_value "$dashboard" DB_HOST postgres || return 1
    set_env_value "$dashboard" DB_PORT 5432 || return 1
    set_env_value "$dashboard" DB_DATABASE "$POSTGRES_DB" || return 1
    set_env_value "$dashboard" DB_USERNAME "$POSTGRES_USER" || return 1
    set_env_value "$dashboard" DB_PASSWORD "$POSTGRES_PASSWORD" || return 1
    set_env_value "$dashboard" REDIS_HOST redis || return 1
    set_env_value "$dashboard" REDIS_PORT 6379 || return 1
    set_env_value "$dashboard" PUSHER_APP_HOST app || return 1
    set_env_value "$dashboard" HTTP_API_URL http://ta-node:8080 || return 1
    set_env_value "$dashboard" SHYFT_TEMPLATE_HELPER_URL http://ta-node:8090 || return 1

    if [ -d "$node" ]; then rmdir "$node" || return 1; fi
    grep -vE '^HTTP_API_HOST=' "$work/node.env" > "$node" || return 1
    chmod 644 "$node" || return 1 # read by the container users
    set_env_value "$node" HTTP '"http://nethermind:8545"' || return 1
    set_env_value "$node" WS '"ws://nethermind:8545"' || return 1
    set_env_value "$node" WEBHOOK '"http://nginx:80/webhook"' || return 1
    set_env_value "$node" HTTP_API_PORT 8080 || return 1
    set_env_value "$node" TEMPLATE_HELPER_PORT 8090 || return 1
    set_env_value "$node" CONTRACTS /app/artifacts/ || return 1
    set_env_value "$node" REDIS_URI "redis://:$REDIS_PASSWORD@redis:6379" || return 1

    # Older versions used a webhook secret that could be guessed
    value=$(openssl rand -hex 32) || return 1
    set_env_value "$node" WEBHOOK_CLIENT_SECRET "$value" || return 1
    set_env_value "$dashboard" WEBHOOK_CLIENT_SECRET "$value" || return 1

    load_env_file .env || return 1
    generate_postgres_credentials || return 1
    set_env_value "$dashboard" REDIS_PASSWORD "$REDIS_PASSWORD"
}

import_database() {
    local work="$1"
    docker compose -f "$COMPOSE_FILE" up -d postgres || return 1
    wait_for_postgres_tcp || return 1
    if ! (set -o pipefail; gzip -dc "$work/db.sql.gz" | docker compose -f "$COMPOSE_FILE" exec -T postgres \
            psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 --single-transaction -q >/dev/null); then
        echo_error "Loading the database failed"
        return 1
    fi
    echo "SELECT format('SELECT %L, count(*) FROM public.%I', tablename, tablename) FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename \\gexec" \
        | docker compose -f "$COMPOSE_FILE" exec -T postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -tA -F, \
        | LC_ALL=C sort > "$work/counts.new" || return 1
    if ! LC_ALL=C sort "$work/counts.csv" | diff - "$work/counts.new"; then
        echo_error "The row counts differ from the old server"
        return 1
    fi
    echo_info "✓ $(wc -l < "$work/counts.csv" | tr -d ' ') tables loaded, every row count matches the old server"
}

import_redis() {
    # With appendonly on, Redis ignores dump.rdb. Load it once with appendonly off, then
    # let Redis write its own append-only files.
    docker compose -f "$COMPOSE_FILE" run --rm --no-deps -T -u root --entrypoint sh redis -c '
        set -e
        unset REDISCLI_AUTH
        cat > /data/dump.rdb
        chown -R redis:redis /data
        docker-entrypoint.sh redis-server --appendonly no --dir /data --bind 127.0.0.1 >/tmp/log 2>&1 &
        i=0
        until [ "$(redis-cli ping 2>/dev/null)" = PONG ]; do
            i=$((i+1)); [ $i -lt 120 ] || { tail -5 /tmp/log; exit 1; }; sleep 1
        done
        keys=$(redis-cli dbsize)
        redis-cli config set appendonly yes >/dev/null
        i=0
        until redis-cli info persistence | tr -d "\r" | grep -qx aof_rewrite_in_progress:0 \
            && redis-cli info persistence | tr -d "\r" | grep -qx aof_rewrite_scheduled:0; do
            i=$((i+1)); [ $i -lt 120 ] || exit 1; sleep 1
        done
        redis-cli info persistence | tr -d "\r" | grep -qx aof_last_bgrewrite_status:ok
        redis-cli shutdown nosave || true
        wait
        echo "Redis keys loaded: $keys"
    ' < "$1/redis.rdb"
}

import_files() {
    # Starting from an empty volume, Docker first fills it with the code from the image
    docker compose -f "$COMPOSE_FILE" run --rm --no-deps -T -u root --entrypoint sh app -c '
        set -e
        cd /var/www/html
        test -f artisan
        mkdir /tmp/in
        tar -C /tmp/in --no-same-owner -xf -
        rm -f /tmp/in/storage/app/version.json   # the version of the old server
        cp -a /tmp/in/storage/. storage/
        cp /tmp/in/migrations/*.php database/migrations/ 2>/dev/null || true
        chown -R serviceuser:1000 storage database/migrations
        chmod 600 storage/oauth-*.key 2>/dev/null || true
    ' < "$1/files.tar" || return 1

    if tar -tf "$1/files.tar" ./letsencrypt/live >/dev/null 2>&1; then
        docker compose -f "$COMPOSE_FILE" run --rm --no-deps -T --entrypoint sh certbot -c \
            'tar -C /etc -xf - ./letsencrypt' < "$1/files.tar" || return 1
    fi
}

# Signed and unsigned calls from the dashboard to the signing node
verify_import() {
    local ok=true account code
    account=$(read_env_value veriscope_ta_node/.env TRUST_ANCHOR_ACCOUNT)
    account=${account%%,*}

    code=$(docker compose -f "$COMPOSE_FILE" exec -T app curl -s -m 10 -o /dev/null -w '%{http_code}' \
        'http://ta-node:8080/ta-get-balance?user_id=1&account=noSelect') || true
    if [ "$code" = 401 ]; then echo_info "✓ The signing node refuses calls without a token"
    else echo_error "The signing node answered $code to a call without a token"; ok=false; fi

    code=$(docker compose -f "$COMPOSE_FILE" exec -T -e ACCOUNT="$account" app php -r '
        require "vendor/autoload.php";
        $app = require "bootstrap/app.php";
        $app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
        try { echo (new App\Support\TaNodeClient)->get("/ta-get-balance", ["user_id" => 1, "account" => getenv("ACCOUNT")])->getStatusCode(); }
        catch (Throwable $e) { echo "failed"; }') || true
    if [ "$code" = 200 ]; then echo_info "✓ The dashboard and the signing node work together"
    else echo_error "The dashboard could not use the signing node ($code)"; ok=false; fi

    code=$(docker compose -f "$COMPOSE_FILE" exec -T app curl -sk -L -m 20 -o /dev/null -w '%{http_code}' \
        --connect-to ::nginx: "http://$VERISCOPE_SERVICE_HOST/login") || true
    if [ "$code" = 200 ]; then echo_info "✓ The login page opens"
    else echo_error "The login page answered $code"; ok=false; fi

    chain_status || ok=false
    [ "$ok" = true ]
}

load_import() {
    local work="$1" network="$2" ethstats="$3"
    echo_info "Writing the settings..."
    import_settings "$work" || return 1
    setup_chain_config || return 1
    if [ "$ethstats" = false ]; then set_env_value .env NETHERMIND_ETHSTATS_ENABLED false || return 1; fi
    load_env_file .env || return 1

    echo_info "Loading the database..."
    import_database "$work" || return 1
    echo_info "Loading Redis..."
    import_redis "$work" || return 1
    echo_info "Loading keys, files and certificates..."
    import_files "$work" || return 1

    start_services || return 1
    wait_for_app_ready 120 || return 1
    run_migrations || return 1
    # Copies of private keys that the old version kept in the database. The old server
    # still has them; keys that are not in the node .env are listed and kept.
    (set -o pipefail; remove_spare_keys | tee "$work/purge.log") || return 1
    clear_cache || return 1
}

import_server() {
    local file="" unsynced=false work network="" manager dir host ethstats status=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --allow-unsynced) unsynced=true ;;
            *) file="$1" ;;
        esac
        shift
    done

    if [ ! -f "$file" ]; then
        echo "Usage: $0 import <file made by migrate-export.sh> [--allow-unsynced]"
        return 1
    fi
    command -v openssl >/dev/null || { echo_error "openssl is not installed"; return 1; }
    check_host_dependencies || return 1
    check_docker || return 1
    require_empty_server || return 1

    if [ -n "${VERISCOPE_EXPORT_PASSPHRASE:-}" ]; then
        PASSPHRASE=$VERISCOPE_EXPORT_PASSPHRASE
    else
        read -rsp "Passphrase of the export file: " PASSPHRASE; echo
    fi

    work=$(mktemp -d) || return 1 # readable only by this user
    # shellcheck disable=SC2064
    trap "rm -rf '$work'" EXIT
    if ! (set -o pipefail; export PASSPHRASE; openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -pass env:PASSPHRASE -in "$file" 2>/dev/null | tar -C "$work" -xf - 2>/dev/null); then
        echo_error "Cannot open the file: wrong passphrase, or the file is damaged"
        return 1
    fi
    unset PASSPHRASE
    if ! (cd "$work" && sha256sum -c SHA256SUMS >/dev/null 2>&1) || [ "$(read_env_value "$work/manifest" format)" != 1 ]; then
        echo_error "The file is damaged or was made by another version"
        return 1
    fi

    # Each network has its own contracts
    manager=$(read_env_value "$work/node.env" TRUST_ANCHOR_MANAGER_CONTRACT_ADDRESS)
    for dir in chains/*/; do
        if [ -n "$manager" ] && [ "$(read_env_value "${dir}ta-node-env" TRUST_ANCHOR_MANAGER_CONTRACT_ADDRESS)" = "$manager" ]; then
            network=$(basename "$dir")
        fi
    done
    host=$(read_env_value "$work/root.env" VERISCOPE_SERVICE_HOST)
    if [ -z "$host" ]; then
        host=$(read_env_value "$work/dashboard.env" APP_URL | sed -E 's|^[a-z]+://||; s|[:/].*$||')
    fi
    if [ -z "$network" ] || [ -z "$host" ]; then
        echo_error "Could not tell which network or host name the old server used"
        return 1
    fi
    if docker volume inspect "$(get_project_name)_nethermind_data" >/dev/null 2>&1 \
            && [ "$(read_env_value .env VERISCOPE_TARGET)" != "$network" ]; then
        echo_error "This server was prepared for another network. The export is from $network."
        return 1
    fi
    ethstats=$(read_env_value "$work/root.env" NETHERMIND_ETHSTATS_ENABLED)
    echo_info "Importing $host on $network, exported $(read_env_value "$work/manifest" created)"

    # Before the real settings are written: a build copies the dashboard .env into the image
    if ! docker image inspect "$(get_project_name)-app" "$(get_project_name)-ta-node" >/dev/null 2>&1; then
        prepare_server "$network" "$host" || return 1
    fi

    # On a half synced chain the signing node would see old events again as new ones
    if [ "$unsynced" = false ]; then
        docker compose -f "$COMPOSE_FILE" up -d nethermind || return 1
        wait_for_nethermind_rpc 60 || true
        if ! chain_status; then
            echo_error "Nothing was imported. Start the old server again (migrate-export.sh resume),"
            echo_error "wait until '$0 chain-status' says the chain is synced, then make a new export."
            return 1
        fi
    fi

    touch "$IMPORT_MARKER" || return 1
    # Interrupted: do not leave a second signing node running next to the old server
    trap 'docker compose -f "$COMPOSE_FILE" stop nginx app ta-node >/dev/null 2>&1; exit 130' INT TERM HUP
    if ! load_import "$work" "$network" "$ethstats"; then
        docker compose -f "$COMPOSE_FILE" stop nginx app ta-node >/dev/null 2>&1 || true
        echo_error "The import failed. Fix the problem and run it again, or go back to the old"
        echo_error "server with: migrate-export.sh resume"
        return 1
    fi
    rm -f "$IMPORT_MARKER" "$PREPARED_MARKER"
    trap - INT TERM HUP

    echo_info "Checking the new server..."
    verify_import || status=1
    echo ""
    if [ "$status" = 0 ]; then echo_info "The import worked and every check passed."
    else echo_warn "Everything is loaded, but look at the warnings above before you switch."; fi
    if grep -q '^KEEP *trust_anchors ' "$work/purge.log"; then
        echo_warn "The database holds trust anchor keys that your node does not use (KEEP above). See step 3 of UPGRADE.md."
    fi
    echo "Next:"
    echo "  1. Log in to the new server and check your trust anchor account"
    echo "  2. Point the DNS of $host to this server"
    echo "  3. Run '$0 obtain-ssl', so the certificate renews here"
    echo "  4. Delete the export file from both servers. It contains your private key"
    echo "Keep the old server switched off until you are sure. Never run both."
    return "$status"
}
