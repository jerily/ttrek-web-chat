# ttrek-web-chat

Private Tcl 9.1 package for member-owned conversations and shared rooms. Each room instance has its own message history. All signed-in members of the site can read and post in it. Mount it at any non-root prefix, embed its widgets in an existing page, or use the same event transport with an application-specific worker.

## Mount

```tcl
package require ttrek-web-chat
::ttrek::web::chat::initdb $db
set chatStore [::ttrek::web::chat::create -connection $db -scope support -reply ::app::reply]
set chatMount [dict get [::ttrek::web::chat::mount $router [dict create prefix /support options [dict create -store $chatStore -user $accounts \
    -settings {transport polling title Support poll_interval_ms 1500}]]] service]
$widgets register ttrek-web-chat $chatMount
```

The store uses a caller-owned tpersist connection. Each mount needs a stable scope. Initialize its tables from `sql/schema.json`. Configure a trusted optional reply command with the signature `reply owner conversationId text turnId`. The command returns assistant text. A provider error records a failed reply. Without a reply command, a trusted handler can complete the pending turn using the turn ID returned by `send`. Send retries reuse the original request key. Identical retries return the original turn, and conflicting text returns 409.

In private mode, the authenticated mount exposes the conversation index at its prefix and each transcript at `/:id`. It issues session-bound CSRF tokens for writes. Use `-writable false` for historical or read-only views. A buffered host can serve polling directly. A streaming listener must give the dispatch context its twebserver connection as `conn` and honor the response marker `streamed 1` alongside the status and body used for router validation, which means the package owns the response. A trusted launcher can alternatively pass a same-origin `-stream-url` template with a literal `{run}` placeholder behind a streaming-capable proxy.

| Manifest input | Default | Use |
|---|---|---|
| `settings.mode` | `private` | Use `private` for member-owned conversations or `room` to share one room among the site’s signed-in members. |
| `settings.reply_mode` | `manual` | Choose manual completion, local echo, or a host-configured AI provider for private chats. Rooms use `manual`. |
| `settings.transport` | `polling` | Choose `polling` or `streaming`. |
| `settings.poll_interval_ms` | `1500` | Poll interval between 100 and 60000 ms. |
| `settings.title` | `Chat` | Conversation index title. |
| `settings.placeholder` | `Message` | Composer prompt. |
| `settings.max_message_chars` | `12000` | Server and composer limit from 1 to 65536 characters. |

Generated apps put these properties in each chat mount’s `settings` object in `app.json`. The native `-settings` dict uses the same unprefixed property names. Give each instance its own stable store scope. The scope identifies its history even if its title or route prefix changes.

```json
{
  "mounts": [
    {"package": "ttrek-web-user", "prefix": "/account"},
    {"package": "ttrek-web-chat", "id": "lounge", "prefix": "/lounge", "settings": {"mode": "room", "title": "Lounge", "transport": "polling"}},
    {"package": "ttrek-web-chat", "id": "support", "prefix": "/support", "settings": {"mode": "private", "title": "Support", "reply_mode": "echo"}}
  ]
}
```


## Shared rooms

The mount prefix opens the room with its latest 50 messages. An empty room renders immediately. A signed-in member sends `POST /prefix/messages` with JSON `{"prompt":"Hi!"}`, an Idempotency-Key and a session CSRF token. The response is HTTP 201 with `{"seq":"1"}`. Repeating the same key and text as the same sender returns the same sequence number, and different members can independently use the same key. The server takes the sender ID and display name from the authenticated account. Native safe bindings may provide a trusted display label with `-author-name`; the store falls back to the authenticated ID.

The room receives all new messages through `GET /prefix/events` (SSE) or `GET /prefix/poll` (JSON) using `after` or Last-Event-ID. Each `message` carries `seq`, `author_id`, `author_name`, `text`, and `created_at` (epoch milliseconds). Room subscriptions stay open across messages. Each read rechecks the session and uses its mount’s scope. The native `-stream-url` option can supply the literal room stream endpoint. Two chat mounts can use different transports.

```tcl
set options {mode room title Lounge transport streaming}
set room [dict get [::ttrek::web::chat::mount $router [dict create prefix /lounge options [dict create -settings $options \
    -user $accounts -store [::ttrek::web::chat::create -connection $db -scope lounge]]]] service]
```

## Standalone page templates

The built-in pages and chat widgets load [the default stylesheet](assets/chat.css) from `_assets/chat.css` under their mount prefix. The defaults use the `ttrek-chat` cascade layer so ordinary app stylesheet rules can override them.

Pass a trusted Tcl command prefix as `-page-renderer` to style the private conversation index, shared rooms and individual transcripts. It receives `mount name request context params` and returns HTML. Call `::ttrek::web::chat::page_fields $mount $name $request $context $params` to obtain the same owner-checked Jinja fields and widgets as the default renderer. The name is `index` or `thread`. A renderer can localize the presentation settings `title` and `placeholder` on its per-request copy of the mount before building the fields.

## Widgets and decoration

```tcl
widget collect [list chat/conversation [dict create conversation $id] transcript]
```

`chat/conversation` renders the transcript and composer. Use `chat/messages` and `chat/composer` with the same conversation property to place them separately. In room mode omit the conversation property. The widget uses the bound mount’s room. Pass `-decorate ::app::decorate` to the mount for additional trusted markup on each rendered turn. The callback receives the turn dict, request, and context. The accepted POST includes the decorated turn at cursor zero. On a terminal update, the browser reads the owner-checked `/:runId/turn` fragment to refresh the decoration in place. In a shared room, the callback receives the message row and its result is included in both the initial transcript and the viewer-specific live message fragment. Escape any user data inserted by a decorator. Common Jinja macros in `templates/chat-messages.jinja` provide the turn wrapper with a caller block, user and assistant text, and textarea for customized layouts.

## Safe Tcl handlers

The host binds `chat` to authorized instances and the current member. Each instance fixes the store and whether the route can write. Private conversations and turns are scoped to their owner. Room operations take the instance name and operate on that instance’s shared messages.

```tcl
set id [chat create support {Order question}]
set run [chat send support $id {Where is my order?} $clientRequestKey]
chat reply support $id $run {Your order is ready for pickup.}
set turns [chat history support $id]
```

| Operation | Result |
|---|---|
| `chat list instance` | Latest 100 conversations as dicts with id, title and created_at. |
| `chat create instance title` | New conversation ID. |
| `chat history instance conversationId ?beforeTurnId?` | Up to 50 turns in chronological order. Pass the first returned ID to read the preceding page. Each turn has id, prompt, created_at and events with seq, kind and payload. |
| `chat send instance conversationId text requestKey` | New or existing turn ID. Use a stable client-generated request key for retries. |
| `chat reply instance conversationId turnId text` | Finish the turn and return its ID. Repeating the same final text is idempotent. |

`create`, `send`, and `reply` require a writable member route.

In a room, `chat send lounge text requestKey` returns the message sequence, and `chat history lounge ?beforeSeq?` returns up to 50 chronological messages with seq, author_id, author_name, text and created_at. A room history request can run on a read-only member route. Posting requires a writable member route. The safe command binds the actor from the request. Room instances support these two operations. Private instances support the conversation API above.

A generated app can override individual fields for this named mount in `etc/config.ini`:

```ini
[mount@lounge]
title = Programmers’ Lounge
poll_interval_ms = 750
```

The ID in the section must match an explicit `id` on the mount. An unnamed mount uses package defaults.

## Transport

Both modes send with POST. The native messages endpoint takes a JSON prompt, the account CSRF header and an Idempotency-Key. The 202 response carries the turn ID in `id`. In private mode, its `/:runId/events` route sends SSE and `/:runId/poll` returns bounded JSON event pages. An `after` cursor resumes from the next event. SSE also accepts Last-Event-ID. New events use increasing per-turn sequence numbers. Terminal events finish the subscription. IDs are decimal strings on the JSON wire to preserve database integer precision.

For an existing worker, supply the same authorized `readPage cursor` command to `open_stream` and `poll_response`. The page dict carries `events`, `cursor`, `terminal`, and an optional `more` flag. Each Tcl event has a kind, an optional sequence number (`seq`), and a `data` dict of typed JSON values. An event without a sequence number is a snapshot and does not advance the cursor. Recheck authorization when reading a page. The shared browser asset exposes `TtrekChat.post`, `TtrekChat.subscribe`, and `TtrekChat.message`. Supply `snapshotEvents` to subscribe when providing non-durable kinds besides usage. Use `close()` when removing a transcript.

Run `make test TCLSH=/path/to/tclsh9.1` with the package dependencies, ttrek-web-widgets, tpersist-sqlite and Node installed. To also exercise a dedicated PostgreSQL test database, run `tests/rooms.test` with `CHAT_TEST_PG` set to its tpersist connection options.

## Browser assets

The `cdn.files` list in [app.json](app.json) registers the browser files under `assets/`. The host supplies the package URLs in `ttrek_cdn`. Standalone templates retain the original local routes. Register new imports and stylesheets with their sibling files and release a new package version when the bytes change.
