<?php

namespace App\Support;

use Firebase\JWT\JWT;
use GuzzleHttp\Client;
use Psr\Http\Message\ResponseInterface;
use RuntimeException;

/**
 * Authenticated client for the TA node HTTP API, which signs transactions with
 * the trust anchor keys. Every call carries a short-lived token, and parameters
 * are always encoded so a value cannot smuggle in extra query parameters.
 */
class TaNodeClient
{
    const API_AUDIENCE = 'ta-node-api';
    const ARENA_AUDIENCE = 'ta-node-arena';

    public static function token(string $audience): string
    {
        $secret = config('shyft.webhook_client_secret');

        if (! is_string($secret) || $secret === '') {
            throw new RuntimeException('WEBHOOK_CLIENT_SECRET is not configured');
        }

        return JWT::encode([
            'iss' => config('app.url'),
            'aud' => $audience,
            'iat' => time(),
            'exp' => time() + 60,
        ], $secret, 'HS256');
    }

    public function get(string $path, array $query = []): ResponseInterface
    {
        return app(Client::class)->request('GET', rtrim(config('shyft.ta_node_url'), '/').$path, [
            'query' => $query,
            'headers' => ['Authorization' => 'Bearer '.self::token(self::API_AUDIENCE)],
            'allow_redirects' => false,
        ]);
    }
}
