<?php

namespace App\Support;

use GuzzleHttp\Client;

/**
 * Nethermind can answer "not syncing" while it is still millions of blocks behind,
 * so the age of its latest block decides whether it has caught up.
 */
class LatestBlock
{
    // New blocks come every 30 (testnet) to 75 (mainnet) seconds
    const MAX_AGE_SECONDS = 600;

    /**
     * Returns why the node is not up to date, or null if it is.
     */
    public static function problem(Client $client): ?string
    {
        $response = $client->post('', ['json' => [
            'jsonrpc' => '2.0',
            'method' => 'eth_getBlockByNumber',
            'params' => ['latest', false],
            'id' => 1,
        ]]);
        $block = json_decode($response->getBody(), true)['result'] ?? null;

        if (!isset($block['number'], $block['timestamp'])) {
            return 'Nethermind did not return its latest block';
        }

        $time = hexdec($block['timestamp']);
        if (time() - $time <= self::MAX_AGE_SECONDS) {
            return null;
        }

        return 'Nethermind is not fully synced. Its latest block is ' . hexdec($block['number'])
            . ', from ' . gmdate('Y-m-d H:i', $time) . ' UTC';
    }
}
