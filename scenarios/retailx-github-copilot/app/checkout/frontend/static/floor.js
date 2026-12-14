"use strict";
// Safety stop for a forgotten visible tab; arrivals are paced, so this also bounds the request count.
const MAX_SECONDS = 3600, QUEUE_LIMIT = 12;
const stores = infos.map(([country, , code]) => {
  const el = $(country);
  return {
    country, code, group: el.querySelector("[data-world]"), badge: el.querySelector(".status"),
    lights: [...el.querySelectorAll("[data-light]")], wait: el.querySelector("[data-wait]"),
    last: el.querySelector("[data-last]"), queue: [], lane: [null, null, null], out: [], blocked: false
  };
});
let clock = 0, arrival = 0, paused = false, started = false, ended = false;
let run = 0, deadline = 0, lastFrame = performance.now();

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
  $("story").textContent = reason + " No more checkouts will be sent.";
  controls();
}
function canSend(store) {
  return started && !paused && !ended && !store.blocked && !document.hidden &&
    performance.now() < deadline;
}
async function submit(store, lane) {
  lane.sent = true;
  const own = run;
  const before = performance.now();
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
    const elapsed = (performance.now() - before) / 1000;
    store.last.textContent = elapsed.toFixed(2) + " s";
    if (!store.blocked) badge(store, "Last: " + receipt.priceRoute, receipt.priceRoute === "legacy");
    // Exaggerate the *measured time*, never the route flag. Walking time is illustrative too.
    lane.release = clock + Math.min(elapsed * 3, 18);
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
  if (started && !ended && performance.now() >= deadline) {
    endRun("Safety stop after 60 minutes.");
  }
  const arriving = clock >= arrival;
  if (arriving) arrival = clock + 1.2;
  for (const s of stores) {
    if (arriving && canSend(s) && s.queue.length < QUEUE_LIMIT) s.queue.push(person(s));
    for (let i = 0; i < lanes.length; i++) {
      if (!s.lane[i] && s.queue.length && canSend(s)) s.lane[i] = {p: s.queue.shift(), sent: false};
      const lane = s.lane[i];
      let light = "#a5bba7";
      if (lane && move(lane.p, 315, lanes[i], dt)) {
        if (!lane.sent && canSend(s)) {
          lane.at = clock;
          void submit(s, lane);
        }
        light = lane.failed ? "#bb3426" : clock - lane.at > 2.5 ? "#d27721" : "#47865b";
        if (!lane.failed && clock >= lane.release) {
          s.out.push({p: lane.p, stage: 0, y: lanes[i]});
          s.lane[i] = null;
        }
      }
      s.lights[i].setAttribute("fill", light);
    }
    s.queue.forEach((p, i) => move(p, 222-(i%6)*29, 154+Math.floor(i/6)*28, dt));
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
    s.last.textContent = "—";
    s.wait.textContent = "0";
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
  $("story").textContent = "Live run started. Both stores receive the same paced arrivals.";
  controls();
};
$("pause").onclick = () => { paused = !paused; controls(); };
$("end").onclick = () => endRun("Run ended.");
document.addEventListener("visibilitychange", () => {
  if (started && !ended && document.hidden) {
    paused = true;
    $("story").textContent = "Arrivals paused while the floor was hidden.";
    controls();
  }
});
$("story").textContent = "Idle. Start to send synthetic purchases to the real checkout service.";
$("legend").textContent = "Last checkout is the measured browser round-trip. Shopper movement and kiosk dwell are illustrative. One tab only; End the run when done. A run stops itself after 60 minutes.";
stores.forEach(s => badge(s, "No observation"));
controls();
function frame(t) {
  const dt = Math.min(.08, (t-lastFrame)/1000);
  lastFrame = t;
  if (!document.hidden && started) step(dt);
  requestAnimationFrame(frame);
}
requestAnimationFrame(frame);
