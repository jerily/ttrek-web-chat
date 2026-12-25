namespace eval ::ttrek::web::chat {}
# Only callbacks installed by the trusted host are callable from a child.
proc ::ttrek::web::chat::safe_interp_chat {prefix owner instances operation instance args} {
    if {$owner eq {}} {throw {TTREK DATA 403} "Sign in to use chat."}
    if {![dict exists $instances $instance]} {throw {TTREK DATA 404} "Unknown chat instance."}
    set arity [dict getdef {list {0} create {1} history {0 1 2} send {2 3} reply {3}} $operation {}]
    if {[llength $args] ni $arity} {
        throw {TTREK DATA 422} "Expected chat list, create, history, send or reply with valid arguments."
    }
    return [{*}[dict get $instances $instance] $operation $owner {*}$args]
}

proc ::ttrek::web::chat::check_operation {mode operation count} {
    if {$mode eq "room"} {
        set commands {history {0 1} send {2}}
    } else {
        set commands {list {0} create {1} history {1 2} send {3} reply {3}}
    }
    if {$count ni [dict getdef $commands $operation {}]} {
        throw {TTREK DATA 422} "Invalid arguments for $mode chat $operation."
    }
}

proc ::ttrek::web::chat::sample_member {mode writable operation owner args} {
    check_operation $mode $operation [llength $args]
    if {$owner eq {}} {throw {TTREK DATA 403} "Sign in to use chat."}
    if {$operation in {create send reply} && !$writable} {throw {TTREK DATA 403} "A writable member route is required."}
    switch -- $operation {
        list - history {return {}}
        create {return chat_000000000000000000000000001}
        send {
            if {$mode eq "room"} {return 1}
            return turn_000000000000000000000000001
        }
        reply {return [lindex $args 1]}
    }
}

proc ::ttrek::web::chat::safe_interp_chat_sample {prefix writable operation owner args} {
    sample_member private $writable $operation $owner {*}$args
}
package provide ttrek-web-chat::handler 1.1
