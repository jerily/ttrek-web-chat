proc ::ttrek::web::chat::fail {code message} {throw [list TTREK DATA $code] $message}
proc ::ttrek::web::chat::initdb {connection} {
    variable root
    db_apply_schema $connection [file join $root sql schema.json] -additive true
}

proc ::ttrek::web::chat::create {args} {
    set store [::ttrek::web::core::options {-connection {} -scope {} -reply {} -mode private -author-name {} -max-message-chars 12000} {*}$args]
    if {[dict get $store -connection] eq {} || ![regexp {^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$} [dict get $store -scope]]} {
        error "Chat requires a connection and a stable scope."
    }
    bounded [dict get $store -max-message-chars] 1 65536
    return $store
}

proc ::ttrek::web::chat::bounded {value min max} {
    if {![string is entier -strict $value] || $value < $min || $value > $max} {
        fail 422 "Expected an integer between $min and $max."
    }
    return $value
}

proc ::ttrek::web::chat::where {store query args} {
    foreach {name value} [list scope [dict get $store -scope] {*}$args] {
        set query [db_where $query [db_eq [db_col $name] [db_value $value]]]
    }
    return $query
}

proc ::ttrek::web::chat::rows {store query} {
    dict get [db_execute [dict get $store -connection] $query] rows
}

proc ::ttrek::web::chat::one {store table args} {
    lindex [rows $store [db_limit [where $store [db_select $table] {*}$args] 1]] 0
}

proc ::ttrek::web::chat::conversation {store owner id} {
    set row [one $store web_chat_conversations owner $owner id $id]
    if {$row eq {}} {fail 404 "Conversation not found."}
    return $row
}

proc ::ttrek::web::chat::turn {store owner id} {
    set row [one $store web_chat_turns id $id]
    if {$row eq {}} {fail 404 "Conversation not found."}
    conversation $store $owner [dict get $row conversation_id]
    return $row
}

proc ::ttrek::web::chat::insert {store table values} {
    db_execute [dict get $store -connection] [db_values [db_insert $table] [dict merge [dict create scope [dict get $store -scope]] $values]]
}

proc ::ttrek::web::chat::events {store id after limit} {
    set q [where $store [db_select web_chat_events -columns {seq kind payload}] run_id $id]
    set q [db_where $q [db_gt [db_col seq] [db_value $after -type integer]]]
    rows $store [db_limit [db_order_by $q -expr {seq}] $limit]
}

proc ::ttrek::web::chat::history {store owner id {before {}}} {
    conversation $store $owner $id
    set q [where $store [db_select web_chat_turns -columns {id created_at prompt}] conversation_id $id]
    if {$before ne {}} {
        set bound [one $store web_chat_turns conversation_id $id id $before]
        if {$bound eq {}} {fail 422 "Invalid history cursor."}
        set q [db_where $q -expr {created_at < :stamp OR (created_at = :stamp AND id < :before)}]
        set params [dict create before $before stamp [dict get $bound created_at]]
    } else {set params {}}
    set q [db_limit [db_order_by $q -expr {created_at DESC,id DESC}] 50]
    set result {}
    foreach row [lreverse [dict get [db_execute [dict get $store -connection] $q -params $params] rows]] {
        dict set row events [events $store [dict get $row id] 0 50]
        lappend result $row
    }
    return $result
}

proc ::ttrek::web::chat::valid_text {text max} {
    if {[string length $text] > $max || [string trim $text] eq {} || [string first \x00 $text] >= 0} {
        fail 422 "Enter between 1 and $max characters."
    }
}

# Serialize idempotency and terminal replies per conversation on SQLite and PostgreSQL.
proc ::ttrek::web::chat::lock {store owner id} {
    set q [where $store [db_values [db_update web_chat_conversations] [dict create id $id]] id $id owner $owner]
    db_execute [dict get $store -connection] $q
    conversation $store $owner $id
}

proc ::ttrek::web::chat::send {store owner id text key} {
    valid_text $text [dict get $store -max-message-chars]
    if {![regexp {^[A-Za-z0-9_-]{1,128}$} $key]} {fail 422 "Provide a request key of 1 to 128 letters, digits, hyphens or underscores."}
    set db [dict get $store -connection]
    set already false
    db_transaction $db {
        lock $store $owner $id
        set existing [one $store web_chat_turns conversation_id $id request_key $key]
        if {$existing ne {}} {
            if {[dict get $existing prompt] ne $text} {fail 409 "Request key already used for a different message."}
            set run [dict get $existing id]
            set already true
        } else {
            set run turn_[::ksuid::generate_ksuid]
            # KSUIDs within a second have random tails. Break same-millisecond
            # send ties under the conversation lock to preserve submission order.
            set preceding [where $store [db_select web_chat_turns -columns created_at] conversation_id $id]
            set row [lindex [rows $store [db_limit [db_order_by $preceding -expr {created_at DESC}] 1]] 0]
            set timestamp [expr {max([clock milliseconds], [dict getdef $row created_at 0] + 1)}]
            insert $store web_chat_turns [dict create id $run conversation_id $id prompt $text request_key $key created_at $timestamp]
        }
    }
    if {!$already && [dict get $store -reply] ne {}} {
        # Keep the committed user message and report a provider failure durably.
        try {
            set reply [{*}[dict get $store -reply] $owner $id $text $run]
            valid_text $reply 1048576
        } on error {message options} {
            finish $store $owner $id $run failed {Could not generate a reply.}
            return $run
        }
        finish $store $owner $id $run completed $reply
    }
    return $run
}

proc ::ttrek::web::chat::finish {store owner conversation run kind text} {
    valid_text $text 1048576
    db_transaction [dict get $store -connection] {
        lock $store $owner $conversation
        if {[one $store web_chat_turns conversation_id $conversation id $run] eq {}} {fail 404 "Message not found."}
        set q [where $store [db_select web_chat_events] run_id $run]
        set last [lindex [rows $store [db_limit [db_order_by $q -expr {seq DESC}] 1]] 0]
        if {[dict getdef $last kind {}] in {completed failed}} {
            if {[dict get $last kind] ne $kind || [dict get $last payload] ne $text} {fail 409 "Message already has a reply."}
        } else {
            set seq [expr {1 + [dict getdef $last seq 0]}]
            insert $store web_chat_events [dict create run_id $run seq $seq kind $kind payload $text]
        }
    }
    return $run
}

proc ::ttrek::web::chat::member {store writable operation owner args} {
    if {$owner eq {} || [string length $owner] > 128} {fail 403 "Sign in to use chat."}
    check_operation [dict get $store -mode] $operation [llength $args]
    if {!$writable && $operation in {create send reply}} {fail 403 "A writable member route is required."}
    if {[dict get $store -mode] eq "room"} {
        switch -- $operation {
            history {return [room_history $store {*}$args]}
            send {return [room_send $store $owner {*}$args]}
            default {fail 422 "Shared rooms support history and send."}
        }
    }
    switch -- $operation {
        list {
            set q [where $store [db_select web_chat_conversations -columns {id title created_at}] owner $owner]
            return [rows $store [db_limit [db_order_by $q -expr {created_at DESC,id DESC}] 100]]
        }
        create {
            lassign $args title
            valid_text $title 160
            set id chat_[::ksuid::generate_ksuid]
            insert $store web_chat_conversations [dict create id $id owner $owner title $title created_at [clock milliseconds]]
            return $id
        }
        history {return [history $store $owner {*}$args]}
        send {return [send $store $owner {*}$args]}
        reply {
            lassign $args id run text
            return [finish $store $owner $id $run completed $text]
        }
        default {fail 422 "Unknown chat operation."}
    }
}

proc ::ttrek::web::chat::echo_reply {owner conversation prompt turn} {return $prompt}
