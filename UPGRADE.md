# Upgrade manual

## Version 5.0.0: security release, December 2026

This release fixes serious security problems. Every operator should install it.

It also **removes spare copies of your node's private key from the dashboard database**. Nothing
uses them: the TA node signs with `TRUST_ANCHOR_PK` from its own `.env`. User keys and all other
data stay.

Choose one way:

| | [Move to a new server](#move-to-a-new-server) | [Upgrade in place](#upgrade-in-place) |
|---|---|---|
| Best for | Most installs, and any server that may have been attacked | A server you trust |
| Old server | Stopped but kept, so you can go back | Changed. Going back needs your backup |
| Outage | A few minutes | While images build or packages install |
| Result | Docker | The same kind of install as before |

**Bare metal or Ansible on Ubuntu 20.04:** move to a new server. The PHP version this
release needs is not available for 20.04.

You must upgrade the dashboard and the TA node together. Your partners can upgrade later:
KYC messages work between old and new installs.

## Move to a new server

This copies the database, keys, settings, uploaded files, Redis data and HTTPS certificates
from any kind of install into a new Docker install. Passwords, 2FA and API tokens keep working.

**Never run the old and the new signing node at the same time.** They hold the same key.

1. **Prepare the new server.** It needs Ubuntu 24.04, Docker, `git`, `jq`, about 50 GB of
   free disk, and ports 80, 443 and 30303 open. The old server keeps running.

   ```bash
   git clone https://github.com/ShyftNetwork/veriscope-v2.git && cd veriscope-v2
   ./docker-scripts/setup-docker.sh prepare-import <network> <host name>
   ```

   `<network>` is `veriscope_testnet`, `fed_testnet` or `fed_mainnet`. `<host name>` is the one
   your node uses now. Do not change the DNS yet.

2. **Wait until the chain is synced.** This can take a long time. Check it with:

   ```bash
   ./docker-scripts/setup-docker.sh chain-status
   ```

3. **Export on the old server.** Copy only the file `scripts/migrate-export.sh` to it, then:

   ```bash
   sudo ./migrate-export.sh export --dir /opt/veriscope --out /root
   ```

   `--dir` is the folder Veriscope is installed in. The script asks for a passphrase and writes
   one encrypted file. **It stops the dashboard and the signing node**, so the outage starts
   here. If the export fails, it starts them again.

4. **Import on the new server.** Copy the encrypted file over, then:

   ```bash
   ./docker-scripts/setup-docker.sh import veriscope-export-<date>.enc
   ```

   This also removes spare copies of your node's key and sets a new webhook secret. If it fails, fix the
   problem and run it again. If it lists keys as `KEEP`, see
   [step 3](#3-check-the-keys-that-were-kept).

5. **Switch.** Log in on the new server and check your trust anchor account. To open it before
   the DNS changes, add its address and your host name to the `hosts` file of your computer.
   Then point the DNS to the new server and run `./docker-scripts/setup-docker.sh obtain-ssl`.

6. **Clean up.** Delete the export file from both servers: it contains your private key. Do
   [step 5](#5-change-the-secrets), except the webhook secret. Keep the old server switched off
   until you are sure, then delete it.

**To go back**, run `docker compose stop` on the new server, then
`sudo ./migrate-export.sh resume --dir /opt/veriscope` on the old one, and point the DNS back.
Anything saved on the new server in the meantime is not copied back.

The export leaves out the chain data, and the log files, which can contain private keys.

## Upgrade in place

> **Until step 2 is finished, do not:**
>
> - run a setup or install option from the **old** scripts
> - run `php artisan encrypt:generate`, or any "regenerate encrypt secret" option
> - delete the Docker `app_data` volume
> - change `TRUST_ANCHOR_PK`
> - click **Load TA Account** in the dashboard
>
> Each of these can destroy a key, or make it impossible to read the stored ones.

Do not send new attestations shortly before you start. Those still waiting in the queue fail
and have to be sent again.

### 1. Back up

Keep the backup **offline**. It contains secrets. **Losing `veriscope_ta_node/.env` means losing
your trust anchor account.**

**Docker**, from the repository folder, before `git pull`:

```bash
mkdir ../veriscope-backup
git rev-parse HEAD > ../veriscope-backup/commit
cp .env ../veriscope-backup/root.env
cp veriscope_ta_dashboard/.env ../veriscope-backup/dashboard.env
cp veriscope_ta_node/.env ../veriscope-backup/node.env
COMPOSE_FILE="$PWD/docker-compose.yml" ./docker-scripts/modules/backup-restore.sh backup-db
docker compose cp app:/var/www/html/storage ../veriscope-backup/storage
docker compose exec redis redis-cli SAVE
docker compose cp redis:/data ../veriscope-backup/redis

# Keep the old images: the old version can no longer be built from its source
docker tag $(docker inspect -f '{{.Image}}' veriscope-app) veriscope-old-app
docker tag $(docker inspect -f '{{.Image}}' veriscope-ta-node) veriscope-old-ta-node
```

Check that there is a new database backup in `docker-scripts/backups/`, and copy it too.

**Bare metal and Ansible:** copy `veriscope_ta_node/.env`, `veriscope_ta_dashboard/.env`, the
folder `veriscope_ta_dashboard/storage`, and the database:

```bash
sudo -u postgres pg_dump trustanchor | gzip > trustanchor-before-upgrade.sql.gz
```

If `DB_HOST` or `DB_DATABASE` in the dashboard's `.env` is different, back up that database
instead. For a database service such as RDS, take a snapshot there.

### 2. Install the new code

Follow the part for your install. If `git pull` stops, see [below](#if-git-pull-stops).

#### Docker

```bash
git pull
./docker-scripts/setup-docker.sh upgrade
```

This also upgrades PostgreSQL, Redis and Nethermind, and keeps your settings and data. If it
stops with an error, fix the problem and run it again.

Do not use `docker compose build` and `up` instead. That keeps running the old dashboard code.

#### Bare metal

First check that `git remote -v` shows `ShyftNetwork/veriscope-v2`. If not, run
`git remote set-url origin https://github.com/ShyftNetwork/veriscope-v2.git`.

Run everything below as root. Replace `serviceuser` with the user your services run as
(`systemctl show -p User ta`).

**1. Get the new code, and upgrade PHP and Node.js.** `fix_apt_sources` turns off the nginx
package source that no longer exists and updates the Redis key. Without it, `apt-get update` fails
on older servers.

```bash
cd /opt/veriscope
RUN_AS=serviceuser
sudo -u $RUN_AS git pull
```

```bash
scripts/setup-vasp.sh fix_apt_sources upgrade_php
apt-get install --only-upgrade nodejs
php -v
node -v
```

PHP must be 8.4.27 or later and Node.js 22.23.4 or later. If not, stop here.

**2. Upgrade Veriscope.** Copy the whole block. It stops at the first error and says so.

```bash
RUN_AS=serviceuser
(
set -e
systemctl stop ta ta-wss ta-schedule horizon ta-node-1 || true

cd /opt/veriscope/veriscope_ta_node
sudo -u $RUN_AS npm ci --legacy-peer-deps

cd /opt/veriscope/veriscope_ta_dashboard
sudo -u $RUN_AS composer install --no-dev
sudo -u $RUN_AS npm ci --legacy-peer-deps
sudo -u $RUN_AS npm run prod
sudo -u $RUN_AS php artisan migrate --force
sudo -u $RUN_AS php artisan keys:purge --force    # spare copies of the node's key
sudo -u $RUN_AS php artisan optimize:clear

# File permissions, and services that start again by themselves
/opt/veriscope/scripts/setup-vasp.sh update_service_files

systemctl restart ta ta-wss ta-schedule horizon ta-node-1
)
if [ $? = 0 ]; then echo "UPGRADE COMPLETE"; else echo "STOPPED: fix the error above, then run this block again"; fi
```

**3. Upgrade Nethermind.** This keeps the chain data and your `config.cfg`. It replaces
`static-nodes.json` with the list of this release.

```bash
scripts/setup-vasp.sh install_or_update_nethermind
```

**4. Renew the HTTPS certificate automatically**, unless you already do that another way:

```bash
scripts/setup-vasp.sh setup_auto_renewal
```

The menu numbers in `scripts/setup-vasp.sh` changed, so read the menu before you choose.

#### Ansible

On the machine you run Ansible from, in the main folder of this repository:

1. Run `git pull`.
2. If you added your own files to `infra-v2`, such as an inventory, credentials or Terraform
   settings, move them to the same place in `infra`. There is only one folder now.
3. Delete the saved webhook secret of each host. The old one could be guessed:

   ```bash
   rm -f infra-v2/configure/playbooks/credentials/webhook-client-secret/<host>
   rm -f infra/configure/playbooks/credentials/webhook-client-secret/<host>
   ```

4. Set `veriscope_version` in `infra/configure/vars/upgrade-veriscope-vars.yaml` to this release.
5. Run the upgrade, also from the main folder. Started from another folder, it stops the
   services and then fails:

   ```bash
   ansible-playbook -i infra/configure/inventory/<nodes>.yaml \
     -e @infra/configure/vars/upgrade-veriscope-vars.yaml \
     infra/configure/playbooks/upgrade-veriscope.yaml
   ```

It downloads `ShyftNetwork/veriscope-v2`. To use your own copy, add `-e repo_url=<address>`.

6. Upgrade PHP and Nethermind the same way, with `upgrade-php.yaml` and `upgrade-nethermind.yaml`.
   The second one keeps the chain data. It writes `/opt/nm/config.cfg` again, so copy that file
   first if you changed it by hand. Do not use this playbook from an older release: it deletes the
   chain.

#### If `git pull` stops

It names the files you changed, often `static-nodes.json`. For each of them: copy it to
another folder, run `git checkout -- <file>`, and pull again. Do not use `git stash` or
`git reset --hard`: they also undo your changes to the tracked `.env` files.

### 3. Check the keys that were kept

Step 2 already erased what is safe to lose: spare copies of your node's key, published test keys
and empty values. It lists every other stored key as `KEEP` and leaves it in the database.

- **`user or wallet key`:** nothing to do. These keys stay in the database. They may be the only
  copy, and old KYC data cannot be read without them.
- **`NOT in the TA node .env`** or **`cannot be decrypted`:** an old trust anchor key that your node
  does not use. It also stays until you decide.
- **No `KEEP` lines:** you are done.

To see the list again, run this. It changes nothing and never prints a key. In Docker, put
`docker compose exec app` in front. On bare metal and Ansible, run it in
`/opt/veriscope/veriscope_ta_dashboard` as the service user.

```bash
php artisan keys:purge
```

If it says `No TRUST_ANCHOR_PK found`, it could not read the TA node's `.env`. Run
`php artisan keys:purge --force` as a user that can, or add `--node-env=/path/to/.env`.

**Optional: erase kept keys.** This cannot be undone. Only do it if you saved the keys somewhere
else, or are sure that nobody needs them:

```bash
php artisan keys:purge --force --unmatched    # old trust anchor keys
php artisan keys:purge --force --user-keys    # user and wallet keys
```

### 4. Close the internal ports (bare metal and Ansible)

Docker users can skip this step. Run the commands as root on each server.

**TA node (port 8080):**

```bash
mkdir -p /etc/systemd/system/ta-node-1.service.d
printf '[Service]\nEnvironment=HTTP_API_HOST=127.0.0.1\n' > /etc/systemd/system/ta-node-1.service.d/bind.conf
systemctl daemon-reload
systemctl restart ta-node-1
```

**Nethermind (port 8545).** With Ansible, `upgrade-nethermind.yaml` does this for you. If your
servers reach each other through NAT, first set `private_ip` for each `web` host to the address
Nethermind sees.

To do it by hand, edit the `JsonRpc` section of `/opt/nm/config.cfg`:

- Remove `"Personal"` from `EnabledModules`.
- If Nethermind runs on the same server as the dashboard, set `"Host": "127.0.0.1"`. If not,
  leave `Host` alone and let the firewall allow port 8545 only from the dashboard server.

Then restart it, and make it start after a reboot, which earlier versions did not:

```bash
systemctl restart nethermind
systemctl enable nethermind
```

**Redis signing key.** Redis
[replaced the key](https://redis.io/docs/latest/operate/oss_and_stack/install/install-stack/apt/#signing-key-change)
for its Ubuntu packages because the old one was stolen. `apt update` fails until you run:

```bash
/opt/veriscope/scripts/update-redis-key.sh
apt-get update
```

### 5. Change the secrets

Older versions could leak all of these. Finish step 3 first.

**Webhook secret.** Ansible already changed it in step 2.

```bash
# Docker
./docker-scripts/setup-docker.sh regenerate-webhook-secret

# Bare metal
sudo scripts/setup-vasp.sh regenerate_webhook_secret
sudo systemctl restart ta ta-wss ta-schedule horizon ta-node-1
```

**API tokens.** This cancels every existing token:

```bash
# Docker
docker compose exec -u serviceuser app php artisan passport:keys --force
docker compose restart app

# Bare metal and Ansible, as the service user in veriscope_ta_dashboard
php artisan passport:keys --force
```

Create new tokens in the dashboard and update every system that calls the API.

**Passwords and 2FA.** Every dashboard user should set a new password and turn 2FA on. If it was
already on, turn it off and on again to get a new secret.

**Unknown accounts.** Older versions let anyone register. Open the database with
`docker compose exec postgres psql -U trustanchor trustanchor`, or on bare metal
`sudo -u postgres psql trustanchor`, and look for users you do not recognise:

```sql
SELECT id, email, created_at FROM users ORDER BY id;
```

**Trust anchor key.** Treat it as exposed. **Contact Shyft before changing it:** a new key means
a new address, which has to be verified on chain and needs its `API_URL` published again. Check
that the `API_URL` published for your address now is really yours.

### 6. Delete old logs and backups

Older logs, images and backups can contain private keys. If you think your node was attacked,
save a copy of the logs offline as evidence first. Then delete:

- `veriscope_ta_dashboard/storage/logs/` and `veriscope_ta_node/logs/`
- systemd logs on bare metal, or container logs in Docker
- saved output of earlier Ansible runs, including CI job logs
- copies in any log service you forward these to
- database backups made before the upgrade, or keep them encrypted and offline. In Docker they are in
  `docker-scripts/backups/` and `backups/postgres12-migration-*.sql`

**Restoring an old backup brings the keys back.** Run
`php artisan keys:purge --force` after any restore.

In Docker, once step 7 passes and you no longer need to go back, also delete the old images, any
copies you pushed to a registry, and the old PostgreSQL 12 volume. Do not remove the volume ending in `postgres17_data`:

```bash
docker rmi veriscope-old-app veriscope-old-ta-node
docker image prune

docker volume ls | grep postgres_data
docker volume rm <project>_postgres_data
```

### 7. Check the result

1. The signing API must refuse a request without a token. This should print `401`:

   ```bash
   # Docker
   docker compose exec app curl -s -o /dev/null -w '%{http_code}\n' 'http://ta-node:8080/ta-get-balance?user_id=1&account=noSelect'

   # Bare metal and Ansible
   curl -s -o /dev/null -w '%{http_code}\n' 'http://127.0.0.1:8080/ta-get-balance?user_id=1&account=noSelect'
   ```

2. Run `php artisan keys:purge` as in step 3. It should print `would erase 0` for all three
   tables.
3. Log in, enter your 2FA code, and check that your trust anchor account shows its balance.

## What behaves differently

**You may have to change something:**

- Your own scripts that call the TA node directly (port 8080) stop working. Use the dashboard
  API instead.
- `WEBHOOK_CLIENT_SECRET` must be the same in both `.env` files. The TA node does not start
  without it.
- Public registration is closed. Create accounts with `php artisan createuser:admin`.
- KYC messages are no longer sent to partners whose `API_URL` points to a private address or
  redirects to another address.
- `/kyc-template` accepts up to 120 requests a minute from each address.
- `GET /api/v1/server/systemchecks` shows only pass or fail without an API token.
- These API calls now need the token of an admin: `upload_addresses` (sending and deleting),
  `rescan_attestations`, `refresh_event_sync`, `edit-latest-block-event` and
  `delete_sandbox_templates`. Others get 403.
- The list of analytics providers in the API no longer contains their keys.
- API calls with a user number in the address work only for the user of the token.
- `retry_kyc_template` now sends every kind of failed KYC message again.
- In Docker, `full-install` on a server with an install asks before it deletes anything.
- The setup scripts no longer print private keys. Back up `veriscope_ta_node/.env` yourself.
- `install-veriscope.yaml` stops if Veriscope is already installed. To start over and lose the
  keys, add `-e allow_reinstall=true`.

**For your users:**

- 2FA protects the whole dashboard. After 5 wrong codes, wait 5 minutes. Turning it off needs
  your password and a current code.
- Changing your email address needs your current password.
- Password reset links expire and work once. Links sent before the upgrade no longer work.
- API tokens of suspended users no longer work.

**Versions:** Laravel 12, PHP 8.4.27 or later, Node.js 22.23.4 or later,
Nethermind 1.39.3. Terraform creates new servers
with Ubuntu 24.04 and does not replace existing ones. nginx now comes from Ubuntu, because the
`ondrej/nginx` source no longer exists.

## Going back after an upgrade in place

The old version still has the security problems, so do not leave it reachable from the
internet. Anything saved in the database after the upgrade is lost.

**Docker.** This needs the backup and old images from step 1, and the PostgreSQL 12 volume that
step 6 removes. Check that `../veriscope-backup` is complete first: **this deletes the current
dashboard, Redis and PostgreSQL 17 volumes.** Replace `<project>` with the prefix shown by
`docker volume ls`, usually `veriscope`.

```bash
docker compose down
git checkout $(cat ../veriscope-backup/commit)
cp ../veriscope-backup/root.env .env
cp ../veriscope-backup/dashboard.env veriscope_ta_dashboard/.env
cp ../veriscope-backup/node.env veriscope_ta_node/.env
docker tag veriscope-old-app <project>-app
docker tag veriscope-old-ta-node <project>-ta-node

docker volume rm <project>_app_data <project>_redis_data <project>_postgres17_data
docker compose create
docker compose cp ../veriscope-backup/storage/. app:/var/www/html/storage
docker compose cp ../veriscope-backup/redis/. redis:/data
docker compose up -d
docker compose exec app chown -R serviceuser:1000 storage
```

**Bare metal and Ansible.** Restore the code, the database, `storage` and both `.env` files from
step 1 together. This has not been tested.
