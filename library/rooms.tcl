# The mount's trusted scope identifies its single room, including on retries.
proc ::ttrek::web::chat::room_send {store author text key} {
    valid_text $text [dict get $store -max-message-chars]
    if {![regexp {^[A-Za-z0-9_-]{1,128}$} $key]} {fail 422 "Provide a valid request key."}
    set label [string trim [dict get $store -author-name]]
    if {$label eq {}} {set label $author}
    set db [dict get $store -connection]
    set scope [dict get $store -scope]
    try {
        db_transaction $db {
            # tpersist allocates and locks the counter using the database's own
            # atomic operation. Roll back provisional allocations for replays.
            set seq [db_increment $db web_chat_rooms [dict create scope $scope] last_seq]
            set prior [one $store web_chat_room_messages author_id $author request_key $key]
            if {$prior ne {}} {
                if {[dict get $prior text] ne $text} {fail 409 "Request key already used for a different message."}
                throw {CHAT ALREADY SENT} [dict get $prior seq]
            }
            insert $store web_chat_room_messages [dict create seq $seq author_id $author author_name $label \
                text $text request_key $key created_at [clock milliseconds]]
        }
    } trap {CHAT ALREADY SENT} {existing options} {return $existing}
    return $seq
}

proc ::ttrek::web::chat::room_select {store} {
    where $store [db_select web_chat_room_messages -columns {seq author_id author_name text created_at}]
}

proc ::ttrek::web::chat::room_history {store {before {}}} {
    set q [room_select $store]
    if {$before ne {}} {
        bounded $before 1 9223372036854775807
        set q [db_where $q [db_lt [db_col seq] [db_value $before -type bigint]]]
    }
    lreverse [rows $store [db_limit [db_order_by $q -expr {seq DESC}] 50]]
}

proc ::ttrek::web::chat::room_fields {row} {
    set fields {}
    foreach name {seq author_id author_name text} {dict set fields $name [list S [dict get $row $name]]}
    dict set fields created_at [list N [dict get $row created_at]]
    return $fields
}

# Render native, trusted host decorations for this viewer only. Stored message
# text and author names go through the same escaping Jinja uses on reload.
proc ::ttrek::web::chat::room_fragment {m row request context} {
    set fields [room_fields $row]
    set decoration {}
    if {[dict get $m -decorate] ne {}} {set decoration [{*}[dict get $m -decorate] $row $request $context]}
    ::ttrek::web::core::place_widget fields chat:decoration $decoration
    render room-message $fields
}

proc ::ttrek::web::chat::room_page {m request context cursor} {
    owner $m $request $context
    set store [dict get $m -store]
    set q [room_select $store]
    set q [db_where $q [db_gt [db_col seq] [db_value $cursor -type bigint]]]
    set page [rows $store [db_limit [db_order_by $q -expr {seq}] 51]]
    if {$cursor && ![llength $page] && $cursor > [dict getdef [one $store web_chat_rooms] last_seq 0]} {
        fail 400 "Invalid room cursor."
    }
    set events {}
    foreach row [lrange $page 0 49] {
        set cursor [dict get $row seq]
        set data [room_fields $row]
        if {[dict get $m -decorate] ne {}} {
            dict set data fragment [list S [room_fragment $m $row $request $context]]
        }
        lappend events [dict create kind message seq $cursor data $data]
    }
    return [dict create cursor $cursor events $events more [expr {[llength $page] > 50}] terminal false]
}
