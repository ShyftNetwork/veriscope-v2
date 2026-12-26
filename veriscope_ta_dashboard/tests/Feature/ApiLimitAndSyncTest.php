<?php

namespace Tests\Feature;

use App\Support\LatestBlock;
use App\User;
use GuzzleHttp\Client;
use GuzzleHttp\Handler\MockHandler;
use GuzzleHttp\HandlerStack;
use GuzzleHttp\Psr7\Response;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Laravel\Passport\Passport;
use Tests\TestCase;

class ApiLimitAndSyncTest extends TestCase
{
    use RefreshDatabase;

    public function test_an_api_request_counts_once_towards_the_limit()
    {
        Passport::actingAs(User::create(['email' => 'limit@example.test', 'first_name' => 'T', 'last_name' => 'A', 'password' => 'x'])->fresh());

        for ($i = 1; $i <= 200; $i++) {
            $this->getJson('/api/v1/countries')->assertOk()->assertHeader('X-RateLimit-Remaining', 200 - $i);
        }
        $this->getJson('/api/v1/countries')->assertStatus(429);
    }

    private function problem($block): ?string
    {
        $mock = new MockHandler([new Response(200, [], json_encode(['jsonrpc' => '2.0', 'id' => 1, 'result' => $block]))]);

        return LatestBlock::problem(new Client(['handler' => HandlerStack::create($mock)]));
    }

    public function test_only_a_recent_latest_block_counts_as_synced()
    {
        $this->assertNull($this->problem(['number' => '0x9b5510', 'timestamp' => '0x' . dechex(time() - 75)]));
        $this->assertStringContainsString('latest block is 457000', $this->problem(['number' => '0x6f928', 'timestamp' => '0x' . dechex(time() - 3600)]));
        $this->assertStringContainsString('not fully synced', $this->problem(['number' => '0x0', 'timestamp' => '0x0']));
        $this->assertStringContainsString('did not return', $this->problem(null));
    }
}
