<?php

namespace Tests\Feature;

use App\Jobs\SafeWebhookJob;
use App\KycTemplate;
use App\Support\EthereumToolsUtils;
use App\User;
use GuzzleHttp\Client;
use GuzzleHttp\HandlerStack;
use GuzzleHttp\Promise\Create;
use GuzzleHttp\Psr7\Response;
use Illuminate\Database\Query\Builder;
use Illuminate\Database\Query\Grammars\SQLiteGrammar;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Bus;
use Illuminate\Support\Facades\DB;
use Laravel\Passport\Passport;
use Tests\TestCase;

/**
 * Two partners exchange KYC data. One dashboard plays both: it keeps a record for each side.
 * Messages to partners are held back and then delivered to our own /kyc-template.
 */
class KycExchangeTest extends TestCase
{
    use RefreshDatabase;

    private const PARTNER = 'http://8.8.8.8/kyc-template';
    private const OPERATOR = 'http://operator.test/hook';

    private User $operator;
    private string $attestation;
    private array $people;
    private array $partnerMessages = [];
    private int $delivered = 0;

    protected function setUp(): void
    {
        parent::setUp();

        // SQLite has no ILIKE; its LIKE already ignores case
        DB::connection()->setQueryGrammar(new class(DB::connection()) extends SQLiteGrammar {
            protected function whereBasic(Builder $query, $where)
            {
                return parent::whereBasic($query, str_ireplace('ilike', 'like', $where));
            }
        });

        Bus::fake([SafeWebhookJob::class]);
        $this->app->bind(Client::class, fn ($app, $with) => new Client([
            'handler' => HandlerStack::create(function ($request) {
                if ((string) $request->getUri() === self::PARTNER) {
                    $this->partnerMessages[] = json_decode((string) $request->getBody(), true);
                }

                return Create::promiseFor(new Response(200));
            }),
        ] + ($with['config'] ?? [])));

        $this->given_two_verified_partners_and_an_attestation();
    }

    private function sign(string $seed, string $message): array
    {
        $key = hash('sha256', $seed);
        $made = EthereumToolsUtils::personalSign($key, $message, 1);

        return [
            'key' => $key,
            'address' => EthereumToolsUtils::privateKeyToAddress($key),
            'public' => EthereumToolsUtils::privateKeyToPublicKey($key),
            'hash' => $made['hash'],
            'signature' => json_encode(['r' => $made['r'], 's' => $made['s'], 'v' => $made['v']]),
        ];
    }

    private function given_two_verified_partners_and_an_attestation(): void
    {
        $this->operator = $operator = User::create(['email' => 'kyc@example.test', 'first_name' => 'T', 'last_name' => 'A', 'password' => 'x'])->fresh();
        $this->attestation = '0x'.hash('sha256', 'attestation');

        foreach (['sender', 'receiver'] as $side) {
            $anchor = $this->sign("anchor $side", 'VERISCOPE_TA');
            $this->people[$side] = ['anchor' => $anchor, 'user' => $this->sign("user $side", 'VERISCOPE_USER')];
            DB::table('verified_trust_anchors')->insert(['account_address' => $anchor['address']]);
            DB::table('trust_anchor_extra_data_uniques')->insert(['transaction_hash' => "0x$side", 'trust_anchor_address' => $anchor['address'], 'key_value_pair_name' => 'API_URL', 'key_value_pair_value' => self::PARTNER]);
            DB::table('trust_anchors')->insert(['user_id' => $operator->id, 'ta_prefname' => $side, 'account_address' => $anchor['address'], 'public_key' => $anchor['public'], 'signature_hash' => $anchor['hash'], 'signature' => $anchor['signature']]);
        }

        DB::table('smart_contract_attestations')->insert([
            'ta_account' => $this->people['sender']['anchor']['address'], 'user_account' => $this->people['sender']['user']['address'],
            'attestation_hash' => $this->attestation, 'transaction_hash' => '0x1', 'coin_blockchain' => 'ETH', 'coin_token' => 'USDT',
            'coin_address' => '0x'.str_repeat('1', 40), 'coin_memo' => '', 'version_code' => '3', 'block_number' => 1,
        ]);

        foreach (['webhook_url' => self::OPERATOR, 'webhook_secret' => 'test'] as $name => $value) {
            DB::table('constants')->updateOrInsert(['name' => $name], ['value' => $value]);
        }
    }

    private function record(string $side): ?KycTemplate
    {
        return KycTemplate::where('attestation_hash', $this->attestation)->where('owner', $side === 'sender' ? 'ORIGINATOR' : 'BENEFICIARY')->first();
    }

    private function post_as(string $side, array $extra = [])
    {
        $user = $this->people[$side]['user'];
        Passport::actingAs($this->operator);

        return $this->postJson('/api/v1/server/create_kyc_template', $extra + [
            'attestation_hash' => $this->attestation, 'ta_account' => $this->people[$side]['anchor']['address'],
            'user_account' => $user['address'], 'user_public_key' => $user['public'],
            'user_signature_hash' => $user['hash'], 'user_signature' => $user['signature'],
            'coin_transaction_value' => '1.5', 'coin_transaction_hash' => '0xcoin',
        ]);
    }

    /** Partners are not signed in here */
    private function partner_writes(array $message)
    {
        $this->app['auth']->forgetGuards();
        $this->app['auth']->shouldUse('web');

        return $this->postJson('/kyc-template', $message);
    }

    /** Send what is waiting, and hand messages for partners to /kyc-template, until nothing is left. */
    private function deliver(): void
    {
        do {
            $jobs = Bus::dispatched(SafeWebhookJob::class)->values()->slice($this->delivered);
            $this->delivered += $jobs->count();
            $jobs->each(fn ($job) => $this->app->call([$job, 'handle']));

            foreach (array_splice($this->partnerMessages, 0) as $message) {
                $this->partner_writes($message)->assertOk();
            }
        } while ($jobs->isNotEmpty());
    }

    private function when(string $side, array $extra = []): void
    {
        $this->post_as($side, $extra)->assertOk();
        $this->deliver();
    }

    private function encrypted_for(string $side, string $data): string
    {
        return EthereumToolsUtils::encryptData($this->people[$side]['user']['public'], $data);
    }

    private function read_as(string $side, string $data): string
    {
        Passport::actingAs($this->operator);

        return $this->postJson('/api/v1/server/decrypt_ivms', ['private_key' => $this->people[$side]['user']['key'], 'kyc_data' => $data])->assertOk()->json('data');
    }

    private function both_send_their_kyc_data(): array
    {
        $sender = json_encode(['name' => "Zoë O'Brien \"山田\" 🙂"], JSON_UNESCAPED_UNICODE);
        $receiver = json_encode(['name' => 'محمد', 'note' => str_repeat('long é ', 1000)], JSON_UNESCAPED_UNICODE);

        $this->when('receiver');
        $this->when('sender');
        $this->when('receiver', ['ivms_encrypt' => $this->encrypted_for('sender', $receiver)]);
        $this->when('sender', ['ivms_encrypt' => $this->encrypted_for('receiver', $sender)]);

        return [$sender, $receiver];
    }

    public function test_given_two_partners_when_both_accept_then_each_can_read_the_other_ones_data(): void
    {
        [$sender, $receiver] = $this->both_send_their_kyc_data();
        $this->when('receiver', ['ivms_state_code' => '0202']);
        $this->when('sender', ['ivms_state_code' => '0202']);

        $this->assertSame(['BE_KYC_ACCEPTED', 'BE_KYC_ACCEPTED'], [$this->record('sender')->status, $this->record('receiver')->status]);
        $this->assertSame($receiver, $this->read_as('sender', $this->record('sender')->beneficiary_kyc));
        $this->assertSame($sender, $this->read_as('receiver', $this->record('receiver')->sender_kyc));
        $this->assertSame('0xcoin', $this->record('receiver')->coin_transaction_hash);
    }

    public function test_given_kyc_data_when_the_receiver_rejects_it_then_both_sides_show_that(): void
    {
        $this->both_send_their_kyc_data();
        $this->when('receiver', ['ivms_state_code' => '0308']);

        $this->assertSame(['OR_KYC_REJECTED', 'OR_KYC_REJECTED'], [$this->record('sender')->status, $this->record('receiver')->status]);
    }

    public function test_given_a_signature_of_someone_else_when_posting_then_nothing_is_stored(): void
    {
        $other = $this->people['sender']['user'];
        $this->post_as('receiver', ['user_signature_hash' => $other['hash'], 'user_signature' => $other['signature']])->assertStatus(400);

        $this->assertSame(0, KycTemplate::count());
    }

    public function test_given_an_unknown_attestation_when_a_partner_writes_then_nothing_is_stored(): void
    {
        $response = $this->partner_writes(['eventType' => 'BE_KYC', 'kycTemplate' => ['AttestationHash' => '0xunknown']]);

        $this->assertNotSame(200, $response->status());
        $this->assertSame(0, KycTemplate::count());
    }
}
