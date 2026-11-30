proc ::ttrek::web::chat::resource {file} {
    variable root
    ::ttrek::web::core::read_text [file join $root $file]
}
proc ::ttrek::web::chat::settings {values} {
    set defaults {}
    dict for {key input} [dict get [::ttrek::web::core::manifest ttrek-web-chat] inputs] {
        set name [string range $key 9 end]
        dict set defaults $name [dict get $input default]
        if {[dict exists $values $name] && [dict get $input type] eq "integer"} {
            bounded [dict get $values $name] [dict get $input minimum] [dict get $input maximum]
        }
    }
    set result [::ttrek::web::core::options $defaults {*}$values]
    if {[dict get $result transport] ni {streaming polling}} {fail 422 "Choose streaming or polling."}
    if {[dict get $result reply_mode] ni {manual echo ai}} {fail 422 "Choose manual, echo or ai replies."}
    if {[dict get $result mode] ni {private room}} {fail 422 "Choose private or room chat."}
    if {[dict get $result mode] eq "room" && [dict get $result reply_mode] ne "manual"} {
        fail 422 "Shared rooms use manual replies."
    }
    return $result
}

proc ::ttrek::web::chat::mount {router args} {
    package require ttrek-web-user 2.0
    set m [::ttrek::web::core::options {-prefix /chat -store {} -user {} -settings {} -decorate {} -writable true -stream-url {}} {*}$args]
    foreach key {-user -store} {if {[dict get $m $key] eq {}} {error "Chat requires $key."}}
    set prefix [::ttrek::web::core::normalize_prefix [dict get $m -prefix] false]
    dict set m -prefix $prefix
    set settings [settings [dict get $m -settings]]
    dict set m -settings $settings
    dict set m -store -mode [dict get $settings mode]
    dict set m -store -max-message-chars [dict get $settings max_message_chars]
    if {[dict get $m -store -reply] eq {}} {
        switch -- [dict get $settings reply_mode] {
            echo {dict set m -store -reply ::ttrek::web::chat::echo_reply}
            ai {error "Configure a trusted AI reply provider."}
        }
    }
    set manifest [::ttrek::web::core::manifest ttrek-web-chat]
    ::ttrek::web::core::install $router [::ttrek::web::core::route_plan $manifest $prefix $m $settings]
    return $m
}

proc ::ttrek::web::chat::viewer {m req ctx} {
    set who [::ttrek::web::user::current_user [dict get $m -user] $req $ctx]
    if {[dict getdef $who id {}] eq {}} {fail 401 "Sign in to use chat."}
    return $who
}
proc ::ttrek::web::chat::owner {m req ctx} {
    dict get [viewer $m $req $ctx] id
}
proc ::ttrek::web::chat::csrf {m req ctx {action issue} {value {}}} {
    return [::ttrek::web::user::csrf [dict get $m -user] $action $req $ctx $value]
}

proc ::ttrek::web::chat::render {name fields} {
    set templates [dict create chat-messages.jinja [resource templates/chat-messages.jinja]]
    ::jinja2::render [resource templates/$name.jinja] [::tjson::typed_to_json [list M $fields]] -templates $templates
}

proc ::ttrek::web::chat::render_turn {m turn request context} {
    set data [dict create id [list S [dict get $turn id]] prompt [list S [dict get $turn prompt]]]
    set cursor 0
    set events {}
    set pending true
    foreach event [dict get $turn events] {
        set cursor [dict get $event seq]
        if {[dict get $event kind] in {completed failed}} {set pending false}
        lappend events [list M [dict create payload [list S [dict get $event payload]]]]
    }
    set decoration {}
    if {[dict get $m -decorate] ne {}} {set decoration [{*}[dict get $m -decorate] $turn $request $context]}
    dict set data decoration [list S $decoration]
    dict set data events [list L $events]
    dict set data cursor [list S $cursor]
    dict set data status [list S [expr {$pending ? "running" : [dict get [lindex [dict get $turn events] end] kind]}]]
    render turn [dict create turn [list M $data]]
}

proc ::ttrek::web::chat::widget_fields {m kind props request context} {
    set who [owner $m $request $context]
    set store [dict get $m -store]
    set cfg [dict get $m -settings]
    set prefix [dict get $m -prefix]
    set room [expr {[dict get $cfg mode] eq "room"}]
    set id [dict getdef $props conversation {}]
    if {$room} {
        if {$id ne {}} {fail 422 "Room widgets use the mounted room."}
        set url $prefix
        set title [dict get $cfg title]
    } else {
        set row [conversation $store $who $id]
        set url "$prefix/$id"
        set title [dict get $row title]
    }
    set fields [dict create prefix [list S $prefix] title [list S $title] url [list S $url] room [list BOOL $room]]
    if {$kind in {conversation messages}} {
        set stream [dict get $m -stream-url]
        if {$room} {
            if {$stream eq {}} {set stream "$prefix/events"}
            set rows [room_history $store]
            set messages [lmap row $rows {list S [room_fragment $m $row $request $context]}]
            dict set fields room_messages [list L $messages]
            dict set fields cursor [list S [dict getdef [lindex $rows end] seq 0]]
        } else {
            set turns {}
            foreach turn [history $store $who $id] {lappend turns [list S [render_turn $m $turn $request $context]]}
            dict set fields turns [list L $turns]
        }
        dict set fields stream_url [list S $stream]
        dict set fields transport [list S [dict get $cfg transport]]
        dict set fields poll_interval [list N [dict get $cfg poll_interval_ms]]
    }
    if {$kind in {conversation composer}} {
        dict set fields csrf [list S [csrf $m $request $context]]
        dict set fields writable [list BOOL [dict get $m -writable]]
        dict set fields placeholder [list S [dict get $cfg placeholder]]
        dict set fields max_chars [list N [dict get $cfg max_message_chars]]
        set prompt [render prompt $fields]
        dict set fields prompt [list S $prompt]
    }
    if {$kind eq "conversation"} {
        foreach part {messages composer} {dict set fields $part [list S [render $part [dict create widget_data [list M $fields]]]]}
    }
    return $fields
}

proc ::ttrek::web::chat::page {m req ctx run cursor} {
    set store [dict get $m -store]
    turn $store [owner $m $req $ctx] $run
    set q [where $store [db_select web_chat_events -columns {kind seq}] run_id $run]
    set latest [lindex [rows $store [db_limit [db_order_by $q -expr {seq DESC}] 1]] 0]
    if {$cursor > [dict getdef $latest seq 0]} {fail 400 "Invalid event cursor."}
    set result {}
    set raw [events $store $run $cursor 51]
    foreach event [lrange $raw 0 49] {
        set cursor [dict get $event seq]
        lappend result [dict create kind [dict get $event kind] seq $cursor data [dict create message [list S [dict get $event payload]]]]
    }
    return [dict create cursor $cursor events $result more [expr {[llength $raw] > 50}] \
        terminal [expr {[dict getdef $latest kind {}] in {completed failed} && $cursor >= [dict get $latest seq]}]]
}

proc ::ttrek::web::chat::request_text {req} {
    if {[string tolower [string trim [lindex [split [::ttrek::web::core::header $req content-type] {;}] 0]]] ne "application/json"} {
        fail 415 "Expected a JSON message."
    }
    set body [dict getdef $req body {}]
    if {[string length $body] > 2000000} {fail 413 "Message is too long."}
    if {[dict getdef $req isBase64Encoded false]} {
        if {[catch {encoding convertfrom utf-8 [binary decode base64 -strict $body]} body]} {fail 400 "Invalid message encoding."}
    }
    if {[catch {::tjson::json_to_typed $body} tree] || [lindex $tree 0] ne "M" ||
        ![dict exists [lindex $tree 1] prompt] || [lindex [dict get [lindex $tree 1] prompt] 0] ne "S"} {fail 400 "Expected a JSON prompt string."}
    return [lindex [dict get [lindex $tree 1] prompt] 1]
}

proc ::ttrek::web::chat::handle {m action req ctx params} {
    if {$action eq "asset"} {return [::ttrek::web::core::response 200 [resource assets/chat.js] text/javascript]}
    set viewer [viewer $m $req $ctx]
    set who [dict get $viewer id]
    set store [dict get $m -store]
    set room [expr {[dict get $store -mode] eq "room"}]
    if {$action ne "index" && $room != [string match room_* $action]} {fail 404 "Chat route not found."}
    set prefix [dict get $m -prefix]
    set writable [dict get $m -writable]
    set write [expr {[dict getdef $req httpMethod [dict getdef $req method GET]] eq "POST"}]
    if {$room && $action eq "index" && $write} {fail 405 "Post room messages to the messages route."}
    if {$write} {
        if {!$writable} {fail 403 "This chat is read-only."}
        if {$action eq "index"} {
            set form [::ttrek::web::core::form $req 4096]
            set token [dict getdef $form csrf {}]
        } else {set token [::ttrek::web::core::header $req x-csrf-token]}
        if {![csrf $m $req $ctx verify $token]} {fail 403 "Invalid form token."}
    }
    switch -- $action {
        index {
            if {$room} {
                set fields [widget_fields $m conversation {} $req $ctx]
                return [::ttrek::web::core::response 200 [render thread [dict create prefix [list S $prefix] room [list BOOL true] title [dict get $fields title] \
                    conversation [list S [render conversation [dict create widget_data [list M $fields]]]]]]]
            }
            if {$write} {
                set id [member $store $writable create $who [dict getdef $form title {}]]
                set res [::ttrek::web::core::response 303 {}]
                dict set res headers location "$prefix/$id"
                return $res
            }
            set threads {}
            foreach row [member $store $writable list $who] {
                lappend threads [list M [dict create id [list S [dict get $row id]] title [list S [dict get $row title]]]]
            }
            return [::ttrek::web::core::response 200 [render index [dict create prefix [list S $prefix] title [list S [dict get $m -settings title]] \
                threads [list L $threads] writable [list BOOL $writable] csrf [list S [csrf $m $req $ctx]]]]]
        }
        thread {
            set fields [widget_fields $m conversation [dict create conversation [dict get $params id]] $req $ctx]
            return [::ttrek::web::core::response 200 [render thread [dict create prefix [list S $prefix] title [dict get $fields title] \
                conversation [list S [render conversation [dict create widget_data [list M $fields]]]]]]]
        }
        turn {
            set row [turn $store $who [dict get $params id]]
            set model [dict create id [dict get $row id] prompt [dict get $row prompt] created_at [dict get $row created_at] \
                events [events $store [dict get $row id] 0 50]]
            return [::ttrek::web::core::response 200 [render_turn $m $model $req $ctx]]
        }
        room_messages {
            if {!$write} {fail 405 "Use POST."}
            dict set store -author-name [dict getdef $viewer display_name {}]
            set seq [member $store $writable send $who [request_text $req] [::ttrek::web::core::header $req idempotency-key]]
            return [::ttrek::web::core::response 201 [::tjson::typed_to_json [list M [dict create seq [list S $seq]]]] application/json]
        }
        send {
            if {!$write} {fail 405 "Use POST."}
            set run [send $store $who [dict get $params id] [request_text $req] [::ttrek::web::core::header $req idempotency-key]]
            # The accepted view starts at cursor zero. Both transports deliver any
            # replies, including those committed before this response was written.
            set row [turn $store $who $run]
            set model [dict create id $run prompt [dict get $row prompt] created_at [dict get $row created_at] events {}]
            set fragment [render_turn $m $model $req $ctx]
            set reply [dict create id [list S $run] fragment [list S $fragment]]
            return [::ttrek::web::core::response 202 [::tjson::typed_to_json [list M $reply]] application/json]
        }
        room_poll - room_events - poll - events {
            set after [cursor $req]
            if {$room} {
                set reader [list ::ttrek::web::chat::room_page $m $req $ctx]
            } else {
                set reader [list ::ttrek::web::chat::page $m $req $ctx [dict get $params id]]
            }
            if {$action in {poll room_poll}} {return [poll_response [{*}$reader $after]]}
            if {![dict exists $ctx conn]} {fail 501 "This host requires polling for chat updates."}
            return [open_stream [dict get $ctx conn] $reader $after]
        }
    }
}

proc ::ttrek::web::chat::dispatch {mount action request context params} {
    try {
        handle $mount $action $request $context $params
    } trap {TTREK DATA} {message options} - trap {WEB USER} {message options} - trap {WEB CORE} {message options} {
        return [::ttrek::web::core::response [lindex [dict get $options -errorcode] 2] $message text/plain]
    }
}
