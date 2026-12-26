#!/bin/bash
# Veriscope Bare-Metal Scripts - Services Module
# Application services installation and management

# Source required modules
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/helpers.sh"

# ============================================================================
# SERVICE FILES AND PERMISSIONS
# ============================================================================

# Bring service files from earlier installs up to date
fix_service_units() {
    local svc
    for svc in ta-node-1 ta-wss horizon; do
        [ -s "/etc/systemd/system/$svc.service" ] || continue
        # Without a pause systemd gives up after 5 quick failures
        grep -q '^RestartSec=' "/etc/systemd/system/$svc.service" || \
            portable_sed 's/^Restart=on-failure$/&\nRestartSec=5/' "/etc/systemd/system/$svc.service"
    done
    # Earlier installs listened on all addresses. Browsers reach it through nginx.
    if [ -s /etc/systemd/system/ta-wss.service ]; then
        portable_sed 's/websockets:serve *$/websockets:serve --host=127.0.0.1/' /etc/systemd/system/ta-wss.service
    fi
    systemctl daemon-reload
}

fix_dashboard_permissions() {
    # Files made by the website must stay writable for the services, like the log and cache.
    # Before the permissions below, so those also repair files made earlier.
    mkdir -p /etc/systemd/system/php8.4-fpm.service.d
    printf '[Service]\nUMask=0002\n' >/etc/systemd/system/php8.4-fpm.service.d/umask.conf
    systemctl daemon-reload
    systemctl restart php8.4-fpm

    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    chown -R $SERVICE_USER ./storage
    chgrp -R www-data ./
    chmod -R 0770 ./storage
    chmod -R g+s ./
    # The signing key and passwords: only for the services and PHP
    chown $SERVICE_USER:www-data .env ../veriscope_ta_node/.env
    chmod 640 .env ../veriscope_ta_node/.env
    popd >/dev/null
}

# Earlier versions used the php-fpm.sock link. PHP cannot repair it when it breaks, for
# example after a power cut, and then every page is a 502.
fix_nginx_php_socket() {
    local cfg=/etc/nginx/sites-enabled/ta-dashboard.conf
    grep -q '/php-fpm\.sock' "$cfg" 2>/dev/null || return 0
    sed -i --follow-symlinks 's#unix:[^;]*/php-fpm\.sock#unix:/run/php/php8.4-fpm.sock#' "$cfg"
    nginx -t && systemctl reload-or-restart nginx
}

# For an upgrade in place (UPGRADE.md): settings that the new code alone does not change
update_service_files() {
    fix_service_units
    fix_nginx_php_socket
    fix_dashboard_permissions
    systemctl enable nethermind 2>/dev/null || true
    # Earlier versions could leave this readable for root only, and then Nethermind has no peers
    if [ -f "$NETHERMIND_DEST/static-nodes.json" ]; then chmod 644 "$NETHERMIND_DEST/static-nodes.json"; fi
    echo_info "Service files and permissions are up to date"
}

# ============================================================================
# NODE.JS APPLICATION
# ============================================================================

install_or_update_nodejs() {
    echo_info "Installing/updating Node.js application..."

    chown -R $SERVICE_USER $INSTALL_ROOT/veriscope_ta_node

    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_node
    su $SERVICE_USER -c "npm install --legacy-peer-deps"
    popd >/dev/null

    if ! test -s "/etc/systemd/system/ta-node-1.service"; then
        echo_info "Installing systemd service: ta-node-1"
        cp scripts/ta-node-1.service /etc/systemd/system/
        portable_sed "s/User=.*/User=$SERVICE_USER/g" /etc/systemd/system/ta-node-1.service
        systemctl daemon-reload
        systemctl enable ta-node-1
    fi
    fix_service_units

    systemctl restart ta-node-1

    echo_info "Node.js application installed and running"
    return 0
}

# ============================================================================
# LARAVEL APPLICATION
# ============================================================================

full_laravel_setup() {
    echo_info "Installing/updating Laravel application..."

    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    chown -R $SERVICE_USER .

    local ENVDEST=.env
    portable_sed "s#APP_URL=.*#APP_URL=https://$VERISCOPE_SERVICE_HOST#g" $ENVDEST
    portable_sed "s#SHYFT_ONBOARDING_URL=.*#SHYFT_ONBOARDING_URL=https://$VERISCOPE_SERVICE_HOST#g" $ENVDEST
    portable_sed "s#PUSHER_APP_HOST=.*#PUSHER_APP_HOST=127.0.0.1#g" $ENVDEST
    portable_sed "s#PUSHER_APP_PORT=.*#PUSHER_APP_PORT=6001#g" $ENVDEST
    portable_sed "s#REDIS_HOST=.*#REDIS_HOST=127.0.0.1#g" $ENVDEST
    portable_sed "s#HTTP_API_URL=.*#HTTP_API_URL=http://localhost:8080#g" $ENVDEST
    portable_sed "s#SHYFT_TEMPLATE_HELPER_URL=.*#SHYFT_TEMPLATE_HELPER_URL=http://localhost:8090#g" $ENVDEST

    echo_info "Building Node.js assets..."
    su $SERVICE_USER -c "npm install --legacy-peer-deps"
    su $SERVICE_USER -c "npm run prod"

    echo_info "Installing PHP dependencies..."
    su $SERVICE_USER -c "composer install --no-dev"

    echo_info "Running migrations..."
    su $SERVICE_USER -c "php artisan migrate --force"

    # First install only. New keys would make existing encrypted data unreadable.
    if grep -qE '^APP_KEY=.+' .env && test -s storage/app/eloquent_encryption; then
        echo_info "Existing install: keeping the application, Passport and encryption keys"
    else
        su $SERVICE_USER -c "php artisan db:seed --force"
        su $SERVICE_USER -c "php artisan key:generate --force"
        # passport:install asks before it creates its tables in production, and "No" is the default
        su $SERVICE_USER -c "php artisan vendor:publish --tag=passport-migrations"
        su $SERVICE_USER -c "php artisan migrate --force"
        su $SERVICE_USER -c "php artisan passport:install --no-interaction"
        su $SERVICE_USER -c "php artisan encrypt:generate"
        su $SERVICE_USER -c "php artisan passportenv:link"
    fi

    popd >/dev/null

    fix_dashboard_permissions

    if ! test -s "/etc/systemd/system/ta.service"; then
        echo_info "Installing systemd services: ta, ta-wss, ta-schedule"
        cp scripts/ta-schedule.service /etc/systemd/system/
        cp scripts/ta-wss.service /etc/systemd/system/
        cp scripts/ta.service /etc/systemd/system/

        portable_sed "s/User=.*/User=$SERVICE_USER/g" /etc/systemd/system/ta-schedule.service
        portable_sed "s/User=.*/User=$SERVICE_USER/g" /etc/systemd/system/ta-wss.service
        portable_sed "s/User=.*/User=$SERVICE_USER/g" /etc/systemd/system/ta.service
    fi
    fix_service_units

    echo_info "Starting Laravel services..."
    systemctl enable ta-schedule ta-wss ta
    systemctl restart ta-schedule ta-wss ta

    echo_info "Laravel application installed and running"
    return 0
}

install_or_update_laravel() {
    full_laravel_setup
}

run_migrations() {
    echo_info "Running Laravel migrations..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "php artisan migrate --force"
    popd >/dev/null
    echo_info "Migrations completed"
    return 0
}

seed_database() {
    echo_info "Seeding database..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "php artisan db:seed"
    popd >/dev/null
    echo_info "Database seeded"
    return 0
}

generate_app_key() {
    echo_info "Generating Laravel APP_KEY..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "php artisan key:generate --force"
    popd >/dev/null
    # The websocket server and Horizon read the key only when they start
    systemctl restart ta-wss horizon 2>/dev/null || true
    echo_info "APP_KEY generated"
    return 0
}

clear_cache() {
    echo_info "Clearing Laravel cache..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "php artisan cache:clear"
    su $SERVICE_USER -c "php artisan config:clear"
    su $SERVICE_USER -c "php artisan route:clear"
    su $SERVICE_USER -c "php artisan view:clear"
    popd >/dev/null
    echo_info "Cache cleared"
    return 0
}

install_node_deps() {
    echo_info "Installing Node.js dependencies..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "npm install --legacy-peer-deps"
    su $SERVICE_USER -c "npm run prod"
    popd >/dev/null
    echo_info "Node.js dependencies installed"
    return 0
}

install_laravel_deps() {
    echo_info "Installing Laravel (PHP) dependencies..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "composer install --no-dev"
    popd >/dev/null
    echo_info "Laravel dependencies installed"
    return 0
}

# ============================================================================
# HORIZON
# ============================================================================

install_horizon() {
    echo_info "Installing Laravel Horizon..."

    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "composer install --no-dev"
    su $SERVICE_USER -c "php artisan horizon:install"
    su $SERVICE_USER -c "php artisan migrate --force"
    popd >/dev/null

    if ! test -s "/etc/systemd/system/horizon.service"; then
        echo_info "Installing systemd service: horizon"
        cp scripts/horizon.service /etc/systemd/system/
        portable_sed "s/User=.*/User=$SERVICE_USER/g" /etc/systemd/system/horizon.service
    fi
    fix_service_units

    systemctl enable horizon
    systemctl restart horizon

    echo_info "Horizon installed and running"
    return 0
}

# ============================================================================
# PASSPORT
# ============================================================================

install_passport() {
    echo_info "Installing/regenerating Laravel Passport..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "php artisan --force passport:install"
    popd >/dev/null
    echo_info "Passport installed"
    return 0
}

install_passport_env() {
    echo_info "Installing Passport client environment..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "php artisan passportenv:link"
    popd >/dev/null
    echo_info "Passport environment configured"
    return 0
}

# ============================================================================
# ADDRESS PROOFS
# ============================================================================

install_address_proofs() {
    echo_info "Installing address proofs..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "php artisan download:addressproof"
    popd >/dev/null
    echo_info "Address proofs installed"
    return 0
}

# ============================================================================
# ADMIN USER
# ============================================================================

create_admin() {
    echo_info "Creating admin user..."
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    su $SERVICE_USER -c "php artisan createuser:admin"
    popd >/dev/null
    echo_info "Admin user created"
    return 0
}

# ============================================================================
# REDIS
# ============================================================================
# Redis Open Source 8 from packages.redis.io. Redis 8 ships the probabilistic
# (RedisBloom), JSON, search and time-series modules inside redis-server, so
# the separate redis-stack-server package is no longer needed. Redis Stack is
# end of life and has no fix for the May 2026 RESTORE/RedisBloom RCE CVEs
# (CVE-2026-25243, CVE-2026-25589 and friends). Fixed from Redis 8.2.6 /
# 8.4.3 / 8.6.3.
#
# The install also sets requirepass and writes the password into the
# dashboard .env (REDIS_PASSWORD) and the TA node .env (REDIS_URI).

REDIS_MIN_VERSION="${REDIS_MIN_VERSION:-8.2.6}"
REDIS_CONF=/etc/redis/redis.conf

# Write REDIS_PASSWORD / REDIS_URI into the application env files
write_redis_password_to_envs() {
    local pw="$1"
    local laravel_env="$INSTALL_ROOT/veriscope_ta_dashboard/.env"
    local node_env="$INSTALL_ROOT/veriscope_ta_node/.env"

    if [ -f "$laravel_env" ]; then
        if grep -q '^REDIS_PASSWORD=' "$laravel_env"; then
            portable_sed "s|^REDIS_PASSWORD=.*|REDIS_PASSWORD=${pw}|" "$laravel_env"
        else
            echo "REDIS_PASSWORD=${pw}" >> "$laravel_env"
        fi
        echo_info "✓ REDIS_PASSWORD written to veriscope_ta_dashboard/.env"
    fi
    if [ -f "$node_env" ]; then
        if grep -q '^REDIS_URI=' "$node_env"; then
            # Keep host:port[/db], replace or insert the password part
            portable_sed "s|^REDIS_URI=redis://\([^@]*@\)\{0,1\}|REDIS_URI=redis://:${pw}@|" "$node_env"
        else
            echo "REDIS_URI=redis://:${pw}@127.0.0.1:6379" >> "$node_env"
        fi
        echo_info "✓ REDIS_URI updated in veriscope_ta_node/.env"
    fi
}

install_redis() {
    echo_info "Installing Redis Open Source 8 (bloom/JSON/search modules built in)..."

    local ubuntu_codename
    ubuntu_codename=$(lsb_release -cs 2>/dev/null || echo "jammy")

    bash "$INSTALL_ROOT/scripts/update-redis-key.sh" install || return 1
    echo "deb [signed-by=/usr/share/keyrings/redis-archive-keyring.gpg] https://packages.redis.io/deb ${ubuntu_codename} main" > /etc/apt/sources.list.d/redis.list
    fix_apt_sources
    apt-get update

    # Migrate away from Redis Stack if it is installed: keep its dump so bloom
    # filters and queues survive (Redis 8 loads 7.2 RDB files, module data included).
    local old_dump=""
    if dpkg -s redis-stack-server >/dev/null 2>&1; then
        echo_warn "Redis Stack Server detected; migrating to Redis 8..."
        if systemctl is-active --quiet redis-stack-server; then
            load_redis_auth
            redis-cli SAVE >/dev/null 2>&1 || true
        fi
        systemctl stop redis-stack-server 2>/dev/null || true
        systemctl disable redis-stack-server 2>/dev/null || true
        for f in /var/lib/redis-stack/dump.rdb /var/lib/redis/dump.rdb; do
            if [ -f "$f" ]; then old_dump="$f"; break; fi
        done
        if [ -n "$old_dump" ]; then
            cp -a "$old_dump" /root/redis-stack-dump-$(date +%Y%m%d-%H%M%S).rdb
            echo_info "Backed up Redis Stack dump to /root/"
        fi
        apt-get remove -y redis-stack-server
    fi

    # Install Redis 8 (package is 'redis' on packages.redis.io; service is redis-server)
    # Keep the edited redis.conf without asking, but not the separate bloom module that the
    # older script added: Redis 8 has its own and does not start with both.
    if [ -f "$REDIS_CONF" ]; then
        portable_sed '/^loadmodule .*redisbloom/d' "$REDIS_CONF"
    fi
    DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold install redis
    local installed
    installed=$(redis-server --version 2>/dev/null | sed -E 's/.*v=([0-9.]+).*/\1/')
    if [ -z "$installed" ] || ! version_ge "$installed" "$REDIS_MIN_VERSION"; then
        echo_error "Redis ${installed:-unknown} installed, but ${REDIS_MIN_VERSION} or newer is required (May 2026 RCE fixes)"
        return 1
    fi

    # Restore old data if we migrated and the new data dir is empty
    if [ -n "$old_dump" ] && [ ! -s /var/lib/redis/dump.rdb ]; then
        systemctl stop redis-server 2>/dev/null || true
        install -o redis -g redis -m 0660 "$old_dump" /var/lib/redis/dump.rdb
        echo_info "Restored previous Redis data into /var/lib/redis/dump.rdb"
    fi

    # Harden config: localhost only, protected mode, systemd supervision, password
    cp -n "$REDIS_CONF" "${REDIS_CONF}.orig" 2>/dev/null || true
    portable_sed 's/^supervised .*/supervised systemd/' "$REDIS_CONF"
    portable_sed 's/^#\{0,1\} *bind .*/bind 127.0.0.1 -::1/' "$REDIS_CONF"
    portable_sed 's/^#\{0,1\} *protected-mode .*/protected-mode yes/' "$REDIS_CONF"

    local redis_pw
    redis_pw=$(grep -E '^requirepass ' "$REDIS_CONF" | awk '{print $2}' | tr -d '"')
    if [ -z "$redis_pw" ]; then
        # Reuse an existing app password if the dashboard already has one
        redis_pw=$(grep -E '^REDIS_PASSWORD=' "$INSTALL_ROOT/veriscope_ta_dashboard/.env" 2>/dev/null | cut -d= -f2- | tr -d '"')
        [ "$redis_pw" = "null" ] && redis_pw=""
        [ -z "$redis_pw" ] && redis_pw=$(generate_secret 24)
        if grep -q '^#\{0,1\} *requirepass ' "$REDIS_CONF"; then
            portable_sed "s|^#\{0,1\} *requirepass .*|requirepass ${redis_pw}|" "$REDIS_CONF"
        else
            echo "requirepass ${redis_pw}" >> "$REDIS_CONF"
        fi
        echo_info "✓ requirepass set in ${REDIS_CONF}"
    fi
    write_redis_password_to_envs "$redis_pw"
    export REDISCLI_AUTH="$redis_pw"

    systemctl enable redis-server
    systemctl restart redis-server

    if redis_cli ping 2>/dev/null | grep -q PONG; then
        echo_info "✓ Redis ${installed} running with authentication"
    else
        echo_error "Redis did not respond to an authenticated PING"
        return 1
    fi
    if redis_cli MODULE LIST 2>/dev/null | grep -qx bf; then
        echo_info "✓ Bloom filter module (bf) available"
    else
        echo_warn "⚠ Bloom filter module not reported by MODULE LIST; check that the 'redis' package from packages.redis.io was installed"
    fi

    # The app services talk to Redis; restart them if they are already set up
    for svc in ta ta-wss ta-schedule ta-node-1 horizon; do
        systemctl is-active --quiet "$svc" 2>/dev/null && systemctl restart "$svc" || true
    done
    return 0
}

install_redis_bloom() {
    echo_info "Configuring bloom filter support..."

    # Verify Redis 8 is installed with the bloom module built in
    if redis_cli MODULE LIST 2>/dev/null | grep -qx bf; then
        echo_info "✓ Bloom filter module is loaded and ready"
    else
        echo_warn "Bloom filter module not detected"
        echo_info "Installing Redis 8..."
        install_redis
    fi

    # Configure PHP for large file uploads (needed for bloom filters)
    echo_info "Configuring PHP for bloom filter uploads..."
    sed -i 's/^.*post_max_size.*/post_max_size = 128M/' /etc/php/8.4/fpm/php.ini
    sed -i 's/^.*upload_max_filesize.*/upload_max_filesize = 128M/' /etc/php/8.4/fpm/php.ini

    # Configure NGINX for large uploads
    local NGINX_CFG=/etc/nginx/sites-enabled/ta-dashboard.conf
    if [ -f "$NGINX_CFG" ]; then
        if grep -q client_max_body_size $NGINX_CFG; then
            echo_info "✓ NGINX config already updated"
        else
            echo_info "Configuring NGINX for large uploads..."
            sed -i 's/listen 443 ssl;/listen 443 ssl;\n\tclient_max_body_size 128M;/' $NGINX_CFG
        fi
    fi

    # Setup Laravel storage for bloom filters
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard

    # Ensure bloom filter folder permissions
    local directory="storage/app/files"
    if [ ! -d "$directory" ]; then
        mkdir -p "$directory"
    fi

    chmod 775 "$directory"
    chown -R $SERVICE_USER .
    su $SERVICE_USER -c "composer install --no-dev"

    systemctl restart php8.4-fpm
    if [ -f "$NGINX_CFG" ]; then
        systemctl restart nginx
    fi

    popd >/dev/null

    echo_info "✓ Bloom filter configuration completed (Redis 8 built-in modules: bf, JSON, search, timeseries)"
    return 0
}

# ============================================================================
# UNINSTALL REDIS
# ============================================================================

uninstall_redis() {
    echo_warn "This will completely remove Redis and all data"
    echo_warn "This action cannot be undone!"
    echo ""

    # Check if running interactively
    if [ -t 0 ]; then
        read -p "Are you sure you want to continue? (Y/n): " -r confirm
        echo
        if [[ "$confirm" =~ ^[Nn]$ ]]; then
            echo_info "Uninstall cancelled"
            return 1
        fi
    fi

    echo_info "Stopping and disabling Redis..."
    for svc in redis-server redis-stack-server; do
        systemctl stop "$svc" 2>/dev/null || true
        systemctl disable "$svc" 2>/dev/null || true
    done

    echo_info "Removing Redis packages..."
    apt-get remove --purge -y redis redis-server redis-tools redis-stack-server 2>/dev/null || true

    echo_info "Removing data directories..."
    rm -rf /var/lib/redis /etc/redis /var/lib/redis-stack

    systemctl daemon-reload

    echo_info "✓ Redis uninstalled successfully"
    return 0
}
