<?php

namespace App\Http\Controllers;

use Illuminate\Http\Request;
use Illuminate\Support\Facades\Auth;
use App\PasswordSecurity;
use Hash;

class PasswordSecurityController extends Controller
{
    public function show2faForm(Request $request){
      $user = Auth::user();

      $google2fa_url = "";
      if($user->passwordSecurity()->exists()){
          $google2fa = app('pragmarx.google2fa');
          /*
          if(config('app.env')!=='production') {
            $google2fa->setAllowInsecureCallToGoogleApis(true);
          }
          */
          $google2fa_url = $google2fa->getQRCodeInline(
              config('app.name'),
              $user->email,
              $user->passwordSecurity->google2fa_secret
          );
      }
      $data = array(
          'user' => $user,
          'google2fa_url' => $google2fa_url
      );
      return view('auth.2fa')->with('data', $data);
    }

    public function generate2faSecret(Request $request){
        $user = Auth::user();
        // Initialise the 2FA class
        $google2fa = app('pragmarx.google2fa');

        // One record per user, and never replace the secret of an active 2FA setup
        if($user->passwordSecurity && $user->passwordSecurity->google2fa_enable) {
            return redirect('/2fa')->with('error',"2FA is already enabled.");
        }

        PasswordSecurity::updateOrCreate(['user_id' => $user->id], [
            'google2fa_enable' => 0,
            'google2fa_secret' => $google2fa->generateSecretKey(),
        ]);

        return redirect('/2fa')->with('success',"Secret Key is generated, Please verify Code to Enable 2FA");
    }

    public function enable2fa(Request $request){
        $user = Auth::user();
        $google2fa = app('pragmarx.google2fa');
        $secret = $request->input('verify-code');
        $valid = $google2fa->verifyKey($user->passwordSecurity->google2fa_secret, $secret);
        if($valid){
            $user->passwordSecurity->google2fa_enable = 1;
            $user->passwordSecurity->save();
            return redirect('2fa')->with('success',"2FA is Enabled Successfully.");
        }else{
            return redirect('2fa')->with('error',"Invalid Verification Code, Please try again.");
        }
    }

    public function disable2fa(Request $request){
        if (!(Hash::check((string) $request->input('current-password'), Auth::user()->password))) {
            // The passwords matches
            return redirect()->back()->with("error","Your  password does not matches with your account password. Please try again.");
        }

        $user = Auth::user();

        if (!$user->passwordSecurity || !app('pragmarx.google2fa')->verifyKey($user->passwordSecurity->google2fa_secret, (string) $request->input('verify-code'))) {
            return redirect()->back()->with("error","Invalid Verification Code, Please try again.");
        }

        $user->passwordSecurity->google2fa_enable = 0;
        $user->passwordSecurity->save();
        return redirect('/2fa')->with('success',"2FA is now Disabled.");
    }

}
