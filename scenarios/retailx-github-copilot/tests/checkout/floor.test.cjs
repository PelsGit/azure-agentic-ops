const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const vm = require("node:vm");

const source = readFileSync(join(__dirname, "../../app/checkout/frontend/static/floor.js"), "utf8");

// Drive the actual presenter controller with a deterministic clock and no network or renderer.
function floor(live, checkout) {
  const elements = new Map(), posts = [];
  function element(id) {
    if (!elements.has(id)) elements.set(id, {
      children: [], classList: { toggle() {} }, setAttribute() {},
      querySelector: key => element(id + key),
      querySelectorAll: () => [0, 1, 2].map(n => element(id + n))
    });
    return elements.get(id);
  }
  let now = 0, onVisibility;
  const document = { hidden: false, addEventListener: (_, fn) => { onVisibility = fn; } };
  const context = vm.createContext({
    URLSearchParams, AbortSignal, performance: { now: () => now },
    document, location: {search: live ? "?mode=live" : ""}, requestAnimationFrame() {},
    $: element, infos: [["NL", "Utrecht", "NL-401"], ["BE", "Antwerp", "BE-102"]],
    move: () => true, person: () => ({node: {remove() {}}}), lanes: [112, 186, 251],
    fetch: async (url, opts) => {
      const body = JSON.parse(opts.body);
      posts.push({url, body});
      return checkout(body);
    }
  });
  vm.runInContext(source, context);
  const tick = async seconds => {
    for (let i = 0; i < seconds * 10; i++) {
      now += 100;
      vm.runInContext("step(.1)", context);
      await new Promise(resolve => setImmediate(resolve));
    }
  };
  return {element, posts, tick, hide() { document.hidden = true; onVisibility(); document.hidden = false; }};
}

test("rehearsal queues only Belgium and drains the original backlog without HTTP", async () => {
  const f = floor(false);
  await f.tick(15);
  f.element("fault").onclick();
  await f.tick(30);
  assert.ok(+f.element("BE[data-wait]").textContent >= 3);
  assert.equal(f.element("NL[data-wait]").textContent, "0");
  f.element("fault").onclick();
  await f.tick(60);
  assert.equal(f.element("BE[data-wait]").textContent, "0");
  assert.equal(f.posts.length, 0);
});

test("live run is opt-in, stops on hide, respects budget and cannot restart after ending", async () => {
  const f = floor(true, body => ({ok: true, json: () => ({...body, transactionId: "test", priceRoute: "primary"})}));
  await f.tick(3);
  assert.equal(f.posts.length, 0);
  f.element("start").onclick();
  await f.tick(4);
  const sent = f.posts.length;
  assert.ok(sent >= 2);
  assert.deepEqual(new Set(f.posts.map(p => p.body.store)), new Set(["NL-401", "BE-102"]));
  assert.ok(f.posts.every(p => p.url === "/checkout" && p.body.channel === "web"));
  f.hide();
  await f.tick(3);
  assert.equal(f.posts.length, sent);
  f.element("pause").onclick();
  await f.tick(125);
  assert.equal(f.posts.length, 120);
  f.element("start").onclick();
  await f.tick(5);
  assert.equal(f.posts.length, 120);
});

test("unobserved checkout is not replayed or shown as a successful sale", async () => {
  const f = floor(true, () => { throw new Error("transport timeout"); });
  f.element("start").onclick();
  await f.tick(20);
  assert.equal(f.posts.length, 2);
  assert.equal(f.element("BE.status").textContent, "Outcome unknown");
  assert.equal(f.element("BE[data-last]").textContent, undefined);
});
