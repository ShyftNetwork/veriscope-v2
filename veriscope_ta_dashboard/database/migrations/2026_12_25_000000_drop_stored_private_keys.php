<?php

use App\Support\StoredPrivateKeys;
use Illuminate\Database\Migrations\Migration;

return new class extends Migration
{
    /**
     * Never destroys a key: tables that still hold one keep their columns until
     * an operator runs `php artisan keys:purge`, which then drops them.
     */
    public function up()
    {
        foreach (StoredPrivateKeys::TABLES as $table) {
            if (! StoredPrivateKeys::dropIfEmpty($table)) {
                echo "  $table still holds private keys. Run: php artisan keys:purge\n";
            }
        }
    }

    public function down()
    {
        // The columns are unused; there is nothing to restore
    }
};
