namespace eval ::ttrek::web::chat {}
# Only callbacks installed by the trusted host are callable from a child.
proc ::ttrek::web::chat::safe_interp_chat {prefix owner instances operation instance args} {
    if {$owner eq {}} {throw {TTREK DATA 403} "Sign in to use chat."}
    if {![dict exists $instances $instance]} {throw {TTREK DATA 404} "Unknown chat instance."}
    set arity [dict getdef {list {0} create {1} history {1 2} send {3} reply {3}} $operation {}]
    if {[llength $args] ni $arity} {
        throw {TTREK DATA 422} "Expected chat list, create, history, send or reply with valid arguments."
    }
    return [{*}[dict get $instances $instance] $operation $owner {*}$args]
}

proc ::ttrek::web::chat::safe_interp_chat_sample {prefix writable operation owner args} {
    if {$operation in {create send reply} && !$writable} {throw {TTREK DATA 403} "A writable member route is required."}
    switch -- $operation {
        list - history {return {}}
        create {return chat_000000000000000000000000001}
        send {return turn_000000000000000000000000001}
        reply {return [lindex $args 1]}
    }
}
package provide ttrek-web-chat::handler 1.0
