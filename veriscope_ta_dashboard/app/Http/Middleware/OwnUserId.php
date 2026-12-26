<?php

namespace App\Http\Middleware;

use Closure;

/** The {id} in the address must be the user who is signed in, or who owns the API token. */
class OwnUserId
{
    public function handle($request, Closure $next)
    {
        abort_unless((string) $request->user()->id === (string) $request->route('id'), 403);

        return $next($request);
    }
}
