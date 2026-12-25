<?php

namespace App\Http\Controllers\Api\Server;

use Illuminate\Http\Request;
use App\Http\Controllers\Controller;
use Illuminate\Support\Facades\Log;
use App\Plugins\SystemChecks\SystemChecksManager;

class SystemChecksController extends Controller
{
    public function index()
    {
        $systemChecks = SystemChecksManager::runAllChecksForAPI();

        // Reachable without a token for uptime monitoring: status only, no details
        if (! auth('api')->check()) {
            $systemChecks = array_map(fn ($check) => ['success' => $check['success']], $systemChecks);
        }

        return response()->json($systemChecks);
    }
}
