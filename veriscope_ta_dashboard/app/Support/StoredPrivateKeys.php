<?php

namespace App\Support;

use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;

/**
 * The legacy private key columns. Nothing reads them: the TA node signs with
 * TRUST_ANCHOR_PK from its own .env. They are dropped once they hold no keys.
 */
class StoredPrivateKeys
{
    const TABLES = ['trust_anchors', 'trust_anchor_users', 'crypto_wallet_addresses'];
    const COLUMNS = ['private_key', 'private_key_encrypt'];

    public static function columns(string $table): array
    {
        return array_values(array_filter(self::COLUMNS, fn ($column) => Schema::hasColumn($table, $column)));
    }

    /** Rows of the table that hold a value in any key column. */
    public static function rows(string $table)
    {
        $columns = self::columns($table);

        return DB::table($table)->where(function ($query) use ($columns) {
            if ($columns === []) {
                $query->whereRaw('1 = 0');
            }
            foreach ($columns as $column) {
                $query->orWhere(fn ($q) => $q->whereNotNull($column)->where($column, '<>', ''));
            }
        });
    }

    public static function erase(string $table, array $ids): void
    {
        if ($ids === []) {
            return;
        }

        DB::table($table)->whereIn('id', $ids)->update(array_fill_keys(self::columns($table), null));
    }

    /** Drop the key columns, unless a key is still stored. Returns false if kept. */
    public static function dropIfEmpty(string $table): bool
    {
        $columns = self::columns($table);

        if ($columns !== [] && self::rows($table)->exists()) {
            return false;
        }

        if ($columns !== []) {
            Schema::table($table, fn (Blueprint $blueprint) => $blueprint->dropColumn($columns));
        }

        return true;
    }
}
