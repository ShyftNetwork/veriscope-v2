<?php

namespace App\Http\Middleware;

use App\Support\Google2FAAuthenticator;
use Closure;
use Illuminate\Support\Facades\RateLimiter;

class Google2FAMiddleware
{
    const MAX_ATTEMPTS = 5;
    const DECAY_SECONDS = 300;

    /**
     * Handle an incoming request.
     *
     * @param  \Illuminate\Http\Request  $request
     * @param  \Closure  $next
     * @return mixed
     */
    public function handle($request, Closure $next)
    {
        $authenticator = app(Google2FAAuthenticator::class)->boot($request);

        // Logging out must work without a code
        if ($request->is('logout') || $authenticator->passesWithoutCode()) {
            return $next($request);
        }

        $key = '2fa-otp:'.$request->user()->getAuthIdentifier();
        $submitted = $request->filled(config('google2fa.otp_input'));

        if ($submitted) {
            abort_if(RateLimiter::tooManyAttempts($key, self::MAX_ATTEMPTS), 429);
            RateLimiter::hit($key, self::DECAY_SECONDS);
        }

        if ($authenticator->isAuthenticated()) {
            RateLimiter::clear($key);

            return $next($request);
        }

        return $authenticator->makeRequestOneTimePasswordResponse();
    }
}
