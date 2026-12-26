<?php

namespace Tests\Feature;

use App\KycTemplate;
use App\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\DB;
use Laravel\Passport\Passport;
use Tests\TestCase;

/** The data behind the KYC pages in the back office */
class KycPagesTest extends TestCase
{
    use RefreshDatabase;

    protected function setUp(): void
    {
        parent::setUp();

        $user = User::create(['email' => 'pages@example.test', 'first_name' => 'T', 'last_name' => 'A', 'password' => 'x'])->fresh();
        $user->attachRole(\HttpOz\Roles\Models\Role::firstOrCreate(['slug' => 'god'], ['name' => 'God']));
        Passport::actingAs($user);

        // Stored newest first, so that the order of the rows is not already right by accident
        foreach (range(25, 1) as $id) {
            DB::table('kyc_templates')->insert([
                'id' => $id, 'attestation_hash' => "0xHash$id", 'system_ta_account' => '0x1', 'owner' => 'ORIGINATOR', 'coin_token' => $id % 2 ? 'BTC' : 'ETH',
                'sender_ta_address' => $id === 7 ? '0xAbCdEf' : '0x0', 'status' => 'START', 'webhook_status' => 'START', 'ivms_status' => 'START',
            ]);
        }
    }

    private function ids(array $query): array
    {
        return array_column($this->getJson('/api/v1/kyctemplates?'.http_build_query($query))->assertOk()->json('rows'), 'id');
    }

    public function test_given_25_records_when_paging_then_every_record_shows_once_in_order(): void
    {
        $pages = array_merge(...array_map(fn ($page) => $this->ids(['page' => $page, 'perPage' => 10]), [1, 2, 3]));

        $this->assertSame(range(1, 25), $pages);
    }

    public function test_given_equal_values_when_sorting_on_them_then_the_order_is_still_fixed(): void
    {
        $sql = [];
        DB::listen(function ($query) use (&$sql) { $sql[] = $query->sql; });
        $this->ids(['sort' => ['field' => 'coin_token', 'type' => 'desc'], 'perPage' => 10]);

        $this->assertStringContainsString('order by "coin_token" desc, "id" asc', implode("\n", $sql));
    }

    public function test_given_25_records_when_a_partner_system_reads_them_by_page_then_each_comes_once_oldest_first(): void
    {
        $sql = [];
        DB::listen(function ($query) use (&$sql) { $sql[] = $query->sql; });
        $ids = [];
        foreach ([1, 2, 3] as $page) {
            $answer = $this->getJson("/api/v1/server/get_kyc_templates?searchTerm=0xhash&perPage=10&page=$page")->assertOk()->assertJson(['totalRecords' => 25]);
            array_push($ids, ...array_column($answer->json('rows'), 'id'));
        }

        $this->assertSame(range(1, 25), $ids);
        // SQLite returns this order by itself, PostgreSQL does not
        $this->assertStringContainsString('order by "id" asc limit 10', implode("\n", $sql));
    }

    public function test_given_an_address_with_capitals_when_searching_without_them_then_it_is_found(): void
    {
        $this->assertSame([7], $this->ids(['searchTerm' => '0xabcdef']));

        // SQLite always ignores capitals, so check what PostgreSQL would run
        $this->assertSame(5, substr_count(KycTemplate::on('pgsql')->search('0xabcdef')->toSql(), ' ilike '), 'searched columns that ignore capitals');
    }

    public function test_given_one_record_when_opening_its_details_then_the_totals_count_only_its_own_rows(): void
    {
        foreach (['A' => 1, 'B' => 1, 'C' => 2] as $state => $id) {
            DB::table('state_histories')->insert(['model_type' => KycTemplate::class, 'model_id' => $id, 'field' => 'status', 'from' => null, 'to' => $state, 'created_at' => now(), 'updated_at' => now()]);
        }

        $history = $this->getJson('/api/v1/kyc-template-data-state-machine?filter=kycTemplateId|1')->assertOk();
        $this->assertSame([2, ['A', 'B']], [$history->json('totalRecords'), array_column($history->json('rows'), 'to')]);
        $this->assertNotNull($history->json('rows.0.date'));

        foreach (['webhook', 'ivms'] as $kind) {
            $this->getJson("/api/v1/kyc-template-$kind-state-machine?filter=kycTemplateId|1")->assertOk()->assertJson(['totalRecords' => 0, 'rows' => []]);
        }

        $details = $this->getJson('/api/v1/kyc-template-details?filter=kycTemplateId|1')->assertOk();
        $this->assertSame(count($details->json('rows')), $details->json('totalRecords'));
        $this->getJson('/api/v1/kyc-template-data-state-machine?filter=kycTemplateId|999')->assertNotFound();
    }
}
