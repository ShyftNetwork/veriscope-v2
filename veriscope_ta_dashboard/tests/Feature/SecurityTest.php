<?php

namespace Tests\Feature;

use App\PasswordSecurity;
use App\Mail\ForgotPasswordRequest;
use App\Support\OutboundUrl;
use App\Support\TaNodeClient;
use App\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Event;
use Illuminate\Support\Facades\Hash;
use Illuminate\Support\Facades\Mail;
use Illuminate\Support\Facades\Password;
use Tests\TestCase;

class SecurityTest extends TestCase
{
    use RefreshDatabase;

    private function user(bool $twoFactor = false): User
    {
        $user = User::create([
            'first_name' => 'Test', 'last_name' => 'Admin',
            'email' => 'admin@example.test', 'password' => Hash::make('Original-Passw0rd'),
        ])->fresh();

        if ($twoFactor) {
            PasswordSecurity::create([
                'user_id' => $user->id, 'google2fa_enable' => 1,
                'google2fa_secret' => app('pragmarx.google2fa')->generateSecretKey(),
            ]);
        }

        return $user;
    }

    private function hasApiCookie($response): bool
    {
        return collect($response->headers->getCookies())->contains(fn ($c) => $c->getName() === 'laravel_token');
    }

    public function test_password_cannot_be_set_without_a_token(): void
    {
        $user = $this->user();

        $this->post('/auth/password/assign', [
            'token' => '', 'email' => $user->email, 'legal_agree' => 1,
            'password' => 'Changed-Passw0rd', 'password_confirmation' => 'Changed-Passw0rd',
        ]);

        $this->assertGuest();
        $this->assertTrue(Hash::check('Original-Passw0rd', $user->fresh()->password));
    }

    public function test_session_awaiting_otp_gets_no_api_cookie(): void
    {
        $this->actingAs($this->user(twoFactor: true));

        foreach (['/', '/2fa', '/errors/404', '/dashboard'] as $uri) {
            $this->assertFalse($this->hasApiCookie($this->get($uri)), "API cookie issued on $uri before OTP");
        }
    }

    public function test_session_awaiting_otp_cannot_reach_passport_or_broadcast_auth(): void
    {
        $this->actingAs($this->user(twoFactor: true));

        // The OTP prompt is served in place of the route (as HTTP 200 on GET)
        foreach (['/oauth/scopes', '/oauth/personal-access-tokens', '/horizon/api/stats'] as $uri) {
            $this->get($uri)->assertViewIs('auth.google2fa');
        }

        $this->postJson('/oauth/personal-access-tokens', ['name' => 'x'])->assertStatus(400);
        $this->postJson('/broadcasting/auth', ['channel_name' => 'private-user.1', 'socket_id' => '1.1'])->assertStatus(400);
    }

    public function test_session_awaiting_otp_cannot_disable_or_replace_two_factor(): void
    {
        $user = $this->user(twoFactor: true);
        $this->actingAs($user);

        $this->post('/disable2fa', ['current-password' => 'Original-Passw0rd']);
        $this->post('/generate2faSecret');

        $rows = PasswordSecurity::where('user_id', $user->id)->get();
        $this->assertCount(1, $rows);
        $this->assertEquals(1, $rows[0]->google2fa_enable);
    }

    public function test_otp_guesses_are_limited_and_a_valid_code_unlocks_the_session(): void
    {
        $user = $this->user(twoFactor: true);
        $this->actingAs($user);
        $input = config('google2fa.otp_input');

        $code = app('pragmarx.google2fa')->getCurrentOtp($user->passwordSecurity->google2fa_secret);
        $this->post('/2faVerify', [$input => $code]);
        $this->assertTrue($this->hasApiCookie($this->get('/2fa')));

        $this->flushSession();
        $this->actingAs($user);
        $wrong = $code === '000000' ? '111111' : '000000';
        for ($i = 0; $i < 5; $i++) {
            $this->assertNotSame(429, $this->post('/2faVerify', [$input => $wrong])->status());
        }
        $this->post('/2faVerify', [$input => $wrong])->assertStatus(429);
    }

    public function test_password_reset_token_is_single_use_and_does_not_reveal_accounts(): void
    {
        Mail::fake();
        $user = $this->user();
        $known = $this->from('/password/reset')->post('/password/email', ['email' => $user->email]);
        $unknown = $this->from('/password/reset')->post('/password/email', ['email' => 'nobody@example.test']);
        $this->assertSame($known->getSession()->get('status'), $unknown->getSession()->get('status'));
        Mail::assertQueued(ForgotPasswordRequest::class, 1);

        $token = Password::broker()->createToken($user);
        $reset = fn ($token, $password) => $this->post('/password/reset', [
            'token' => $token, 'email' => $user->email, 'password' => $password, 'password_confirmation' => $password,
        ]);

        $reset('', 'Empty-Passw0rd');
        $reset('wrong', 'Wrong-Passw0rd');
        $this->assertTrue(Hash::check('Original-Passw0rd', $user->fresh()->password));

        $reset($token, 'Second-Passw0rd');
        $this->assertTrue(Hash::check('Second-Passw0rd', $user->fresh()->password));
        $this->app['auth']->guard()->logout();
        $reset($token, 'Third-Passw0rd');
        $this->assertTrue(Hash::check('Second-Passw0rd', $user->fresh()->password));
    }

    public function test_email_change_requires_the_password(): void
    {
        $user = $this->user();
        $this->actingAs($user);
        $this->put('/auth/email/manage', ['email' => 'new@example.test', 'confirm_email' => 'new@example.test']);
        $this->assertSame('admin@example.test', $user->fresh()->email);
    }

    public function test_node_calls_are_signed_and_parameters_cannot_be_injected(): void
    {
        $sent = [];
        $stack = \GuzzleHttp\HandlerStack::create(new \GuzzleHttp\Handler\MockHandler([new \GuzzleHttp\Psr7\Response(200)]));
        $stack->push(\GuzzleHttp\Middleware::history($sent));
        $this->app->instance(\GuzzleHttp\Client::class, new \GuzzleHttp\Client(['handler' => $stack]));

        (new TaNodeClient)->get('/ta-set-key-value-pair', ['ta_key_value' => 'x&account=0xother']);

        parse_str($sent[0]['request']->getUri()->getQuery(), $query);
        $this->assertSame(['ta_key_value' => 'x&account=0xother'], $query);
        $this->assertStringStartsWith('Bearer ', $sent[0]['request']->getHeaderLine('Authorization'));
    }

    public function test_webhooks_only_go_to_public_addresses(): void
    {
        foreach (['http://127.0.0.1:8080/', 'http://169.254.169.254/', 'http://10.0.0.1/', 'http://[::1]/', 'http://[::ffff:127.0.0.1]/', 'http://[fd00::1]/', 'http://100.64.0.1/', 'http://0.0.0.0/', 'file:///etc/passwd', 'gopher://8.8.8.8/', '', null] as $url) {
            try {
                OutboundUrl::publicAddress($url);
                $this->fail("$url was allowed");
            } catch (\InvalidArgumentException $e) {
                $this->addToAssertionCount(1);
            }
        }

        $this->assertSame('8.8.8.8', OutboundUrl::publicAddress('https://8.8.8.8/kyc-template'));
        $this->assertSame(\App\Jobs\SafeWebhookJob::class, config('webhook-server.webhook_job'));
    }

    public function test_registration_is_closed(): void
    {
        $this->get('/register')->assertNotFound();
    }

    public function test_webhook_fails_closed_when_no_secret_is_configured(): void
    {
        foreach ([null, ''] as $secret) {
            config(['shyft.webhook_client_secret' => $secret]);
            $headers = $secret === null ? [] : ['X-WEBHOOK-TOKEN' => ''];
            $response = $this->postJson('/webhook', ['obj' => ['message' => 'ta-ping']], $headers);
            $this->assertNotSame(200, $response->status());
        }
    }

    public function test_private_keys_are_never_broadcast_or_stored(): void
    {
        $user = $this->user();
        $broadcast = null;
        Event::listen(\App\Events\ContractsInstantiate::class, function ($e) use (&$broadcast) { $broadcast = $e->data; });

        $this->postJson('/webhook', ['obj' => [
            'message' => 'create-new-user-account', 'user_id' => $user->id,
            'data' => [['account' => [
                'prefname' => 'x', 'address' => '0xabc', 'private_key' => 'SENTINEL-KEY', 'public_key' => 'pub',
                'signature_hash' => ['SignatureHash' => 'h', 'Signature' => ['r' => '1']],
            ]]],
        ]], ['X-WEBHOOK-TOKEN' => config('shyft.webhook_client_secret')])->assertOk();

        $this->assertNotNull($broadcast);
        $this->assertStringNotContainsString('SENTINEL-KEY', json_encode($broadcast));
        $this->assertSame(1, \App\TrustAnchor::count());
        $this->assertSame([], \App\Support\StoredPrivateKeys::columns('trust_anchors'));
    }

    public function test_kyc_template_errors_do_not_leak_traces(): void
    {
        $body = $this->postJson('/kyc-template', ['kycTemplate' => 'nonsense'])->getContent();
        $this->assertStringNotContainsString('"trace"', $body);
        $this->assertStringNotContainsString(base_path(), stripslashes($body));
    }

    public function test_websocket_secret_is_never_the_published_default(): void
    {
        $this->assertNotContains(config('broadcasting.connections.pusher.secret'), [null, '', 'websocketkeysecret']);
        $this->assertSame(config('broadcasting.connections.pusher.secret'), config('websockets.apps.0.secret'));
    }

    public function test_api_tokens_cannot_be_changed_by_a_link(): void
    {
        $user = $this->user();
        $this->actingAs($user)->get('/dashboard/tokens/create')->assertStatus(405);
        $this->actingAs($user)->get('/dashboard/tokens/revoke/abc')->assertStatus(405);

        $this->artisan('migrate', ['--path' => base_path('vendor/laravel/passport/database/migrations'), '--realpath' => true]);
        \DB::table('oauth_access_tokens')->insert(['id' => 'abc', 'user_id' => $user->id, 'client_id' => 1, 'revoked' => 0]);
        $this->actingAs($user)->post('/dashboard/tokens/revoke/abc')->assertRedirect('dashboard/tokens');
        $this->assertEquals(1, \DB::table('oauth_access_tokens')->where('id', 'abc')->value('revoked'));
    }

    public function test_kyc_template_is_rate_limited(): void
    {
        for ($i = 0; $i < 120; $i++) {
            $this->assertNotSame(429, $this->postJson('/kyc-template', [])->status());
        }
        $this->postJson('/kyc-template', [])->assertStatus(429);
    }

    public function test_generated_shyft_user_has_a_matching_key_and_address(): void
    {
        $data = app(\App\Http\Controllers\Api\Server\ContractsController::class)
            ->create_shyft_user(request())->getData(true);

        $this->assertMatchesRegularExpression('/^[0-9a-f]{64}$/', $data['private_key']);
        $this->assertMatchesRegularExpression('/^0x[0-9a-f]{40}$/', $data['account_address']);
        $this->assertSame($data['account_address'], \App\Support\EthereumToolsUtils::privateKeyToAddress($data['private_key']));

        // Known pair, so a shared mistake in both calls above would be caught
        $this->assertSame('0x7e5f4552091a69125d5dfcb7b8c2659029395bdf',
            strtolower(\App\Support\EthereumToolsUtils::privateKeyToAddress(str_repeat('0', 63).'1')));
    }
}
