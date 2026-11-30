const test = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const path = require("node:path");

function client(globals) {
  const context = {
    window: {location: {href: "https://app.test/chat"}},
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
