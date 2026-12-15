const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const vm = require("node:vm");

const source = readFileSync(join(__dirname, "../../app/checkout/frontend/static/floor.js"), "utf8");
const workerSource = readFileSync(join(__dirname, "../../app/checkout/frontend/static/floor-worker.js"), "utf8");

// Drive the actual presenter controller with a deterministic clock and no network or renderer.
function floor(checkout) {
  const elements = new Map(), posts = [];
  function element(id) {
    if (!elements.has(id)) elements.set(id, {
      children: [], classList: { toggle() {} }, setAttribute() {},
      querySelector: key => element(id + key),
      querySelectorAll: key => [0, 1, 2].map(n => element(id + key + n))
    });
    return elements.get(id);
  }
  let now = 0, wallOffset = 0, onVisibility, worker;
  const document = { hidden: false, addEventListener: (_, fn) => { onVisibility = fn; } };
  class Worker {
    constructor(url) {
      assert.equal(url, "/floor-worker.js");
      worker = this;
      vm.runInNewContext(workerSource, {
        setInterval: (callback, interval) => { this.tick = callback; assert.equal(interval, 100); },
        postMessage: value => this.onmessage?.({data: value})
      });
    }
    terminate() { this.terminated = true; }
  }
  const context = vm.createContext({
    AbortSignal, performance: { now: () => now },
    Date: {now: () => now + wallOffset}, Worker, document, requestAnimationFrame() {},
    $: element, infos: [["NL", "Utrecht", "NL-401"], ["BE", "Antwerp", "BE-102"]],
    move: (p, x, y) => { p.x = x; p.y = y; return true; },
    person: () => ({node: {remove() {}}}), lanes: [112, 186, 251],
    fetch: async (url, opts) => {
      const body = JSON.parse(opts.body);
      posts.push({url, body, at: now});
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
  const tickHidden = async seconds => {
    for (let i = 0; i < seconds * 10; i++) {
      now += 100;
      if (worker && !worker.terminated) worker.tick();
      await new Promise(resolve => setImmediate(resolve));
    }
  };
  return {element, posts, tick, tickHidden, store: vm.runInContext("stores[1]", context),
    hide() { document.hidden = true; onVisibility(); },
    show() { document.hidden = false; onVisibility(); },
    jumpWall(seconds) { wallOffset += seconds * 1000; },
    get worker() { return worker; }};
}

const ok = body => ({ok: true, json: () => ({...body, transactionId: "test", priceRoute: "primary"})});

test("both stores receive a steady stream at the original average rate", async () => {
  const f = floor(ok);
  f.element("start").onclick();
  await f.tick(24);
  for (const store of ["NL-401", "BE-102"]) {
    const times = f.posts.filter(p => p.body.store === store).map(p => p.at);
    assert.ok(times.length >= 19 && times.length <= 20);
    for (let i = 1; i < times.length; i++) {
      assert.ok(times[i] - times[i - 1] >= 1200 && times[i] - times[i - 1] <= 1300,
        "arrivals remain evenly spaced without waves or catch-up bursts");
    }
  }
});

test("a kiosk releases on receipt and excludes queue time from successful round-trips", async () => {
  const pending = [];
  const f = floor(body => body.country === "BE"
    ? new Promise(resolve => pending.push(() => resolve(ok(body)))) : ok(body));
  f.element("start").onclick();
  for (let frame = 0; !pending.length && frame < 30; frame++) await f.tick(.1);
  assert.equal(pending.length, 1);
  const first = f.store.lane[0].p;
  await f.tick(4);
  assert.equal(f.store.timers[0].textContent, "4.00 s");
  pending[0]();
  await new Promise(resolve => setImmediate(resolve));
  await f.tick(.1);
  assert.equal(f.store.out[0].p, first);
  assert.equal(f.store.timers[0].textContent, "");
  assert.equal(f.store.last.textContent, "4.00 s");
  assert.equal(f.store.average.textContent, "4.00 s");
  await f.tick(.1);
  assert.ok(parseFloat(f.store.queueAverage.textContent) > 0);
  f.element("end").onclick();
  f.element("start").onclick();
  assert.equal(f.store.average.textContent, "—");
  assert.equal(f.store.queueAverage.textContent, "—");
});

test("a full line drains in FIFO order through every bend without jumping slots", async () => {
  const pending = [];
  const f = floor(body => body.country === "BE"
    ? new Promise(resolve => pending.push(() => resolve(ok(body)))) : ok(body));
  f.element("start").onclick();
  await f.tick(20);
  const line = [...f.store.queue];
  assert.equal(line.length, 12);
  for (let i = 1; i < line.length; i++) {
    const distance = Math.hypot(line[i].x - line[i-1].x, line[i].y - line[i-1].y);
    assert.ok(distance >= 25 && distance <= 50, "adjacent shoppers stay one step apart across bends");
  }
  const waited = line[0].waited;
  f.element("pause").onclick();
  await f.tick(3);
  assert.equal(line[0].waited, waited);
  f.element("pause").onclick();
  const dispatched = [];
  for (let frame = 0; frame < 40 && dispatched.length < line.length; frame++) {
    pending.splice(0).forEach(resolve => resolve());
    await new Promise(resolve => setImmediate(resolve));
    const slots = line.map(p => p.slot);
    await f.tick(.1);
    line.forEach((p, i) => assert.ok([slots[i], slots[i] - 1].includes(p.slot)));
    for (const lane of f.store.lane) {
      if (lane && line.includes(lane.p) && !dispatched.includes(lane.p)) dispatched.push(lane.p);
    }
  }
  assert.deepEqual(dispatched, line);
});

test("live run continues in a hidden tab until the one-hour safety stop", async () => {
  const f = floor(ok);
  await f.tick(3);
  assert.equal(f.posts.length, 0);
  f.element("start").onclick();
  await f.tick(4);
  const sent = f.posts.length;
  assert.ok(sent >= 2);
  assert.deepEqual(new Set(f.posts.map(p => p.body.store)), new Set(["NL-401", "BE-102"]));
  assert.ok(f.posts.every(p => p.url === "/checkout" && p.body.channel === "web"));
  f.hide();
  await f.tickHidden(600);
  assert.ok(f.posts.length > sent + 900, "both stores continue through a backgrounded demo");
  f.element("pause").onclick();
  const paused = f.posts.length;
  await f.tickHidden(3);
  assert.equal(f.posts.length, paused);
  f.element("pause").onclick();
  await f.tickHidden(3000);
  const stopped = f.posts.length;
  assert.ok(stopped <= 6100);
  assert.equal(f.worker.terminated, true);
  assert.equal(f.element("start").hidden, false);
  assert.equal(f.element("start").textContent, "Start new run");
  await f.tickHidden(5);
  assert.equal(f.posts.length, stopped);
});

test("a suspended hidden tab cannot send after the wall-clock deadline", async () => {
  const f = floor(ok);
  f.element("start").onclick();
  f.hide();
  await f.tickHidden(4);
  const sent = f.posts.length;
  f.jumpWall(3600);
  await f.tickHidden(.1);
  assert.equal(f.posts.length, sent);
  assert.equal(f.worker.terminated, true);
  f.show();
  assert.equal(f.element("start").textContent, "Start new run");
});

test("background scheduling failure ends the run visibly", async () => {
  const f = floor(ok);
  f.element("start").onclick();
  f.hide();
  f.worker.onerror();
  assert.equal(f.worker.terminated, true);
  assert.match(f.element("story").textContent, /Background scheduling failed/);
  const sent = f.posts.length;
  await f.tickHidden(4);
  assert.equal(f.posts.length, sent);
});

test("returning to the tab stops background scheduling without pausing", async () => {
  const f = floor(ok);
  f.element("start").onclick();
  f.hide();
  await f.tickHidden(4);
  const sent = f.posts.length;
  const worker = f.worker;
  f.show();
  assert.equal(worker.terminated, true);
  await f.tick(4);
  assert.ok(f.posts.length > sent);
  assert.equal(f.element("pause").textContent, "Pause arrivals");
});

test("ended run restarts cleanly and ignores the previous run's late outcome", async () => {
  let fail;
  const f = floor(body => body.store === "BE-102" && !fail
    ? new Promise((_, reject) => { fail = () => reject(new Error("transport timeout")); })
    : ok(body));
  f.element("start").onclick();
  await f.tick(4);
  assert.ok(fail);
  f.element("end").onclick();
  const ended = f.posts.length;
  await f.tick(3);
  assert.equal(f.posts.length, ended);
  f.element("start").onclick();
  fail();
  await f.tick(4);
  assert.notEqual(f.element("BE.status").textContent, "Outcome unknown");
  assert.ok(f.posts.filter((p, i) => i >= ended && p.body.store === "BE-102").length >= 2);
});

test("unobserved checkout is not replayed or shown as a successful sale", async () => {
  const f = floor(() => { throw new Error("transport timeout"); });
  f.element("start").onclick();
  await f.tick(20);
  assert.equal(f.posts.length, 2);
  assert.equal(f.element("BE.status").textContent, "Outcome unknown");
  assert.equal(f.element("BE[data-last]").textContent, undefined);
});
