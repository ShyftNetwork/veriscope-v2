#!/bin/bash
# Save a whole Veriscope install into one encrypted file, to move it to a new server.
#
# This file works on its own: copy it to the OLD server and run it there. It does not
# need the new code, and it works with Docker, bare metal and Ansible installs.
#
#   sudo ./migrate-export.sh export [--dir /opt/veriscope] [--out /root]
#   sudo ./migrate-export.sh resume [--dir /opt/veriscope]     go back to the old server
#
# The export STOPS the dashboard and the signing node and leaves them stopped. Two nodes
# must never run with the same trust anchor key. Nothing is deleted.
set -uo pipefail
umask 077
export COPYFILE_DISABLE=1 # macOS: no ._ files in the archive

SERVICES="ta ta-wss ta-schedule horizon ta-node-1"
DIR=/opt/veriscope
OUT=$PWD
WORK=""
STOPPED=no

info() { echo "[INFO] $*"; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

cleanup() {
    local code=$?
    trap - EXIT
    trap '' INT TERM HUP # finish this, even if the SSH session is gone
    if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
    if [ "$code" -ne 0 ] && [ "$STOPPED" = yes ]; then
        echo "[ERROR] The export failed. Starting the old services again." >&2
        start_all || echo "[ERROR] They did not start. Run: $0 resume --dir $DIR" >&2
    elif [ "$code" -ne 0 ] && [ "$STOPPED" = before ]; then
        echo "[ERROR] The export failed. The services were already stopped, so they stay stopped." >&2
    fi
    exit "$code"
}

# Value of a key in a .env file, without quotes
env_value() {
    grep -E "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '\r' | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}

# Value of a key in the dashboard .env, read the way Laravel does: escapes, comments, ${VAR}
laravel_value() {
    local user dashboard="$DIR/veriscope_ta_dashboard"
    user=$(systemctl show -p User --value ta)
    runuser -u "${user:-root}" -- php -r 'require "$argv[1]/vendor/autoload.php"; echo Dotenv\Dotenv::parse(file_get_contents("$argv[1]/.env"))[$argv[2]] ?? "";' \
        "$dashboard" "$1" 2>/dev/null || env_value "$dashboard/.env" "$1"
}

# The new docker-compose.yml does not load without a Redis password, which an old install
# does not have. Nothing here recreates a container, so the value is not used.
dc() { REDIS_PASSWORD="${REDIS_PASSWORD:-unset}" docker compose -f "$DIR/docker-compose.yml" --project-directory "$DIR" "$@"; }

detect_mode() {
    if [ -f "$DIR/docker-compose.yml" ] && command -v docker >/dev/null && [ -n "$(dc ps -aq app 2>/dev/null)" ]; then
        MODE=docker
    elif command -v systemctl >/dev/null && systemctl cat ta-node-1 >/dev/null 2>&1; then
        MODE=host
    else
        fail "No Veriscope install found in $DIR. Give its folder with --dir"
    fi
}

artisan() {
    local user
    user=$(systemctl show -p User --value ta)
    (cd "$DIR/veriscope_ta_dashboard" && runuser -u "${user:-root}" -- php artisan "$@")
}

existing_services() {
    local s
    for s in $SERVICES; do
        if systemctl cat "$s" >/dev/null 2>&1; then echo "$s"; fi
    done
}

stop_all() {
    if [ "$MODE" = docker ]; then
        dc stop nginx app ta-node
    else
        # Disabled as well, so a reboot does not start a second signing node
        artisan down && systemctl disable --now $(existing_services)
    fi
}

start_all() {
    if [ "$MODE" = docker ]; then
        dc start app ta-node nginx
    else
        systemctl enable --now $(existing_services) && artisan up
    fi
}

load_db_settings() {
    if [ "$MODE" = docker ]; then
        DB_USER=$(env_value "$DIR/.env" POSTGRES_USER); DB_USER=${DB_USER:-trustanchor}
        DB_NAME=$(env_value "$DIR/.env" POSTGRES_DB); DB_NAME=${DB_NAME:-trustanchor}
    else
        DB_USER=$(laravel_value DB_USERNAME)
        DB_NAME=$(laravel_value DB_DATABASE)
        PGHOST=$(laravel_value DB_HOST); PGPORT=$(laravel_value DB_PORT); PGPASSWORD=$(laravel_value DB_PASSWORD)
        export PGHOST PGPORT PGPASSWORD
    fi
}

pg() { # pg <psql|pg_dump> [args]
    local tool=$1; shift
    if [ "$MODE" = docker ]; then dc exec -T postgres "$tool" -U "$DB_USER" -d "$DB_NAME" "$@"
    else "$tool" -U "$DB_USER" -d "$DB_NAME" "$@"; fi
}

save_redis() {
    if [ "$MODE" = docker ]; then
        dc exec -T redis redis-cli --rdb /tmp/export.rdb >/dev/null || return 1
        docker cp "$(dc ps -q redis):/tmp/export.rdb" "$WORK/redis.rdb" || return 1
        dc exec -T redis rm -f /tmp/export.rdb
    else
        local pw host port
        pw=$(laravel_value REDIS_PASSWORD); host=$(laravel_value REDIS_HOST); port=$(laravel_value REDIS_PORT)
        if [ -n "$pw" ] && [ "$pw" != null ]; then export REDISCLI_AUTH=$pw; fi
        redis-cli -h "${host:-127.0.0.1}" -p "${port:-6379}" --rdb "$WORK/redis.rdb" >/dev/null
    fi
}

was_running() {
    if [ "$MODE" = docker ]; then
        [ -n "$(dc ps -q --status running --status restarting app ta-node)" ]
    else
        systemctl is-active --quiet $(existing_services) || systemctl is-enabled --quiet $(existing_services)
    fi
}

# Everything is written unencrypted first, next to the export file
check_space() {
    local db files need have
    db=$(pg psql -tAc 'select pg_database_size(current_database()) / 1024') || fail "Cannot read the database size. Nothing was changed."
    if [ "$MODE" = docker ]; then files=$(dc exec -T app du -sk /var/www/html/storage 2>/dev/null | cut -f1)
    else files=$(du -sk "$DIR/veriscope_ta_dashboard/storage" | cut -f1); fi
    need=$(( ${files:-0} * 2 + ${db:-0} + 51200 ))
    have=$(df -Pk "$OUT" | awk 'NR==2 {print $4}')
    [ "${have:-0}" -ge "$need" ] || fail "Not enough space in $OUT: about $((need / 1024)) MB needed, $((have / 1024)) MB free. Give another folder with --out. Nothing was changed."
}

save_files() {
    mkdir -p "$WORK/files/migrations" || return 1
    if [ "$MODE" = docker ]; then
        local app nginx
        app=$(dc ps -aq app); nginx=$(dc ps -aq nginx)
        docker cp "$app:/var/www/html/storage" "$WORK/files/storage" || return 1
        docker cp "$app:/var/www/html/database/migrations" "$WORK/migrations" || return 1
        if [ -n "$nginx" ]; then docker cp "$nginx:/etc/letsencrypt" "$WORK/files/letsencrypt" || return 1; fi
    else
        cp -a "$DIR/veriscope_ta_dashboard/storage" "$WORK/files/storage" || return 1
        cp -a "$DIR/veriscope_ta_dashboard/database/migrations" "$WORK/migrations" || return 1
        if [ -d /etc/letsencrypt ]; then cp -a /etc/letsencrypt "$WORK/files/letsencrypt" || return 1; fi
    fi
    # Old logs can contain private keys, and the framework folder is only a cache
    rm -rf "$WORK/files/storage/logs" "$WORK/files/storage/framework"
    # Passport published these into the install; they are not in the repository
    cp "$WORK"/migrations/*_create_oauth_*.php "$WORK/files/migrations/" 2>/dev/null
    rm -rf "$WORK/migrations"
    tar -C "$WORK/files" -cf "$WORK/files.tar" . && rm -rf "$WORK/files"
}

read_passphrase() {
    if [ -n "${VERISCOPE_EXPORT_PASSPHRASE:-}" ]; then
        PASSPHRASE=$VERISCOPE_EXPORT_PASSPHRASE
    else
        local again
        echo "Choose a passphrase for the export file. You need it on the new server."
        read -rsp "Passphrase (12 characters or more): " PASSPHRASE; echo
        read -rsp "Again: " again; echo
        [ "$PASSPHRASE" = "$again" ] || fail "The passphrases differ. Nothing was changed."
    fi
    [ "${#PASSPHRASE}" -ge 12 ] || fail "The passphrase is too short. Nothing was changed."
    export PASSPHRASE
}

do_export() {
    local tool file denied
    for tool in openssl tar gzip sha256sum; do command -v "$tool" >/dev/null || fail "$tool is not installed"; done
    if [ "$MODE" = host ]; then
        [ "$(id -u)" = 0 ] || fail "Run this as root (sudo)"
        for tool in psql pg_dump redis-cli php runuser; do command -v "$tool" >/dev/null || fail "$tool is not installed"; done
    fi
    [ -n "$(env_value "$DIR/veriscope_ta_node/.env" TRUST_ANCHOR_PK)" ] || fail "No TRUST_ANCHOR_PK in $DIR/veriscope_ta_node/.env"
    load_db_settings
    pg psql -tAc 'select 1' >/dev/null || fail "Cannot reach the database. Nothing was changed."
    # Also fails when the database is newer than pg_dump on this server
    pg pg_dump --schema-only >/dev/null || fail "The database cannot be saved (see above). For 'server version mismatch', install the postgresql-client package of the database's version. Nothing was changed."
    denied=$(pg psql -tAc "select count(*) from pg_class where relnamespace = 'public'::regnamespace and ((relkind in ('r', 'p') and not has_table_privilege(oid, 'select')) or (relkind = 'S' and not has_sequence_privilege(oid, 'select')))") \
        || fail "Cannot check the database user. Nothing was changed."
    [ "$denied" = 0 ] || fail "The database user $DB_USER cannot read $denied tables or sequences. Nothing was changed."
    mkdir -p "$OUT" && OUT=$(cd "$OUT" && pwd) || fail "Cannot use $OUT"
    check_space
    read_passphrase

    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP
    WORK=$(mktemp -d "$OUT/.veriscope-export.XXXXXX") || fail "Cannot write to $OUT"

    info "Stopping the dashboard and the signing node..."
    # After an earlier export the new server may be running: never start these again then
    if was_running; then STOPPED=yes; else STOPPED=before; fi
    stop_all || fail "Could not stop the services"

    info "Saving the database..."
    pg pg_dump --no-owner --no-privileges | gzip > "$WORK/db.sql.gz" || fail "Saving the database failed"
    echo "SELECT format('SELECT %L, count(*) FROM public.%I', tablename, tablename) FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename \\gexec" \
        | pg psql -v ON_ERROR_STOP=1 -tA -F, > "$WORK/counts.csv" || fail "Counting the rows failed"
    [ -s "$WORK/counts.csv" ] || fail "The database has no tables"

    info "Saving Redis..."
    save_redis || fail "Saving Redis failed"

    info "Saving settings, keys and certificates..."
    cp "$DIR/veriscope_ta_dashboard/.env" "$WORK/dashboard.env" || fail "No dashboard .env"
    cp "$DIR/veriscope_ta_node/.env" "$WORK/node.env" || fail "No node .env"
    if [ "$MODE" = docker ]; then cp "$DIR/.env" "$WORK/root.env" || fail "No .env in $DIR"; fi
    save_files || fail "Saving the files failed"
    printf 'format=1\nsource=%s\ncreated=%s\n' "$MODE" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$WORK/manifest"
    (cd "$WORK" && sha256sum -- * > SHA256SUMS) || fail "Checksums failed"

    info "Encrypting..."
    file="$OUT/veriscope-export-$(date +%Y%m%d-%H%M%S).enc"
    tar -C "$WORK" -cf - . | openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -salt -pass env:PASSPHRASE -out "$file" \
        || { rm -f "$file"; fail "Encrypting failed"; }
    openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -pass env:PASSPHRASE -in "$file" | tar -tf - >/dev/null \
        || { rm -f "$file"; fail "The export file cannot be read back"; }

    info "Done: $file ($(du -h "$file" | cut -f1))"
    echo
    echo "The dashboard and the signing node on THIS server are stopped. Leave them stopped."
    echo "Next, copy the file to the new server and run there:"
    echo "  ./docker-scripts/setup-docker.sh import <file>"
    echo "To go back to this server, stop the new one first, then run here:"
    echo "  $0 resume --dir $DIR"
}

ACTION=${1:-}; [ $# -gt 0 ] && shift
while [ $# -gt 0 ]; do
    case "$1" in
        --dir) DIR=${2:?--dir needs a folder}; shift 2 ;;
        --out) OUT=${2:?--out needs a folder}; shift 2 ;;
        *) fail "Unknown option: $1" ;;
    esac
done

case "$ACTION" in
    export) detect_mode; do_export ;;
    resume)
        detect_mode
        if [ "$MODE" = host ] && [ "$(id -u)" != 0 ]; then fail "Run this as root (sudo)"; fi
        echo "Only do this when the signing node on the new server is stopped."
        start_all && info "The old server is running again" ;;
    *) sed -n '2,12p' "$0"; exit 1 ;;
esac
