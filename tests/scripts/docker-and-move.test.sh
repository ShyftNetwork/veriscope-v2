#!/bin/bash
# docker-scripts/setup-docker.sh and scripts/migrate-export.sh. Docker itself is replaced by a stand-in.
source "$(dirname "${BASH_SOURCE[0]}")/bdd.sh"

load_docker_scripts() {
    COMPOSE_FILE=docker-compose.yml PROJECT_ROOT=$DIR_TEST MODULES_DIR=$REPO/docker-scripts/modules
    for m in helpers validators docker-ops database ssl chain secrets services migrate guide; do source "$MODULES_DIR/$m.sh"; done
    get_project_name() { echo veriscope; }
    VOLUMES="" # the ones that exist
    docker() {
        echo "docker $*" >> "$DIR_TEST/calls"
        if [ "$1 ${2:-}" = "volume inspect" ]; then grep -qw -- "$3" <<< "$VOLUMES"; fi
    }
    touch "$DIR_TEST/calls"; set +e
}

env_values() {
    load_docker_scripts
    printf 'A=1\nPASS=old\nAPASS=other\nPASS=twice\n' > .env
    local value='a&b|c\d$e"f #g/='
    set_env_value .env PASS "$value"; set_env_value .env NEW x
    equal "$(cat .env)" "A=1
PASS=$value
APASS=other
NEW=x" ".env"
    printf "Q=\"two words\"\nS='single'\n" > q; equal "$(read_env_value q Q)/$(read_env_value q S)" "two words/single" "values without quotes"
}

guide_choice() { # guide_choice <answers> ; prints the action
    printf "$1" | { start_guide > /dev/null 2>&1; echo "$GUIDE_ACTION ${GUIDE_ARGS[*]:-}"; }
}
guide() {
    load_docker_scripts
    equal "$(guide_choice '2\n3\nnode.example.com\nyes\n')" "prepare veriscope_testnet node.example.com" "move to an empty server"
    equal "$(guide_choice '2\n3\nnode.example.com\n\n')" "menu " "move without a yes"
    equal "$(guide_choice '2\n3\nbad host;rm\n')" "menu " "a host name that is not one"
    VOLUMES="veriscope_app_data"
    equal "$(guide_choice '1\nyes\n')" "upgrade " "upgrade with a backup"
    equal "$(guide_choice '1\nno\n')" "menu " "upgrade without a backup"
    equal "$(guide_choice '2\ny\n')" "menu " "export without a clear yes"
    equal "$(guide_choice '')" "menu " "no answer"
}

import_refused() {
    load_docker_scripts
    VOLUMES="veriscope_postgres17_data"
    ! require_empty_server > out || die "it went on"
    has "$(cat out)" "already has an install"; lacks "$(cat calls)" "volume rm"
}

imported_settings() {
    load_docker_scripts
    mkdir -p work veriscope_ta_dashboard veriscope_ta_node
    printf 'POSTGRES_PASSWORD=Abcdefgh12345678Abcdefgh12345678\nPOSTGRES_USER=trustanchor\nPOSTGRES_DB=trustanchor\nREDIS_PASSWORD=newredis\n' > .env
    printf 'APP_KEY=\nPUSHER_APP_KEY=shipped\n' > veriscope_ta_dashboard/.env; touch veriscope_ta_node/.env
    printf 'APP_KEY=base64:old=\nDB_HOST=10.0.0.5\nDB_PASSWORD=olddb\nDATABASE_URL=postgres://elsewhere\nPUSHER_APP_KEY=mine\nWEBHOOK_CLIENT_SECRET=guess\n' > work/dashboard.env
    printf 'TRUST_ANCHOR_PK=abc,def\nTRUST_ANCHOR_PREFNAME="My Org"\nHTTP_API_HOST=127.0.0.1\nHTTP="http://localhost:8545"\nWEBHOOK_CLIENT_SECRET=guess\n' > work/node.env
    POSTGRES_USER=trustanchor POSTGRES_DB=trustanchor POSTGRES_PASSWORD=Abcdefgh12345678Abcdefgh12345678 REDIS_PASSWORD=newredis
    import_settings work > out 2>&1 || die "$(tail -3 out)"

    local d=veriscope_ta_dashboard/.env n=veriscope_ta_node/.env
    equal "$(read_env_value $d APP_KEY)" 'base64:old=' "app key"
    equal "$(read_env_value $n TRUST_ANCHOR_PK)" 'abc,def' "signing keys"
    equal "$(read_env_value $d DB_HOST) $(read_env_value $d REDIS_PASSWORD) $(read_env_value $n REDIS_URI)" 'postgres newredis redis://:newredis@redis:6379' "services"
    lacks "$(cat $d)" DATABASE_URL; lacks "$(cat $n)" HTTP_API_HOST
    equal "$(read_env_value $d PUSHER_APP_KEY)" shipped "live update key"
    equal "$(read_env_value $d WEBHOOK_CLIENT_SECRET)" "$(read_env_value $n WEBHOOK_CLIENT_SECRET)" "webhook secrets"
    [ "$(read_env_value $n WEBHOOK_CLIENT_SECRET)" != guess ] || die "the old webhook secret is still used"
}

chain_is_synced() {
    load_docker_scripts
    BLOCK_TIME=0
    chain_rpc() { case "$1" in net_peerCount) echo '{"result":"0x2"}' ;; *) printf '{"result":{"number":"0x10","timestamp":"0x%x"}}' "$BLOCK_TIME" ;; esac; }
    BLOCK_TIME=$(date +%s); chain_status > /dev/null || die "a new block is not accepted"
    BLOCK_TIME=$(($(date +%s) - 86400)); ! chain_status > /dev/null || die "a day old block counts as synced"
    chain_rpc() { :; }; ! chain_status > /dev/null || die "no answer counts as synced"
}

upgrade_stubs() {
    load_docker_scripts
    touch docker-compose.yml; echo REDIS_PASSWORD=x > .env
    local f; for f in backup_database build_images generate_redis_credentials start_services wait_for_app_ready run_migrations remove_spare_keys clear_cache wait_for_postgres_tcp; do
        eval "$f() { echo $f >> steps; [ \"\${BROKEN:-}\" != $f ]; }"
    done
    docker() { case "$*" in *"volume inspect"*) return 1 ;; *"ps -aq app"*) echo id ;; inspect*Mounts*) echo volume ;; inspect*) echo image ;; esac; }
}
upgrade_order() {
    upgrade_stubs
    upgrade_services > out 2>&1 || die "$(tail -3 out)"
    equal "$(tr '\n' ' ' < steps)" "backup_database build_images generate_redis_credentials start_services wait_for_app_ready run_migrations remove_spare_keys clear_cache " "steps"
}
new_version_shown() {
    # Runs the real copy commands. This container is thrown away, so it can use their folders.
    local app=/var/www/html; mkdir -p $app/storage/app $app/database/migrations /live/storage/app /live/database/migrations
    touch $app/artisan; echo new > $app/storage/app/version.json; echo old > /live/storage/app/version.json; echo key > /live/storage/app/eloquent_encryption
    upgrade_stubs
    docker() { case "$*" in *"volume inspect"*) return 1 ;; *"ps -aq app"*) echo id ;; inspect*Mounts*) echo volume ;; inspect*) echo image ;; *:/live*) sh -c "${@: -1}" ;; esac; }
    upgrade_services > out 2>&1 || die "$(tail -3 out)"
    equal "$(cat /live/storage/app/version.json)" new "version after an upgrade"
    equal "$(cat /live/storage/app/eloquent_encryption)" key "encryption key after an upgrade"

    mkdir -p in/storage/app in/migrations; echo old > in/storage/app/version.json; echo key > in/storage/app/eloquent_encryption; touch in/migrations/2016_create_oauth_x.php; tar -C in -cf files.tar .
    docker() { case "$*" in *"/tmp/in/storage"*) sh -c "${@: -1}" ;; esac; }; chown() { :; }; useradd serviceuser 2>/dev/null
    (cd $app && import_files "$DIR_TEST") > out 2>&1 || die "$(tail -3 out)"
    equal "$(cat $app/storage/app/version.json)" new "version after a move"
    equal "$(cat $app/storage/app/eloquent_encryption)" key "encryption key after a move"
}
upgrade_without_backup() {
    upgrade_stubs; BROKEN=backup_database
    ! upgrade_services > out 2>&1 || die "it reported success"
    equal "$(cat steps)" backup_database "steps"; has "$(cat out)" "Nothing was changed"
}
upgrade_cleanup_fails() {
    upgrade_stubs; BROKEN=remove_spare_keys
    upgrade_services > out 2>&1 || die "the upgrade stopped"
    has "$(cat out)" "see step 3 of UPGRADE.md"; has "$(cat steps)" clear_cache
}

old_docker_server() {
    mkdir -p bin old/veriscope_ta_dashboard old/veriscope_ta_node out
    touch old/docker-compose.yml; echo "POSTGRES_USER=u" > old/.env; echo "APP_KEY=k" > old/veriscope_ta_dashboard/.env; echo "TRUST_ANCHOR_PK=SIGNING-KEY" > old/veriscope_ta_node/.env
    cat > bin/docker <<'D'
#!/bin/bash
echo "$*" >> "$CALLS"
case "$*" in
    *" stop nginx app ta-node") echo stopped > "$STATE" ;;
    *" start app ta-node nginx") echo running > "$STATE" ;;
    *"--status running"*) [ "$(cat "$STATE")" = running ] && echo id ;;
    *" ps "*) echo id ;;
    *pg_database_size*) echo 100 ;;
    *pg_class*) echo 0 ;;
    *"psql -U u -d trustanchor -v"*) cat > /dev/null; echo users,1 ;;
    *psql*) echo 1 ;;
    *pg_dump*) echo "-- dump" ;;
    *"redis-cli --rdb"*) [ "${REDIS:-up}" = up ] ;;
    "cp "*"rdb "*) echo REDIS > "${@: -1}" ;;
    "cp "*/storage*) mkdir -p "${@: -1}/logs"; echo x > "${@: -1}/file"; echo KEY-IN-LOG > "${@: -1}/logs/laravel.log" ;;
    "cp "*) mkdir -p "${@: -1}"; echo x > "${@: -1}/file" ;;
    *"du -sk"*) echo "10 x" | tr ' ' '\t' ;;
esac
D
    chmod +x bin/docker
    export CALLS=$DIR_TEST/calls STATE=$DIR_TEST/state PATH=$DIR_TEST/bin:$PATH VERISCOPE_EXPORT_PASSPHRASE='correct horse battery'
    echo running > state
}
export_works() {
    old_docker_server
    bash "$REPO/scripts/migrate-export.sh" export --dir "$DIR_TEST/old" --out "$DIR_TEST/out" > log 2>&1 || die "$(tail -3 log)"
    equal "$(cat state)" stopped "the old server"
    ! grep -aq SIGNING-KEY out/*.enc || die "the key is readable in the file"
    mkdir x; PASSPHRASE=$VERISCOPE_EXPORT_PASSPHRASE openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -pass env:PASSPHRASE -in out/*.enc 2> /dev/null | tar -C x -xf - || die "it cannot be opened"
    (cd x && sha256sum -c SHA256SUMS > /dev/null) || die "checksums"
    has "$(cat x/node.env)" SIGNING-KEY; equal "$(cat x/counts.csv)" users,1 "row counts"
    lacks "$(tar -tf x/files.tar)" laravel.log
    equal "$(ls -A out | wc -l)" 1 "files left in the output folder"
}
export_fails() {
    old_docker_server; export REDIS=down
    ! bash "$REPO/scripts/migrate-export.sh" export --dir "$DIR_TEST/old" --out "$DIR_TEST/out" > log 2>&1 || die "it reported success"
    equal "$(cat state)" running "the old server"; equal "$(ls -A out)" "" "files left behind"
}
export_short_passphrase() {
    old_docker_server; export VERISCOPE_EXPORT_PASSPHRASE=short
    ! bash "$REPO/scripts/migrate-export.sh" export --dir "$DIR_TEST/old" --out "$DIR_TEST/out" > log 2>&1 || die "it reported success"
    equal "$(cat state)" running "the old server"; lacks "$(cat calls)" " stop "
}

repeat_install() {
    load_docker_scripts
    confirm_new_install < /dev/null > out || die "an empty server was refused"
    VOLUMES="veriscope_postgres17_data"
    ! confirm_new_install < /dev/null > out 2>&1 || die "it went on without an answer"
    ! confirm_new_install <<< yes > out 2>&1 || die "it went on after a plain yes"
    has "$(cat out)" "upgrade"; lacks "$(cat calls)" "volume rm"
    confirm_new_install <<< 'delete everything' > out 2>&1 || die "refused after the full answer"
    # The keys must never go without the data they belong to, or the other way round
    local list v; list=$(sed -n 's/^readonly RESETTABLE_VOLUMES="\(.*\)"/\1/p' "$REPO/docker-scripts/setup-docker.sh")
    for v in app_data postgres_data postgres17_data; do has " $list " " $v "; done
    # Docker keeps volumes of stopped containers, so the containers go first
    local step; step=$(sed -n '/^perform_full_install()/,/^}/p' "$REPO/docker-scripts/setup-docker.sh" | grep -nE '^ *docker compose .* down |^ *remove_data_volumes ')
    has "$(head -1 <<< "$step")" " down "; has "$(tail -1 <<< "$step")" remove_data_volumes
}

page_settings() {
    load_docker_scripts
    mkdir veriscope_ta_dashboard; docker() { echo "$PAGE_SETTINGS" >> "$DIR_TEST/settings"; }
    for key in a a b; do echo "PUSHER_APP_KEY=$key" > veriscope_ta_dashboard/.env; build_images > /dev/null || die "failed"; done
    equal "$(uniq settings | wc -l | tr -d ' ')" 2 "different checksums for the keys a, a, b"
    has "$(cat "$REPO/docker-compose.yml")" 'PAGE_SETTINGS: ${PAGE_SETTINGS:-none}'
}

restore() {
    load_docker_scripts
    source <(sed -n '/^restore_database() {/,/^}/p' "$REPO/docker-scripts/modules/backup-restore.sh")
    load_db_credentials() { POSTGRES_USER=u POSTGRES_DB=d; }; validate_backup_path() { :; }; is_container_running() { :; }; wait_for_postgres_ready() { :; }; log_operation() { echo "$1 $2" >> "$DIR_TEST/log"; }
    docker() {
        echo "docker $*" >> "$DIR_TEST/calls"
        case "$*" in *"ps --services"*) printf 'app\npostgres\n' ;; *psql*) cat > "$DIR_TEST/sql"; [ ! -e "$DIR_TEST/broken" ] || { echo "ERROR: no" >&2; return 3; } ;; esac
    }
    printf 'CREATE TABLE a();\n' > half.sql
    ! restore_database half.sql <<< yes > out 2>&1 || die "half a backup was accepted"
    lacks "$(cat calls)" psql

    printf 'CREATE TABLE a();\n-- PostgreSQL database dump complete\n' | gzip > full.sql.gz
    restore_database full.sql.gz <<< yes > out 2>&1 || die "$(cat out)"
    has "$(cat sql)" "DROP SCHEMA public"; has "$(cat sql)" "CREATE TABLE a"
    has "$(cat calls)" "ON_ERROR_STOP=1 --single-transaction"
    has "$(cat calls)" "stop app"; has "$(cat calls)" "start app"

    touch broken
    ! restore_database full.sql.gz <<< yes > out 2>&1 || die "an error was reported as success"
    has "$(cat out)" "ERROR: no"; equal "$(tail -1 log)" "DATABASE_RESTORE FAILED" "log"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "Docker upgrade and move to a new server"
    scenario "Given values with special characters, when a .env file is changed, then only that key changes" env_values
    scenario "Given the guided menu, when there is no clear yes, then nothing is started" guide
    scenario "Given a server with data, when an import starts, then it is refused and nothing is deleted" import_refused
    scenario "Given settings of an old server, when they are imported, then keys stay and the webhook secret is new" imported_settings
    scenario "Given a chain that is behind, when its status is checked, then it does not count as synced" chain_is_synced
    scenario "Given an old install, when it is upgraded, then the backup comes first and the key cleanup after the migration" upgrade_order
    scenario "Given an old install, when it is upgraded or moved, then it shows the new version and keeps its keys" new_version_shown
    scenario "Given a backup that fails, when upgrading, then nothing is changed" upgrade_without_backup
    scenario "Given a key cleanup that fails, when upgrading, then the upgrade still finishes" upgrade_cleanup_fails
    scenario "Given a running server, when it is exported, then it stops and the file is encrypted and complete" export_works
    scenario "Given an export that fails, when it stops, then the old server runs again" export_fails
    scenario "Given a short passphrase, when exporting, then the server is not touched" export_short_passphrase
    scenario "Given an install, when a new install is started, then nothing is deleted without the full answer" repeat_install
    scenario "Given a changed websocket key, when images are built, then the page scripts are built again" page_settings
    scenario "Given a backup, when it is restored, then it replaces the data or reports the error" restore
    finish
fi
