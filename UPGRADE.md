# Upgrade manual

## Security release, December 2026

This release fixes several serious security problems and **removes the private
key columns from the dashboard database**. Every operator should install it.

Trust anchor keys used to be copied into the dashboard database. Nothing uses
those copies: the TA node signs with `TRUST_ANCHOR_PK` from its own `.env`. The
columns `private_key` and `private_key_encrypt` are removed from
`trust_anchors`, `trust_anchor_users` and `crypto_wallet_addresses`. The tables
and all other data stay.

There are two ways to do it:

| | [Move to a new server](#move-to-a-new-server) | Upgrade in place (steps 1 to 7) |
|---|---|---|
| Best for | Most installs, and any server that may have been attacked | A small Docker install on a server you trust |
| Old server | Stopped, but nothing is deleted, so you can go back | Changed. Going back needs your backup |
| Outage | A few minutes, once the new server has synced | While images build or packages install |
| Result | Docker | The same kind of install as before |

**Bare metal or Ansible on Ubuntu 20.04:** the PHP version this release needs is no longer
available for it. Move to a new server.

In Docker, `./docker-scripts/setup-docker.sh` without a command looks at the server and
asks which way you want. On bare metal it is option `v` in the `setup-vasp.sh` menu. Both
are there once you have pulled this version. The steps below are the same ones, with the commands typed by hand.

## Move to a new server

This copies the database, all keys, settings, uploaded files, Redis data and HTTPS
certificates from a Docker, bare metal or Ansible install into a new Docker install.
Users keep their passwords and 2FA, and API tokens keep working.

**Never run the old and the new signing node at the same time.** They hold the same key.

1. **Prepare the new server.** Use Ubuntu 24.04 with Docker, `git` and `jq`, about 50 GB
   of free disk, and ports 80, 443 and 30303 open. The old server keeps running.

   ```bash
   git clone https://github.com/ShyftNetwork/veriscope-v2.git && cd veriscope-v2
   ./docker-scripts/setup-docker.sh prepare-import <network> <host name>
   ```

   The network is `veriscope_testnet`, `fed_testnet` or `fed_mainnet`. The host name is
   the one your node uses now. Do not change the DNS yet.

2. **Wait until the chain is synced.** This can take a long time. Check it with:

   ```bash
   ./docker-scripts/setup-docker.sh chain-status
   ```

3. **Export on the old server.** Copy `scripts/migrate-export.sh` from the new server to
   the old one. It is a single file and needs none of the new code.

   ```bash
   sudo ./migrate-export.sh export --dir /opt/veriscope --out /root
   ```

   `--dir` is the folder Veriscope is installed in. The script asks for a passphrase and
   writes one encrypted file. **It stops the dashboard and the signing node and leaves them
   stopped**, so the outage starts here. If it fails, it starts them again.

4. **Import on the new server.** Copy the file over, then:

   ```bash
   ./docker-scripts/setup-docker.sh import veriscope-export-<date>.enc
   ```

   It compares the row count of every table with the old server, updates the database,
   removes stored copies of private keys, sets a new webhook secret, and checks the
   signing node and the login page. If it fails, fix the problem and run it again.
   If it lists keys as `KEEP`, see [step 3](#3-remove-the-stored-private-keys).

5. **Switch.** Log in on the new server and check your trust anchor account. To open it
   before the DNS changes, add its address and your host name to the `hosts` file of your
   computer. Then point the DNS to the new server and run
   `./docker-scripts/setup-docker.sh obtain-ssl`, so the certificate renews there.

6. **Clean up.** Delete the export file from both servers: it contains your private key.
   Do [step 5](#5-change-the-secrets) except the webhook secret. Keep the old server switched
   off until you are sure, then delete it.

**To go back**, stop the new server with `docker compose stop`, then run
`sudo ./migrate-export.sh resume --dir /opt/veriscope` on the old one and point the DNS
back. Anything saved on the new server in the meantime is not copied back.

The export does not include log files, which can contain private keys, or the chain data,
which the new server syncs itself.

## Upgrade in place

Work through the steps in order:

1. [Back up](#1-back-up)
2. [Install the new code](#2-install-the-new-code)
3. [Remove the stored private keys](#3-remove-the-stored-private-keys)
4. [Close the internal ports](#4-close-the-internal-ports-bare-metal-and-ansible) (bare metal and Ansible)
5. [Change the secrets](#5-change-the-secrets)
6. [Delete old logs and backups](#6-delete-old-logs-and-backups)
7. [Check the result](#7-check-the-result)

> **Until step 3 is finished, do not:**
>
> - run any setup or install option from the **old** scripts. They replace your keys.
>   The new scripts keep the keys of an existing install.
> - run `php artisan encrypt:generate`, or any "regenerate encrypt secret" option
> - delete the Docker `app_data` volume
> - change `TRUST_ANCHOR_PK`
> - click **Load TA Account** in the dashboard. It deletes accounts that are not in the TA
>   node's `.env`, together with their stored keys
>
> Otherwise step 3 may no longer be able to match the stored keys to your node.

Your dashboard and your TA node must be upgraded together: an old one cannot talk
to a new one. Expect a short outage. Your partners do not have to upgrade at the
same time. KYC messages work between old and new installs.

### 1. Back up

Copy these somewhere **offline**. They contain secrets.

- `veriscope_ta_node/.env`, which holds your live trust anchor key. **Losing it
  means losing your trust anchor account.**
- `veriscope_ta_dashboard/.env`
- The dashboard's `storage` folder, which holds its encryption and login keys
- The database

Docker, from the repository folder:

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

Run these before `git pull`. The database backup is saved in `docker-scripts/backups/`.
Check that the new file is there before you go on.

Bare metal and Ansible:

```bash
sudo -u postgres pg_dump trustanchor | gzip > trustanchor-before-upgrade.sql.gz
```

This is for a database on the same server with the default name. Yours is in `DB_HOST`
and `DB_DATABASE` in `veriscope_ta_dashboard/.env`.

Also copy the dashboard's `storage` folder and both `.env` files.

If your database is on another server, such as RDS, take a snapshot there instead.

### 2. Install the new code

#### Docker

```bash
git pull
./docker-scripts/setup-docker.sh upgrade
```

If `git pull` stops, see [If `git pull` stops](#if-git-pull-stops).

This backs up the database, rebuilds the images, replaces the dashboard code and
runs the migrations. If they are still on the old versions, it also moves the
database from PostgreSQL 12 to 17 and Redis to version 8, and sets a Redis password
in your `.env` files. Your other settings and the dashboard's `storage` folder are
kept. If it stops with an error, fix the problem and run it again.

Do not use `docker compose build` and `up` on their own. The dashboard code lives in
the `app_data` volume, so a rebuild alone keeps running the old version.

#### If `git pull` stops

It names the files you changed, often `static-nodes.json`. For each of them: copy it to
another folder, run `git checkout -- <file>`, and pull again. Do not use `git stash` or
`git reset --hard`: they also undo your changes to the tracked `.env` files.

#### Bare metal

`git remote -v` must show `ShyftNetwork/veriscope-v2`. If it shows the older
`ShyftNetwork/veriscope`, there is nothing new to pull: run
`git remote set-url origin https://github.com/ShyftNetwork/veriscope-v2.git` first.

`node -v` must show 22.23.4 or later. If it does not, run
`apt-get update && apt-get install --only-upgrade nodejs`.

Run as root. Replace `serviceuser` with the user your services run as
(`systemctl show -p User ta`).

```bash
cd /opt/veriscope
RUN_AS=serviceuser

sudo -u $RUN_AS git pull

systemctl stop ta ta-wss ta-schedule horizon ta-node-1

cd /opt/veriscope/veriscope_ta_node
sudo -u $RUN_AS npm ci --legacy-peer-deps

cd /opt/veriscope/veriscope_ta_dashboard
sudo -u $RUN_AS composer install --no-dev
sudo -u $RUN_AS npm ci --legacy-peer-deps
sudo -u $RUN_AS npm run prod
sudo -u $RUN_AS php artisan migrate --force
sudo -u $RUN_AS php artisan optimize:clear

# File permissions, and services that start again by themselves
/opt/veriscope/scripts/setup-vasp.sh update_service_files

systemctl restart ta ta-wss ta-schedule horizon ta-node-1
```

If `git pull` stops, see [If `git pull` stops](#if-git-pull-stops).

There is now one bare metal setup script, `scripts/setup-vasp.sh`. The numbers in its menu
changed, so read the menu before you choose. `q` quits, and `st` stops the services.

#### Ansible

Earlier versions generated the webhook secret from the server's public hostname,
so it could be guessed. On the machine you run Ansible from, delete the saved
value first, or it will be reused:

```bash
cd <the main folder of this repository>
rm -f infra-v2/configure/playbooks/credentials/webhook-client-secret/<host>
rm -f infra/configure/playbooks/credentials/webhook-client-secret/<host>
```

Set `veriscope_version` in `infra/configure/vars/upgrade-veriscope-vars.yaml` to
this release. Then run this from the main folder of the repository. Started from
another folder, it stops the services and then fails:

```bash
ansible-playbook -i infra/configure/inventory/<nodes>.yaml \
  -e @infra/configure/vars/upgrade-veriscope-vars.yaml \
  infra/configure/playbooks/upgrade-veriscope.yaml
```

The folders `infra` and `infra-v2` are now one folder, `infra`. If you added your own files
to `infra-v2`, such as an inventory, credentials or Terraform settings, they are still in
`infra-v2` after you pull. Move them to the same place in `infra` before you run anything.

The playbook downloads `ShyftNetwork/veriscope-v2`. Earlier versions of it downloaded the
older `ShyftNetwork/veriscope`, which has none of these fixes, so pull this repository on
the machine you run Ansible from first. To use your own copy, add `-e repo_url=<address>`.

### 3. Remove the stored private keys

The migration in step 2 already removed the key columns from every table that
held no keys. If it printed `still holds private keys`, finish the job here.
Running this when there is nothing left to remove is harmless.

In Docker, put `docker compose exec app` in front of each command. On bare metal
and Ansible, run them in `/opt/veriscope/veriscope_ta_dashboard` as the service
user.

**First, look.** This changes nothing and never prints a key:

```bash
php artisan keys:purge
```

Each stored key is listed as `erase` or `KEEP`:

| Message | Meaning |
|---|---|
| `matches the TA node .env` | A spare copy of your live key. Erased. |
| `published test wallet` | A test key that shipped with Veriscope. Erased. |
| `encrypted blank value` | No key in it. Erased. |
| `NOT in the TA node .env` | Kept. This may be the only copy, for example from an old account. |
| `cannot be decrypted` | Kept. The file that decrypts it has been replaced. |
| `user or wallet key` | Kept. This may be the only copy. |

If you see `No TRUST_ANCHOR_PK found`, the command could not read the TA node's
`.env`. Run it as a user that can, or pass `--node-env=/path/to/.env`.

**Then erase.** This cannot be undone:

```bash
php artisan keys:purge --force
```

**If any keys were kept**, their table keeps its columns. Decide whether you still
need those keys. An old user key may be needed to decrypt old KYC data, and a
wallet key may control funds. Keep the backup from step 1 offline for as long as
you need them, then erase the rest:

```bash
php artisan keys:purge --force --unmatched    # trust anchor keys not in the node's .env
php artisan keys:purge --force --user-keys    # user and wallet keys
```

You are done when all three tables report `key columns removed`.

The old `encrypt:keys` command has been deleted.

### 4. Close the internal ports (bare metal and Ansible)

Docker does not publish these ports, so Docker users can skip this step. Existing
configuration files are not changed by the upgrade.

**TA node API.** Make it reachable from this server only:

```bash
mkdir -p /etc/systemd/system/ta-node-1.service.d
printf '[Service]\nEnvironment=HTTP_API_HOST=127.0.0.1\n' > /etc/systemd/system/ta-node-1.service.d/bind.conf
systemctl daemon-reload
systemctl restart ta-node-1
```

**Websocket server (port 6001).** Browsers reach it through nginx, so it only has to listen on
this server. The Ansible upgrade already changed this. On bare metal:

```bash
sed -i 's/websockets:serve *$/websockets:serve --host=127.0.0.1/' /etc/systemd/system/ta-wss.service
systemctl daemon-reload
systemctl restart ta-wss
```

**Nethermind (port 8545).** New Ansible installs and `upgrade-nethermind.yaml` do this for you:
on one server it listens on `127.0.0.1`, and on a separate server a firewall rule lets in only
your dashboard servers. The playbook asks each host in the `web` group which address it uses to
reach Nethermind. If they reach each other through NAT, also set `private_ip` for the `web` host
to the address Nethermind sees. The addresses are in `/etc/nethermind-rpc.nft` on the Nethermind
server; after a change there, run `systemctl restart nethermind`.

To do it yourself, in the `JsonRpc` section of its configuration
(`/opt/nm/config.cfg` on bare metal):

- Remove `"Personal"` from `EnabledModules`.
- If Nethermind runs on the same server as the dashboard, set `"Host": "127.0.0.1"`.
- If it runs on its own server, leave `Host` alone and make sure the firewall
  allows port 8545 only from the dashboard server.

Then restart it with `systemctl restart nethermind`. Also run `systemctl enable nethermind`:
earlier versions never did, so it did not start after a reboot.

**Redis signing key.** On December 16, 2026 Redis
[revoked the key](https://redis.io/docs/latest/operate/oss_and_stack/install/install-stack/apt/#signing-key-change)
that signed its Ubuntu packages, because it was stolen. Until a server has the new key,
`apt update` fails there. Docker installs are not affected. On every bare metal or Ansible server:

```bash
sudo /opt/veriscope/scripts/update-redis-key.sh
sudo apt-get update
```

It removes the old key and installs the new one. The setup scripts and the playbooks that
install packages do the same. Redis found no changed packages, so you do not have to reinstall it.

### 5. Change the secrets

Older versions could leak all of these. Finish step 3 first.

**Webhook secret.** Ansible users already did this in step 2.

| Install | How |
|---|---|
| Docker | `./docker-scripts/setup-docker.sh regenerate-webhook-secret` |
| Bare metal | `sudo scripts/setup-vasp.sh regenerate_webhook_secret` |

On bare metal, then run `systemctl restart ta ta-wss ta-schedule horizon ta-node-1`.

**API tokens.** This cancels every existing token:

```bash
# Docker
docker compose exec -u serviceuser app php artisan passport:keys --force
docker compose restart app

# Bare metal and Ansible, as the service user in veriscope_ta_dashboard
php artisan passport:keys --force
```

Create new tokens in the dashboard and update every system that calls the API.

**Passwords and 2FA.** Every dashboard user should set a new password and turn 2FA
on. If 2FA was already on, turn it off and on again to get a new secret. Also look
for accounts you do not recognise, because older versions allowed anyone to register.
Open the database with `docker compose exec postgres psql -U trustanchor trustanchor`, or on
bare metal with `sudo -u postgres psql trustanchor`:

```sql
SELECT id, email, created_at FROM users ORDER BY id;
```

**Trust anchor key.** Treat it as exposed if the node ran an older version. A new
key means a new trust anchor address, which has to be verified on chain and needs
its `API_URL` published again. **Contact Shyft before changing it.** Check that the
`API_URL` currently published for your address is really yours.

### 6. Delete old logs and backups

Logs from older versions can contain private keys and personal data. If you think
your node was attacked, save a copy offline as evidence first. Then clear:

- `veriscope_ta_dashboard/storage/logs/`
- `veriscope_ta_node/logs/`
- systemd logs on bare metal, or container logs in Docker
- saved output of earlier Ansible runs, including CI job logs: every install and
  upgrade printed the trust anchor private keys
- any log service that you forward these to

Docker images built from older versions contain your trust anchor key. Once you no
longer need to go back, run `docker rmi veriscope-old-app veriscope-old-ta-node` and
`docker image prune`, and delete any copies you pushed to a registry.

Database backups made before step 3 still contain the stored keys. In Docker these
are the files in `docker-scripts/backups/`, `backups/postgres12-migration-*.sql`, and
the old PostgreSQL 12 volume. Once step 7 passes, remove the volume. Find its exact name
first, and do not remove the one ending in `postgres17_data`:

```bash
docker volume ls | grep postgres_data
docker volume rm <project>_postgres_data
```

Delete the backups too, or keep them encrypted and offline. **Restoring one brings the keys back**, so repeat
step 3 after any restore.

### 7. Check the result

The signing API must refuse a request that has no token. This should print `401`:

```bash
# Docker
docker compose exec app curl -s -o /dev/null -w '%{http_code}\n' 'http://ta-node:8080/ta-get-balance?user_id=1&account=noSelect'

# Bare metal and Ansible
curl -s -o /dev/null -w '%{http_code}\n' 'http://127.0.0.1:8080/ta-get-balance?user_id=1&account=noSelect'
```

No private key columns should be left. This should return no rows:

```sql
SELECT table_name, column_name FROM information_schema.columns
WHERE table_name IN ('trust_anchors', 'trust_anchor_users', 'crypto_wallet_addresses')
  AND column_name IN ('private_key', 'private_key_encrypt');
```

Then log in, enter your 2FA code, and check that your trust anchor account shows
its balance. If it does, the dashboard and the TA node are talking to each other.

### What behaves differently

- **Your own scripts that call the TA node directly (port 8080) stop working.** Every call
  now needs a token signed with `WEBHOOK_CLIENT_SECRET`. Use the dashboard API instead.
- The TA node does not start without `WEBHOOK_CLIENT_SECRET`. It must be the same in both
  `.env` files.
- The queue page of the TA node (`/arena`) can no longer be opened directly.
- Attestations that were still waiting in the TA node's queue during the upgrade fail. Do not
  send new ones shortly before you start, and send failed ones again.
- API tokens of suspended users no longer work.
- 2FA now protects the whole dashboard. Calls with an API token need no code. After 5 wrong codes, wait 5
  minutes. Turning 2FA off needs your password and a current code.
- Public registration is closed. Create accounts with `php artisan createuser:admin`.
- Password reset links expire and work once. Links sent before the upgrade no
  longer work.
- Changing your email address needs your current password.
- KYC messages are no longer sent to partners whose `API_URL` points to a private
  or internal address, or redirects to another address.
- `/kyc-template` accepts up to 120 requests a minute from each address. Its error
  replies no longer contain internal details.
- nginx on new bare metal and Ansible servers comes from Ubuntu. The `ondrej/nginx`
  source no longer exists and made every `apt update` fail, so the scripts disable it.
  Servers that installed nginx from it keep that version, which gets no more updates.
- `install-veriscope.yaml` stops when Veriscope is already installed, because installing
  again deleted its keys. To start over on purpose, add `-e allow_reinstall=true`.
- On bare metal, a full install no longer deletes the chain data.
- Terraform creates new servers with Ubuntu 24.04. Existing servers are not replaced.
- Nethermind goes from 1.25.4 to 1.39.3. In Docker this happens during the upgrade.
- The dashboard now runs on Laravel 12 and needs PHP 8.4.1 or later.
- The setup scripts no longer print private keys or replace existing ones. Back up
  `veriscope_ta_node/.env` yourself.
- `GET /api/v1/server/systemchecks` shows only pass or fail without an API token.

### Going back

The old version still has the security problems, so do not leave it reachable from
the internet.

**Docker.** This needs the backup and the old images from step 1, and the old
PostgreSQL 12 volume that step 6 removes. Anything saved in the database after the
upgrade is lost. Replace `<project>` with the prefix shown by `docker volume ls`,
usually `veriscope`. Check that `../veriscope-backup` is complete first: this
deletes the current dashboard, Redis and PostgreSQL 17 volumes.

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

Redis has to be restored because the old version cannot read data written by Redis 8.
The chain data needs nothing: the old Nethermind can read it.

**Bare metal and Ansible.** Restore the code, the database, `storage` and both `.env`
files from step 1 together. This has not been tested.
