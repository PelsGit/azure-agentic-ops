const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const vm = require("node:vm");

const source = readFileSync(join(__dirname, "../../app/checkout/frontend/static/floor.js"), "utf8");
const workerSource = readFileSync(join(__dirname, "../../app/checkout/frontend/static/floor-worker.js"), "utf8");
const sceneSource = readFileSync(join(__dirname, "../../app/checkout/frontend/static/floor-scene.js"), "utf8");

// Run the actual movement and controller against a minimal DOM and deterministic response clock.
function floor(checkout) {
  const elements = new Map(), posts = [], scheduled = [];
  function element(id) {
    if (!elements.has(id)) elements.set(id, {
      children: [], dataset: {}, classList: { toggle() {} }, setAttribute() {},
      lastElementChild: {setAttribute() {}},
      append(node) { this.children.push(node); node.parent = this; },
      insertBefore(node, before) {
        this.children.splice(this.children.indexOf(node), 1);
        this.children.splice(this.children.indexOf(before), 0, node);
      },
      remove() { this.parent.children.splice(this.parent.children.indexOf(this), 1); },
      querySelector: key => element(id + key),
      querySelectorAll: key => [0, 1, 2].map(n => element(id + key + n))
    });
    return elements.get(id);
  }
  let now = 0, wallOffset = 0, onVisibility, worker;
  let actor = 0;
  const document = {
    hidden: false, addEventListener: (_, fn) => { onVisibility = fn; },
    getElementById: element, createElementNS: () => element("actor" + actor++)
  };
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
    matchMedia: () => ({matches: false}),
    fetch: async (url, opts) => {
      const body = JSON.parse(opts.body);
      posts.push({url, body, at: now});
      return checkout(body, (response, ms) => new Promise(resolve => {
        scheduled.push({at: now + ms, resolve: () => resolve(response)});
      }));
    }
  });
  vm.runInContext(sceneSource, context);
  vm.runInContext(source, context);
  const advance = async (ms, hidden) => {
    now += ms;
    for (let i = scheduled.length - 1; i >= 0; i--) {
      if (scheduled[i].at <= now) scheduled.splice(i, 1)[0].resolve();
    }
    await new Promise(resolve => setImmediate(resolve));
    if (hidden) {
      if (worker && !worker.terminated) worker.tick();
    } else vm.runInContext(`step(${ms / 1000})`, context);
    await new Promise(resolve => setImmediate(resolve));
  };
  const tick = async seconds => {
    for (let i = 0; i < Math.round(seconds * 50); i++) await advance(20, false);
  };
  const tickHidden = async seconds => {
    for (let i = 0; i < Math.round(seconds * 10); i++) await advance(100, true);
  };
  return {element, posts, tick, tickHidden, store: vm.runInContext("stores[1]", context),
    stores: vm.runInContext("stores", context),
    hide() { document.hidden = true; onVisibility(); },
    show() { document.hidden = false; onVisibility(); },
    jumpWall(seconds) { wallOffset += seconds * 1000; },
    get worker() { return worker; }};
}

const ok = body => ({ok: true, json: () => ({...body, transactionId: "test", priceRoute: "primary"})});

test("both stores receive the same constant offered traffic every half second", async () => {
  const f = floor(ok);
  f.element("start").onclick();
  await f.tick(24);
  for (const store of ["NL-401", "BE-102"]) {
    const times = f.posts.filter(p => p.body.store === store).map(p => p.at);
    assert.ok(times.length >= 42 && times.length <= 43, `${store}: ${times.length} requests`);
    for (let i = 1; i < times.length; i++) {
      assert.ok(times[i] - times[i - 1] >= 480 && times[i] - times[i - 1] <= 540,
        "arrivals remain evenly spaced without waves or catch-up bursts");
    }
    assert.equal(f.stores[0].totals.offered, f.store.totals.offered);
    assert.ok(f.store.totals.offered >= 47 && f.store.totals.offered <= 48);
  }
});

test("a kiosk releases on receipt and excludes queue time from successful round-trips", async () => {
  const pending = [];
  const f = floor(body => body.country === "BE"
    ? new Promise(resolve => pending.push(() => resolve(ok(body)))) : ok(body));
  f.element("start").onclick();
  for (let frame = 0; !pending.length && frame < 80; frame++) await f.tick(.1);
  assert.equal(pending.length, 1);
  const first = f.store.lane[0].p;
  await f.tick(4);
  const elapsed = f.store.timers[0].textContent;
  assert.ok(parseFloat(elapsed) >= 4 && parseFloat(elapsed) < 4.1);
  pending[0]();
  await new Promise(resolve => setImmediate(resolve));
  await f.tick(.1);
  assert.equal(f.store.out[0].p, first);
  assert.equal(f.store.timers[0].textContent, "");
  assert.equal(f.store.last.textContent, elapsed);
  assert.equal(f.store.average.textContent, elapsed);
  await f.tick(.1);
  assert.ok(parseFloat(f.store.queueAverage.textContent) > 0);
  f.element("end").onclick();
  f.element("start").onclick();
  assert.equal(f.store.average.textContent, "—");
  assert.equal(f.store.queueAverage.textContent, "—");
});

test("a full railed line allocates kiosks in FIFO order without skipping bends", async () => {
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
  for (let frame = 0; frame < 600 && dispatched.length < line.length; frame++) {
    pending.splice(0).forEach(resolve => resolve());
    await new Promise(resolve => setImmediate(resolve));
    const slots = line.map(p => p.slot);
    await f.tick(.02);
    line.forEach((p, i) => assert.ok([slots[i], slots[i] - 1].includes(p.slot)));
    for (const lane of f.store.lane) {
      if (lane && line.includes(lane.p) && !dispatched.includes(lane.p)) dispatched.push(lane.p);
    }
  }
  assert.deepEqual(dispatched, line);
});

test("real walking plus 60ms vs 1.8s responses keeps fast traffic flowing and queues slow traffic", async t => {
  const f = floor((body, delay) => delay(ok(body), body.country === "NL" ? 60 : 1800));
  f.element("start").onclick();
  await f.tick(20);
  const earlySlow = f.store.totals.overflow;
  await f.tick(70);
  const [fast, slow] = f.stores;
  assert.equal(fast.totals.offered, 180);
  assert.equal(slow.totals.offered, fast.totals.offered);
  assert.equal(fast.totals.overflow, 0, "fast kiosks must keep up without shedding arrivals");
  assert.ok(fast.totals.completed >= 165, `fast completed: ${fast.totals.completed}`);
  assert.ok(fast.queue.length < 8, `fast walkers: ${fast.queue.length}`);
  assert.equal(fast.queue.filter((p, i) => p.slot === i).length, 0, "fast line has no standing backlog");
  assert.ok(slow.queue.length >= 10 && slow.queue.length <= 12, "slow line stays near capacity");
  assert.ok(slow.queue.filter((p, i) => p.slot === i).length >= 7, "slow line is visibly standing");
  assert.ok(slow.totals.overflow > earlySlow, "offered traffic continues after saturation");
  assert.ok(slow.totals.completed < 120, `slow completed: ${slow.totals.completed}`);
  assert.equal(fast.last.textContent, "0.06 s");
  assert.equal(slow.last.textContent, "1.80 s");
  assert.ok(parseFloat(slow.queueAverage.textContent) > parseFloat(fast.queueAverage.textContent));
  t.diagnostic(`90s: equal ${fast.totals.offered} offered/store; fast ${fast.totals.completed} completed, ` +
    `${fast.queue.length} walking, ${fast.totals.overflow} overflow; slow ${slow.totals.completed} completed, ` +
    `${slow.queue.length} queued, ${slow.totals.overflow} overflow`);
});

test("capacity turns arrivals away explicitly without sending or fabricating checkouts", async () => {
  const f = floor(() => new Promise(() => {}));
  f.element("start").onclick();
  await f.tick(30);
  for (const s of f.stores) {
    assert.equal(s.queue.length, 12);
    assert.equal(s.lane.filter(Boolean).length, 3);
    assert.equal(s.group.children.length, 15, "no off-floor actors accumulate");
    assert.equal(s.totals.offered, 60);
    assert.equal(s.totals.overflow, 45);
    assert.equal(s.overflow.textContent, "45");
    assert.equal(s.totals.completed, 0);
    assert.equal(s.totals.served, 3);
    assert.equal(s.average.textContent, undefined, "no successful timing is invented");
  }
  assert.equal(f.posts.length, 6, "only occupied kiosks submit, with no overflow retry");
  f.element("end").onclick();
  f.element("start").onclick();
  for (const s of f.stores) {
    assert.equal(s.totals.offered, 0);
    assert.equal(s.overflow.textContent, "0");
    assert.equal(s.queue.length, 0);
  }
});

test("the slow backlog drains after real response timing recovers while arrivals continue", async () => {
  let slow = true;
  const f = floor((body, delay) => delay(ok(body), slow && body.country === "BE" ? 1800 : 60));
  f.element("start").onclick();
  await f.tick(40);
  assert.ok(f.store.queue.length >= 10);
  assert.ok(f.store.totals.overflow > 0);
  const offered = f.store.totals.offered, completed = f.store.totals.completed;
  slow = false;
  await f.tick(30);
  assert.equal(f.store.totals.offered - offered, 60, "recovery does not throttle offered traffic");
  assert.ok(f.store.totals.completed - completed > 60, "spare capacity drains the standing backlog");
  assert.equal(f.store.queue.filter((p, i) => p.slot === i).length, 0);
  assert.ok(f.store.queue.length < 8);
  assert.equal(f.store.last.textContent, "0.06 s");
});

test("walking follows the alternating rail openings, including the exit to kiosks", async () => {
  const f = floor((body, delay) => delay(ok(body), 1800));
  assert.match(f.element("stores").innerHTML, /data-rail/);
  const rails = [[58,127,240], [93,157,240], [58,187,204], [58,217,240]];
  f.element("start").onclick();
  let crossings = 0;
  for (let frame = 0; frame < 1000; frame++) {
    const before = f.stores.flatMap(s => [...s.queue, ...s.lane.filter(Boolean).map(l => l.p)])
      .map(p => ({p, x: p.x, y: p.y}));
    await f.tick(.02);
    for (const {p, x, y} of before) {
      for (const [start, railY, end] of rails) {
        if ((y < railY && p.y >= railY) || (y > railY && p.y <= railY)) {
          const crossingX = x + (p.x - x) * (railY - y) / (p.y - y);
          assert.ok(crossingX < start || crossingX > end, `crossed rail at ${crossingX}, ${railY}`);
          crossings++;
        }
      }
      assert.ok(Math.hypot(p.x - x, p.y - y) <= 4.800001, "walking is bounded to 240 units/second");
    }
  }
  assert.ok(crossings > 40, "test covers actual shoppers turning through both openings");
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
  assert.ok(stopped <= 14400);
  for (const s of f.stores) assert.ok(s.totals.offered <= 7200);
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
  await f.tick(8);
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
  assert.ok(f.posts.filter((p, i) => i >= ended && p.body.store === "BE-102").length >= 1);
});

test("unobserved checkout is not replayed or shown as a successful sale", async () => {
  const f = floor(() => { throw new Error("transport timeout"); });
  f.element("start").onclick();
  await f.tick(20);
  assert.equal(f.posts.length, 2);
  assert.equal(f.element("BE.status").textContent, "Outcome unknown");
  assert.equal(f.element("BE[data-last]").textContent, undefined);
});
