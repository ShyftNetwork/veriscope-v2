<?php

namespace App;

use Illuminate\Database\Eloquent\Model;

class BlockchainAnalyticsProvider extends Model
{

    protected $fillable = ['name', 'description', 'key', 'enabled'];

    /** Not for the API: every API token can read the provider list */
    protected $hidden = ['key', 'secret_key'];

}
