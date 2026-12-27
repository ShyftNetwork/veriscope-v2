<?php

namespace App\Jobs;

use App\Support\OutboundUrl;
use GuzzleHttp\Client;
use GuzzleHttp\ClientInterface;
use Spatie\WebhookServer\CallWebhookJob;

/**
 * Never follows redirects. Calls marked with the `counterparty` meta flag go to
 * a URL another trust anchor published on chain, so they may only reach public
 * addresses, pinned to the address that was checked (no DNS rebinding).
 */
class SafeWebhookJob extends CallWebhookJob
{
    protected function getClient(): ClientInterface
    {
        $options = ['allow_redirects' => false];

        if (! empty($this->meta['counterparty'])) {
            $address = OutboundUrl::publicAddress($this->webhookUrl);
            $parts = parse_url($this->webhookUrl);
            $port = $parts['port'] ?? (strtolower($parts['scheme']) === 'https' ? 443 : 80);
            $target = str_contains($address, ':') ? "[$address]" : $address;

            $options['proxy'] = '';
            $options['curl'] = [CURLOPT_RESOLVE => [trim($parts['host'], '[]').":$port:$target"]];
        }

        return app()->makeWith(Client::class, ['config' => $options]);
    }
}
