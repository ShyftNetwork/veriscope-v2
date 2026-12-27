#!/bin/bash
# scripts/setup-vasp.sh and its modules, on an existing server
source "$(dirname "${BASH_SOURCE[0]}")/bdd.sh"

old_server() {
    export INSTALL_ROOT=$DIR_TEST/veriscope SERVICE_USER=nobody NETHERMIND_DEST=$DIR_TEST/nm NETHERMIND_CFG=$DIR_TEST/nm/config.cfg
    mkdir -p "$INSTALL_ROOT"/veriscope_ta_dashboard/storage "$INSTALL_ROOT"/veriscope_ta_node "$NETHERMIND_DEST" /etc/systemd/system /etc/nginx/sites-enabled
    KEY=$(printf 'a%.0s' {1..64})
    printf 'TRUST_ANCHOR_PK=%s\nREDIS_URI=redis://127.0.0.1:6379/2\nWEBHOOK_CLIENT_SECRET=old\n' "$KEY" > "$INSTALL_ROOT/veriscope_ta_node/.env"
    printf 'APP_KEY=base64:x\nREDIS_PASSWORD=null\nWEBHOOK_CLIENT_SECRET=old\n' > "$INSTALL_ROOT/veriscope_ta_dashboard/.env"
    systemctl() { echo "systemctl $*" >> "$DIR_TEST/calls"; }
    nginx() { :; }
    touch "$DIR_TEST/calls"
    for m in services chain secrets; do source "$REPO/scripts/modules/$m.sh"; done
}

keeps_the_signing_key() {
    old_server
    create_sealer_keypair > out
    grep -q "^TRUST_ANCHOR_PK=$KEY$" "$INSTALL_ROOT/veriscope_ta_node/.env" || die "the key changed"
    lacks "$(cat out)" "$KEY"
}

redis_password() {
    old_server
    write_redis_password_to_envs s3cret > /dev/null; write_redis_password_to_envs n3w > /dev/null
    has "$(cat "$INSTALL_ROOT/veriscope_ta_node/.env")" 'REDIS_URI=redis://:n3w@127.0.0.1:6379/2'
    has "$(cat "$INSTALL_ROOT/veriscope_ta_dashboard/.env")" 'REDIS_PASSWORD=n3w'
    has "$(cat "$INSTALL_ROOT/veriscope_ta_node/.env")" "$KEY"
}

webhook_secret() {
    old_server
    pwgen() { head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
    regenerate_webhook_secret > /dev/null
    local a b
    a=$(grep ^WEBHOOK "$INSTALL_ROOT/veriscope_ta_node/.env"); b=$(grep ^WEBHOOK "$INSTALL_ROOT/veriscope_ta_dashboard/.env")
    equal "$a" "$b" "secret of the dashboard"
    [ "$a" != WEBHOOK_CLIENT_SECRET=old ] && [ "${#a}" -gt 50 ] || die "not a new secret"
}

service_files() {
    old_server
    printf '[Service]\nExecStart=/usr/bin/php artisan websockets:serve\nRestart=on-failure\n' > /etc/systemd/system/ta-wss.service
    printf '[Service]\nRestart=on-failure\n' | tee /etc/systemd/system/ta-node-1.service > /etc/systemd/system/horizon.service
    printf 'fastcgi_pass unix:/var/run/php/php-fpm.sock;\n' > /etc/nginx/sites-available-ta; ln -sf /etc/nginx/sites-available-ta /etc/nginx/sites-enabled/ta-dashboard.conf
    echo '[]' > "$NETHERMIND_DEST/static-nodes.json"; chmod 600 "$NETHERMIND_DEST/static-nodes.json"

    update_service_files > /dev/null || die "exit $?"
    local once; once=$(cat /etc/systemd/system/{ta-wss,ta-node-1,horizon}.service /etc/nginx/sites-available-ta)
    update_service_files > /dev/null || die "second run: exit $?"
    equal "$(cat /etc/systemd/system/{ta-wss,ta-node-1,horizon}.service /etc/nginx/sites-available-ta)" "$once" "files after a second run"

    has "$once" 'websockets:serve --host=127.0.0.1'
    equal "$(grep -c '^RestartSec=5$' <<< "$once")" 3 "services that keep trying"
    has "$once" 'fastcgi_pass unix:/run/php/php8.4-fpm.sock;'
    [ -L /etc/nginx/sites-enabled/ta-dashboard.conf ] || die "the nginx link was replaced by a file"
    has "$(cat /etc/systemd/system/php8.4-fpm.service.d/umask.conf)" UMask=0002
    has "$(cat "$DIR_TEST/calls")" 'enable nethermind'
    equal "$(stat -c %a "$NETHERMIND_DEST/static-nodes.json")" 644 "static nodes mode"
    equal "$(stat -c '%a %U %G' "$INSTALL_ROOT/veriscope_ta_node/.env")" '640 nobody www-data' "access to the signing key"
}

nethermind_config() {
    old_server
    echo '{"Init":{"IsMining":true,"StoreReceipts":true,"DiscoveryEnabled":true},"Pruning":{"Enabled":false},"Sync":{"FastBlocks":true},"JsonRpc":{"Host":"127.0.0.1"}}' > "$NETHERMIND_CFG"
    migrate_nethermind_config > /dev/null
    equal "$(jq -c '[.Mining.Enabled,.Receipt.StoreReceipts,.Pruning.Mode,.Init.DiscoveryEnabled,.JsonRpc.Host,.Init.IsMining,.Sync.FastBlocks]' "$NETHERMIND_CFG")" '[true,true,"None",false,"127.0.0.1",null,null]' "migrated settings"
    local once; once=$(cat "$NETHERMIND_CFG"); migrate_nethermind_config > /dev/null
    equal "$(cat "$NETHERMIND_CFG")" "$once" "a second run"
}

static_nodes() {
    old_server
    mkdir -p /opt/nm; echo '["enode://kept"]' > /opt/nm/static-nodes.json
    wscat() { :; }; timeout() { shift; "$@"; }; sleep() { :; }; export ETHSTATS_GET_ENODES=ws://127.0.0.1:9
    ! refresh_static_nodes > /dev/null || die "it reported success"
    equal "$(cat /opt/nm/static-nodes.json)" '["enode://kept"]' "static nodes"
}

second_kernel_run() {
    old_server
    source "$REPO/scripts/modules/system-updates.sh"
    apt-get() { :; }; sysctl() { :; }; fix_apt_sources() { :; }; ls() { echo /boot/vmlinuz-6.8.0-149-generic; }
    detect_kernel_meta_package() { echo linux-image-generic; }; lsb_release() { echo noble; }; kernel_fragnesia_status() { echo ok; }
    # As setup-vasp.sh runs it: set -e, and not inside a condition, which would turn that off
    ( set -e; KERNEL_FROM_PROPOSED=yes APPLY_TCP_MITIGATION=yes SYSTEM_REBOOT=no; upgrade_system ) > out 2>&1
    equal "$?" 0 "exit status"
    has "$(cat out)" "already at the -proposed version"
    has "$(cat out)" "sysctl mitigation"
}

certificate_renewal() {
    old_server
    source "$REPO/scripts/modules/ssl.sh"
    echo '5 4 * * * /root/my-own-job' > cron
    crontab() { if [ "$1" = -l ]; then cat "$DIR_TEST/cron"; else cat > "$DIR_TEST/cron.new"; mv "$DIR_TEST/cron.new" "$DIR_TEST/cron"; fi; }
    setup_auto_renewal > /dev/null; setup_auto_renewal > /dev/null
    equal "$(grep -c renew-veriscope-ssl cron)" 1 "renewal entries after two runs"
    has "$(cat cron)" my-own-job
    unset -f crontab; apt-get() { echo "apt-get $*" >> "$DIR_TEST/apt"; [ "$1" = update ]; }
    ! (PATH=/nowhere; setup_auto_renewal) > /dev/null 2>&1 || die "it went on without cron"
    has "$(cat apt)" "install -y cron"
    bash -n /usr/local/bin/renew-veriscope-ssl.sh || die "not valid"
    has "$(sed -n '/^full_install()/,/^}/p' "$REPO/scripts/setup-vasp.sh")" setup_auto_renewal
}

ansible_static_nodes() {
    mkdir bin nm; echo '["enode://old@1.1.1.1:30303"]' > nm/static-nodes.json
    run() { PATH=$PWD/bin:$PATH NM_ROOT=$PWD/nm ETHSTATS_GET_ENODES=ws://x bash "$REPO/infra/configure/playbooks/scripts/refresh-static-nodes-from-ethstats.sh" > out 2>&1; }
    local reply
    for reply in 'exit 1' 'exit 0' "echo '{\"emit\":[\"enode\",{\"nodes\":[]}]}'"; do
        printf '#!/bin/bash\n%s\n' "$reply" > bin/wscat; chmod +x bin/wscat
        run || die "exit $? for: $reply"
        equal "$(jq -c . nm/static-nodes.json)" '["enode://old@1.1.1.1:30303"]' "nodes after '$reply'"
    done
    cat > bin/wscat <<'W'
#!/bin/bash
echo '{"emit":["ready",{"nodes":[{"info":{"contact":"enode://a@2.2.2.2:30303"}},{"info":{"contact":"enode://b@3.3.3.3:30303"}},{"info":{"contact":"none"}}]}]}'
W
    run || die "exit $?"
    equal "$(jq -c . nm/static-nodes.json)" '["enode://a@2.2.2.2:30303","enode://b@3.3.3.3:30303"]' "new nodes"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "Bare metal server"
    scenario "Given a live signing key, when the key step runs again, then the key stays and is not printed" keeps_the_signing_key
    scenario "Given old settings, when Redis gets a password, then both .env files have it and nothing else changes" redis_password
    scenario "Given a guessable webhook secret, when it is regenerated, then both .env files get the same new one" webhook_secret
    scenario "Given an old install, when service files are updated twice, then ports, restarts, nginx and permissions are right" service_files
    scenario "Given a 1.25 Nethermind config, when it is migrated, then sealing stays on and discovery is off" nethermind_config
    scenario "Given a stats server that does not answer, when static nodes refresh, then the old list stays" static_nodes
    scenario "Given a kernel that is already current, when upgrading the system again, then the other steps still run" second_kernel_run
    scenario "Given a server with its own cron jobs, when renewal is set up twice, then there is one entry and the others stay" certificate_renewal
    scenario "Given an Ansible server, when ethstats gives no nodes, then the old static nodes stay" ansible_static_nodes
    finish
fi
