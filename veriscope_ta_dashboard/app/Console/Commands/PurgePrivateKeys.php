<?php

namespace App\Console\Commands;

use App\Support\StoredPrivateKeys;
use Illuminate\Console\Command;
use Illuminate\Support\Facades\DB;
use RichardStyles\EloquentEncryption\EloquentEncryption;

class PurgePrivateKeys extends Command
{
    protected $signature = 'keys:purge
        {--force : Erase the keys. Without this, only report what would be erased}
        {--unmatched : Also erase trust anchor keys that are not in the TA node .env}
        {--user-keys : Also erase trust anchor user and wallet keys, which may be the only copy}
        {--node-env= : Path of the TA node .env}';

    protected $description = 'Erase private keys stored in the dashboard database, then drop the empty columns';

    // Test wallets the seeder used to insert with keys that are public in this repository
    const SEEDED_WALLETS = [
        '0x05feb2db29b5a1f6321c6331ee9cfb627c302bb3',
        '0x8d407841bbaac19083c40c39012ac1a40e05f33d',
        '0x09a1ed24bd304fc620e7e6ac5c5324bf0bc866ef',
        '0xab00d650758d95bc7a9cefe248960eeb77344eed',
        '0x59d7ce3f10136b1603c156e85cf0cf446c01fdc9',
        '0xbbefa4f2292f0e3eaa08ea3ed693fcbbdc8c9a69',
        '0xddd3a33e0ca7824b8140b1ddc21e8aed6e391905',
        '0x7e49174b69d2ec85b4a9e03d5cd7f3e1f57c24d5',
        '0x1387e301d493d1210ff7c2cc483fccafd676f5b7',
        '0x09797bb13d9b925ed2ff42f44535c7054406dc9b',
        '0x348fbd7c3115329e02854499d47b5f29bdb50df7',
        '0xc412a07706bc53be445a66382288e14b9fb00a1a',
        '0xdaf65be26140d182efaf5684918240f031e1967c',
        '0xaccf9ebf1c10c6b8ba933c8855a9f79ed9efa59f',
        '0xb877b10ad688986bf0189b3f8544db023890c413',
        '0x0bb4b0e0f1af7a44337fc4d257abe7c075f896fa',
        '0x7e9f4ffbd435bf47b9f1df1b14e68fd6c2c26bdc',
        '0x08a8ae7a3656008c65f8f0cd339335f5805ea361',
        '0xf23d5796b6d0866ef51877fadb6e4acb01dfe58a',
        '0xd0854af8f266f9653c09a8d02cf146bfa5f69ab8',
        '0x6c3843127f1c693f45b3f47806e3ad84c087dc15',
        '0x8e8ff2f9e416567ee107f631059c355973260364',
        '0x1ce2aa3381ee340fb657bf8bd3564c0c89fa2637',
        '0x0ca46756d7879a128199bf57022d97abcf5a5a38',
        '0x9d9fa8eca40cb572ba680b093654475828ad453e',
        '0x6e852d01e7834fae1b6639917115018e4ba12eb4',
    ];

    public function handle()
    {
        $nodeKeys = $this->nodeKeys();

        if ($nodeKeys === []) {
            $this->warn('No TRUST_ANCHOR_PK found in the TA node .env, so no trust anchor key can be matched.');
        }

        $kept = ['anchor' => 0, 'user' => 0];

        foreach (StoredPrivateKeys::TABLES as $table) {
            $erase = [];

            foreach (StoredPrivateKeys::rows($table)->orderBy('id')->get() as $row) {
                [$ok, $reason] = $this->decide($table, $row, $nodeKeys);
                $address = $row->account_address ?? $row->address ?? '';
                $this->line(sprintf('%s  %s #%d %s: %s', $ok ? 'erase' : 'KEEP ', $table, $row->id, $address, $reason));

                if ($ok) {
                    $erase[] = $row->id;
                } else {
                    $kept[$table === 'trust_anchors' ? 'anchor' : 'user']++;
                }
            }

            if ($this->option('force')) {
                DB::transaction(fn () => StoredPrivateKeys::erase($table, $erase));
                $dropped = StoredPrivateKeys::dropIfEmpty($table);
                $this->info("$table: erased ".count($erase).', '.($dropped ? 'key columns removed' : 'key columns kept because keys remain'));
            } else {
                $this->info("$table: would erase ".count($erase));
            }
        }

        if (! $this->option('force')) {
            $this->warn('Dry run, nothing was changed. Back up the TA node .env offline, then run again with --force.');
        }

        if ($kept['user'] > 0) {
            $this->info("{$kept['user']} user or wallet key(s) stay in the database. There is nothing to do.");
        }

        if ($kept['anchor'] > 0) {
            $this->warn("{$kept['anchor']} trust anchor key(s) kept that the TA node does not use. See step 3 of UPGRADE.md.");
        }

        return self::SUCCESS;
    }

    private function decide(string $table, object $row, array $nodeKeys): array
    {
        if ($table === 'crypto_wallet_addresses' && in_array(strtolower($row->address), self::SEEDED_WALLETS, true)) {
            return [true, 'published test wallet'];
        }

        $keys = $this->storedKeys($row);

        if ($keys === []) {
            return [true, 'encrypted blank value'];
        }

        if ($table !== 'trust_anchors') {
            return [(bool) $this->option('user-keys'), 'user or wallet key, stays in the database'];
        }

        if (in_array(null, $keys, true)) {
            return [(bool) $this->option('unmatched'), 'cannot be decrypted with the current encryption key'];
        }

        if (array_diff($keys, $nodeKeys) === []) {
            return [true, 'matches the TA node .env'];
        }

        return [(bool) $this->option('unmatched'), 'NOT in the TA node .env, may be the only copy'];
    }

    /** Distinct keys held by a row; null stands for one that cannot be decrypted. */
    private function storedKeys(object $row): array
    {
        $keys = [];

        if (($row->private_key ?? '') !== '') {
            $keys[] = $this->normalize($row->private_key);
        }

        $encrypted = $row->private_key_encrypt ?? '';
        $encrypted = is_resource($encrypted) ? stream_get_contents($encrypted) : $encrypted;

        if ($encrypted !== '') {
            try {
                $plain = (new EloquentEncryption())->decryptString(hex2bin($encrypted));
                $value = unserialize($plain, ['allowed_classes' => false]);
                $key = is_string($plain) && ($value !== false) ? $this->normalize((string) $value) : null;
            } catch (\Throwable $e) {
                $key = null;
            }
            if ($key !== '') {
                $keys[] = $key;
            }
        }

        return $keys;
    }

    private function nodeKeys(): array
    {
        $path = $this->option('node-env') ?: base_path('../veriscope_ta_node/.env');

        if (! is_readable($path) || ! preg_match('/^TRUST_ANCHOR_PK=(.*)$/m', file_get_contents($path), $match)) {
            return [];
        }

        return array_values(array_filter(array_map([$this, 'normalize'], explode(',', trim($match[1], " \t\r\"'")))));
    }

    private function normalize(string $key): string
    {
        return preg_replace('/^0x/', '', strtolower(trim($key)));
    }
}
