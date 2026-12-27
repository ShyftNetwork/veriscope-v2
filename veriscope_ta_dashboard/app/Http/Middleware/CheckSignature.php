<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;

class CheckSignature
{

    public function handle(Request $request, Closure $next)
    {

      $webhook_token = $request->header('X-WEBHOOK-TOKEN');

      $signingSecret = config('shyft.webhook_client_secret');

      // An unset secret must reject every request, not match a missing header
      if(!is_string($signingSecret) || $signingSecret === '' || !hash_equals($signingSecret, (string) $webhook_token)){
        return abort(503);
      }

      return $next($request);

    }
}
