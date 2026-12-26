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
    const steps = blocks.find(b => b.includes('RUN_AS='));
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
