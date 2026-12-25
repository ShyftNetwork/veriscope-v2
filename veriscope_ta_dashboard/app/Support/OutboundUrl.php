<?php

namespace App\Support;

use InvalidArgumentException;

/**
 * Validates URLs that come from other parties (API_URL values published on
 * chain) before this server connects to them.
 */
class OutboundUrl
{
    /**
     * Resolve the URL's host and return a public IP address to connect to.
     *
     * @throws InvalidArgumentException when any address is private or reserved
     */
    public static function publicAddress(?string $url): string
    {
        $parts = parse_url((string) $url);
        $host = trim($parts['host'] ?? '', '[]');

        if (! in_array(strtolower($parts['scheme'] ?? ''), ['http', 'https'], true) || $host === '') {
            throw new InvalidArgumentException('Webhook URL must be an http(s) URL');
        }

        $addresses = filter_var($host, FILTER_VALIDATE_IP) ? [$host] : self::resolve($host);

        if ($addresses === []) {
            throw new InvalidArgumentException('Webhook host does not resolve');
        }

        foreach ($addresses as $address) {
            if (! self::isPublic($address)) {
                throw new InvalidArgumentException('Webhook host resolves to a non-public address');
            }
        }

        return $addresses[0];
    }

    private static function resolve(string $host): array
    {
        $v4 = @gethostbynamel($host) ?: [];
        $v6 = array_column(@dns_get_record($host, DNS_AAAA) ?: [], 'ipv6');

        return array_merge($v4, $v6);
    }

    private static function isPublic(string $address): bool
    {
        $packed = inet_pton($address);

        // IPv6 forms that embed an IPv4 address: judge the embedded address
        if (strlen($packed) === 16) {
            $prefix = substr($packed, 0, 12);
            if ($prefix === str_repeat("\0", 10)."\xff\xff" || $prefix === "\0\x64\xff\x9b".str_repeat("\0", 8)) {
                return self::isPublic(inet_ntop(substr($packed, 12)));
            }
        } elseif ((ord($packed[0]) === 100 && (ord($packed[1]) & 0xC0) === 64) || ord($packed[0]) >= 224) {
            return false; // carrier-grade NAT, multicast
        }

        return filter_var($address, FILTER_VALIDATE_IP, FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE) !== false;
    }
}
