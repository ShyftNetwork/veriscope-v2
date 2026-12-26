#!/bin/bash
# Veriscope Docker Scripts - Database Module
# This module provides database management functions
#
# Functions:
# - Environment: init_dashboard_env
# - Credentials: generate_postgres_credentials
# - Initialization: init_database, run_migrations, seed_database
# - Backup/Restore: backup_database, restore_database

# Source required modules
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/helpers.sh"
source "${SCRIPT_DIR}/validators.sh"

# ============================================================================
# ENVIRONMENT INITIALIZATION
# ============================================================================

# Initialize dashboard .env file from template
# Creates veriscope_ta_dashboard/.env from .env.example if it doesn't exist
# Returns: 0 on success, 1 on failure
init_dashboard_env() {
    local dashboard_dir="veriscope_ta_dashboard"
    local env_file="$dashboard_dir/.env"
    local env_example="$dashboard_dir/.env.example"

    echo_info "Initializing dashboard environment file..."

    # Check if dashboard directory exists
    if [ ! -d "$dashboard_dir" ]; then
        echo_error "Dashboard directory not found: $dashboard_dir"
        return 1
    fi

    # Check if .env.example exists
    if [ ! -f "$env_example" ]; then
        echo_error "Dashboard .env.example not found: $env_example"
        return 1
    fi

    # Create .env from .env.example if it doesn't exist
    if [ ! -f "$env_file" ]; then
        echo_info "Creating dashboard .env from template..."
        cp "$env_example" "$env_file"
        echo_info "✓ Dashboard .env created from .env.example"
    else
        echo_info "Dashboard .env already exists"
    fi

    return 0
}

# ============================================================================
# CREDENTIALS MANAGEMENT
# ============================================================================

# Generate PostgreSQL credentials
# Sets Docker Compose environment variables in root .env:
#   POSTGRES_PASSWORD - PostgreSQL database password
#   POSTGRES_USER - PostgreSQL database username (default: trustanchor)
#   POSTGRES_DB - PostgreSQL database name (default: trustanchor)
# Also updates Laravel .env with Docker networking configuration
# Returns: 0 on success, 1 on failure
generate_postgres_credentials() {
    local env_file=".env"
    local pgpass=""
    local pguser="trustanchor"
    local pgdb="trustanchor"

    # Check if postgres password is already set in root .env
    if [ -f "$env_file" ] && grep -q "^POSTGRES_PASSWORD=" "$env_file"; then
        local existing_pass=$(grep "^POSTGRES_PASSWORD=" "$env_file" | cut -d'=' -f2 | tr -d '"' | tr -d "'")

        if [ ! -z "$existing_pass" ]; then
            # Validate existing password
            if validate_postgres_password "$existing_pass"; then
                echo_info "PostgreSQL credentials already exist in root .env"
                # Use existing credentials
                pgpass="$existing_pass"
                pguser=$(grep "^POSTGRES_USER=" "$env_file" | cut -d'=' -f2 | tr -d '"' | tr -d "'" || echo "trustanchor")
                pgdb=$(grep "^POSTGRES_DB=" "$env_file" | cut -d'=' -f2 | tr -d '"' | tr -d "'" || echo "trustanchor")
                # Continue to update Laravel .env (don't return early!)
            else
                # Existing password is weak or invalid - regenerate
                echo_warn "Existing PostgreSQL password is weak or invalid"
                echo_info "Generating new secure PostgreSQL credentials..."
                pgpass=$(generate_secret)

                # Validate generated password
                if ! validate_postgres_password "$pgpass"; then
                    echo_error "Failed to generate valid password - this should not happen"
                    return 1
                fi
            fi
        else
            # Empty password - generate new
            echo_info "Generating new PostgreSQL credentials..."
            pgpass=$(generate_secret)

            # Validate generated password
            if ! validate_postgres_password "$pgpass"; then
                echo_error "Failed to generate valid password - this should not happen"
                return 1
            fi
        fi
    else
        # Generate new credentials
        echo_info "Generating PostgreSQL credentials..."
        pgpass=$(generate_secret)

        # Validate generated password
        if ! validate_postgres_password "$pgpass"; then
            echo_error "Failed to generate valid password - this should not happen"
            return 1
        fi
    fi

    # Update root .env file
    if [ -f "$env_file" ]; then
        # Update or add POSTGRES_PASSWORD
        if grep -q "^POSTGRES_PASSWORD=" "$env_file"; then
            portable_sed "s/^POSTGRES_PASSWORD=.*/POSTGRES_PASSWORD=$pgpass/" "$env_file"
        else
            # Add PostgreSQL section with proper formatting
            cat >> "$env_file" <<EOF

# PostgreSQL Database Configuration
# Used by the Trust Anchor Dashboard application
POSTGRES_PASSWORD=$pgpass
POSTGRES_USER=$pguser
POSTGRES_DB=$pgdb
EOF
        fi

        # Ensure POSTGRES_USER and POSTGRES_DB are set if POSTGRES_PASSWORD already existed
        if grep -q "^POSTGRES_PASSWORD=" "$env_file"; then
            if ! grep -q "^POSTGRES_USER=" "$env_file"; then
                portable_sed "/^POSTGRES_PASSWORD=/a\\
POSTGRES_USER=$pguser" "$env_file"
            fi
            if ! grep -q "^POSTGRES_DB=" "$env_file"; then
                portable_sed "/^POSTGRES_USER=/a\\
POSTGRES_DB=$pgdb" "$env_file"
            fi
        fi
    fi

    # Update Laravel .env file for Docker networking
    local laravel_env="veriscope_ta_dashboard/.env"
    if [ -f "$laravel_env" ]; then
        echo_info "Updating Laravel configuration for Docker..."

        # First update on host filesystem
        portable_sed "s#^DB_CONNECTION=.*#DB_CONNECTION=pgsql#" "$laravel_env"
        portable_sed "s#^DB_HOST=.*#DB_HOST=postgres#" "$laravel_env"
        portable_sed "s#^DB_PORT=.*#DB_PORT=5432#" "$laravel_env"
        portable_sed "s#^DB_DATABASE=.*#DB_DATABASE=$pgdb#" "$laravel_env"
        portable_sed "s#^DB_USERNAME=.*#DB_USERNAME=$pguser#" "$laravel_env"
        portable_sed "s#^DB_PASSWORD=.*#DB_PASSWORD=$pgpass#" "$laravel_env"

        # Redis configuration (Docker service names)
        portable_sed 's|^REDIS_HOST=127\.0\.0\.1|REDIS_HOST=redis|g' "$laravel_env"
        portable_sed 's|^REDIS_HOST=localhost|REDIS_HOST=redis|g' "$laravel_env"

        # Pusher/WebSocket configuration (Docker service names)
        portable_sed 's|^PUSHER_APP_HOST=127\.0\.0\.1|PUSHER_APP_HOST=app|g' "$laravel_env"
        portable_sed 's|^PUSHER_APP_HOST=localhost|PUSHER_APP_HOST=app|g' "$laravel_env"

        # Ensure PUSHER_APP_PORT is set (required for laravel-websockets)
        if ! grep -q "^PUSHER_APP_PORT=" "$laravel_env"; then
            portable_sed "/^PUSHER_APP_HOST=/a\\
PUSHER_APP_PORT=6001" "$laravel_env"
            echo_info "Added PUSHER_APP_PORT=6001 to Laravel .env"
        fi

        # TA Node API URLs (Docker service names)
        portable_sed 's|^HTTP_API_URL=http://localhost:8080|HTTP_API_URL=http://ta-node:8080|g' "$laravel_env"
        portable_sed 's|^SHYFT_TEMPLATE_HELPER_URL=http://localhost:8090|SHYFT_TEMPLATE_HELPER_URL=http://ta-node:8090|g' "$laravel_env"

        # Set APP_URL from VERISCOPE_SERVICE_HOST
        local service_host="${VERISCOPE_SERVICE_HOST:-localhost}"
        local app_url="https://$service_host"
        if [ "$service_host" = "localhost" ] || [ "$service_host" = "127.0.0.1" ]; then
            app_url="http://$service_host"
        fi
        portable_sed "s|^APP_URL=.*|APP_URL=$app_url|g" "$laravel_env"
        echo_info "Set APP_URL=$app_url"

        # Set production environment settings
        portable_sed "s|^APP_ENV=.*|APP_ENV=production|g" "$laravel_env"
        portable_sed "s|^APP_DEBUG=.*|APP_DEBUG=false|g" "$laravel_env"
        # Set LOG_LEVEL to error to prevent verbose debug logging in production
        if grep -q "^LOG_LEVEL=" "$laravel_env"; then
            portable_sed "s|^LOG_LEVEL=.*|LOG_LEVEL=error|g" "$laravel_env"
        else
            portable_sed "/^LOG_CHANNEL=/a\\
LOG_LEVEL=error" "$laravel_env"
        fi
        echo_info "Set APP_ENV=production, APP_DEBUG=false, LOG_LEVEL=error"

        echo_info "Laravel .env configured (changes are immediately visible in container via bind mount)"
    fi

    echo_info "PostgreSQL Docker Compose environment variables configured in .env:"
    echo_info "  POSTGRES_DB=$pgdb"
    echo_info "  POSTGRES_USER=$pguser"
    echo_info "  POSTGRES_PASSWORD=(saved in .env)"
    echo_warn "These environment variables are used by Docker Compose services"
    echo_warn "Store these credentials securely!"
}

# ============================================================================
# REDIS CREDENTIALS
# ============================================================================
# Redis 8 runs with --requirepass. The password lives in the root .env
# (REDIS_PASSWORD, read by docker-compose), the Laravel .env (REDIS_PASSWORD)
# and the TA node .env (inside REDIS_URI). Idempotent: reuses an existing one.
generate_redis_credentials() {
    local env_file=".env"
    local laravel_env="veriscope_ta_dashboard/.env"
    local node_env="veriscope_ta_node/.env"
    local redis_pw=""

    if [ -f "$env_file" ] && grep -q "^REDIS_PASSWORD=" "$env_file"; then
        redis_pw=$(grep "^REDIS_PASSWORD=" "$env_file" | cut -d'=' -f2- | tr -d '"' | tr -d "'")
    fi
    if [ -z "$redis_pw" ] && [ -f "$laravel_env" ]; then
        redis_pw=$(grep "^REDIS_PASSWORD=" "$laravel_env" | cut -d'=' -f2- | tr -d '"' | tr -d "'")
        [ "$redis_pw" = "null" ] && redis_pw=""
    fi
    redis_pw="${redis_pw:-${REDIS_PASSWORD:-}}"
    if [ -z "$redis_pw" ]; then
        echo_info "Generating Redis password..."
        redis_pw=$(generate_secret 32) || return 1
    else
        echo_info "Using existing Redis password"
    fi

    # Root .env (docker-compose)
    if [ -f "$env_file" ]; then
        if grep -q "^REDIS_PASSWORD=" "$env_file"; then
            portable_sed "s|^REDIS_PASSWORD=.*|REDIS_PASSWORD=$redis_pw|" "$env_file"
        else
            cat >> "$env_file" <<EOF

# Redis authentication (redis-server --requirepass)
REDIS_PASSWORD=$redis_pw
EOF
        fi
    fi

    # Laravel .env
    if [ -f "$laravel_env" ]; then
        if grep -q "^REDIS_PASSWORD=" "$laravel_env"; then
            portable_sed "s|^REDIS_PASSWORD=.*|REDIS_PASSWORD=$redis_pw|" "$laravel_env"
        else
            portable_sed "/^REDIS_HOST=/a\\
REDIS_PASSWORD=$redis_pw" "$laravel_env"
        fi
    fi

    # TA node .env: REDIS_URI=redis://:<pw>@redis:6379
    if [ -f "$node_env" ]; then
        if grep -q "^REDIS_URI=" "$node_env"; then
            portable_sed "s|^REDIS_URI=redis://\([^@]*@\)\{0,1\}|REDIS_URI=redis://:$redis_pw@|" "$node_env"
            portable_sed "s|@127\.0\.0\.1:|@redis:|; s|@localhost:|@redis:|" "$node_env"
        else
            echo "REDIS_URI=redis://:$redis_pw@redis:6379" >> "$node_env"
        fi
    fi

    echo_info "✓ REDIS_PASSWORD configured in .env, Laravel .env and TA node .env"
    return 0
}

# ============================================================================
# POSTGRESQL MAJOR VERSION MIGRATION (12 -> 17)
# ============================================================================
# docker-compose.yml now runs postgres:17 on a new volume (postgres17_data).
# This dumps the old PostgreSQL 12 cluster from the legacy postgres_data volume
# with the matching 12.x image, restores it into the running 17 container, and
# leaves the old volume untouched for rollback. Idempotent: refuses to overwrite
# a non-empty 17 database unless FORCE_PG_MIGRATE=yes.
count_postgres_tables() {
    docker compose -f "$COMPOSE_FILE" exec -T postgres psql -U "${POSTGRES_USER:-trustanchor}" -d "${POSTGRES_DB:-trustanchor}" \
        -tAc "select count(*) from pg_tables where schemaname='public'" 2>/dev/null | tr -d '[:space:]'
}

# Wait for TCP: while a new volume is being set up, PostgreSQL answers on its
# local socket and then restarts.
wait_for_postgres_tcp() {
    local i=0
    until docker compose -f "$COMPOSE_FILE" exec -T postgres pg_isready -q -h 127.0.0.1 -U "${POSTGRES_USER:-trustanchor}" 2>/dev/null; do
        i=$((i+1)); if [ $i -gt 60 ]; then echo_error "PostgreSQL did not become ready"; return 1; fi
        sleep 1
    done
}

migrate_postgres_to_17() {
    local project_name old_volume new_volume dump_file ts
    project_name=$(get_project_name) || return 1
    old_volume="${project_name}_postgres_data"
    new_volume="${project_name}_postgres17_data"
    ts=$(date +%Y%m%d-%H%M%S)
    mkdir -p backups
    dump_file="backups/postgres12-migration-${ts}.sql"

    load_env_file ".env" 2>/dev/null || true
    local pguser="${POSTGRES_USER:-trustanchor}"
    local pgdb="${POSTGRES_DB:-trustanchor}"
    local pgpass="${POSTGRES_PASSWORD:-}"
    if [ -z "$pgpass" ]; then
        echo_error "POSTGRES_PASSWORD not set in .env"
        return 1
    fi

    if ! docker volume inspect "$old_volume" >/dev/null 2>&1; then
        echo_info "No legacy volume ${old_volume} found; nothing to migrate"
        return 0
    fi

    local old_ver
    old_ver=$(docker run --rm -v "${old_volume}:/data:ro" alpine:3.20 cat /data/PG_VERSION 2>/dev/null | tr -d '[:space:]')
    if [ -z "$old_ver" ]; then
        echo_info "Legacy volume ${old_volume} has no PostgreSQL cluster; nothing to migrate"
        return 0
    fi
    if [ "$old_ver" -ge 17 ] 2>/dev/null; then
        echo_info "Legacy volume already holds PostgreSQL ${old_ver}; nothing to migrate"
        return 0
    fi
    echo_info "Found PostgreSQL ${old_ver} cluster in ${old_volume}; migrating to 17 (${new_volume})"

    # 1. Move the service to PostgreSQL 17 first. That stops the old server, which
    # must not share its data folder with the temporary one started below.
    echo_info "Starting PostgreSQL 17..."
    docker compose -f "$COMPOSE_FILE" up -d postgres || return 1
    wait_for_postgres_tcp || return 1

    local table_count
    table_count=$(count_postgres_tables)
    if [ "${table_count:-0}" -gt 0 ] && [ "${FORCE_PG_MIGRATE:-no}" != "yes" ]; then
        echo_error "PostgreSQL 17 database already has ${table_count} tables; refusing to overwrite."
        echo_error "Re-run with FORCE_PG_MIGRATE=yes to drop and reload it from ${old_volume}"
        return 1
    fi

    # 2. Dump from the old cluster using a matching major-version image
    echo_info "Starting temporary PostgreSQL ${old_ver} container for the dump..."
    docker rm -f veriscope-pg-migrate-src >/dev/null 2>&1 || true
    if ! docker run -d --name veriscope-pg-migrate-src \
            -e POSTGRES_PASSWORD="$pgpass" -e POSTGRES_USER="$pguser" -e POSTGRES_DB="$pgdb" \
            -v "${old_volume}:/var/lib/postgresql/data" "postgres:${old_ver}-alpine" >/dev/null; then
        echo_error "Could not start postgres:${old_ver}-alpine on ${old_volume}"
        return 1
    fi
    local i=0
    until docker exec veriscope-pg-migrate-src pg_isready -U "$pguser" >/dev/null 2>&1; do
        i=$((i+1)); if [ $i -gt 30 ]; then echo_error "Old PostgreSQL did not become ready"; docker rm -f veriscope-pg-migrate-src >/dev/null; return 1; fi
        sleep 2
    done
    echo_info "Dumping ${pgdb} to ${dump_file}..."
    if ! docker exec veriscope-pg-migrate-src pg_dump -U "$pguser" --no-owner --no-privileges "$pgdb" > "$dump_file"; then
        echo_error "pg_dump failed"; docker rm -f veriscope-pg-migrate-src >/dev/null; return 1
    fi
    docker rm -f veriscope-pg-migrate-src >/dev/null
    if [ ! -s "$dump_file" ]; then echo_error "Dump is empty"; return 1; fi
    echo_info "✓ Dump complete ($(du -h "$dump_file" | cut -f1))"

    # 3. Restore into the PostgreSQL 17 service
    if [ "${table_count:-0}" -gt 0 ]; then
        echo_warn "Dropping existing schema in PostgreSQL 17 (FORCE_PG_MIGRATE=yes)"
        docker compose -f "$COMPOSE_FILE" exec -T postgres psql -U "$pguser" -d "$pgdb" -c "DROP SCHEMA public CASCADE; CREATE SCHEMA public;" >/dev/null || return 1
    fi
    echo_info "Restoring into PostgreSQL 17..."
    if ! docker compose -f "$COMPOSE_FILE" exec -T postgres psql -U "$pguser" -d "$pgdb" -v ON_ERROR_STOP=1 --single-transaction -q < "$dump_file"; then
        echo_error "Restore failed; the dump is kept at ${dump_file} and the old volume ${old_volume} is untouched"
        return 1
    fi
    local new_count
    new_count=$(docker compose -f "$COMPOSE_FILE" exec -T postgres psql -U "$pguser" -d "$pgdb" -tAc "select count(*) from pg_tables where schemaname='public'" | tr -d '[:space:]')
    echo_info "✓ Restored ${new_count} tables into PostgreSQL 17"
    echo_info "Old PostgreSQL ${old_ver} data remains in volume ${old_volume} for rollback."
    echo_info "Once the application is verified, remove it with: docker volume rm ${old_volume}"
    echo_info "Now restart the stack: docker compose -f $COMPOSE_FILE up -d"
    log_operation "POSTGRES_MIGRATE" "SUCCESS" "${old_ver} -> 17, dump ${dump_file}"
    return 0
}

# ============================================================================
# DATABASE INITIALIZATION
# ============================================================================

# Initialize database
# Runs Laravel migrations to create database schema
# Returns: 0 on success, 1 on failure
init_database() {
    echo_info "Initializing Laravel database..."
    if ! docker compose -f "$COMPOSE_FILE" exec app php artisan migrate --force; then
        echo_error "Failed to initialize database"
        return 1
    fi
    echo_info "Database initialized"
}

# Run Laravel migrations
# Returns: 0 on success, 1 on failure
run_migrations() {
    echo_info "Running Laravel migrations..."
    if ! docker compose -f "$COMPOSE_FILE" exec app php artisan migrate --force; then
        echo_error "Failed to run migrations"
        return 1
    fi
    echo_info "Migrations completed"
}

# Erase copies of the node's own key that old versions kept in the database, published test
# keys and empty values. Any other key stays and is listed as KEEP.
remove_spare_keys() {
    echo_info "Removing spare copies of the node's key from the database..."
    docker compose -f "$COMPOSE_FILE" exec -T app php artisan keys:purge --force
}

# Seed database
# Populates database with initial data
# Returns: 0 on success, 1 on failure
seed_database() {
    echo_info "Seeding database..."
    if ! docker compose -f "$COMPOSE_FILE" exec app php artisan db:seed --force; then
        echo_error "Failed to seed database"
        return 1
    fi
    echo_info "Database seeded"
}

# ============================================================================
# BACKUP AND RESTORE
# ============================================================================

# Backup database
# Delegates to modules/backup-restore.sh
backup_database() {
    "$PROJECT_ROOT/docker-scripts/modules/backup-restore.sh" backup-db
}

# Restore database
# Delegates to modules/backup-restore.sh
# Usage: restore_database <backup_file>
# Returns: 1 if backup file not specified
restore_database() {
    local backup_file=$1
    if [ -z "$backup_file" ]; then
        echo_error "Backup file not specified"
        return 1
    fi
    "$PROJECT_ROOT/docker-scripts/modules/backup-restore.sh" restore-db "$backup_file"
}
