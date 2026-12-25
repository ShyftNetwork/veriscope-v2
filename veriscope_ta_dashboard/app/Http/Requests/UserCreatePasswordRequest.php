<?php

namespace App\Http\Requests;

use Illuminate\Foundation\Http\FormRequest;
use App\User;

class UserCreatePasswordRequest extends FormRequest
{
    /**
     * Determine if the user is authorized to make this request.
     *
     * @return bool
     */
    public function authorize()
    {
        $token = $this->input('token');
        $email = $this->input('email');

        // A missing/empty token must never authorize anything: in the query
        // builder `where('remember_token', null)` compiles to `IS NULL`, which
        // would match every account whose remember_token has not been set
        // (i.e. essentially every account). Require a non-empty token/email and
        // explicitly exclude NULL remember_token rows.
        if (! is_string($token) || trim($token) === ''
            || ! is_string($email) || trim($email) === '') {
            return false;
        }

        // only allow users where a non-null remember_token matches the email
        return User::whereNotNull('remember_token')
            ->where('remember_token', $token)
            ->where('email', $email)
            ->exists();
    }

    /**
     * Get the validation rules that apply to the request.
     *
     * @return array
     */
    public function rules()
    {
        return [
            'password' => 'required|min:8|regex:/^(?=.*[a-z])(?=.*[A-Z])(?=.*\d).+$/|confirmed',
            'legal_agree' => 'required',
        ];
    }

    /**
     * Get the error messages for the defined validation rules.
     *
     * @return array
     */
    public function messages()
    {
        return [
            'password.regex' => 'Password must contain one lowercase letter, one uppercase letter, and one number.',
            'legal_agree.required' => 'You must agree to the terms of use and privacy policy.',
        ];
    }
}
