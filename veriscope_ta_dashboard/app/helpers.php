<?php

function getISO3166CountryCode(string $country) {
    switch (strtolower($country)) {
        case 'canada':
        case 'ca':
            return 'CA';
        break;
    }
}

function formatPhone(string $phone) {
    return preg_replace('/\D/', '', $phone);
}

function str_snake_title(string $str) {
    return title_case(str_replace('_', ' ', $str));
}

function comma_number($number, $decimalPlaces = 0) {
    $numberDecimalsPlaces = strlen(substr(strrchr((string)$number, "."), 1));
    if($numberDecimalsPlaces > $decimalPlaces) $decimalPlaces = $numberDecimalsPlaces;
    if(is_null($number)) $number = 0;
    return  money_format('%!.'.$decimalPlaces.'n', $number);
}

function cryptoLookup($key) {
    $cryptos = collect(config('shyft.cryptos'));
    $crypto = $cryptos->where('symbol', $key)->first();
    if(!empty($crypto)) {
      return $crypto['name'];
    }
    return '';
}

if (! function_exists('websocket_secret')) {
    /**
     * Secret that authorises websocket subscriptions. The value shipped in the
     * public .env template (or none at all) would let anyone subscribe to private
     * channels, so those installs use a secret derived from their own APP_KEY.
     */
    function websocket_secret()
    {
        $secret = env('PUSHER_APP_SECRET');

        return in_array($secret, [null, '', 'websocketkeysecret'], true)
            ? hash_hmac('sha256', 'websocket-secret', (string) env('APP_KEY'))
            : $secret;
    }
}
