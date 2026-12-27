<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\Log;

class RedirectIfAccessRevoked
{
    /**
     * Handle an incoming request.
     *
     * @param  \Illuminate\Http\Request  $request
     * @param  \Closure  $next
     * @return mixed
     */
    public function handle($request, Closure $next)
    {
        if(Auth::check()) {
            if(Auth::user()->status != 'active') {
              $status = Auth::user()->status;

              // API guards are stateless: nothing to log out of, just refuse
              if($request->is('api/*')) {
                return response()->json(['message' => 'Account '.$status], 403);
              }

              Auth::logout();
              return redirect('/errors/'.$status);
            }
        }
        return $next($request);
    }
}
