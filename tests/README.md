# Tests

```bash
tests/run.sh                      # everything, about 15 seconds
tests/run.sh dashboard scripts    # only some groups
```

You need PHP 8.4.1 or later, Node.js and Docker. The first run also builds a small Docker image, which takes a few minutes. Nothing connects to a real server or blockchain.

| Group | What it checks | Files |
|---|---|---|
| `dashboard` | KYC exchange between two partners, stored keys, API limits, security | `veriscope_ta_dashboard/tests` |
| `node` | Signing node: login, events, keys | `veriscope_ta_node/test` |
| `scripts` | Upgrade, move and export scripts, with Docker and systemd replaced by stand-ins | `tests/scripts` |
| `ansible` | Syntax of every playbook | `infra/configure/playbooks` |
| `repo` | Upgrade guide, open ports, configuration files | `tests/repo` |

These tests do not install a server. Before a release, also do one real upgrade on a testnet server.
