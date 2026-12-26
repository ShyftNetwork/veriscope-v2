<?php

namespace Tests;

use Illuminate\Contracts\Console\Kernel;
use Illuminate\Foundation\Testing\TestCase as BaseTestCase;

abstract class TestCase extends BaseTestCase
{
    public function createApplication()
    {
        $app = require __DIR__.'/../bootstrap/app.php';
        $app->make(Kernel::class)->bootstrap();

        return $app;
    }

    private static ?array $passportKeys = null;

    protected function setUp(): void
    {
        parent::setUp();

        // A throwaway pair, so that the tests do not need the keys of an install
        if (self::$passportKeys === null) {
            $key = openssl_pkey_new(['private_key_bits' => 2048, 'private_key_type' => OPENSSL_KEYTYPE_RSA]);
            openssl_pkey_export($key, $private);
            self::$passportKeys = ['passport.private_key' => $private, 'passport.public_key' => openssl_pkey_get_details($key)['key']];
        }
        config(self::$passportKeys);
    }
}
