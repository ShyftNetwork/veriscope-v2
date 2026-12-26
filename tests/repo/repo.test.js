// The upgrade guide, configuration files and scripts, checked without running anything
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync, spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '../..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const files = execFileSync('git', ['ls-files', '-co', '--exclude-standard'], { cwd: root, encoding: 'utf8' })
  .split('\n').filter(f => f && fs.existsSync(path.join(root, f)));
const guide = read('UPGRADE.md');
const blocks = [...guide.matchAll(/^( *)```bash\n([\s\S]*?)^ *```/gm)].map(m => m[2].replace(new RegExp(`^${m[1]}`, 'gm'), ''));
const code = blocks.join('\n') + [...guide.matchAll(/`([^`\n]+)`/g)].map(m => m[1]).join('\n');

describe('Given the upgrade guide', () => {
  it('when a link points to a heading, then that heading exists', () => {
    const slug = h => h.toLowerCase().replace(/[^\w\- ]/g, '').replace(/ /g, '-');
    const headings = new Set([...guide.matchAll(/^#+ (.*)$/gm)].map(m => slug(m[1])));
    const links = [...guide.matchAll(/\]\(#([^)]+)\)/g)].map(m => m[1]);
    assert.ok(links.length > 0);
    assert.deepEqual(links.filter(l => !headings.has(l)), []);
  });

  it('when a command block is copied, then it is valid bash', () => {
    assert.ok(blocks.length > 10);
    for (const block of blocks) {
      const run = spawnSync('bash', ['-n'], { input: block.replace(/<[a-z ]+>/g, 'x'), encoding: 'utf8' });
      assert.equal(run.status, 0, run.stderr + block);
    }
  });

  it('when it names a script or playbook, then that file exists', () => {
    const named = [...code.matchAll(/(?:^|[\s/`])((?:docker-scripts|scripts|infra)\/[\w./-]+\.(?:sh|ya?ml))/gm)].map(m => m[1]);
    assert.ok(named.length > 5);
    assert.deepEqual([...new Set(named)].filter(f => !fs.existsSync(path.join(root, f))), []);
  });

  it('when it names a command of a setup script, then the script has it', () => {
    const docker = read('docker-scripts/setup-docker.sh');
    for (const [, name] of code.matchAll(/setup-docker\.sh ([a-z][a-z-]+)/g)) assert.match(docker, new RegExp(`^\\s+${name}\\)`, 'm'), name);
    const bare = files.filter(f => /^scripts\/.*\.sh$/.test(f)).map(read).join('\n');
    for (const [, name] of code.matchAll(/setup-vasp\.sh ([a-z_]+)/g)) assert.match(bare, new RegExp(`^${name}\\(\\)`, 'm'), name);
  });

  it('when a script sends people to step 3, then step 3 is about stored keys', () => {
    assert.match(guide, /^### 3\. .*keys/m);
  });

  it('when following the bare metal steps, then keys are cleaned up after the migration, without erasing user keys', () => {
    const steps = blocks.find(b => b.includes('artisan migrate --force'));
    assert.ok(steps.indexOf('artisan migrate --force') < steps.indexOf('artisan keys:purge --force'));
    assert.doesNotMatch(steps, /--user-keys|--unmatched/);
  });
});

describe('Given the scripts and playbooks', () => {
  it('when a shell script is read, then its syntax is valid', () => {
    const scripts = files.filter(f => f.endsWith('.sh'));
    assert.ok(scripts.length > 20);
    for (const f of scripts) {
      const run = spawnSync('bash', ['-n', f], { cwd: root, encoding: 'utf8' });
      assert.equal(run.status, 0, run.stderr);
    }
  });

  it('when an upgrade or move cleans up keys, then it never erases user keys or unmatched keys', () => {
    const automatic = files.filter(f => /^(docker-scripts|scripts|infra)\//.test(f) && /\.(sh|ya?ml)$/.test(f));
    const callers = automatic.filter(f => read(f).includes('keys:purge --force'));
    assert.ok(callers.length >= 2);
    for (const f of callers) assert.doesNotMatch(read(f), /keys:purge.*(--user-keys|--unmatched)/, f);
  });

  it('when looking for the removed folders, then nothing uses them', () => {
    const used = files.filter(f => /\.(sh|ya?ml|j2|service)$/.test(f) && /scripts-v2|infra-v2/.test(read(f)));
    assert.deepEqual(used, []);
  });
});

describe('Given the network settings', () => {
  it('when Docker starts, then only the web and peer ports are published', () => {
    const ports = [...read('docker-compose.yml').matchAll(/^\s+- "?(?:[\d.]+:)?(\d+):\d+(?:\/(?:tcp|udp))?"?\s*(?:#.*)?$/gm)].map(m => m[1]);
    assert.deepEqual([...new Set(ports)].sort(), ['30303', '443', '80']);
  });

  it('when services are installed, then the signing node and websocket server listen on this server only', () => {
    for (const f of ['veriscope_ta_node/scripts/ta-node-1.service', 'scripts/ta-node-1.service', 'infra/configure/playbooks/templates/ta-node-1.service.j2'].filter(f => files.includes(f))) {
      assert.match(read(f), /^Environment=HTTP_API_HOST=127\.0\.0\.1$/m, f);
    }
    for (const f of files.filter(f => /ta-wss\.service(\.j2)?$/.test(f))) assert.match(read(f), /websockets:serve --host=127\.0\.0\.1/, f);
  });

  it('when Nethermind is configured, then discovery is off', () => {
    // The templates for Nethermind 1.15 and 1.25 may have it on: only 1.39 drops working peers
    const on = files.filter(f => !/^tests\/|nm-config\/v1\.(15|25)\./.test(f) && /\.(sh|ya?ml|j2|json|cfg)$/.test(f) && /DISCOVERYENABLED=true|"DiscoveryEnabled": *true/i.test(read(f)));
    assert.deepEqual(on, []);
  });
});

describe('Given the dashboard page scripts', () => {
  it('when one file imports another, then that file exists', () => {
    const missing = [];
    for (const f of files.filter(f => /^veriscope_ta_dashboard\/resources\/js\/.*\.(js|vue)$/.test(f))) {
      const code = read(f).replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');
      for (const [, name] of code.matchAll(/(?:from\s+|import\s+|require\(|import\()\s*['"](\.[^'"]+)['"]/g)) {
        const target = path.join(root, path.dirname(f), name);
        const found = ['', '.js', '.vue', '.json', '/index.js'].some(end => fs.existsSync(target + end) && fs.statSync(target + end).isFile());
        if (!found) missing.push(`${f} -> ${name}`);
      }
    }
    assert.deepEqual(missing, []);
  });

  it('when searching or sorting a table from page 3, then it loads page 1', () => {
    const script = read('veriscope_ta_dashboard/resources/js/common/VueUrlGoodTable.vue').split('<script>')[1].split('</script>')[0]
      .replace(/^import [\s\S]*?;$/gm, '').replace('export default', 'return');
    const { methods } = new Function('VueGoodTable', 'SimpleButton', 'tableFormatter', script)();
    const load = act => {
      let asked;
      const table = { ...methods, searchTerm: '0xab', columns: [{ field: 'id' }], serverParams: { page: 3, perPage: 10 }, loadItems() { asked = this.serverParams; } };
      act(table);
      return asked;
    };
    assert.equal(load(t => t.onSearch({})).page, 1);
    assert.equal(load(t => t.onSortChange({ sortType: 'asc', columnIndex: 0 })).page, 1);
    assert.equal(load(t => t.onPageChange({ currentPage: 2 })).page, 2);
  });
});

describe('Given a server that restarts or is upgraded', () => {
  const compose = read('docker-compose.yml');
  const part = compose.slice(compose.indexOf('\nservices:') + 11, compose.indexOf('\nvolumes:'));
  const services = Object.fromEntries(part.split(/^(?=  [a-z-]+:$)/m).filter(s => /^  [a-z-]+:\n/.test(s)).map(s => [s.trim().split(':')[0], s]));

  it('when Docker starts again, then every service does too', () => {
    assert.ok(Object.keys(services).length >= 8, Object.keys(services).join());
    assert.deepEqual(Object.keys(services).filter(s => !/^    restart: unless-stopped$/m.test(services[s])), []);
  });

  it('when the database is ready later than the dashboard, then the dashboard programs keep trying', () => {
    const programs = read('veriscope_ta_dashboard/docker/8.0/supervisord.conf').split(/^(?=\[program:)/m).filter(p => p.includes('autostart=true'));
    assert.ok(programs.length >= 4);
    for (const p of programs) assert.match(p, /^startretries=1000$/m);
  });

  it('when an image is built, then no .env file is in it', () => {
    const ignored = read('.dockerignore').split('\n');
    for (const dir of ['veriscope_ta_dashboard', 'veriscope_ta_node']) assert.ok(ignored.includes(`${dir}/.env`), dir);
    assert.doesNotMatch(read('veriscope_ta_dashboard/docker/8.0/Dockerfile'), /^COPY .*\.env/m);
  });

  it('when Nethermind is upgraded with Ansible, then the chain stays and the download comes first', () => {
    const play = read('infra/configure/playbooks/upgrade-nethermind.yaml');
    const deleted = [...play.matchAll(/path: "?([^"\n]+)"?\n\s+state: absent/g)].map(m => m[1]);
    assert.deepEqual(deleted, ['{{ nm_root }}/plugins', '{{ nm_download.path }}']);
    assert.ok(play.indexOf('get_url') < play.indexOf('state: stopped'));
    const restore = read('infra/configure/playbooks/nm-maintenance/restore-nethermind-db.yaml');
    assert.ok(restore.indexOf('tar -tzf') > 0 && restore.indexOf('tar -tzf') < restore.indexOf('nethermind_db"'));
  });

  it('when a yes/no setting is given on the command line, then "false" means no', () => {
    const play = read('infra/configure/playbooks/upgrade-system.yaml');
    const lines = play.split('\n').filter(l => /^\s+(when|ignore_errors):/.test(l) || l.includes('{{'));
    assert.ok(lines.length > 15);
    for (const line of lines) {
      const code = line.replace(/-e \w+=\w+|system_reboot=false/g, '');
      assert.doesNotMatch(code, /\b(system_reboot|kernel_from_proposed|apply_tcp_mitigation)\b(?! \| bool)/, line);
    }
  });

  it('when large files are uploaded, then nginx and PHP accept them', () => {
    assert.match(read('veriscope_ta_dashboard/docker/8.0/php.ini'), /post_max_size = 128M\nupload_max_filesize = 128M/);
    assert.match(read('infra/configure/playbooks/templates/ta-dashboard.conf.j2'), /client_max_body_size 128M;/);
    assert.match(read('infra/configure/playbooks/setup-nginx.yaml'), /upload_max_filesize = 128M/);
  });

  it('when a bare metal step fails, then the later ones do not run', () => {
    const steps = blocks.find(b => b.includes('artisan migrate --force'));
    const run = spawnSync('bash', ['-c', `systemctl() { :; }; cd() { :; }; sudo() { [[ "$*" != *"composer install"* ]] || return 1; echo "$*"; }\n${steps}`], { encoding: 'utf8' });
    assert.match(run.stdout, /npm ci[\s\S]*STOPPED/);
    assert.doesNotMatch(run.stdout, /migrate/);
  });

  it('when the sample inventory is copied, then it has no password', () => {
    assert.doesNotMatch(read('infra/configure/inventory/sample-veriscope-nodes.yaml'), /^\s*password:/m);
  });
});
