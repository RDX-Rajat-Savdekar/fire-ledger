// The public page: a list of fires, a map, and what each agency said. It reads three files and asks no server.
import * as maplibre from "./vendor/maplibre-gl-6.23.1/maplibre-gl.mjs";
import { swarm } from "./rdx-swarm.js";
import { byText, showcase } from "./rdx-tour.js";
import { startStats } from "./rdx-stats.js";

startStats("fireledger");

const $ = (id) => document.getElementById(id);
const el = (tag, props = {}, ...children) => {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
};
const read = async (name) => {
  const answer = await fetch(`data/${name}.json`);
  if (!answer.ok) throw new Error(`data/${name}.json answered ${answer.status}`);
  return { body: await answer.json(), made: answer.headers.get("last-modified") };
};
const EMPTY = { type: "FeatureCollection", features: [] };
const AREA = [[-118.95, 33.68], [-117.64, 34.84]];
const SOURCES = { calfire: "CAL FIRE", frap: "FRAP", wfigs: "WFIGS", air: "Aircraft" };
const FIELDS = { acres: "Size", started: "Start", started_on: "Start", started_at: "Start", name: "Name", county: "County" };
const acres = (n) => (n ? `${Math.round(n).toLocaleString("en-US")} acres` : "Size not reported");
const LA = { timeZone: "America/Los_Angeles" };
const plainDay = (day) => new Date(`${day}T12:00Z`).toLocaleDateString("en-US", { timeZone: "UTC", month: "short", day: "numeric", year: "numeric" });
const moment = (iso) => new Date(iso).toLocaleString("en-US", { ...LA, month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });

const [{ body: fires, made }, { body: flights }, { body: runs }] = await Promise.all(["fires", "flights", "runs"].map(read)).catch((error) => {
  $("count").textContent = `The records did not load. Reload the page to try again. (${error.message})`;
  throw error;
});
$("made").textContent = made ? new Date(made).toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric" }) : "the last export";
fires.sort((a, b) => (b.acres ?? 0) - (a.acres ?? 0));

const state = { year: "", words: "", id: null };
let map, player = null;

// ---------------------------------------------------------------- list

const shown = () => fires.filter((f) => f.started_on?.startsWith(state.year)
  && `${f.name} ${f.county}`.toLowerCase().includes(state.words.toLowerCase().trim()));

function list() {
  const found = shown();
  $("count").textContent = found.length ? `${found.length} ${found.length === 1 ? "fire" : "fires"}, largest first` : "No fire matches. Try another name or year.";
  $("fires").replaceChildren(...found.map((f) => {
    const row = el("button", { type: "button" }, f.name, el("small", { textContent: acres(f.acres) }),
      el("small", { textContent: f.county ?? "" }), el("small", { textContent: f.started_on ? plainDay(f.started_on) : "" }));
    row.setAttribute("aria-pressed", f.id === state.id);
    row.addEventListener("click", () => choose(f.id));
    return el("li", {}, row);
  }));
  map?.getSource("fires")?.setData({ ...EMPTY, features: found.filter((f) => f.geometry).map((f) => ({ type: "Feature", geometry: f.geometry, properties: { id: f.id } })) });
}

for (const [label, year] of [["All", ""], ["2025", "2025"], ["2026", "2026"]]) {
  const choice = el("button", { type: "button", className: "rdx-choice", textContent: label });
  choice.setAttribute("aria-pressed", year === state.year);
  choice.addEventListener("click", () => {
    state.year = year;
    for (const b of $("years").children) b.setAttribute("aria-pressed", b === choice);
    list();
  });
  $("years").append(choice);
}
$("search").addEventListener("input", (e) => { state.words = e.target.value; list(); });

// ---------------------------------------------------------------- one fire

function written(fact) {
  if (fact.field === "acres") return Number(fact.value) ? `${Number(fact.value).toLocaleString("en-US", { maximumFractionDigits: 0 })} acres` : "not reported";
  if (/^\d{4}-\d\d-\d\d$/.test(fact.value)) return plainDay(fact.value);
  if (/^\d{4}-\d\d-\d\d[T ]/.test(fact.value)) return moment(fact.value.replace(" ", "T"));
  return fact.value;
}

function facts(fire, field, title) {
  const rows = fire.facts.filter((f) => f.field === field).sort((a, b) => b.chosen - a.chosen);
  const plain = (f) => (f.field === "name" ? f.value.toLowerCase().replace(/ (fire|incident)$/, "") : written(f)); // EATON is the Eaton Fire
  const same = new Set(rows.map(plain)).size === 1;
  if (!rows.length || (same && field !== "acres")) return []; // only what they disagree about, and always the size
  return [el("h3", { textContent: title }), el("p", { className: "rdx-hint", textContent: rows.length === 1 ? "Only one agency reported it." : same ? "The agencies agree." : "The agencies disagree. The used answer comes first." }),
    el("ul", { className: "facts" }, ...rows.map((f) => {
      const row = el("li", { className: "fact" }, el("strong", { textContent: written(f) }),
        el("span", { textContent: `${SOURCES[f.source] ?? f.source}, ${f.method}${f.chosen ? `. Used: ${f.reason}.` : ""}` }));
      if (f.chosen) row.dataset.chosen = "";
      return row;
    }))];
}

function detail(fire) {
  if (!fire) {
    $("detail").replaceChildren(el("h2", { className: "rdx-title", textContent: "Pick a fire" }),
      el("p", { textContent: "Choose one from the list or the map to see what each agency said about it." }));
    return;
  }
  const acts = el("div", { className: "acts" }), run = runs.find((r) => r.fire_id === fire.id);
  if (flights[fire.id]) acts.append(button("How it grew", () => grow(fire)));
  if (run) acts.append(button("Simulate the first hours", () => simulate(run)));
  const more = [];
  if (fire.damage?.checked) {
    const destroyed = fire.damage.buildings["Destroyed (>50%)"] ?? 0, all = Object.values(fire.damage.buildings).reduce((a, b) => a + b, 0);
    more.push(el("h3", { textContent: "Buildings" }), el("p", { textContent: `${destroyed.toLocaleString("en-US")} destroyed, of ${all.toLocaleString("en-US")} inspected.` }));
  }
  if (fire.satellite?.checked) more.push(el("h3", { textContent: "Satellites" }), el("p", { textContent: fire.satellite.detections
    ? `${fire.satellite.detections.toLocaleString("en-US")} detections. First seen ${moment(fire.satellite.first_seen)}.` : "No detections." }));
  $("detail").replaceChildren(el("h2", { className: "rdx-title", textContent: fire.name }),
    el("p", { className: "rdx-hint", textContent: [fire.county, fire.started_on && plainDay(fire.started_on)].filter(Boolean).join(", ") }),
    ...(fire.needs_review ? [el("p", { className: "rdx-notice", textContent: "Two records may be the same fire. A person has to decide." })] : []),
    ...(acts.children.length ? [acts] : []),
    ...facts(fire, "acres", "Size"), ...[...new Set(fire.facts.map((f) => f.field))].filter((f) => f !== "acres").flatMap((f) => facts(fire, f, FIELDS[f] ?? f)), ...more);
  $("detail").scrollTop = 0;
}

const button = (text, act) => {
  const b = el("button", { type: "button", className: "rdx-button", textContent: text });
  b.addEventListener("click", act);
  return b;
};

function choose(id) {
  stop();
  state.id = id;
  const fire = fires.find((f) => f.id === id);
  detail(fire);
  for (const [i, f] of shown().entries()) $("fires").children[i].firstChild.setAttribute("aria-pressed", f.id === id);
  if (!map) return;
  map.setFilter("picked", ["==", ["get", "id"], id ?? ""]);
  if (fire?.geometry) look(fire.geometry);
}

// ---------------------------------------------------------------- map

function look(geometry) {
  const box = new maplibre.LngLatBounds(), add = (part) => (typeof part[0] === "number" ? box.extend(part) : part.forEach(add));
  add(geometry.coordinates);
  map.fitBounds(box, { padding: 70, maxZoom: 13, duration: matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 900 });
}

/** Shows `steps` one after another on the map. Each has a label and features. */
function show(steps, around) {
  stop();
  player = { steps, timer: null };
  $("player").hidden = false;
  $("step").max = steps.length - 1;
  map.setPaintProperty("fires", "fill-opacity", 0.06);
  look(around);
  draw(0);
  play();
}
function draw(i) {
  $("step").value = i;
  $("step-label").textContent = player.steps[i].label;
  map.getSource("growth").setData({ ...EMPTY, features: player.steps[i].features });
}
function play() {
  if (Number($("step").value) === player.steps.length - 1) draw(0);
  $("play").textContent = "Pause";
  player.timer = setInterval(() => {
    const next = Number($("step").value) + 1;
    if (next < player.steps.length) draw(next);
    if (next >= player.steps.length - 1) pause();
  }, 1000);
}
function pause() {
  clearInterval(player?.timer);
  if (player) player.timer = null;
  $("play").textContent = "Play";
}
function stop() {
  if (!player) return;
  pause();
  player = null;
  $("player").hidden = true;
  map.getSource("growth").setData(EMPTY);
  map.setPaintProperty("fires", "fill-opacity", 0.35);
}
$("play").addEventListener("click", () => (player.timer ? pause() : play()));
$("step").addEventListener("input", (e) => { pause(); draw(Number(e.target.value)); });

const shape = (geometry, kind) => ({ type: "Feature", geometry, properties: { kind } });
function grow(fire) {
  const seen = flights[fire.id];
  show(seen.map((s) => ({ label: `${moment(s.seen_at)}: ${acres(s.acres)}, mapped from the air`, features: [shape(s.geometry, "sure")] })), seen.at(-1).geometry);
}
function simulate(run) {
  const steps = Array.from({ length: run.hours }, (_, i) => ({
    label: `Hour ${i + 1}: ${acres(run.nearly_all_ha[i] * 2.471)} where nearly all ${run.runs} simulated fires agree. Not what happened.`,
    features: run.outlines.filter((o) => (o.kind === "half" ? o.hour === i + 1 : o.hour <= i + 1)).map((o) => shape(o.geometry, o.kind === "half" ? "half" : "sure")) }));
  show(steps, run.outlines.findLast((o) => o.kind === "half").geometry);
}

const plain = { version: 8, sources: {}, layers: [{ id: "bg", type: "background", paint: { "background-color": "#1b1b1b" } }] };
const style = await fetch("https://tiles.openfreemap.org/styles/dark", { signal: AbortSignal.timeout(6000) }).then((r) => (r.ok ? r.json() : plain)).catch(() => plain);
const drawn = new maplibre.Map({ container: "map", style, bounds: AREA, fitBoundsOptions: { padding: 12 }, dragRotate: false, attributionControl: { compact: true } });
drawn.addControl(new maplibre.NavigationControl({ showCompass: false }), "top-right");
drawn.once("load", () => {
  map = drawn;
  const under = map.getStyle().layers.find((l) => l.type === "symbol")?.id, area = ["==", ["geometry-type"], "Polygon"];
  map.addSource("fires", { type: "geojson", data: EMPTY });
  map.addSource("growth", { type: "geojson", data: EMPTY });
  map.addLayer({ id: "fires", type: "fill", source: "fires", filter: area, paint: { "fill-color": "#e09a6e", "fill-opacity": 0.35 } }, under);
  map.addLayer({ id: "edges", type: "line", source: "fires", filter: area, paint: { "line-color": "#e09a6e", "line-width": 1.2 } }, under);
  map.addLayer({ id: "points", type: "circle", source: "fires", filter: ["==", ["geometry-type"], "Point"], paint: { "circle-radius": 5, "circle-color": "#e09a6e", "circle-stroke-color": "#161616", "circle-stroke-width": 1.5 } });
  map.addLayer({ id: "growth", type: "fill", source: "growth", paint: { "fill-color": "#e09a6e", "fill-opacity": ["match", ["get", "kind"], "half", 0.25, 0.7] } }, under);
  map.addLayer({ id: "picked", type: "line", source: "fires", filter: ["==", ["get", "id"], ""], paint: { "line-color": "#c9a0dc", "line-width": 3 } });
  for (const layer of ["fires", "points"]) {
    map.on("click", layer, (e) => choose(e.features[0].properties.id));
    map.on("mouseenter", layer, () => { map.getCanvas().style.cursor = "pointer"; });
    map.on("mouseleave", layer, () => { map.getCanvas().style.cursor = ""; });
  }
  list();
  if (state.id) choose(state.id);
});

// ---------------------------------------------------------------- demo

$("watch-demo").addEventListener("click", async () => {
  await swarm(["#intro", "#side .rdx-field", "#years button", "#fires li", "#map", "#detail", "#detail > *"]);
  await showcase([
  { say: "Agencies give the same wildfire different names, sizes and dates. This page puts them side by side." },
  { say: "For example, the Eaton Fire of January 2025.", target: byText("#fires button", "Eaton Fire"), do: "click", after: 1800 },
  { say: "Three agencies, more than one size. The one that is used comes first, with the reason.", target: ".facts" },
  { say: "Some fires were simulated. This is the model’s guess for the first hours, next to what really burned.", target: byText("#detail button", "Simulate"), do: "click" },
  { say: "Each step is one more hour. The darker part is where nearly all runs agree.", target: "#player", after: 5500 },
  { say: "Others were mapped from the air while they burned. Find one.", target: "#search", do: "type", text: "Sandy" },
  { say: "Open it.", target: byText("#fires button", "Sandy Fire"), do: "click", after: 1500 },
  { say: "Now watch it grow, flight by flight.", target: byText("#detail button", "How it grew"), do: "click" },
  { say: "Every step is a real flight. Nothing is invented in between.", target: "#player", after: 5000 },
  { say: "That is the tour. Pick any fire in the list or on the map.", target: "#search", do: (box) => { box.value = ""; box.dispatchEvent(new Event("input")); } },
  ]);
});

detail(null);
list();
