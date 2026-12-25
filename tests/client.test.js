const test = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const path = require("node:path");

function client(globals) {
  const context = {
    window: {addEventListener() {}, location: {href: "https://app.test/chat"}},
    document: {addEventListener() {}, readyState: "loading"},
    URL, AbortController, setTimeout, clearTimeout, ...globals
  };
  vm.runInNewContext(fs.readFileSync(path.resolve(__dirname, "../assets/chat.js"), "utf8"), context);
  return context.window.TtrekChat;
}

test("polling drains pages, ignores duplicates, handles bigint cursors and receives terminal reply", async () => {
  const cursor = "9007199254740992";
  const urls = [];
  const pages = [
    {events: [{seq: cursor, kind: "progress", data: {}}, {kind: "usage", data: {total: 2}},
      {seq: "9007199254740993", kind: "progress", data: {message: "working"}}],
    cursor: "9007199254740993", more: true},
    {events: [{kind: "usage", data: {total: 2}}, {seq: "9007199254740994", kind: "completed", data: {message: "done"}}],
      cursor: "9007199254740994", terminal: true}
  ];
  const api = client({fetch: async url => {urls.push(url.href); return {ok: true, json: async () => pages.shift()};}});
  const received = [];
  let opened = 0;
  await new Promise((resolve, reject) => {
    api.subscribe({transport: "polling", pollUrl: "/chat/turn/poll", after: cursor, pollInterval: 10,
      events: ["progress", "usage", "completed"], onOpen() {opened++;}, onError: reject,
      onEvent(event) {received.push(event.type); if (event.type === "completed") resolve();}
    });
  });
  assert.deepEqual(received, ["usage", "progress", "completed"]);
  assert.equal(opened, 1);
  assert.deepEqual(urls.map(u => new URL(u).searchParams.get("after")), [cursor, "9007199254740993"]);
});

test("SSE preserves cursors and does not suppress snapshots with an inherited id", () => {
  let source;
  const api = client({EventSource: class {
    constructor(url) {source = this; this.url = url;}
    addEventListener(kind, callback) {this[kind] = callback;}
    close() {this.closed = true;}
  }});
  const received = [];
  const stream = api.subscribe({transport: "streaming", streamUrl: "/events", after: "23", events: ["progress","usage"],
    onEvent: event => received.push(event.type)});
  for (const [kind, id] of [["progress", "23"], ["progress", "24"], ["usage", "24"], ["progress", "24"]]) {
    source[kind]({type: kind, lastEventId: id});
  }
  assert.equal(source.url.searchParams.get("after"), "23");
  assert.deepEqual(received, ["progress", "usage"]);
  stream.close();
  assert.equal(source.closed, true);
});

test("a live terminal event replaces the pending turn with the decorated server fragment", async () => {
  let submit, stream, visible, resolveRefresh;
  const refreshed = new Promise(resolve => {resolveRefresh = resolve;});
  const block = {dataset: {thread: "/chat/abc", prefix: "/chat", transport: "streaming", pollInterval: 100},
    children: [], append(turn) {this.children.push(turn); visible = turn;}};
  const form = {elements: {prompt: {value: "hello"}}, dataset: {csrf: "token", thread: "/chat/abc"}, action: "/chat/abc/messages",
    querySelector() {return {};}};
  function parse(fragment) {
    return {dataset: {run: "turn1", pending: fragment === "pending" ? "true" : "false", cursor: "0"}, fragment,
      append() {}, replaceWith(next) {visible = next; resolveRefresh();}};
  }
  const requests = [];
  client({
    document: {readyState: "loading", addEventListener(name, fn) {if (name === "submit") submit = fn;},
      querySelectorAll() {return [block];}, createElement() {return {};}},
    DOMParser: class {parseFromString(fragment) {return {querySelector() {return parse(fragment);}};}},
    crypto: {randomUUID: () => "key"},
    EventSource: class {constructor() {stream = this;} addEventListener(kind, fn) {this[kind] = fn;} close() {}},
    fetch: async (url, opts) => {
      requests.push(String(url));
      return opts.method === "POST"
        ? {ok: true, json: async () => ({id: "turn1", fragment: "pending"})}
        : {ok: true, text: async () => "complete with decoration"};
    }
  });
  await submit({target: {closest: () => form}, preventDefault() {}});
  assert.equal(visible.fragment, "pending");
  stream.completed({type: "completed", data: '{"message":"done"}', lastEventId: "1"});
  await refreshed;
  assert.equal(visible.fragment, "complete with decoration");
  assert.deepEqual(requests, ["/chat/abc/messages", "/chat/turn1/turn"]);
});

function roomBlock(thread, cursor = "0", transport = "streaming") {
  return {
    dataset: {thread, cursor, transport, streamUrl: thread + "/events", pollUrl: thread + "/poll", pollInterval: "100"},
    children: [], append(node) {this.children.push(node);}
  };
}

function roomClient(blocks, globals) {
  const listeners = {};
  client({
    window: {location: {href: "https://app.test/"}, addEventListener(name, listener) {listeners[name] = listener;}},
    document: {
      readyState: "complete",
      querySelectorAll(selector) {return selector === "[data-chat-room]" ? blocks : [];},
      addEventListener(name, listener) {listeners[name] = listener;},
      createElement(tag) {return {tag, dataset: {}, children: [], append(...nodes) {this.children.push(...nodes);}};}
    },
    ...globals
  });
  return listeners;
}

function roomEvent(seq, text) {
  return {seq, kind: "message", data: {seq, author_id: "id", author_name: "Alice & Bob", text, created_at: 1234}};
}

test("room streams start while empty, share a connection per mount and merge sends in committed order", async () => {
  const sources = [];
  const first = roomBlock("/lounge"), mirror = roomBlock("/lounge", "1"), other = roomBlock("/help");
  mirror.children.push({dataset: {seq: "1"}});
  let acknowledge;
  const accepted = new Promise(resolve => {acknowledge = resolve;});
  let postCount = 0;
  const listeners = roomClient([first, mirror, other], {
    EventSource: class {
      constructor(url) {this.url = url; sources.push(this);}
      addEventListener(kind, listener) {this[kind] = listener;}
      close() {this.closed = true;}
    },
    crypto: {randomUUID: () => "request-123"},
    fetch: (url, options) => {
      assert.equal(url, "/lounge/messages");
      assert.equal(options.headers["Idempotency-Key"], "request-123");
      postCount++;
      return accepted;
    }
  });
  assert.deepEqual(sources.map(s => s.url.pathname + s.url.search), ["/lounge/events?after=0", "/help/events?after=0"]);
  const status = {}, input = {value: "<b>hello</b>"};
  const form = {dataset: {chatRoomComposer: "", csrf: "token", thread: "/lounge", sent: "Envoyé"}, action: "/lounge/messages",
    elements: {prompt: input}, querySelector: () => status};
  const sent = listeners.submit({target: {closest: () => form}, preventDefault() {}});
  function deliver(source, seq, text) {
    source.message({type: "message", lastEventId: seq, data: JSON.stringify(roomEvent(seq, text).data)});
  }
  deliver(sources[0], "1", "First");
  deliver(sources[0], "2", input.value);
  deliver(sources[0], "2", input.value);
  acknowledge({ok: true, json: async () => ({seq: "2"})});
  await sent;
  assert.equal(postCount, 1);
  assert.equal(input.value, "");
  assert.equal(status.textContent, "Envoyé");
  for (const block of [first, mirror]) {
    assert.deepEqual(block.children.map(row => row.dataset.seq), ["1", "2"]);
    const [label, text] = block.children[1].children;
    assert.deepEqual([label.tag, label.textContent, text.tag, text.textContent], ["strong", "Alice & Bob", "p", "<b>hello</b>"]);
  }
  assert.equal(other.children.length, 0);
  listeners.pagehide();
  assert.ok(sources.every(s => s.closed));
  listeners.pageshow({persisted: true});
  assert.deepEqual(sources.slice(2).map(s => s.url.searchParams.get("after")), ["2", "0"]);
  deliver(sources[3], "1", "Support");
  assert.equal(first.children.length, 2);
  assert.equal(other.children[0].children[1].textContent, "Support");
  listeners.pagehide();
});

test("room polling keeps watching an idle transcript, recovers after disconnect and drains older pages", async () => {
  const block = roomBlock("/room", "0", "polling");
  const pages = [
    {events: [], cursor: "0", terminal: false},
    new Error("Disconnected"),
    {events: [roomEvent("1", "a")], cursor: "1", more: true},
    {events: [roomEvent("1", "a"), roomEvent("2", "b")], cursor: "2", terminal: false}
  ];
  const requests = [], timers = [];
  const listeners = roomClient([block], {
    fetch: async url => {
      requests.push(url.pathname + url.search);
      const page = pages.shift();
      if (page instanceof Error) throw page;
      return {ok: true, json: async () => page};
    },
    setTimeout: (fn, delay) => {timers.push({fn, delay}); return timers.length;},
    clearTimeout() {}
  });
  for (const delay of [100, 100, 0]) {
    await new Promise(setImmediate);
    const next = timers.shift();
    assert.equal(next.delay, delay);
    await next.fn();
  }
  assert.deepEqual(requests, ["/room/poll?after=0", "/room/poll?after=0", "/room/poll?after=0", "/room/poll?after=1"]);
  assert.deepEqual(block.children.map(row => row.dataset.seq), ["1", "2"]);
  assert.equal(block.dataset.cursor, "2");
  assert.equal(timers[0].delay, 100);
  listeners.pagehide();
});

test("room updates adopt authorized decorations for the matching sequence and render mismatches as text", () => {
  const block = roomBlock("/lounge");
  const safeRow = '<article data-seq="1"><strong>&lt;img&gt;</strong><p>&lt;b&gt;</p><aside>Helper</aside></article>';
  let source;
  const listeners = roomClient([block], {
    DOMParser: class {
      parseFromString(fragment, type) {
        assert.equal(type, "text/html");
        assert.equal(fragment, safeRow);
        return {querySelector(selector) {
          assert.equal(selector, "article[data-seq]");
          return {dataset: {seq: "1"}, fragment};
        }};
      }
    },
    EventSource: class {
      constructor() {source = this;}
      addEventListener(kind, listener) {this[kind] = listener;}
      close() {}
    }
  });
  const data = {author_name: "<img>", text: "<b>", fragment: safeRow};
  for (const seq of ["1", "2"]) source.message({type: "message", lastEventId: seq, data: JSON.stringify(data)});
  assert.equal(block.children[0].fragment, safeRow);
  assert.equal(block.children[1].dataset.seq, "2");
  assert.deepEqual(block.children[1].children.map(el => el.textContent), ["<img>", "<b>"]);
  listeners.pagehide();
});
