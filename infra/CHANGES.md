# Infrastructure v2 Changes

> **December 2026:** there is one folder again. `infra-v2/` was renamed to `infra/` and
> the original `infra/` was removed. The text below compares those two older folders.

This document outlines the key improvements and updates in `infra-v2/` compared to the original `infra/` directory.

## Summary

The `infra-v2/` directory contains updated Ansible playbooks, CloudFormation templates, and configuration files with:
- **Redis Stack Server** with built-in RedisBloom (replacing manual compilation)
- **Nethermind 1.25.4** (upgraded from 1.15.0)
- **Version locking** for reproducible deployments
- **Deprecated outdated playbooks** with clear documentation

## Key Changes

### 1. Redis Stack Server (7.2.0-v9)

**File**: `configure/playbooks/install-redis.yaml`

- **Changed from**: `redis-server` (basic Redis installation)
- **Changed to**: `redis-stack-server` version `7.2.0-v9`
- **Benefits**:
  - Built-in RedisBloom module (no manual compilation required)
  - Additional modules included: RedisJSON, RedisSearch, RedisProbabilistic
  - Simplified installation and maintenance
  - Version-locked for consistency with docker compose deployments
  - Automatic fallback to latest if specific version unavailable

**Implementation details**:
- Adds Redis Stack repository with GPG key
- Installs specific version with fallback mechanism
- Verifies RedisBloom module is loaded
- Updates service name to `redis-stack-server`

### 2. Deprecated RedisBloom Manual Compilation

**File**: `configure/playbooks/install-bloom-filter.yaml`

- **Status**: DEPRECATED (kept for reference only)
- **Reason**: Redis Stack Server includes RedisBloom by default
- **Replacement**: Use `install-redis.yaml` instead
- **Note**: File includes clear deprecation notice explaining the change

### 3. Nethermind Version Update

**File**: `configure/inventory/group_vars/all.yaml`

- **Changed from**: `target_nethermind_version: 1.15.0`
- **Changed to**: `target_nethermind_version: 1.25.4`
- **Benefits**:
  - Latest stable Nethermind release
  - Improved performance and bug fixes
  - Consistent with docker compose and scripts-v2 deployments

### 4. Nethermind v1.25.4 Configuration Template

**Directory**: `configure/playbooks/templates/nm-config/v1.25.4/`

- **Created**: New config template directory for Nethermind v1.25.4
- **Based on**: v1.15.0 configuration (compatible settings)
- **Contains**: `config.cfg.j2` Jinja2 template for Nethermind configuration

### 5. PHP Upgrade Playbook

**File**: `configure/playbooks/upgrade-php.yaml` (also added to `infra/`)

- Upgrades all `php8.4-*` packages on `web` hosts to the latest build from the
  `ondrej/php` PPA, asserts the result is at least `php_min_version`
  (default `8.4.27`), then restarts php-fpm and the web services.
- Added for the October 2026 "php2shell" advisory (CVE-2026-109618,
  CVE-2026-109619: pre-auth RCE in PHP core, fixed in 8.4.27). Re-run for any
  future PHP point release.
- Usage: `ansible-playbook -i inventory/<nodes>.yaml playbooks/upgrade-php.yaml`
  Override the floor with `-e php_min_version=8.4.28` when a newer fix ships.

### 6. System / Kernel Upgrade Playbook

**File**: `configure/playbooks/upgrade-system.yaml` (also added to `infra/`)

- Runs `apt dist-upgrade` on all hosts (web and nethermind), writes the
  interim sysctl mitigation for CVE-2026-98432 (remote TCP use-after-free,
  no Ubuntu kernel available yet) to `/etc/sysctl.d/99-cve-2026-98432.conf`,
  reboots when `/var/run/reboot-required` exists, then asserts the running
  kernel is at or above the CVE-2026-46300 ("Fragnesia", local root, in CISA
  KEV and chained with php2shell) fix for its series.
- Kernel floors live in the `kernel_min_abi` var; bump them as new advisories
  land. Unknown series only warn.
- Usage: `ansible-playbook -i inventory/<nodes>.yaml playbooks/upgrade-system.yaml`
  Flags: `-e system_reboot=false` (never reboot; kernel floor becomes a
  warning), `-e apply_tcp_mitigation=false`, `-l web` to limit hosts.
- `-e kernel_from_proposed=true` installs the CVE-2026-98432 kernel from
  Ubuntu's `-proposed` pocket (jammy 5.15.0-203, noble 6.8.0-149, resolute
  7.0.0-43). Only the kernel meta package is pulled from `-proposed`; the pocket
  is pinned to priority 100 in `/etc/apt/preferences.d/veriscope-proposed-kernel`
  so nothing else drifts. The running kernel is then asserted against
  `kernel_tcp_fix_abi`. Without the flag that check is a warning. Remove the
  two `veriscope-proposed-kernel` apt files once Ubuntu promotes the fix, and
  fold `kernel_tcp_fix_abi` into `kernel_min_abi`.
- Run `upgrade-php.yaml` as well; patching only one side leaves the
  php2shell -> Fragnesia chain half open.

### 7. Redis 8 (replaces Redis Stack) and Redis authentication

**Files**: `configure/playbooks/install-redis.yaml` (both trees), `inventory/group_vars/all.yaml`,
`scripts-v2/modules/services.sh`, `docker-compose.yml`, `docker-scripts/modules/database.sh`

- Redis Stack 7.2 is end of life and has no fix for the May 2026 RESTORE and
  RedisBloom remote code execution advisories (CVE-2026-23479, 25243, 25588,
  25589, 23631). Redis Open Source 8 ships the bloom, JSON, search and
  time-series modules inside `redis-server`, fixed from 8.2.6 / 8.4.3 / 8.6.3.
- Bare metal and Ansible install the `redis` package from packages.redis.io
  (service `redis-server`, config `/etc/redis/redis.conf`), bind to localhost,
  enable protected mode and set `requirepass`. The password is written to the
  dashboard `.env` (`REDIS_PASSWORD`) and the TA node `.env` (`REDIS_URI`).
  An existing Redis Stack install is migrated: its `dump.rdb` is backed up to
  `/root/` and loaded by Redis 8.
- Docker uses `redis:8.2.11` with `--requirepass`; `gen-postgres` (or the new
  `gen-redis`) generates and propagates the password. `REDISCLI_AUTH` is set in
  the container so `redis-cli` keeps working for health checks and backups.
- `veriscope_web_prereq_services` is `redis-server` again. The legacy `infra/`
  bloom-filter playbook now exits early when `bf` is already built in.
- Health checks warn when Redis is below 8.2.6 or has no password.

### 8. TLS hardening, nginx, PostgreSQL 17 and Node pins

- Nginx configs (`scripts-v2/modules/nginx.sh`, `templates/ta-dashboard.conf.j2`
  in both trees) now allow only TLS 1.2 and 1.3 with a modern cipher list and
  send HSTS. TLS 1.0 and 1.1 were previously enabled.
- Docker: `nginx:1.30.6-alpine` (26 nginx advisories in 2026, one exploited),
  `postgres:17.11-alpine` on a new `postgres17_data` volume (PostgreSQL 12 is
  end of life), and `node:22.23.4-alpine` for the TA node (Oct 2026 Brotli RCE
  CVE-2026-111497). `./docker-scripts/setup-docker.sh migrate-postgres` dumps the
  legacy 12 volume with a matching image and restores into 17; the old volume
  is kept for rollback.
- Bare-metal health check warns when Node.js is below 22.23.4; the NodeSource
  package is upgraded by `upgrade-system.yaml` / `upgrade_system`.

### 9. Nethermind 1.39.3, TA node dependency migration, certbot

- **Nethermind 1.25.4 -> 1.39.3** (`target_nethermind_version`, new template
  `templates/nm-config/v1.39.3/config.cfg.j2`, `scripts-v2/setup-vasp.sh`,
  `docker-compose.yml`). 1.39.3 is flagged mandatory by Nethermind. Existing
  nodes keep their hash-scheme state DB; no resync is required. Three config
  keys moved and must be migrated or a sealer silently stops sealing:
  `Init.IsMining` -> `Mining.Enabled`, `Init.StoreReceipts` ->
  `Receipt.StoreReceipts`, `Pruning.Enabled` -> `Pruning.Mode`. Bare metal does
  this automatically in `migrate_nethermind_config` (jq, backup kept as
  `config.cfg.pre-1.39.bak`); Ansible re-renders the new template. The
  `upgrade-nethermind.yaml` S3 snapshot lookup now uses the `v1.39.3/` key and
  falls back to a resync if no snapshot was uploaded. 2.x is not adopted: it
  defaults to the flat DB and has not been validated on the Shyft AuRa chain.
- **TA node (`veriscope_ta_node`)**: ethers 5 -> 6, web3 1.x and
  `@0xhamachi/ethereum-events` replaced by an in-house ethers poller
  (`lib/ethereum-events.js`), eth-crypto and ethereumjs-util replaced by ethers
  signing primitives, express-jwt 6 -> 8, bull-arena 2 -> 4, axios/express/
  underscore patched. Unused `@ethereumjs/devp2p`, `secp256k1`, `crypto-js`
  removed. `package-lock.json` regenerated; `npm audit` drops from 8 critical /
  26 high to 2 moderate (uuid via bull, no upstream fix). Wire compatibility
  was verified by diffing 18 golden outputs (document encoding v2/v3,
  signatures, public keys, byte helpers) between the old and new code.
- **certbot** Docker image v2.11.0 -> v5.9.0.

### 10. Lock files and dependency audit CI

- `veriscope_ta_dashboard/composer.lock`, `veriscope_ta_dashboard/package-lock.json`
  and `veriscope_ta_node/package-lock.json` are no longer gitignored and are now
  generated and present, so deployments install exactly what was audited and
  `composer audit` / `npm audit` reflect reality.
- New workflow `.github/workflows/security-audit.yml` runs `composer audit
  --locked` (dashboard), `npm audit --omit=dev --audit-level=high` (TA node) and
  an audit of the dashboard frontend on manifest/lock changes and weekly. The
  composer job is expected to fail until the Laravel 12 upgrade lands (Laravel
  11 advisories have no 11.x fix); it is there to stop new advisories slipping
  in, not to assert the current state is clean.
- Dashboard frontend: axios 1.13 -> 1.21, lodash 4.17.21 -> 4.18.1 and the
  semver-compatible `npm audit fix` set applied with `--legacy-peer-deps`
  (mocha-webpack 1.x pins mocha <=5 while the project uses mocha 9, which blocks
  the plain command). webpack is pinned to 5.102.1: laravel-mix 6 (the last
  Mix line) requires `webpack/lib/SizeFormatHelpers`, which newer webpack 5.1xx
  removed, so `npm run production` breaks on anything newer. Verified with a
  full `npm ci` and production build. What remains is in the Mix / webpack
  tooling and the Vue 2 runtime set and needs the Mix-to-Vite and Vue upgrade.

### 11. Service Name Updates

**File**: `configure/inventory/group_vars/all.yaml`

- **Changed**: `veriscope_web_prereq_services`
  - **From**: `[ nginx, redis-server ]`
  - **To**: `[ nginx, redis-stack-server ]`
- **Impact**: Service management playbooks now reference correct systemd service

## Migration Guide

### From infra/ to infra-v2/

1. **Redis Migration**:
   - Old Redis installations will continue to work
   - For new deployments, use `install-redis.yaml` (installs Redis Stack)
   - For existing deployments, backup data before migrating to Redis Stack
   - DO NOT run `install-bloom-filter.yaml` on new deployments

2. **Nethermind Upgrade**:
   - Use `upgrade-nethermind.yaml` playbook with `target_nethermind_version: 1.25.4`
   - Configuration template v1.25.4 is compatible with existing chainspecs
   - Backup Nethermind database before upgrading

3. **Variable Updates**:
   - Update inventory files to use `redis-stack-server` service name
   - Verify `target_nethermind_version` is set to desired version

## Version Compatibility

| Component | infra/ | infra-v2/ |
|-----------|--------|-----------|
| Redis | redis-server (latest) | redis-stack-server 7.2.0-v9 |
| RedisBloom | Manual compile v2.4.5 | Built-in (Redis Stack) |
| Nethermind | 1.15.0 | 1.25.4 |
| Config Templates | v1.12.4, v1.15.0 | v1.12.4, v1.15.0, v1.25.4 |

## Benefits of infra-v2/

1. **Simplified Deployment**: No manual RedisBloom compilation
2. **Version Consistency**: Matches docker-compose.yml and scripts-v2 versions
3. **Improved Reliability**: Version locking prevents unexpected updates
4. **Better Maintainability**: Clearer structure with deprecation notices
5. **Feature Parity**: Consistent versions across all deployment methods

## Files Modified

```
infra-v2/
├── CHANGES.md (new)
├── configure/
│   ├── inventory/group_vars/all.yaml (updated; redis-server)
│   └── playbooks/
│       ├── install-redis.yaml (rewritten)
│       ├── install-bloom-filter.yaml (deprecated)
│       ├── upgrade-php.yaml (new)
│       ├── upgrade-system.yaml (new)
│       ├── install-redis.yaml (rewritten for Redis 8 + requirepass)
│       ├── templates/nm-config/v1.39.3/config.cfg.j2 (new)
│       ├── templates/ta-dashboard.conf.j2 (TLS 1.2/1.3 only)
│       └── templates/nm-config/
│           └── v1.25.4/ (new)
│               └── config.cfg.j2
└── cloudformation/ (no changes needed)
```

## CloudFormation Templates

No changes were required for CloudFormation templates as they don't contain hard-coded version references for Redis or Nethermind. IAM policies and S3 configurations remain unchanged.

## Testing Recommendations

1. Test Redis Stack installation on a fresh Ubuntu/Debian system
2. Verify RedisBloom module functionality with `redis-cli MODULE LIST`
3. Test Nethermind 1.25.4 connectivity to existing chains
4. Validate service restarts and systemd integration
5. Confirm Ansible variable substitution in templates

## Support

For issues or questions about infra-v2:
- Review the original `infra/` directory for comparison
- Check Ansible playbook documentation
- Verify Redis Stack Server compatibility: https://redis.io/docs/stack/
- Verify Nethermind compatibility: https://docs.nethermind.io/

---

**Last Updated**: 2025-11-13
**Compatible With**: scripts-v2, docker-compose.yml (version-locked deployments)
