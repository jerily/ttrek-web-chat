# Last-Event-ID wins on automatic browser reconnect.
proc ::ttrek::web::chat::cursor {request} {
    set value [::ttrek::web::core::header $request Last-Event-ID]
    if {$value eq {}} {
        set value [dict getdef $request queryStringParameters after 0]
        if {![dict exists $request queryStringParameters after]} {
            foreach field [split [dict getdef $request queryString {}] &] {
                if {[string match after=* $field]} {set value [string range $field 6 end]; break}
            }
        }
    }
    if {![regexp {^(0|[1-9][0-9]{0,18})$} $value] || $value > 9223372036854775807} {fail 400 "Invalid event cursor."}
    return $value
}

proc ::ttrek::web::chat::poll_response {page} {
    set updates {}
    foreach event [dict get $page events] {
        set item [dict create kind [list S [dict get $event kind]] data [list M [dict get $event data]]]
        if {[dict exists $event seq]} {dict set item seq [list S [dict get $event seq]]}
        lappend updates [list M $item]
    }
    set body [::tjson::typed_to_json [list M [dict create events [list L $updates] cursor [list S [dict get $page cursor]] \
        terminal [list BOOL [dict get $page terminal]] more [list BOOL [dict getdef $page more false]]]]]
    ::ttrek::web::core::response 200 $body application/json
}

# The caller sends any ordinary response. A stream owns its connection until finish.
proc ::ttrek::web::chat::open_stream {conn readPage after {intervalMs 250} {heartbeatMs 12000}} {
    set page [{*}$readPage $after]
    if {[dict get $page terminal] && [dict get $page cursor] == $after && ![dict getdef $page more false]} {
        return [::ttrek::web::core::response 204 {}]
    }
    set stream [::twebserver::open_stream $conn]
    try {
        $stream write [encoding convertto utf-8 ": connected\n\n"]
        stream_page $stream $readPage $page $intervalMs $heartbeatMs [clock milliseconds] {}
    } on error {message options} {catch {$stream abort}}
    return [dict create statusCode 200 body {} streamed 1]
}

proc ::ttrek::web::chat::stream_page {stream readPage page interval heartbeat lastWrite snapshots} {
    foreach event [dict get $page events] {
        set kind [dict get $event kind]
        if {![regexp {^[A-Za-z][A-Za-z0-9_-]*$} $kind]} {error "Invalid SSE event name"}
        set data [::tjson::typed_to_json [list M [dict get $event data]]]
        set packet {}
        if {[dict exists $event seq]} {
            set seq [bounded [dict get $event seq] 1 9223372036854775807]
            append packet "id: $seq\n"
        } else {
            if {[dict getdef $snapshots $kind {}] eq $data} {continue}
            dict set snapshots $kind $data
        }
        append packet "event: $kind\ndata: $data\n\n"
        $stream write [encoding convertto utf-8 $packet]
        set lastWrite [clock milliseconds]
    }
    if {[dict get $page terminal] && ![dict getdef $page more false]} {$stream finish; return}
    if {[clock milliseconds] - $lastWrite >= $heartbeat} {
        $stream write [encoding convertto utf-8 ": heartbeat\n\n"]
        set lastWrite [clock milliseconds]
    }
    set delay [expr {[dict getdef $page more false] ? 0 : $interval}]
    after $delay [list ::ttrek::web::chat::stream_next $stream $readPage [dict get $page cursor] $interval $heartbeat $lastWrite $snapshots]
}

proc ::ttrek::web::chat::stream_next {stream readPage cursor interval heartbeat lastWrite snapshots} {
    if {![llength [info commands $stream]]} {return}
    try {
        stream_page $stream $readPage [{*}$readPage $cursor] $interval $heartbeat $lastWrite $snapshots
    } on error {message options} {catch {$stream abort}}
}
