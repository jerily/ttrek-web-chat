package require -exact ttrek-web-chat::manifest 0.3.1
package require ttrek-web-chat::handler 1.1
package require ttrek-web-i18n 0.2.0
package require tpersist
package require ksuid
package require jinja2
namespace eval ::ttrek::web::chat {
    variable root [file dirname [file dirname [info script]]]
    namespace import ::tpersist::db_*
}
foreach file {store rooms transport http} {source [file join $::ttrek::web::chat::root library $file.tcl]}
package provide ttrek-web-chat 0.3.1
