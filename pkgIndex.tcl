if {![package vsatisfies [package provide Tcl] 9.1]} {return}
package ifneeded ttrek-web-chat::manifest 0.3.1 [list apply {{dir} {
    package require ttrek-web-core 0.3.3
    ::ttrek::web::core::register ttrek-web-chat $dir
    package provide ttrek-web-chat::manifest 0.3.1
}} $dir]
package ifneeded ttrek-web-chat::handler 1.1 [list source [file join $dir library handler.tcl]]
package ifneeded ttrek-web-chat 0.3.1 [list source [file join $dir library chat.tcl]]
