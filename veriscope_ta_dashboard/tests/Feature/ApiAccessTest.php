<?php

namespace Tests\Feature;

use App\User;
use HttpOz\Roles\Models\Role;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\DB;
use Laravel\Passport\Passport;
use Tests\TestCase;

class ApiAccessTest extends TestCase
{
    use RefreshDatabase;

    private function user(string $name, ?string $group = null): User
    {
        $user = User::create(['email' => "$name@example.test", 'first_name' => $name, 'last_name' => 'T', 'password' => 'x']);
        if ($group) {
            $user->attachRole(Role::firstOrCreate(['slug' => "test-$group"], ['name' => $group, 'group' => $group]));
        }

        return $user->fresh();
    }

    public function test_provider_keys_are_not_in_the_api_but_stay_on_the_settings_page(): void
    {
        DB::table('blockchain_analytics_providers')->update(['key' => 'provider-key-1', 'secret_key' => 'provider-secret-1', 'secret_key_exists' => true]);
        $admin = $this->user('admin', 'admin');
        $provider = DB::table('blockchain_analytics_providers')->value('id');
        DB::table('blockchain_analytics_addresses')->insert(['blockchain_analytics_provider_id' => $provider, 'crypto_address' => '0x1', 'response_status_code' => 200, 'response' => '{}']);

        Passport::actingAs($admin);
        foreach (['v1/server/get-blockchain-analytics-providers', 'v1/baProviders', 'v1/blockchain-analytics-addresses?page=1&perPage=10&sort={"field":"id","type":"asc"}'] as $url) {
            $body = $this->getJson("/api/$url")->assertOk()->assertSee('Crystal')->getContent();
            $this->assertStringNotContainsString('provider-key-1', $body, $url);
            $this->assertStringNotContainsString('provider-secret-1', $body, $url);
        }

        $this->app['auth']->forgetGuards();
        $this->actingAs($admin, 'web')->get(route('blockchain.analytics'))->assertOk()->assertSee('provider-key-1')->assertSee('provider-secret-1');
    }

    public function test_a_user_reaches_only_their_own_accounts(): void
    {
        [$one, $two] = [$this->user('one'), $this->user('two')];
        foreach ([$one, $two] as $user) {
            DB::table('trust_anchors')->insert(['user_id' => $user->id, 'ta_prefname' => $user->first_name, 'account_address' => "0x{$user->first_name}"]);
        }
        Passport::actingAs($one);

        $this->getJson("/api/v1/contracts/trust-anchor/{$one->id}/ta-get-trust-anchors")->assertOk()->assertJsonCount(1)->assertSee('0xone');
        $this->getJson("/api/v1/contracts/trust-anchor/{$two->id}/ta-get-trust-anchors")->assertForbidden();

        $routes = collect(app('router')->getRoutes())->filter(fn ($r) => str_starts_with($r->uri(), 'api/v1/contracts/trust-anchor/{id}/'));
        $this->assertGreaterThan(10, $routes->count());
        foreach ($routes as $route) {
            $url = '/'.str_replace(['{id}', '/{type?}'], [$two->id, ''], $route->uri());
            $this->json($route->methods()[0], $url, ['account' => '0xone'])->assertForbidden();
        }

        // Their own address, but an account of someone else
        $fields = array_fill_keys(['legal_person_name', 'ta_key_name', 'ta_key_value'], 'changed') + ['account' => '0xtwo'];
        foreach (['ta-save-ivms', 'export-ivms-data', 'ta-set-key-value-pair', 'ta-assign-crypto-address'] as $action) {
            $this->postJson("/api/v1/contracts/trust-anchor/{$one->id}/$action", $fields)->assertNotFound();
        }
    }

    public function test_only_admins_can_delete_or_rewrite_data(): void
    {
        $actions = [
            ['DELETE', 'delete_sandbox_templates'], ['GET', 'refresh_event_sync'], ['POST', 'edit-latest-block-event/1'],
            ['POST', 'upload_addresses'], ['DELETE', 'upload_addresses'], ['POST', 'rescan_attestations'],
        ];
        Passport::actingAs($this->user('member', 'member'));
        foreach ($actions as [$method, $url]) {
            $this->json($method, "/api/v1/server/$url")->assertForbidden();
        }
        $this->getJson('/api/v1/server/get_kyc_templates')->assertOk();

        Passport::actingAs($this->user('admin', 'admin'));
        // Past the door. SQLite does not know the ILIKE that follows, so the result does not matter here
        $this->assertNotSame(403, $this->deleteJson('/api/v1/server/delete_sandbox_templates')->status());
    }
}
