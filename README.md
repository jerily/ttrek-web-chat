# ttrek-web-chat

Private Tcl 9.1 package for persisted, member-owned conversations. Mount it at any non-root prefix, embed its widgets in an existing page, or use the same event transport with an application-specific worker.

## Mount

```tcl
package require ttrek-web-chat
::ttrek::web::chat::initdb $db
set chatStore [::ttrek::web::chat::create -connection $db -scope support -reply ::app::reply]
set chatMount [::ttrek::web::chat::mount $router -prefix /support -store $chatStore -user $accounts \
    -settings {chat_transport polling chat_title Support chat_poll_interval_ms 1500}]
$widgets register ttrek-web-chat $chatMount
```

The store uses a caller-owned tpersist connection. Each mount needs a stable scope. Initialize its tables from `sql/schema.json`. Configure a trusted optional reply command with the signature `reply owner conversationId text turnId`. The command returns assistant text. A provider error records a failed reply. Without a reply command, a trusted handler can complete the pending turn using the turn ID returned by `send`. Send retries reuse the original request key. Identical retries return the original turn, and conflicting text returns 409.

The authenticated mount exposes the conversation index at its prefix and each transcript at `/:id`. It issues session-bound CSRF tokens for writes. Use `-writable false` for historical or read-only views. A buffered host can serve polling directly. A streaming listener must give the dispatch context its twebserver connection as `conn` and honor the response marker `streamed 1` alongside the status and body used for router validation, which means the package owns the response. A trusted launcher can alternatively pass a same-origin `-stream-url` template with a literal `{run}` placeholder behind a streaming-capable proxy.

| Manifest input | Default | Use |
|---|---|---|
| `settings.chat_reply_mode` | `manual` | Choose manual completion, local echo, or a host-configured AI reply provider. |
| `settings.chat_transport` | `polling` | Choose `polling` or `streaming`. |
| `settings.chat_poll_interval_ms` | `1500` | Poll interval between 100 and 60000 ms. |
| `settings.chat_title` | `Chat` | Conversation index title. |
| `settings.chat_placeholder` | `Message` | Composer prompt. |
| `settings.chat_max_message_chars` | `12000` | Server and composer limit from 1 to 65536 characters. |

The native `-settings` dict takes these keys without the `settings.` prefix.

## Widgets and decoration

```tcl
widget collect [list chat/conversation [dict create conversation $id] transcript]
```

`chat/conversation` renders the transcript and composer. Use `chat/messages` and `chat/composer` with the same conversation property to place them separately. Pass `-decorate ::app::decorate` to the mount for additional trusted markup on each rendered turn. The callback receives the turn dict, request, and context. The accepted POST includes the decorated turn at cursor zero. On a terminal update, the browser reads the owner-checked `/:runId/turn` fragment to refresh the decoration in place. Escape any user data inserted by a decorator. Common Jinja macros in `templates/chat-messages.jinja` provide the turn wrapper with a caller block, user and assistant text, and textarea for customized layouts.

## Safe Tcl handlers

The host binds `chat` to authorized instances and the current member. Each instance fixes the store and whether the route can write. Conversations and turns are private to their owner and scope.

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

## Transport

Both modes send with POST. The native messages endpoint takes a JSON prompt, the account CSRF header and an Idempotency-Key. The 202 response carries the turn ID in `id`. Its `/:runId/events` route sends SSE and `/:runId/poll` returns bounded JSON event pages. An `after` cursor resumes from the next event. SSE also accepts Last-Event-ID. New events use increasing per-turn sequence numbers. Terminal events finish the subscription. IDs are decimal strings on the JSON wire to preserve database integer precision.

For an existing worker, supply the same authorized `readPage cursor` command to `open_stream` and `poll_response`. The page dict carries `events`, `cursor`, `terminal`, and an optional `more` flag. Each Tcl event has a kind, an optional sequence number (`seq`), and a `data` dict of typed JSON values. An event without a sequence number is a snapshot and does not advance the cursor. Recheck authorization when reading a page. The shared browser asset exposes `TtrekChat.post`, `TtrekChat.subscribe`, and `TtrekChat.message`. Supply `snapshotEvents` to subscribe when providing non-durable kinds besides usage. Use `close()` when removing a transcript.

Run `make test TCLSH=/path/to/tclsh9.1` with the package dependencies, tpersist-sqlite, and Node installed.
