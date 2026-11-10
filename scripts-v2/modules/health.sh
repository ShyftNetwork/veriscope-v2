#!/bin/bash
# Veriscope Bare-Metal Scripts - Health and Monitoring Module
# Health checks and system monitoring for bare-metal deployments

# Source required modules
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/helpers.sh"

# ============================================================================
# HEALTH CHECK
# ============================================================================

health_check() {
    echo_info "Running comprehensive health check..."
    echo ""

    local all_healthy=true

    # 1. SystemD Services Status
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "1. SystemD Services Status"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    local services=("nethermind" "ta" "ta-wss" "ta-schedule" "ta-node-1" "nginx" "postgresql" "redis-server" "horizon")
    local service_names=("Nethermind" "Laravel Queue" "Laravel WebSocket" "Laravel Scheduler" "TA Node" "Nginx" "PostgreSQL" "Redis" "Laravel Horizon")

    for i in "${!services[@]}"; do
        local service="${services[$i]}"
        local name="${service_names[$i]}"

        if systemctl is-active --quiet "$service" 2>/dev/null; then
            echo_info "✓ $name is running"
        else
            echo_error "✗ $name is not running"
            all_healthy=false
        fi
    done
    echo ""

    # 2. Service Health
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "2. Service Health"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    # PostgreSQL
    if su postgres -c "psql -U trustanchor -d trustanchor -c 'SELECT 1'" >/dev/null 2>&1; then
        echo_info "✓ PostgreSQL is accepting connections"
    else
        echo_error "✗ PostgreSQL is not ready"
        all_healthy=false
    fi

    # Redis
    if redis_cli ping 2>/dev/null | grep -q "PONG"; then
        local redis_ver
        redis_ver=$(redis-server --version 2>/dev/null | sed -E 's/.*v=([0-9.]+).*/\1/')
        echo_info "✓ Redis is responding (${redis_ver:-unknown})"
        if [ -n "$redis_ver" ] && ! version_ge "$redis_ver" "${REDIS_MIN_VERSION:-8.2.6}"; then
            echo_warn "⚠ Redis ${redis_ver} is below ${REDIS_MIN_VERSION:-8.2.6} (May 2026 RESTORE/RedisBloom RCE CVEs). Run: sudo scripts-v2/setup-vasp.sh install_redis"
            all_healthy=false
        fi
        if [ -z "$REDISCLI_AUTH" ]; then
            echo_warn "⚠ Redis accepts unauthenticated connections (no REDIS_PASSWORD in dashboard .env). Run: sudo scripts-v2/setup-vasp.sh install_redis"
        fi

        # Check bloom filter module
        if redis_cli MODULE LIST 2>/dev/null | grep -q '"bf"'; then
            echo_info "✓ Bloom filter module is loaded"
        else
            echo_warn "⚠ Bloom filter module not detected"
        fi
    else
        echo_error "✗ Redis is not responding"
        all_healthy=false
    fi

    # Laravel
    if php -v >/dev/null 2>&1; then
        local php_ver
        php_ver=$(php -r 'echo PHP_VERSION;')
        echo_info "✓ PHP is functional (${php_ver})"
        if ! php_version_ge "$php_ver" "${PHP_MIN_VERSION:-8.4.27}"; then
            echo_warn "⚠ PHP ${php_ver} is below ${PHP_MIN_VERSION:-8.4.27} (php2shell CVE-2026-109618/109619). Run: sudo scripts-v2/setup-vasp.sh upgrade_php"
        fi
    else
        echo_error "✗ PHP is not functional"
        all_healthy=false
    fi

    # Kernel (CVE-2026-46300 Fragnesia, local root; chained with php2shell)
    case "$(kernel_fragnesia_status 2>/dev/null)" in
        ok)         echo_info "✓ Kernel $(uname -r) contains the CVE-2026-46300 fix" ;;
        vulnerable) echo_warn "⚠ Kernel $(uname -r) is below the CVE-2026-46300 (Fragnesia) fix. Run: sudo scripts-v2/setup-vasp.sh upgrade_system" ;;
        *)          echo_warn "⚠ Kernel $(uname -r): unknown series, cannot verify CVE-2026-46300 fix" ;;
    esac
    case "$(kernel_tcp_uaf_status 2>/dev/null)" in
        ok)         echo_info "✓ Kernel $(uname -r) contains the CVE-2026-98432 (TCP UAF) fix" ;;
        vulnerable) echo_warn "⚠ Kernel $(uname -r) lacks the CVE-2026-98432 (TCP UAF) fix. Run: sudo KERNEL_FROM_PROPOSED=yes scripts-v2/setup-vasp.sh upgrade_system" ;;
        *)          echo_warn "⚠ Kernel $(uname -r): unknown series, cannot verify CVE-2026-98432 fix" ;;
    esac
    if [ -f /var/run/reboot-required ]; then
        echo_warn "⚠ Reboot required (pending kernel/security update)"
    fi
    if [ "$(sysctl -n net.mptcp.enabled 2>/dev/null)" = "1" ]; then
        echo_warn "⚠ MPTCP is enabled; CVE-2026-98432 mitigation not applied. Run: sudo scripts-v2/setup-vasp.sh upgrade_system"
    fi

    # Node.js
    if node --version >/dev/null 2>&1; then
        local node_ver
        node_ver=$(node --version | sed 's/^v//')
        echo_info "✓ Node.js is functional (v${node_ver})"
        if ! version_ge "$node_ver" "${NODE_MIN_VERSION:-22.23.4}"; then
            echo_warn "⚠ Node.js v${node_ver} is below ${NODE_MIN_VERSION:-22.23.4} (Oct 2026 Brotli RCE, CVE-2026-111497). Run: sudo scripts-v2/setup-vasp.sh upgrade_system"
        fi
    else
        echo_error "✗ Node.js is not functional"
        all_healthy=false
    fi

    # Nginx
    if nginx -t >/dev/null 2>&1; then
        echo_info "✓ Nginx configuration is valid"
    else
        echo_error "✗ Nginx configuration has errors"
        all_healthy=false
    fi
    echo ""

    # 3. Network Connectivity
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "3. Network Connectivity"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    # Test database connection from Laravel
    pushd >/dev/null $INSTALL_ROOT/veriscope_ta_dashboard
    if su $SERVICE_USER -c "php artisan db:show" >/dev/null 2>&1; then
        echo_info "✓ Laravel can connect to database"
    else
        echo_error "✗ Laravel cannot connect to database"
        all_healthy=false
    fi
    popd >/dev/null

    # Test Nethermind RPC
    if curl -s -X POST -H "Content-Type: application/json" --data '{"jsonrpc":"2.0","method":"web3_clientVersion","params":[],"id":1}' http://localhost:8545 2>/dev/null | grep -q "result"; then
        echo_info "✓ Nethermind RPC is responding"
    else
        echo_error "✗ Nethermind RPC is not responding"
        all_healthy=false
    fi
    echo ""

    # 4. Disk Space
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "4. Disk Space"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    local free_space=$(df -BG / | tail -1 | awk '{print $4}' | sed 's/G//')
    if [ "$free_space" -gt 10 ]; then
        echo_info "✓ Disk space: ${free_space}GB free"
    else
        echo_warn "⚠ Low disk space: ${free_space}GB free (recommend at least 10GB)"
        all_healthy=false
    fi
    echo ""

    # 5. SSL Certificates
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "5. SSL Certificates"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    local cert_file="/etc/letsencrypt/live/$VERISCOPE_SERVICE_HOST/fullchain.pem"
    if [ -f "$cert_file" ]; then
        local expiry=$(openssl x509 -enddate -noout -in "$cert_file" 2>/dev/null | cut -d= -f2)
        local expiry_epoch=$(date -d "$expiry" +%s 2>/dev/null || echo 0)
        local now_epoch=$(date +%s)
        local days_until_expiry=$(( ($expiry_epoch - $now_epoch) / 86400 ))

        if [ $days_until_expiry -gt 30 ]; then
            echo_info "✓ SSL certificate valid (expires in $days_until_expiry days)"
        elif [ $days_until_expiry -gt 0 ]; then
            echo_warn "⚠ SSL certificate expires soon ($days_until_expiry days)"
        else
            echo_error "✗ SSL certificate has expired"
            all_healthy=false
        fi
    else
        echo_warn "⚠ SSL certificate not found"
    fi
    echo ""

    # Summary
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [ "$all_healthy" = true ]; then
        echo_info "Health check: ALL SYSTEMS HEALTHY ✓"
    else
        echo_error "Health check: ISSUES DETECTED ✗"
    fi
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    if [ "$all_healthy" = true ]; then
        return 0
    else
        return 1
    fi
}
