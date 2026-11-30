/* The web package, the standalone host and project chat share this client. */
(() => {
  "use strict";
  if (window.TtrekChat) return;

  function afterUrl(address, cursor) {
    const url = new URL(address, window.location.href);
    url.searchParams.set("after", cursor);
    return url;
  }

  function subscribe({transport, streamUrl, pollUrl, after = "0", pollInterval = 1500,
    events = ["progress", "completed", "failed"], snapshotEvents = ["usage"], onEvent, onOpen = () => {}, onError = () => {}}) {
    let cursor = String(after);
    let closed = false;
    let timer;
    let source;
    let connected = false;
    const controller = new AbortController();
    const snapshots = new Map();
    function close() {
      closed = true;
      clearTimeout(timer);
      controller.abort();
      source?.close();
    }
    async function poll() {
      let delay = pollInterval;
      try {
        const response = await fetch(afterUrl(pollUrl, cursor), {cache: "no-store", signal: controller.signal});
        if (!response.ok) {
          if ([400, 401, 403, 404, 410].includes(response.status)) close();
          throw Error("Could not read chat updates.");
        }
        const page = await response.json();
        if (closed) return;
        if (!connected) { connected = true; onOpen(); }
        for (const {seq, kind, data} of page.events) {
          if (closed) return;
          const json = JSON.stringify(data);
          if (seq != null && BigInt(seq) <= BigInt(cursor)) continue;
          if (seq == null) {
            if (snapshots.get(kind) === json) continue;
            snapshots.set(kind, json);
          }
          if (events.includes(kind)) onEvent({type: kind, data: json, lastEventId: seq == null ? "" : String(seq)});
          if (seq != null) cursor = String(seq);
        }
        cursor = String(page.cursor);
        if (page.terminal && !page.more) close();
        else if (page.more) delay = 0;
      } catch (error) {
        connected = false;
        if (error.name !== "AbortError") onError({closed, error});
      }
      if (!closed) timer = setTimeout(poll, delay);
    }
    if (transport === "streaming") {
      source = new EventSource(afterUrl(streamUrl, cursor));
      source.onopen = onOpen;
      for (const kind of events) {
        source.addEventListener(kind, event => {
          // Native EventSource reports the previous id for snapshots without an id.
          if (!snapshotEvents.includes(kind) && event.lastEventId) {
            if (BigInt(event.lastEventId) <= BigInt(cursor)) return;
            cursor = event.lastEventId;
          }
          onEvent(event);
        });
      }
      source.onerror = error => onError({closed: source.readyState === EventSource.CLOSED, error});
    } else if (transport === "polling") {
      poll();
    } else throw Error("Unknown chat transport.");
    return {close};
  }

  function post(url, body, {csrf, idempotencyKey} = {}) {
    const headers = {"Content-Type": "application/json"};
    if (csrf) headers["X-CSRF-Token"] = csrf;
    if (idempotencyKey) headers["Idempotency-Key"] = idempotencyKey;
    return fetch(url, {method: "POST", headers, body: JSON.stringify(body)});
  }

  function message(text, className = "user-message") {
    const p = document.createElement("p");
    p.className = className;
    p.textContent = text;
    return p;
  }

  window.TtrekChat = Object.freeze({subscribe, post, message});

  // A request key survives a failed network response while the text is unchanged.
  document.addEventListener("submit", async event => {
    const form = event.target.closest("[data-chat-composer]");
    if (!form) return;
    event.preventDefault();
    if (form.dataset.sending) return;
    const input = form.elements.prompt;
    const status = form.querySelector("[role=status]");
    const prompt = input.value;
    if (!prompt.trim()) return;
    if (form.previousText !== prompt || !form.requestKey) {
      form.requestKey = crypto.randomUUID();
      form.previousText = prompt;
    }
    form.dataset.sending = "true";
    try {
      const response = await post(form.action, {prompt}, {csrf: form.dataset.csrf, idempotencyKey: form.requestKey});
      if (!response.ok) throw Error(await response.text());
      const result = await response.json();
      const blocks = Array.from(document.querySelectorAll("[data-chat-messages]"))
        .filter(block => block.dataset.thread === form.dataset.thread);
      if (input.value === prompt) input.value = "";
      status.textContent = blocks.length ? "" : "Sent";
      for (const block of blocks) {
        if (Array.from(block.children).some(child => child.dataset.run === result.id)) continue;
        const turn = parseTurn(result.fragment, result.id);
        if (!turn) throw Error("Could not display the accepted message.");
        block.append(turn);
        watch(block, turn);
      }
      form.requestKey = "";
    } catch (error) { status.textContent = error.message; }
    finally { delete form.dataset.sending; }
  });

  function parseTurn(fragment, id) {
    const parsed = new DOMParser().parseFromString(fragment, "text/html");
    const turn = parsed.querySelector("article[data-run]");
    return turn && turn.dataset.run === id ? turn : null;
  }

  async function refreshTurn(block, turn) {
    try {
      const url = block.dataset.prefix + "/" + encodeURIComponent(turn.dataset.run) + "/turn";
      const response = await fetch(url, {cache: "no-store"});
      if (!response.ok) return turn;
      const next = parseTurn(await response.text(), turn.dataset.run);
      if (!next) return turn;
      turn.replaceWith(next);
      return next;
    } catch {
      // The visible text and current cursor remain usable if a view fetch fails.
      return turn;
    }
  }

  function watch(block, turn) {
    if (turn.dataset.watching || turn.dataset.pending !== "true") return;
    turn.dataset.watching = "true";
    const run = encodeURIComponent(turn.dataset.run);
    const resource = block.dataset.prefix + "/" + run;
    const sub = subscribe({
      transport: block.dataset.transport, streamUrl: (block.dataset.stream || resource + "/events").replace("{run}", run),
      pollUrl: resource + "/poll", pollInterval: Number(block.dataset.pollInterval), after: turn.dataset.cursor,
      onEvent(event) {
        const value = JSON.parse(event.data);
        turn.append(message(value.message, "chat-reply"));
        if (event.lastEventId) turn.dataset.cursor = event.lastEventId;
        if (["completed", "failed"].includes(event.type)) {
          turn.dataset.pending = "false";
          sub.close();
          refreshTurn(block, turn);
        }
      }
    });
  }

  function start() {
    for (const block of document.querySelectorAll("[data-chat-messages]")) {
      for (const turn of block.querySelectorAll("[data-run]")) watch(block, turn);
    }
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();
