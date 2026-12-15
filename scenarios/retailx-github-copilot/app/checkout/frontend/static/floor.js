"use strict";
// The deadline and paced arrivals bound a forgotten run.
const MAX_SECONDS = 3600, QUEUE_LIMIT = 12, ARRIVAL_INTERVAL_SECONDS = .5;
const positions = Array.from({length: QUEUE_LIMIT}, (_, i) => {
  const row = Math.floor(i / 4), column = i % 4;
  return [75 + 49 * (row === 1 ? column : 3 - column), 142 + 30 * row];
});
const seconds = ms => (ms / 1000).toFixed(2) + " s";
const totals = () => ({wait: 0, served: 0, checkout: 0, completed: 0, offered: 0, overflow: 0});
const stores = infos.map(([country, , code]) => {
  const el = $(country);
  return {
    country, code, group: el.querySelector("[data-world]"), badge: el.querySelector(".status"),
    lights: [...el.querySelectorAll("[data-light]")], wait: el.querySelector("[data-wait]"),
    timers: [...el.querySelectorAll("[data-timer]")], totals: totals(),
    queueAverage: el.querySelector("[data-queue-average]"), average: el.querySelector("[data-average]"),
    last: el.querySelector("[data-last]"), overflow: el.querySelector("[data-overflow]"),
    queue: [], lane: [null, null, null], out: [], blocked: false
  };
});
let clock = 0, arrival = 0, paused = false, started = false, ended = false;
let run = 0, deadline = 0, wallDeadline = 0, lastFrame = performance.now();
let backgroundWorker = null;

function badge(store, label, warn = false) {
  store.badge.textContent = label;
  store.badge.classList.toggle("slow", warn);
}
function controls() {
  $("start").hidden = started && !ended;
  $("start").textContent = ended ? "Start new run" : "Start live run";
  $("pause").hidden = !started || ended;
  $("pause").textContent = paused ? "Resume" : "Pause arrivals";
  $("end").hidden = !started || ended;
}
function endRun(reason) {
  ended = true;
  stopBackground();
  $("story").textContent = reason + " No more checkouts will be sent.";
  controls();
}
function expired() {
  return performance.now() >= deadline || Date.now() >= wallDeadline;
}
function canSend(store) {
  return started && !paused && !ended && !store.blocked && !expired();
}
async function submit(store, lane) {
  lane.sent = true;
  const own = run;
  lane.at = performance.now();
  try {
    const response = await fetch("/checkout", {
      method: "POST", headers: {"Content-Type": "application/json"},
      body: JSON.stringify({country: store.country, store: store.code, sku: "MILK-1L", quantity: 1, channel: "web"}),
      signal: AbortSignal.timeout(7000), redirect: "error", cache: "no-store"
    });
    if (!response.ok) throw new Error(response.status === 503 ? "Price service unavailable" : "Checkout failed");
    const receipt = await response.json();
    if (own !== run) return;
    if (receipt.country !== store.country || receipt.store !== store.code || !receipt.transactionId ||
        !["primary", "legacy"].includes(receipt.priceRoute)) throw new Error("Invalid checkout receipt");
    const elapsed = performance.now() - lane.at;
    store.last.textContent = seconds(elapsed);
    store.totals.checkout += elapsed;
    store.totals.completed++;
    store.average.textContent = seconds(store.totals.checkout / store.totals.completed);
    if (!store.blocked) badge(store, "Last: " + receipt.priceRoute, receipt.priceRoute === "legacy");
    lane.done = true;
  } catch (error) {
    // A previous run's late outcome must not block or relabel the new run.
    if (own !== run) return;
    store.blocked = lane.failed = true;
    const known = ["Price service unavailable", "Checkout failed", "Invalid checkout receipt"];
    badge(store, known.includes(error.message) ? error.message : "Outcome unknown", true);
    $("story").textContent = `${store.code}: traffic stopped. Check the service before starting a new run; no automatic retry.`;
  }
}
function step(dt) {
  clock += dt;
  if (started && !ended && expired()) {
    endRun("Safety stop after 60 minutes.");
  }
  const arriving = clock + 1e-9 >= arrival;
  if (arriving) arrival = clock + ARRIVAL_INTERVAL_SECONDS;
  for (const s of stores) {
    if (arriving && canSend(s)) {
      s.totals.offered++;
      if (s.queue.length < QUEUE_LIMIT) {
        s.queue.push({...person(s), slot: QUEUE_LIMIT, waited: 0});
      } else {
        s.totals.overflow++;
        s.overflow.textContent = String(s.totals.overflow);
      }
    }
    // Visit each bend even when several kiosks become free in one frame.
    s.queue.forEach((p, i) => {
      if (p.slot > i) {
        if (move(p, ...positions[p.slot - 1], dt)) p.slot--;
      } else if (canSend(s)) p.waited += dt;
    });
    for (let i = 0; i < lanes.length; i++) {
      let assigned = false;
      if (!s.lane[i] && s.queue[0]?.slot === 0 && canSend(s)) {
        const p = s.queue.shift();
        s.totals.wait += p.waited;
        s.totals.served++;
        s.queueAverage.textContent = seconds(1000 * s.totals.wait / s.totals.served);
        s.lane[i] = {p, sent: false, approach: false};
        assigned = true;
      }
      const lane = s.lane[i];
      let light = "#a5bba7", timer = "";
      // Leave the rail opening before turning down the unobstructed kiosk aisle.
      if (lane && !assigned && !lane.approach) lane.approach = move(lane.p, 284, 142, dt);
      else if (lane && !assigned && move(lane.p, 315, lanes[i], dt)) {
        if (!lane.sent && canSend(s)) {
          void submit(s, lane);
        }
        if (lane.failed) light = "#bb3426";
        else if (lane.done) {
          s.out.push({p: lane.p, stage: 0, y: lanes[i]});
          s.lane[i] = null;
        } else if (lane.sent) {
          const elapsed = performance.now() - lane.at;
          timer = seconds(elapsed);
          light = elapsed > 2500 ? "#d27721" : "#47865b";
        }
      }
      s.timers[i].textContent = timer;
      s.lights[i].setAttribute("fill", light);
    }
    s.out = s.out.filter(o => {
      const target = [[318,o.y+25], [407,o.y+25], [471,188]][o.stage];
      if (move(o.p, ...target, dt)) o.stage++;
      if (o.stage < 3) return true;
      o.p.node.remove();
      return false;
    });
    [...s.group.children].sort((a,b) => a.dataset.depth-b.dataset.depth).forEach((n,i) => {
      if (s.group.children[i] !== n) s.group.insertBefore(n, s.group.children[i]);
    });
    s.wait.textContent = String(s.queue.length);
  }
}
function resetFloor() {
  for (const s of stores) {
    [...s.queue, ...s.lane.filter(Boolean), ...s.out].forEach(item => (item.p || item).node.remove());
    s.queue = []; s.lane = [null, null, null]; s.out = []; s.blocked = false;
    s.totals = totals();
    s.timers.forEach(timer => { timer.textContent = ""; });
    s.last.textContent = s.queueAverage.textContent = s.average.textContent = "—";
    s.wait.textContent = s.overflow.textContent = "0";
    badge(s, "No observation");
  }
  paused = ended = false;
  arrival = clock;
}
$("start").onclick = () => {
  if ((started && !ended) || document.hidden) return;
  if (ended) resetFloor();
  run++;
  started = true;
  deadline = performance.now() + MAX_SECONDS * 1000;
  wallDeadline = Date.now() + MAX_SECONDS * 1000;
  $("story").textContent = "Live run started. Each store receives one shopper every 0.5 seconds; full lines turn new arrivals away.";
  controls();
};
$("pause").onclick = () => { paused = !paused; controls(); };
$("end").onclick = () => endRun("Run ended.");
function stopBackground() {
  if (backgroundWorker) backgroundWorker.terminate();
  backgroundWorker = null;
}
function startBackground() {
  if (!started || ended || backgroundWorker) return;
  try {
    const worker = new Worker("/floor-worker.js");
    backgroundWorker = worker;
    lastFrame = performance.now();
    worker.onmessage = () => {
      if (backgroundWorker !== worker || !document.hidden) return;
      const now = performance.now();
      const dt = Math.min(.25, (now - lastFrame) / 1000);
      lastFrame = now;
      step(dt);
    };
    worker.onerror = () => {
      if (backgroundWorker === worker) endRun("Background scheduling failed.");
    };
  } catch {
    endRun("Background scheduling unavailable.");
  }
}
document.addEventListener("visibilitychange", () => {
  if (document.hidden) startBackground();
  else {
    stopBackground();
    lastFrame = performance.now();
    if (started && !ended && expired()) endRun("Safety stop after 60 minutes.");
  }
});
$("story").textContent = "Idle. Start to send synthetic purchases to the real checkout service.";
$("legend").textContent = "Equal offered traffic: 2 shoppers/second/store, no catch-up bursts. Rails guide a FIFO line: 12 waiting + 3 kiosks. Not admitted counts arrivals turned away at capacity, not failed checkouts. Checkout measures successful browser round-trips; queue wait counts standing, not walking. Averages cover this run. Use one tab. Safety stop: 60 minutes.";
stores.forEach(s => badge(s, "No observation"));
controls();
function frame(t) {
  const dt = Math.min(.08, (t-lastFrame)/1000);
  lastFrame = t;
  if (!document.hidden && started) step(dt);
  requestAnimationFrame(frame);
}
requestAnimationFrame(frame);
