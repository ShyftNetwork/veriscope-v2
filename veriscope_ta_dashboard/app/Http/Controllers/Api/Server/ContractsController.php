<?php

namespace App\Http\Controllers\Api\Server;

use Illuminate\Http\Request;
use App\Support\TaNodeClient;
use App\Http\Controllers\Controller;
use Illuminate\Support\Facades\Log;
use App\Http\Requests\{SetV3AttestationRequest};
use App\{Country};
use App\Support\EthereumToolsUtils;

class ContractsController extends Controller
{
      /**
     * Create a new controller instance.
     *
     * @return void
     */
    public function __construct()
    {
    }

    /**
    * Create action for new entity
    *
    * @param  App\Http\Requests\SetV3AttestationRequest $request
    * @return \Illuminate\Http\Response
    */

    public function ta_set_v3_attestation(SetV3AttestationRequest $request)
    {
        $input = $request->all();

        $input['user_id'] = auth()->user()->id;

        $res = (new TaNodeClient)->get('/ta-set-v3-attestation', $input);
        if ($res->getStatusCode() == 200) {
            $response = json_decode($res->getBody());
            Log::debug('ContractsController ta_set_v3_attestation');
            Log::debug($response);
        } else {
            Log::error('ContractsController ta_set_v3_attestation: ' . $res->getStatusCode());
        }

        return response()->json([]);
    }


    /**
    * Create Shyft User
    *
    * @param  \Illuminate\Http\Request  $request
    * @return \Illuminate\Http\Response
    */
    public function create_shyft_user(Request $request)
    {
        $privateKey = EthereumToolsUtils::generateNewPrivateKey();
        $data = [
            'address' => EthereumToolsUtils::privateKeyToAddress($privateKey),
            'privateKey' => $privateKey,
            'publicKey'  => EthereumToolsUtils::privateKeyToPublicKey($privateKey),
          ];

        $message = "VERISCOPE_USER";
        $signed_message = EthereumToolsUtils::personalSign($data['privateKey'], $message, 1);

        return response()->json([
            'account_address' => $data['address'],
            'private_key' => $data['privateKey'],
            'public_key' => $data['publicKey'],
            'message' => $message,
            'signature_hash' => $signed_message["hash"],
            'signature' => [
              'r' => $signed_message["r"],
              's' => $signed_message["s"],
              'v' => $signed_message["v"]
            ]
          ]);
    }

    /**
    * Get all jurisdictions
    *
    * @param  \Illuminate\Http\Request  $request
    * @return \Illuminate\Http\Response
    */
    public function get_jurisdictions(Request $request)
    {
        $data = Country::select('id', 'sortname', 'name', 'created_at', 'updated_at')->get();

        return response()->json($data);
    }
}
