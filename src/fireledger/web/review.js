import * as maplibre from "./vendor/maplibre-gl-6.23.1/maplibre-gl.mjs";

const $ = (id) => document.getElementById(id);
const SOURCE = { calfire: "CAL FIRE", wfigs: "WFIGS (federal)", frap: "FRAP (final map)", air: "Aircraft", dins: "Building inspection" };
const BASEMAP = "https://tiles.openfreemap.org/styles/positron"; // no key; roads and place names only
let pairs = [], at = 0, map, turn = 0;

const ask = async (path, body) => {
  const r = await fetch(path, body && { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  if (!r.ok) throw new Error((await r.json().catch(() => ({}))).detail?.toString() || `The server said ${r.status}`);
  return r.json();
};
const job = () => $("job").value;
const collection = (features) => ({ type: "FeatureCollection", features });

async function buildMap() {
  const blank = { version: 8, sources: {}, layers: [{ id: "bg", type: "background", paint: { "background-color": "#eceff0" } }] };
  const style = await fetch(BASEMAP, { signal: AbortSignal.timeout(6000) }).then((r) => (r.ok ? r.json() : blank)).catch(() => blank);
  map = new maplibre.Map({ container: "map", style, center: [-119.5, 37], zoom: 5, dragRotate: false });
  map.addControl(new maplibre.NavigationControl({ showCompass: false }), "top-right");
  map.addControl(new maplibre.ScaleControl({ unit: "imperial" }), "bottom-right");
  await new Promise((done) => map.once("style.load", done));
  for (const [id, color, dash] of [["a", "#0b5cad", null], ["b", "#c2410c", [2, 1.5]]]) {
    map.addSource(id, { type: "geojson", data: collection([]) });
    const area = ["!=", ["geometry-type"], "Point"];
    map.addLayer({ id: id + "-fill", type: "fill", source: id, filter: area, paint: { "fill-color": color, "fill-opacity": 0.15 } });
    map.addLayer({ id: id + "-line", type: "line", source: id, filter: area, paint: { "line-color": color, "line-width": 3, ...(dash && { "line-dasharray": dash }) } });
    // Different sizes, so that both rings show when two points are in one place.
    map.addLayer({ id: id + "-dot", type: "circle", source: id, filter: ["==", ["geometry-type"], "Point"],
      paint: { "circle-radius": id === "a" ? 7 : 12, "circle-color": color, "circle-opacity": id === "a" ? 0.9 : 0.15, "circle-stroke-color": color, "circle-stroke-width": 3 } });
  }
}

const corners = (g, box = new maplibre.LngLatBounds()) => {
  const walk = (c) => (typeof c[0] === "number" ? box.extend(c) : c.forEach(walk));
  if (g) walk(g.coordinates);
  return box;
};

const ROWS = [["Name", (r) => r.name], ["Started", (r) => r.started], ["Seen or edited", (r) => r.reported_at?.slice(0, 16).replace("T", " ") + " UTC", (r) => r.reported_at],
  ["Acres", (r) => r.acres?.toLocaleString("en-US", { maximumFractionDigits: 1 })], ["Incident no.", (r) => r.incident_id],
  ["County", (r) => r.county], ["Place", (r) => r.place], ["Kind", (r) => r.method]];

async function show() {
  const mine = ++turn, p = pairs[at];
  $("error").textContent = "";
  if (!p) { $("reason").textContent = "Nothing to review. Run the merge first."; return; }
  const answered = pairs.filter((x) => x.answer).length;
  $("count").textContent = `Pair ${at + 1} of ${pairs.length}, ${answered} answered`;
  $("reason").textContent = p.reason && !p.reason.startsWith("decided by") ? `Why it is here: ${p.reason}.` : "";
  $("as").textContent = SOURCE[p.a_source]; $("bs").textContent = SOURCE[p.b_source];
  const { km, days } = p.evidence;
  const when = days == null ? "days apart unknown" : p.b_source === "air" ? `seen ${days} days after the start` : days === 0 ? "same day" : `${Math.abs(days)} days apart`;
  $("gap").textContent = `${km < 0.05 ? "Touching" : km.toFixed(1) + " km apart"}, ${when}.`;
  $("why").value = p.answer ? p.why || "" : "";
  status();
  $("facts").replaceChildren();
  const get = (s, k) => ask(`/api/record?${new URLSearchParams({ source: s, key: k })}`);
  try {
    const [a, b] = await Promise.all([get(p.a_source, p.a_key), get(p.b_source, p.b_key)]);
    if (mine !== turn) return; // the reader has moved on
    for (const [label, value, has = value] of ROWS) {
      if (!has(a) && !has(b)) continue;
      const tr = document.createElement("tr"), th = document.createElement("th");
      th.textContent = label; th.scope = "row"; tr.append(th);
      for (const r of [a, b]) { const td = document.createElement("td"); td.textContent = has(r) ? value(r) : "not given"; tr.append(td); }
      $("facts").append(tr);
    }
    for (const [id, r] of [["a", a], ["b", b]]) map.getSource(id).setData(collection(r.geometry ? [{ type: "Feature", properties: {}, geometry: r.geometry }] : []));
    map.fitBounds(corners(b.geometry, corners(a.geometry)), { padding: 70, maxZoom: 14, animate: false });
  } catch (e) { if (mine === turn) $("error").textContent = e.message; }
}

function status() {
  const p = pairs[at];
  $("unsure").hidden = job() !== "labels";
  $("undo").disabled = !p.answer;
  $("back").disabled = at === 0; $("next").disabled = at === pairs.length - 1;
  document.querySelectorAll("[data-v]").forEach((b) => { b.classList.toggle("on", b.dataset.v === p.answer); b.setAttribute("aria-pressed", b.dataset.v === p.answer); });
  let text = p.answer ? `${p.who} said ${p.answer}.` : "Not answered yet.";
  if (p.answer && p.draft) text += p.draft === p.answer ? " The draft label agrees." : ` The draft label said ${p.draft}.`;
  $("said").textContent = text;
}

async function answer(verdict) {
  const p = pairs[at], who = $("who").value.trim();
  if (!p) return;
  if (!who) { $("error").textContent = "Enter your initials first, so the file says who decided."; $("who").focus(); return; }
  const { a_source, a_key, b_source, b_key } = p;
  try {
    const r = await ask(`/api/${job()}`, { a_source, a_key, b_source, b_key, verdict, who, why: $("why").value });
    Object.assign(p, { answer: r.answer, who, why: $("why").value, draft: r.draft });
    $("error").textContent = "";
    status();
    $("count").textContent = `Pair ${at + 1} of ${pairs.length}, ${pairs.filter((x) => x.answer).length} answered`;
  } catch (e) { $("error").textContent = `Not saved: ${e.message}`; }
}

const go = (n) => { if (pairs[at + n]) { at += n; show(); } };
async function start() {
  try {
    pairs = await ask(`/api/${job()}`);
    at = Math.max(0, pairs.findIndex((p) => !p.answer));
    await show();
  } catch (e) { $("error").textContent = e.message; }
}

document.querySelectorAll("[data-v]").forEach((b) => b.addEventListener("click", () => answer(b.dataset.v)));
$("undo").addEventListener("click", () => answer(null));
$("back").addEventListener("click", () => go(-1)); $("next").addEventListener("click", () => go(1));
$("job").addEventListener("change", start);
$("who").value = localStorage.getItem("who") || "";
$("who").addEventListener("change", () => localStorage.setItem("who", $("who").value.trim()));
addEventListener("keydown", (e) => {
  if (e.target.matches("input, select") || e.metaKey || e.ctrlKey || e.altKey || e.repeat) return;
  const act = { s: () => answer("same"), d: () => answer("separate"), u: () => job() === "labels" && answer("unsure"), ArrowRight: () => go(1), ArrowLeft: () => go(-1) }[e.key];
  if (act) { e.preventDefault(); act(); }
});
await buildMap();
start();
