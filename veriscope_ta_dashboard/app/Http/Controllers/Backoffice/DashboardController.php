<?php

namespace App\Http\Controllers\Backoffice;

use App\{SmartContractAttestation, KycTemplate, TrustAnchorExtraDataUnique, VerifiedTrustAnchor, BlockchainAnalyticsAddress};
use Illuminate\Http\Request;
use App\Http\Controllers\Controller;
use Carbon\Carbon;
use Exception;
use App\Support\TaNodeClient;


class DashboardController extends Controller
{
    /**
     * Create a new controller instance.
     *
     * @return void
     */
    public function __construct()
    {
        $this->middleware('auth');
    }

    /**
     * Show the application dashboard.
     *
     * @return \Illuminate\Http\Response
     */
    public function index()
    {

        $verified_trust_anchors = VerifiedTrustAnchor::count();
        $trust_anchors = TrustAnchorExtraDataUnique::count();
        $attestations = SmartContractAttestation::count();
        $kyc_templates = KycTemplate::count();
        $ba_addresses = BlockchainAnalyticsAddress::count();


        return view('backoffice.dashboard', compact('verified_trust_anchors', 'trust_anchors', 'attestations', 'kyc_templates', 'ba_addresses'));
    }

    public function arena_auth(){

      return redirect('/arena/?token='.TaNodeClient::token(TaNodeClient::ARENA_AUDIENCE));

    }
}
