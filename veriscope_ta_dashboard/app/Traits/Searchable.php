<?php

namespace App\Traits;

trait Searchable
{
    /**
     * Search ignores capitals: addresses are written both with and without them
     */
    function scopeSearch($query, $term ) {
        if(isset($this->searchable)) {
            foreach($this->searchable as $i => $col) {
                if(stripos($col, '.') !== false) {
                  // if the term has a child element (eg user.first_name)
                  // then make subqueries.
                  $sub = explode('.', $col);
                  if($i > 0) {
                    $query->orWhereHas($sub[0], function($q) use($sub, $term, $i) {
                        $q->whereLike($sub[1], "%{$term}%");
                    });
                  } else {
                    $query->whereHas($sub[0], function($q) use($sub, $term, $i) {
                        $q->whereLike($sub[1], "%{$term}%");
                    });
                  }
                } else {
                  // search the base model normally
                  if($i > 0) {
                      $query->orWhereLike($col, "%{$term}%");
                  } else {
                      $query->whereLike($col, "%{$term}%");
                  }
                }
            }
        }
        //dd($query->toSql());

        return $query;
    }
}
