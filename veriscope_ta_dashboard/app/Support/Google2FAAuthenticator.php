<?php

namespace App\Support;

use PragmaRX\Google2FALaravel\Exceptions\InvalidSecretKey;
use PragmaRX\Google2FALaravel\Support\Authenticator;

class Google2FAAuthenticator extends Authenticator
{
    /**
     * True when no code is needed: no user, 2FA not enabled, or already verified.
     */
    public function passesWithoutCode(): bool
    {
        return $this->canPassWithoutCheckingOTP();
    }

    protected function canPassWithoutCheckingOTP()
    {
          if($this->noUserIsAuthenticated())
              return true;
          if(!$this->getUser()->passwordSecurity()->exists())
              return true;
          return
            !$this->getUser()->passwordSecurity->google2fa_enable ||
            !$this->isEnabled() ||
            $this->twoFactorAuthStillValid();
    }

    protected function getGoogle2FASecretKey()
    {
        $secret = $this->getUser()->passwordSecurity->{$this->config('otp_secret_column')};

        if (is_null($secret) || empty($secret)) {
            throw new InvalidSecretKey('Secret key cannot be empty.');
        }

        return $secret;
    }


}
