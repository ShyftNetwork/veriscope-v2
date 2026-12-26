<?php

namespace Tests\Feature;

use App\Support\StoredPrivateKeys;
use App\User;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Artisan;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;
use Illuminate\Support\Facades\Storage;
use RichardStyles\EloquentEncryption\EloquentEncryption;
use Tests\TestCase;

class PurgePrivateKeysTest extends TestCase
{
    use RefreshDatabase;

    private string $nodeEnv;
    private string $live;
    private string $other;

    protected function setUp(): void
    {
        parent::setUp();

        Storage::fake();
        config(['eloquent_encryption.key.length' => 1024]);
        (new EloquentEncryption())->makeEncryptionKeys();

        // An installation from before the columns were removed
        foreach (StoredPrivateKeys::TABLES as $table) {
            Schema::table($table, function (Blueprint $blueprint) {
                $blueprint->string('private_key')->nullable();
                $blueprint->encrypted('private_key_encrypt')->nullable();
            });
        }

        $this->live = bin2hex(random_bytes(32));
        $this->other = bin2hex(random_bytes(32));
        $this->nodeEnv = tempnam(sys_get_temp_dir(), 'node-env');
        file_put_contents($this->nodeEnv, "#TRUST_ANCHOR_PK=$this->other\nTRUST_ANCHOR_PK=".bin2hex(random_bytes(32)).",$this->live\nX=1\n");
    }

    protected function tearDown(): void
    {
        unlink($this->nodeEnv);
        parent::tearDown();
    }

    private function encrypt(string $key): string
    {
        return bin2hex((new EloquentEncryption())->encrypt($key));
    }

    private function anchor(string $name, array $values): int
    {
        $user = User::firstOrCreate(['email' => 'ta@example.test'], ['first_name' => 'T', 'last_name' => 'A', 'password' => 'x']);

        return DB::table('trust_anchors')->insertGetId(['user_id' => $user->id, 'ta_prefname' => $name, 'account_address' => $name] + $values);
    }

    private function purge(array $options = []): string
    {
        $this->assertSame(0, Artisan::call('keys:purge', $options + ['--node-env' => $this->nodeEnv]));
        $output = Artisan::output();
        $this->assertStringNotContainsString($this->live, $output);
        $this->assertStringNotContainsString($this->other, $output);

        return $output;
    }

    private function left(string $table = 'trust_anchors'): array
    {
        return StoredPrivateKeys::rows($table)->orderBy('id')->pluck('id')->all();
    }

    public function test_dry_run_changes_nothing(): void
    {
        $id = $this->anchor('live', ['private_key_encrypt' => $this->encrypt($this->live)]);
        $this->assertStringContainsString('Dry run', $this->purge());
        $this->assertSame([$id], $this->left());
    }

    public function test_only_keys_the_node_holds_are_erased(): void
    {
        $this->anchor('encrypted', ['private_key_encrypt' => $this->encrypt('0x'.strtoupper($this->live))]);
        $this->anchor('plaintext', ['private_key' => $this->live]);
        $this->anchor('blank', ['private_key' => '', 'private_key_encrypt' => $this->encrypt('')]);
        $keep = [
            $this->anchor('unmatched', ['private_key_encrypt' => $this->encrypt($this->other)]),
            $this->anchor('mixed', ['private_key' => $this->other, 'private_key_encrypt' => $this->encrypt($this->live)]),
            $this->anchor('undecryptable', ['private_key_encrypt' => bin2hex(random_bytes(128))]),
        ];

        $this->purge(['--force' => true]);

        $this->assertSame($keep, $this->left());
        $this->assertNotSame([], StoredPrivateKeys::columns('trust_anchors'));
        $this->assertSame(6, DB::table('trust_anchors')->count());

        $this->purge(['--force' => true, '--unmatched' => true]);
        $this->assertSame([], StoredPrivateKeys::columns('trust_anchors'));
        $this->assertSame(6, DB::table('trust_anchors')->count());
    }

    public function test_nothing_matches_when_the_node_env_is_missing(): void
    {
        $id = $this->anchor('live', ['private_key_encrypt' => $this->encrypt($this->live)]);
        $this->purge(['--force' => true, '--node-env' => '/nonexistent']);
        $this->assertSame([$id], $this->left());
    }

    public function test_user_and_wallet_keys_need_an_explicit_option(): void
    {
        $anchor = $this->anchor('ta', []);
        DB::table('trust_anchor_users')->insert(['trust_anchor_id' => $anchor, 'prefname' => 'u', 'account_address' => '0x1', 'private_key_encrypt' => $this->encrypt($this->other)]);
        DB::table('crypto_wallet_types')->insertOrIgnore(['id' => 2, 'wallet_type' => 'ETH']);
        DB::table('crypto_wallet_addresses')->insert(['address' => '0x05Feb2db29b5a1f6321c6331eE9CfB627c302bB3', 'crypto_wallet_type_id' => 2, 'private_key' => 'published']);
        $wallet = DB::table('crypto_wallet_addresses')->insertGetId(['address' => '0x2', 'crypto_wallet_type_id' => 2, 'private_key' => $this->other]);

        $this->purge(['--force' => true]);
        $this->assertCount(1, $this->left('trust_anchor_users'));
        $this->assertSame([$wallet], $this->left('crypto_wallet_addresses'));

        $this->purge(['--force' => true, '--user-keys' => true]);
        $this->assertSame([], StoredPrivateKeys::columns('trust_anchor_users'));
        $this->assertSame([], StoredPrivateKeys::columns('crypto_wallet_addresses'));

        // Safe to run again once everything is gone
        $this->purge(['--force' => true]);
    }

    public function test_loading_the_node_account_keeps_accounts_with_users_or_keys(): void
    {
        $user = \App\User::create(['email' => 'load@example.test', 'first_name' => 'T', 'last_name' => 'A', 'password' => 'x']);
        $empty = $this->anchor('empty', []);
        $withKey = $this->anchor('with-key', ['private_key_encrypt' => $this->encrypt($this->other)]);
        $withUser = $this->anchor('with-user', []);
        DB::table('trust_anchor_users')->insert(['trust_anchor_id' => $withUser, 'prefname' => 'u', 'account_address' => '0x1', 'private_key_encrypt' => $this->encrypt($this->other)]);
        $withWallet = $this->anchor('with-wallet', []);
        DB::table('crypto_wallet_types')->insertOrIgnore(['id' => 2, 'wallet_type' => 'ETH']);
        DB::table('crypto_wallet_addresses')->insert(['address' => '0x2', 'crypto_wallet_type_id' => 2, 'trust_anchor_id' => $withWallet, 'private_key' => $this->other]);

        $this->postJson('/webhook', ['obj' => [
            'message' => 'create-new-user-account', 'user_id' => $user->id,
            'data' => [['account' => [
                'prefname' => 'node', 'address' => '0xabc', 'public_key' => 'pub',
                'signature_hash' => ['SignatureHash' => 'h', 'Signature' => ['r' => '1']],
            ]]],
        ]], ['X-WEBHOOK-TOKEN' => config('shyft.webhook_client_secret')])->assertOk();

        $ids = DB::table('trust_anchors')->pluck('id')->all();
        $this->assertNotContains($empty, $ids);
        $this->assertSame([], array_diff([$withKey, $withUser, $withWallet], $ids));
        $this->assertCount(1, $this->left('trust_anchor_users'));
        $this->assertCount(1, $this->left('crypto_wallet_addresses'));
    }

    public function test_migration_keeps_columns_that_still_hold_a_key(): void
    {
        $id = $this->anchor('live', ['private_key' => $this->live]);
        $migration = require database_path('migrations/2026_12_25_000000_drop_stored_private_keys.php');

        ob_start();
        $migration->up();
        $this->assertStringContainsString('keys:purge', ob_get_clean());

        $this->assertSame([$id], $this->left());
        $this->assertSame([], StoredPrivateKeys::columns('trust_anchor_users'));
    }
}
