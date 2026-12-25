<?php

namespace App\Http\Controllers\Api\Server;

use Illuminate\Http\Request;
use App\Support\TaNodeClient;
use App\Http\Controllers\Controller;
use Illuminate\Support\Facades\Log;
use App\{LatestBlockEvents};
use App\Http\Requests\{EditLatestBlockEventNumberRequest, RefreshEventSyncRequest};


class BlockEventsController extends Controller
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
      * Get all blockchain analytics providers
      *
      * @param  \Illuminate\Http\Request  $request
      * @return \Illuminate\Http\Response
      */

      public function getBlockEvents(Request $request)
      {
          $data = LatestBlockEvents::all();
          return response()->json($data);
      }

      public function getRefreshEventSync(RefreshEventSyncRequest $request)
      {

        $startBlock = $request->input('startBlock', 1);
        $res = (new TaNodeClient)->get('/refresh_event_sync', ['startBlock' => $startBlock]);
        if($res->getStatusCode() == 200) {
          return response()->json(['status' => 'success']);

        } else {
          return response()->json(['status' => 'fail']);
        }

      }

      public function editBlockEvent(EditLatestBlockEventNumberRequest $request, $id)
      {
          $input = $request->all();

          $event = LatestBlockEvents::where('id', $id)->firstOrFail();

          $event->block_number = (int) $input['block_number'];
          $event->save();
          return response()->json($event);
      }
}
