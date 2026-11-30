if {![package vsatisfies [package provide Tcl] 9.1]} {return}
package ifneeded ttrek-web-chat::manifest 0.1.0 [list apply {{dir} {
    package require ttrek-web-core 0.2.6
    ::ttrek::web::core::register ttrek-web-chat $dir
    package provide ttrek-web-chat::manifest 0.1.0
}} $dir]
package ifneeded ttrek-web-chat::handler 1.0 [list source [file join $dir library handler.tcl]]
package ifneeded ttrek-web-chat 0.1.0 [list source [file join $dir library chat.tcl]]
