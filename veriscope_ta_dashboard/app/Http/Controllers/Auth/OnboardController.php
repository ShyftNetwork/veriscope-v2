<?php

namespace App\Http\Controllers\Auth;

use App\User;
use App\Http\Controllers\Controller;
use Session;
use Illuminate\Support\Facades\Hash;
use Illuminate\Support\Facades\Validator;
use Illuminate\Foundation\Auth\RegistersUsers;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\Storage;
use Illuminate\Support\Facades\File;

class OnboardController extends Controller
{

  /**
   * Create a new controller instance.
   *
   * @return void
   */
  public function __construct()
  {
      //$this->middleware('guest')->except(['kyc', 'welcome']);
  }

    /**
     * Update password from the settings page
     *
     * @return \Illuminate\Http\Response
     */


    public function passwordUpdate()
    {
      $input = request()->all();
      $this->validate(request(), [
        'old_password'    => 'required|string',
        'password'        => 'required|min:8|regex:/^(?=.*[a-z])(?=.*[A-Z])(?=.*\d).+$/|confirmed',
      ]);

      $password = bcrypt($input['password']);

      if(Hash::check($input['old_password'], Auth::user()->password)) {
        Auth::user()->update(['password' => $password]);
        Session::flash('flash_message', 'Successfully updated password.');
        Session::flash('flash_type', 'success');
      } else {
        Session::flash('flash_message', 'Your old password does not match.');
        Session::flash('flash_type', 'error');
        return redirect()->back();
      }

      return redirect()->route('settings');
    }


    /**
     * Update email from the settings page
     *
     * @return \Illuminate\Http\Response
     */


    public function emailUpdate()
    {
      $input = request()->all();

      // The email address receives password reset links, so changing it needs the password
      $this->validate(request(), [
        'email'            => 'required|string|email|max:255|unique:users,email,'.Auth::id(),
        'confirm_email'    => 'required|same:email',
        'current_password' => 'required|current_password:web',
      ]);

      $email = $input['email'];
      if(Auth::user()->update(['email' => $email])) {
        Session::flash('flash_message', 'Successfully updated email.');
        Session::flash('flash_type', 'success');
      } else {
        Session::flash('flash_message', 'There was an error updating your email.');
        Session::flash('flash_type', 'error');
      }


      return redirect()->route('settings');
    }

    /**
     * Collect additional data and build job in the state machine for 4stop verification
     *
     * @return \Illuminate\Http\Response
     */


    public function kyc()
    {
        if(Auth::user()->isMember()) {
            return redirect()->route('shyft-id');
        }
        return response()->view('.auth.kyc');
    }

}
