"use strict";
const $ = id => document.getElementById(id);
const el = (tag, props = {}, ...kids) => { const e = Object.assign(document.createElement(tag), props); e.append(...kids); return e; };
const clone = v => JSON.parse(JSON.stringify(v));
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const POSE_NAMES = { top: "top" };
/* resolves when the picture is in; img.decode() can hang for seconds on pictures that are scrolled out of view */
const setPicture = (img, src) => new Promise(done => { img.onload = () => done(); img.onerror = () => done(); img.src = src; });

let G = null;                       // the garment as the server has it (saved)
let S = null;                       // edited state {params:{name:value}, colors:{...}}
let history = [], at = 0, wearer = null;
let version = 0, rendered = 0, pumping = false, changedAt = 0, busy = false;

async function api(path, body) {
  const r = await fetch(path, body && { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  const j = await r.json();
  if (!r.ok) throw new Error(j.error || r.statusText);
  return j;
}
function fail(e) { $("error").hidden = !e; $("error").textContent = e ? String(e.message || e) : ""; }

const savedState = () => ({ params: Object.fromEntries(Object.entries(G.params).map(([k, p]) => [k, p.value])), colors: clone(G.colors) });

async function openGarment(name) {
  G = await api("/api/garment?name=" + encodeURIComponent(name));
  S = savedState(); history = [clone(S)]; at = 0;
  if (!G.wearers.includes(wearer)) wearer = G.wearers[0];
  $("fig_photo").hidden = !G.photo;
  buildWearers(); buildParams(); buildPixels(); refresh(); changed(false);
}

/* ---------- controls ---------- */
function buildWearers() {
  $("wearers").replaceChildren(...G.wearers.map(w => el("button", { textContent: w, className: w === wearer ? "on" : "", onclick: () => {
    wearer = w; buildWearers(); buildColours(); orderPixels(); changed(false);
  } })));
}

function buildParams() {
  $("params").replaceChildren(...Object.entries(G.params).map(([name, p]) => {
    const step = p.step || +((p.max - p.min) / 200).toPrecision(1);
    const slider = el("input", { type: "range", min: p.min, max: p.max, step, id: "p_" + name });
    const num = el("input", { type: "number", step, id: "n_" + name });
    slider.oninput = () => { S.params[name] = +slider.value; num.value = slider.value; changed(); };
    slider.onchange = commit;
    num.onchange = () => { if (num.value === "") return; S.params[name] = +num.value; slider.value = num.value; changed(); commit(); };
    const row = el("div", { className: "param", id: "row_" + name }, el("label", { textContent: p.label || name, htmlFor: "p_" + name }), el("span"), slider, num);
    row.ondblclick = e => { if (e.target.tagName === "LABEL") { S.params[name] = G.params[name].value; refresh(); changed(); commit(); } };
    return row;
  }));
}

/* the colours the game would get for the selected wearer: the edit if there is one, else the server's */
function colourEntry(slot) {
  const was = G.effective[wearer][slot], own = (S.colors[wearer] || {})[slot] || {};
  const pad = (a, n, v) => Array.from({ length: n }, (_, i) => a[i] ?? v ?? a[a.length - 1]);
  return { ramp: pad(own.ramp || was.ramp, 5), cuts: pad(own.cuts || was.cuts, 4, 9),
           cutsDown: pad(own.cutsDown || own.cuts || was.cutsDown, 4, 9), amp: own.amp ?? was.amp };
}
function editColour(slot, field, value) {
  const e = colourEntry(slot);
  e[field] = value;
  (S.colors[wearer] = S.colors[wearer] || {})[slot] = e;
  changed();
}

function buildColours() {
  $("colourwho").textContent = "of " + wearer;
  const slots = Object.keys(G.effective[wearer]);
  const blocks = slots.map(slot => {
    const e = colourEntry(slot);
    const ramp = el("div", { className: "ramp" }, ...e.ramp.map((hex, i) => {
      const c = el("input", { type: "color", value: "#" + hex.replace("#", ""), title: `${slot} shade ${i + 1} of 5, dark to light` });
      c.oninput = () => { const r = colourEntry(slot).ramp.slice(); r[i] = c.value.slice(1); editColour(slot, "ramp", r); };
      c.onchange = commit;
      return c;
    }));
    const cuts = [["cuts", "standing"], ["cutsDown", "lying"]].map(([field, label]) => el("div", { className: "cuts" },
      el("span", { textContent: label, title: "shade limits: light above a limit takes the next shade; 9 = not used" }),
      ...[0, 1, 2, 3].map(i => {
        const n = el("input", { type: "number", step: 0.05, value: e[field][i] ?? 9, ariaLabel: `${slot} ${label} limit ${i + 1}` });
        n.onchange = () => { const v = [0, 1, 2, 3].map(k => colourEntry(slot)[field][k] ?? 9); v[i] = +n.value; editColour(slot, field, v); commit(); };
        return n;
      })));
    const amp = el("input", { type: "number", step: 0.1, min: 0, max: 3, value: e.amp });
    amp.onchange = () => { editColour(slot, "amp", +amp.value); commit(); };
    return el("div", { className: "slot" }, el("h3", { textContent: slot }), ramp, ...cuts,
      el("label", { className: "note" }, "painted pattern strength ", amp));
  });
  const all = el("button", { textContent: "Copy to all wearers", onclick: () => {
    const mine = Object.fromEntries(slots.map(s => [s, colourEntry(s)]));
    for (const w of G.wearers) S.colors[w] = Object.assign(S.colors[w] || {}, clone(mine));
    changed(); commit();
  } });
  $("colours").replaceChildren(...blocks, all);
}

/* ---------- state, history ---------- */
function commit() {
  if (same(S, history[at])) return;
  history = history.slice(0, at + 1); history.push(clone(S)); at++;
  status();
}
function go(to) { if (to < 0 || to >= history.length) return; at = to; S = clone(history[at]); refresh(); changed(); }
function refresh() {
  for (const [name, v] of Object.entries(S.params)) { $("p_" + name).value = v; $("n_" + name).value = +(+v).toFixed(3); }
  buildColours(); status();
}
function status() {
  const dirty = !same(S, savedState());
  for (const name of Object.keys(G.params)) $("row_" + name).classList.toggle("changed", S.params[name] !== G.params[name].value);
  $("undo").disabled = at === 0; $("redo").disabled = at >= history.length - 1; $("reset").disabled = !dirty;
  $("save").disabled = !dirty;
  $("saveinfo").textContent = (dirty ? "Unsaved changes. " : "Saved. ") + "Spec: " + G.saves_to;
  $("saveinfo").className = "note" + (dirty ? " warn" : "");
  const a = G.approved;
  const match = a && Object.keys(S.params).every(k => a.params[k] === S.params[k]);
  $("approval").textContent = !a ? "Not approved yet." : match ? "This shape was approved " + a.approved_at + "." : "Changed since the shape approved " + a.approved_at + ".";
  $("approval").className = "note " + (match ? "ok" : a ? "warn" : "");
  const off = dirty ? { build: "save first", install: "save first" } : G.ship_blocked;
  $("ship").disabled = !!off.build || busy; $("install").disabled = !!off.install || busy;
  $("shipinfo").textContent = off.build ? "Off: " + off.build + "." : off.install ? "Install is off: " + off.install + "."
    : "Runs studio/ship.py " + G.name + ". Install needs the game closed and the editor started from your own terminal.";
}

/* ---------- pictures ---------- */
function buildPixels() {
  $("pixels").replaceChildren(...G.wearers.map(w => el("div", { className: "wearer stale", id: "w_" + w },
    el("h3", { textContent: w }), el("div", { className: "poses" }))));
  orderPixels();
}
function orderPixels() { $("pixels").prepend($("w_" + wearer)); }

function zoomImages() {
  const z = +$("zoom").value;
  $("zoomout").textContent = z + "x";
  for (const i of document.querySelectorAll(".pair img")) { i.width = i.naturalWidth * z; i.height = i.naturalHeight * z; }
}

async function showPixels(res) {
  const box = $("w_" + res.wearer), poses = box.querySelector(".poses"), waits = [];
  for (const [pose, v] of Object.entries(res.views)) {
    let pair = poses.querySelector(`[data-pose="${pose}"]`);
    if (!pair) {
      const label = POSE_NAMES[pose] || pose.replace("death", "death ");
      pair = el("div", { className: "pair" },
        el("figure", {}, el("img", { alt: `${res.wearer} ${label}, editor`, className: "m" }), el("figcaption", { textContent: label })),
        el("figure", {}, el("img", { alt: `${res.wearer} ${label}, game sprite`, className: "g" }), el("figcaption", { textContent: "game" })));
      pair.dataset.pose = pose; poses.append(pair);
    }
    pair.lastChild.querySelector("figcaption").textContent = v.game ? "game" : "no game sprite";
    pair.querySelector(".g").hidden = !v.game;
    for (const [sel, src] of [[".m", v.mine], [".g", v.game]]) {
      const img = pair.querySelector(sel);
      if (src && img.getAttribute("src") !== src) waits.push(setPicture(img, src));
    }
  }
  await Promise.all(waits);
  zoomImages(); box.classList.remove("stale");
}

function changed(edit = true) {
  version++; changedAt = performance.now();
  for (const b of document.querySelectorAll(".wearer")) b.classList.add("stale");
  if (edit) status();
  pump();
}

/* one request at a time, always for the latest state: the selected wearer first, then the smooth views, then the others */
async function pump() {
  if (pumping) return;
  pumping = true;
  try {
    while (rendered !== version) {
      const v = version, t0 = changedAt, name = G.name, who = wearer;
      const ask = (w, kind) => api("/api/render", { name, wearer: w, params: S.params, colors: S.colors, kind, clay: $("clay").checked });
      const lat = $("latency"); lat.classList.add("busy");
      const first = await ask(who, "pixel");
      if (first.rev !== G.rev) {                          // the spec changed on disk
        if (same(S, savedState())) { await openGarment(name); continue; }
        fail("The spec changed on disk. Your unsaved values are still shown; Reset after reloading the page to take the file's.");
      }
      await showPixels(first);
      const t1 = performance.now() - t0, m = first.ms;
      const head = `${who} pixels <b>${Math.round(t1)} ms</b> <span class="note">(server: build ${m.build}${first.cached ? " cached" : ""}, draw ${m.render}, png ${m.encode}${m.wait > 20 ? ", waited " + m.wait : ""})</span>`;
      lat.innerHTML = head; window.lastLatency = { pixels: Math.round(t1), server: m };
      if (first.restart) fail("The studio's code changed on disk: restart the editor server, then reload this page.");
      else if (first.rev === G.rev) fail(null);
      if (v !== version) continue;                       // newer values are waiting: skip the slower views
      const sm = await ask(who, "smooth");
      for (const [pose, view] of Object.entries(sm.views)) if ($(pose).getAttribute("src") !== view.mine) await setPicture($(pose), view.mine);
      const t2 = performance.now() - t0; window.lastLatency.smooth = Math.round(t2);
      lat.innerHTML = head + ` · smooth <b>${Math.round(t2)} ms</b>`;
      let stale = false;
      for (const w of G.wearers.filter(w => w !== who)) {
        if (v !== version) { stale = true; break; }
        await showPixels(await ask(w, "pixel"));
      }
      if (stale) continue;
      const t3 = performance.now() - t0; window.lastLatency.all = Math.round(t3);
      lat.innerHTML += ` · all ${G.wearers.length} <b>${Math.round(t3)} ms</b>`;
      rendered = v;
    }
  } catch (e) { fail(e); rendered = version; }
  $("latency").classList.remove("busy");
  pumping = false;
  if (rendered !== version) pump();
}

/* ---------- buttons ---------- */
$("undo").onclick = () => go(at - 1);
$("redo").onclick = () => go(at + 1);
$("reset").onclick = () => { S = savedState(); commit(); refresh(); changed(); };
$("save").onclick = async () => {
  try { commit(); G = await api("/api/save", { name: G.name, params: S.params, colors: S.colors, rev: G.rev }); S = savedState(); history[at] = clone(S); refresh(); fail(null); }
  catch (e) { fail(e); }
};
$("approve").onclick = async () => {
  try { const r = await api("/api/approve", { name: G.name, params: S.params }); G.approved = r.approved; G.ship_blocked = r.ship_blocked; status(); fail(null); }
  catch (e) { fail(e); }
};
async function ship(install) {
  if (install && !confirm("Build " + G.name + " and install it into the game folder?")) return;
  try {
    await api("/api/ship", { name: G.name, install });
    $("shiplog").hidden = false; busy = true; status();
    const poll = async () => {
      const j = await api("/api/ship");
      $("shiplog").textContent = j.cmd + "\n" + j.log + (j.running ? "" : "\nexit code " + j.code);
      if (j.running) setTimeout(poll, 500);
      else { busy = false; status(); if (install) changed(false); }
    };
    poll();
  } catch (e) { fail(e); }
}
$("ship").onclick = () => ship(false);
$("install").onclick = () => ship(true);
$("zoom").oninput = zoomImages;
$("clay").onchange = () => changed(false);
$("garment").onchange = () => openGarment($("garment").value).catch(fail);
document.addEventListener("keydown", e => {
  if (!(e.ctrlKey || e.metaKey) || e.target.type === "number") return;
  const k = e.key.toLowerCase();
  if (k === "z" && !e.shiftKey) { e.preventDefault(); go(at - 1); }
  if (k === "y" || (k === "z" && e.shiftKey)) { e.preventDefault(); go(at + 1); }
});
window.addEventListener("focus", () => { if (G) changed(false); });     // pick up files changed meanwhile
window.addEventListener("beforeunload", e => { if (G && !same(S, savedState())) e.preventDefault(); });

for (const [id, alt] of [["smooth_back", "smooth back view"], ["smooth_34", "smooth three-quarter view"]])
  $("fig_" + id).prepend(el("img", { id, alt }));

(async () => {
  const s = await api("/api/status");
  $("garment").replaceChildren(...s.garments.map(n => el("option", { value: n, textContent: n })));
  await openGarment(s.garments[0]);
})().catch(fail);
