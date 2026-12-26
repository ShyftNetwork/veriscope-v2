<?php

namespace App\Http\Middleware;

use Closure;

/** Like group:admin, but answers API calls with 403 */
class AdminOnly
{
    public function handle($request, Closure $next)
    {
        abort_unless($request->user()->inGroup('admin'), 403);

        return $next($request);
    }
}
