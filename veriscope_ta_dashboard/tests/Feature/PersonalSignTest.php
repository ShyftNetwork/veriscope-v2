<?php

namespace Tests\Feature;

use App\Rules\CryptoSignatureHash;
use App\Support\EthereumToolsUtils;
use Tests\TestCase;

class PersonalSignTest extends TestCase
{
    /** About 1 in 90 signatures has a value that starts with zeros. It used to be cut off. */
    public function test_every_signature_is_accepted_by_our_own_check()
    {
        $short = 0;

        // The first key gives such a signature
        foreach (['user or5', ...range(1, 20)] as $seed) {
            $key = hash('sha256', "local test only $seed");
            $made = EthereumToolsUtils::personalSign($key, 'VERISCOPE_USER', 1);

            $this->assertSame([66, 66, 4], array_map('strlen', [$made['r'], $made['s'], $made['v']]));
            $short += str_starts_with($made['r'], '0x00') || str_starts_with($made['s'], '0x00');

            $rule = new CryptoSignatureHash(
                EthereumToolsUtils::privateKeyToAddress($key),
                EthereumToolsUtils::privateKeyToPublicKey($key),
                json_encode(['r' => $made['r'], 's' => $made['s'], 'v' => $made['v']])
            );
            $this->assertTrue($rule->passes('user_signature_hash', $made['hash']));
        }

        $this->assertGreaterThan(0, $short);
    }
}
