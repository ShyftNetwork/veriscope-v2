#!/bin/bash
# Veriscope Bare-Metal Scripts - Helper Functions Module
# Core utility functions for logging, text processing, and common operations

# Colors for output
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

# ============================================================================
# LOGGING FUNCTIONS
# ============================================================================

echo_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

echo_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

echo_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# ============================================================================
# TEXT PROCESSING
# ============================================================================

# In-place sed for Linux
# Note: This is Linux-only. Use sed -i for in-place file editing.
portable_sed() {
    local sed_expression="$1"
    local file="$2"
    sed -i "$sed_expression" "$file"
}

# ============================================================================
# SECRET GENERATION
# ============================================================================

# Generate cryptographically secure random string
generate_secret() {
    local length=${1:-32}
    openssl rand -hex $length 2>/dev/null || xxd -l $length -p /dev/urandom | tr -d '\n'
}

# Generate password with pwgen
generate_password() {
    local length=${1:-20}
    pwgen -s $length 1
}

# Returns 0 if $1 >= $2 (dotted version compare, e.g. php_version_ge 8.4.27 8.4.16)
php_version_ge() {
	[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]
}

# ----------------------------------------------------------------------------
# Redis helpers
# ----------------------------------------------------------------------------
# Redis 8 is installed with requirepass. The password lives in the dashboard
# .env (REDIS_PASSWORD) and the TA node .env (inside REDIS_URI). redis-cli
# honours REDISCLI_AUTH, so export it once and every redis-cli call just works.
load_redis_auth() {
	local env_file="${INSTALL_ROOT:-/opt/veriscope}/veriscope_ta_dashboard/.env"
	if [ -z "$REDISCLI_AUTH" ] && [ -f "$env_file" ]; then
		local pw
		pw=$(grep -E '^REDIS_PASSWORD=' "$env_file" | head -n1 | cut -d= -f2- | tr -d '"'"'"'')
		if [ -n "$pw" ] && [ "$pw" != "null" ]; then
			export REDISCLI_AUTH="$pw"
		fi
	fi
}

redis_cli() {
	load_redis_auth
	redis-cli "$@"
}

# ppa:ondrej/nginx was removed from Launchpad. A server that still lists it gets an error
# from every apt update, so set the entry aside (apt ignores *.disabled).
fix_apt_sources() {
	local file
	for file in $(grep -ls 'ondrej/nginx' /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null); do
		echo_info "Disabling the removed nginx source $file"
		mv "$file" "$file.disabled"
	done
	# Redis revoked its old signing key in December 2026
	bash "$INSTALL_ROOT/scripts/update-redis-key.sh"
}

# Generic dotted version compare (alias of php_version_ge, kept for readability)
version_ge() { php_version_ge "$1" "$2"; }
