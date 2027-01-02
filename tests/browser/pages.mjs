// Every page of the dashboard in headless Chrome, against the real backend
// and a real Postgres. Fails on a panic, an exception, or a vapor [ERROR]
// or [WARN] log, and checks what the data pages show.
//
//   zig build && (cd backend && zig build) && node tests/browser/pages.mjs
//
// The error dashboard's reports come from backend/'s `ryven-seed-errors`,
// written as an app's backend writes them (reverb-errors).
//
// The frontend is built for http://localhost:8080 (the default
// -Dbackend_base_url), so the backend runs there and the site on
// http://localhost:5173, its default ALLOWED_ORIGIN. Both ports must be
// free. The database is TEST_DATABASE_URL, as for `zig build test` in
// backend/; this creates and drops a `ryven_browser` table in it, and
// reverb-errors' tables.
//
// With RYVEN set to a binary from `zig build ryven`, it tests that instead:
// the site and the API from one process, on http://localhost:8080, or on
// API_PORT, to keep clear of a backend running on 8080.
//
//   zig build ryven && (cd backend && zig build) && RYVEN=zig-out/bin/ryven node tests/browser/pages.mjs
//
// Node >= 22, Chrome.
import { spawn } from "node:child_process";
import { createServer, request as httpRequest } from "node:http";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, extname, join, normalize, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const databaseUrl = process.env.TEST_DATABASE_URL ?? "postgres://postgres:postgres@127.0.0.1:54329/assembler_test";
const single = process.env.RYVEN ? resolve(process.env.RYVEN) : null;
const apiPort = Number(process.env.API_PORT ?? 8080);
// The split frontend is built for 8080; only the one binary can move.
if (!single && apiPort !== 8080) throw new Error("API_PORT needs RYVEN: the frontend is built for http://localhost:8080");
const api = `http://localhost:${apiPort}`;
// SITE_PORT moves the site off 5173, when something else has it.
const sitePort = Number(process.env.SITE_PORT ?? 5173);
const site = single ? api : `http://localhost:${sitePort}`;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const failures = [];
const fail = (message) => {
  failures.push(message);
  console.log(`   ✗ ${message}`);
};

// ── the site ────────────────────────────────────────────────────────────────

const mime = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript",
  ".wasm": "application/wasm",
  ".svg": "image/svg+xml",
  ".css": "text/css",
  ".woff2": "font/woff2",
};

const server = createServer((req, res) => {
  let path = decodeURIComponent(new URL(req.url, "http://x").pathname);
  if (path === "/bundle.min.js" || path === "/browser.min.js") path = "/zig-out/bin" + path;
  const file = normalize(join(root, path));
  if (!file.startsWith(root)) return res.writeHead(400).end();
  if (extname(path)) {
    if (!existsSync(file) || !statSync(file).isFile()) return res.writeHead(404).end("not found");
    res.writeHead(200, { "content-type": mime[extname(path)] ?? "application/octet-stream" });
    return res.end(readFileSync(file));
  }
  // Routes are client-side: every extensionless path gets the app shell.
  res.writeHead(200, { "content-type": mime[".html"] });
  res.end(readFileSync(join(root, "template.html")));
});
if (!single) await new Promise((r, j) => server.listen(sitePort, "localhost", r).on("error", j));

// ── the backend ─────────────────────────────────────────────────────────────

// A backend left running on the port answered in this one's place once
// (a second one started beside it), so refuse to run with one there.
if (await fetch(api).then(() => true, () => false)) throw new Error(`something already answers on ${api}; stop it first`);
const backendExe = single ?? join(root, "backend/zig-out/bin/ryven-backend");
// Two connections kept by name, to switch to from the header: the same
// database, the second read-only.
const configDir = mkdtempSync(join(tmpdir(), "ryven-config-"));
const config = join(configDir, "config");
writeFileSync(config, `[browser-a]\nDATABASE_URL=${databaseUrl}\n\n[browser-b]\nDATABASE_URL=${databaseUrl}\nREAD_ONLY=1\n`, { mode: 0o600 });
if (!existsSync(backendExe)) throw new Error(`no ${backendExe}; run \`zig build\` in backend/`);
let backendLog = "";
const backend = single
  ? // As someone would run it: the database as its argument, nothing else.
    spawn(backendExe, [databaseUrl], { cwd: tmpdir(), env: { PATH: process.env.PATH, PORT: String(apiPort), RYVEN_CONFIG: config } })
  : spawn(backendExe, [], {
      cwd: tmpdir(), // so no backend/.env is read
      env: { PATH: process.env.PATH, DATABASE_URL: databaseUrl, ALLOWED_ORIGIN: site, PORT: "8080", RYVEN_CONFIG: config },
    });
backend.stdout.on("data", (d) => (backendLog += d));
backend.stderr.on("data", (d) => (backendLog += d));

async function sql(text) {
  const res = await fetch(`${api}/sql_raw`, { method: "POST", headers: { Origin: site }, body: text });
  const body = await res.text();
  if (!res.ok) throw new Error(`${text}: ${res.status} ${body}`);
  return JSON.parse(body);
}

for (let i = 0; ; i++) {
  try {
    if ((await fetch(api)).ok) break;
  } catch {}
  if (i === 50) throw new Error(`the backend did not start:\n${backendLog}`);
  await sleep(100);
}

const dropErrorTables = "DROP TABLE IF EXISTS trace_events, stack_frames, error_reports, error_groups";
await sql(dropErrorTables);
const seeder = spawn(join(root, "backend/zig-out/bin/ryven-seed-errors"), [], {
  env: { PATH: process.env.PATH, DATABASE_URL: databaseUrl },
  stdio: ["ignore", "ignore", "inherit"],
});
const seeded = await new Promise((r) => seeder.on("exit", r));
if (seeded !== 0) throw new Error(`ryven-seed-errors exited with ${seeded}`);

await sql(`DROP TABLE IF EXISTS ryven_browser;
  CREATE TABLE ryven_browser (id bigserial PRIMARY KEY, label text NOT NULL, seen_at timestamptz);
  INSERT INTO ryven_browser (label, seen_at) VALUES ('first', '2026-10-21 12:00:00+00'), ('never', 'infinity')`);

// ── chrome ──────────────────────────────────────────────────────────────────

function findChrome() {
  const found = [
    process.env.CHROME,
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/usr/bin/google-chrome",
    "/usr/bin/google-chrome-stable",
    "/usr/bin/chromium",
    "/usr/bin/chromium-browser",
  ].filter(Boolean).find((c) => existsSync(c));
  if (!found) throw new Error("Chrome not found; set $CHROME");
  return found;
}

const profile = mkdtempSync(join(tmpdir(), "ryven-browser-"));
const chrome = spawn(findChrome(), [
  "--headless=new",
  "--disable-gpu",
  "--no-first-run",
  "--no-default-browser-check",
  "--no-sandbox", // CI containers run as root
  // Chrome picks a free port and writes it to DevToolsActivePort in the
  // profile, so no other process can hold the one it was given.
  "--remote-debugging-port=0",
  `--user-data-dir=${profile}`,
  "about:blank",
], { stdio: "ignore" });
let chromeExit = null;
chrome.on("exit", (code, signal) => (chromeExit = signal ?? code));

// A cold runner can take a while to start it the first time.
let targets;
for (let i = 0; i < 300 && !targets && chromeExit === null; i++) {
  try {
    const port = readFileSync(join(profile, "DevToolsActivePort"), "utf8").split("\n")[0];
    targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json();
  } catch {
    await sleep(100);
  }
}
if (!targets) throw new Error(chromeExit === null ? "Chrome did not start in 30 s" : `Chrome exited (${chromeExit}) before it started`);
const ws = new WebSocket(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });

let nextId = 0;
const pending = new Map();
const problems = [];
ws.onmessage = (ev) => {
  const msg = JSON.parse(ev.data);
  if (msg.id && pending.has(msg.id)) {
    pending.get(msg.id)(msg);
    pending.delete(msg.id);
  } else if (msg.method === "Runtime.exceptionThrown") {
    const d = msg.params.exceptionDetails;
    problems.push(`exception: ${(d.exception?.description ?? d.text).split("\n").slice(0, 6).join(" | ")}`);
  } else if (msg.method === "Runtime.consoleAPICalled") {
    // vapor reports problems through console.log with an [ERROR] or [WARN]
    // label, and a panic in a render as "An error occurred during the
    // render cycle".
    const text = msg.params.args.map((a) => a.value ?? a.description).join(" ").replace(/%c/g, "");
    const bad = msg.params.type === "error" || msg.params.type === "warning" || /\[(ERROR|WARN)\]|render cycle/.test(text);
    if (bad) problems.push(`console.${msg.params.type}: ${text.split("\n").slice(0, 6).join(" | ")}`);
  }
};
const send = (method, params = {}) => new Promise((res, rej) => {
  const id = ++nextId;
  pending.set(id, (m) => (m.error ? rej(new Error(`${method}: ${m.error.message}`)) : res(m.result)));
  ws.send(JSON.stringify({ id, method, params }));
});
await send("Runtime.enable");
await send("Page.enable");
await send("Emulation.setDeviceMetricsOverride", { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false });
const evaluate = async (expression) => (await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true })).result.value;
const pageText = () => evaluate(`document.body.innerText.replace(/\\s+/g, " ")`);

// Waits up to five seconds for every one of `wanted` to be on the page.
async function expectText(wanted) {
  let text = "";
  for (let i = 0; i < 50; i++) {
    text = await pageText();
    if (wanted.every((w) => text.includes(w))) return;
    await sleep(100);
  }
  for (const w of wanted) if (!text.includes(w)) fail(`missing "${w}"; the page says: ${text.slice(0, 300)}`);
}

// ── the pages ───────────────────────────────────────────────────────────────

const pages = [
  // Postgres's own statistics, from GET /stats/*: the table this test
  // made, and pg_stat_statements, which the test database lacks.
  ["/", ["PostgreSQL", "Connections", "Cache hits", "Status", "Advisors", "Since the statistics", "public.ryven_browser", "pg_stat_statements is not installed"]],
  // The statements, from GET /stats/statements: the test database has no
  // pg_stat_statements.
  ["/queries", ["Queries", "pg_stat_statements is not installed"]],
  ["/sessions", ["Sessions", "[busy", "[all"]],
  // A quick HTTP client for the app being built.
  ["/router", ["Requests", "Send", "Send a request to see the response"]],
  // Each role and what it may do, from GET /stats/roles; the test
  // database's own is a superuser, so the read-only role is offered.
  ["/roles", ["Roles", "the dashboard", "SUPERUSER", "CREATE ROLE ryven_reader"]],
  // This server's WAL, from GET /stats/wal, /stats/replicas and
  // /stats/slots: the test database is a primary, with no replica.
  ["/wal", ["Primary", "WAL on disk", "Archiving", "No replica streams from this server."]],
  // The extensions, from GET /stats/extensions: plpgsql is in every
  // database, and not the user's to remove.
  ["/extensions", ["Extensions", "plpgsql", "Postgres's own", "installed 1"]],
  // What is worth fixing, from GET /stats/advisors.
  ["/advisors", ["Advisors", "Check again"]],
  // The first table's rows, from POST /sql_raw.
  ["/database", ["Page 1 of"]],
  // The seeded reports, from GET /errors/groups; the latest group's stack,
  // from /errors/groups/:id/frames.
  ["/errors", ["RuntimeError in drafts.save", "3 events", "TypeError in exporter.download", "drafts.onSaveClick"]],
  ["/auth/login", ["Sign in to Ryven"]],
  ["/sql_editor", ["Submit ⌘ + Enter"]],
];

// Clicks the innermost visible element whose whole text is `text`,
// waiting up to two seconds for it to render.
// The table of rows is on screen with a width, not only in the page's
// text: it was once drawn 0 px wide, its rows in the DOM and unseen.
const tableShown = async (what) => {
  const width = await evaluate(`Math.round(document.querySelector('[role="grid"]')?.getBoundingClientRect().width ?? 0)`);
  if (width < 200) fail(`${what}: the table is ${width}px wide`);
};

// A real double-click, where `text` is shown.
const doubleClick = async (text) => {
  const at = await evaluate(`(() => {
    const el = [...document.querySelectorAll("body *")].find((e) => e.children.length === 0 && e.textContent.trim() === ${JSON.stringify(text)} && e.getClientRects().length > 0);
    if (!el) return null;
    const b = el.getBoundingClientRect();
    return [b.x + b.width / 2, b.y + b.height / 2];
  })()`);
  if (!at) return fail(`nothing shows "${text}" to double-click`);
  for (const clickCount of [1, 2]) {
    for (const type of ["mousePressed", "mouseReleased"]) await send("Input.dispatchMouseEvent", { type, x: at[0], y: at[1], button: "left", clickCount });
  }
};

const click = async (text) => {
  for (let i = 0; i < 20; i++) {
    const done = await evaluate(`(() => {
      const all = [...document.querySelectorAll("body *")].filter((e) => e.textContent.trim() === ${JSON.stringify(text)} && e.getClientRects().length > 0);
      const el = all.find((e) => !all.some((o) => o !== e && e.contains(o)));
      if (!el) return false;
      el.click();
      return true;
    })()`);
    if (done) return;
    await sleep(100);
  }
  fail(`nothing to click that says "${text}"`);
};

// Presses a key, as the keyboard would.
const press = async (key, code, keyCode) => {
  const text = key === "Enter" ? "\r" : undefined;
  await send("Input.dispatchKeyEvent", { type: "keyDown", key, code, windowsVirtualKeyCode: keyCode, text });
  await send("Input.dispatchKeyEvent", { type: "keyUp", key, code, windowsVirtualKeyCode: keyCode });
  await sleep(100);
};

// Waits up to two seconds for `expression` to be true.
const waitFor = async (expression, what) => {
  for (let i = 0; i < 20; i++) {
    if (await evaluate(expression)) return true;
    await sleep(100);
  }
  fail(what);
  return false;
};

const rail = `document.getElementById("nav-rail")`;
const shown = (el) => `(!!${el} && ${el}.getClientRects().length > 0)`;
const menuButton = `document.getElementById("nav-menu-button")`;

// Replaces the SQL editor's text, as typing would.
const typeSql = async (text) => {
  await evaluate(`(() => { const t = document.querySelector("textarea"); t.focus(); t.select(); })()`);
  await send("Input.insertText", { text });
  await sleep(200);
};

try {
  for (const [path, wanted] of pages) {
    console.log(`── ${path}`);
    problems.length = 0;
    await send("Page.navigate", { url: site + path });
    await sleep(1500);
    await expectText(wanted);
    for (const p of [...new Set(problems)]) fail(p);
  }

  // The SQL editor runs a query, and explains a DELETE without deleting.
  console.log("── /sql_editor, running SQL");
  problems.length = 0;
  // Code, not prose: no spelling marks or corrections.
  const editor = await evaluate(`(() => { const t = document.querySelector("textarea"); return [t.getAttribute("aria-label"), t.spellcheck, t.getAttribute("autocapitalize"), t.getAttribute("autocorrect")].join(" "); })()`);
  if (editor !== "SQL false off off") fail(`the SQL editor's attributes: ${editor}`);
  // With nothing typed, nothing is sent, and the page says what to do.
  await click("Submit ⌘ + Enter");
  await expectText(["Type a query first."]);
  await typeSql("SELECT label, seen_at, id * 10 AS tenfold FROM ryven_browser ORDER BY id");
  await click("Submit ⌘ + Enter");
  // `infinity` is not Unix seconds, so it shows as text.
  await expectText(["first", "never", "infinity", "20"]);
  await typeSql("DELETE FROM ryven_browser");
  await click("Explain");
  await click("Explain + Analyze");
  await expectText(["Delete on ryven_browser", "Execution Time"]);
  const kept = await sql("SELECT count(*) FROM ryven_browser");
  if (kept.rows[0][0] !== 2) fail(`explaining the DELETE deleted rows: ${JSON.stringify(kept)}`);
  // What does not fit in the panels is scrolled to, not drawn below them.
  const reachable = (text) => `(() => {
    const last = [...document.querySelectorAll("p")].filter((p) => p.textContent.includes(${JSON.stringify(text)})).pop();
    let box = last?.parentElement;
    while (box && !(/auto|scroll/.test(getComputedStyle(box).overflowY) && box.scrollHeight > box.clientHeight)) box = box.parentElement;
    if (!box) return false;
    box.scrollTop = box.scrollHeight;
    const at = last.getBoundingClientRect(), panel = box.getBoundingClientRect();
    return at.bottom <= panel.bottom + 1 && at.top >= panel.top && panel.bottom <= innerHeight;
  })()`;
  await typeSql("SELECT generate_series(1, 90) a ORDER BY a");
  await click("Explain + Analyze");
  await expectText(["Sort Key"]);
  await waitFor(reachable("Execution Time"), "the end of a plan cannot be scrolled to");
  await click("Results");
  await typeSql("SELECT generate_series(1, 90) a");
  await click("Submit ⌘ + Enter");
  await waitFor(reachable("Page 1 of"), "the end of the results cannot be scrolled to");
  // The chart: a bar a row, under its label from the X column, which may be
  // markup; numeric comes as text; and a row without a number has no bar.
  await typeSql("SELECT '<i id=oops>' || n AS tagged, 'row ' || n AS named, CASE WHEN n <> 4 THEN (n * 1.5)::numeric END AS height FROM generate_series(1, 12) n ORDER BY n");
  await click("Submit ⌘ + Enter");
  await expectText(["row 9"]);
  await click("Chart");
  await expectText(["Choose a Y axis"]);
  const pickColumn = async (axis, column) => {
    await evaluate(`(() => {
      const label = [...document.querySelectorAll("p")].find((p) => p.textContent === ${JSON.stringify(axis)});
      label.parentElement.querySelector("button").click();
    })()`);
    await sleep(300);
    const picked = await evaluate(`(() => { const o = [...document.querySelectorAll('[role="option"]')].find((o) => o.textContent.trim() === ${JSON.stringify(column)}); o?.click(); return !!o; })()`);
    if (!picked) fail(`${axis} does not offer ${column}`);
    await sleep(300);
  };
  const ticks = `[...document.querySelectorAll(".tick-label")].map((t) => t.textContent)`;
  await pickColumn("Y Axis", "height");
  await waitFor(`document.querySelectorAll(".series-bar").length === 11`, "the chart does not have a bar for each row with a number");
  await pickColumn("X Axis", "named");
  await waitFor(`${ticks}.includes("row 1") && ${ticks}.includes("row 11")`, "the chart's labels are not the X column's");
  await pickColumn("X Axis", "tagged");
  await waitFor(`${ticks}.includes("<i id=oops>1") && !document.getElementById("oops")`, "a label with markup is not shown as text");
  await waitFor(`(() => {
    const plot = document.querySelector(".tick-label").ownerSVGElement.getBoundingClientRect();
    return Math.max(...[...document.querySelectorAll(".tick-label")].map((t) => t.getBoundingClientRect().bottom)) <= innerHeight && plot.width > 200;
  })()`, "the chart does not fit its panel");
  await click("Results");
  for (const p of [...new Set(problems)]) fail(p);

  // The overview's charts draw the backend's samples, the first of which
  // comes 10 seconds after it starts; the connection shows without its
  // password; and the project's name is kept in this browser.
  console.log("── /, the charts and the name");
  problems.length = 0;
  await send("Page.navigate", { url: site + "/" });
  await sleep(1500);
  const u = new URL(databaseUrl);
  await expectText([`${u.protocol}//${u.username}@${u.host}${u.pathname}`]);
  if ((await pageText()).includes(`${u.username}:${u.password}@`)) fail("the overview shows the database's password");
  // The charts begin once the backend has a minute of samples.
  let charted = false;
  for (let i = 0; i < 180 && !charted; i++) {
    charted = !(await pageText()).includes("Collecting samples") && (await evaluate(`document.querySelectorAll("g.chart").length`)) === 9;
    if (!charted) await sleep(500);
  }
  if (!charted) fail(`the charts did not draw the samples: ${await evaluate(`document.querySelectorAll("g.chart").length`)} charts; ${(await pageText()).slice(0, 300)}`);
  // A day and a week come from the same samples, in buckets; the choice
  // is kept in this browser.
  for (const range of ["day", "week", "hour"]) {
    await click(`[${range}]`);
    await waitFor(`document.querySelector('[aria-pressed="true"]')?.innerText.trim() === "[${range}]"`, `[${range}] was not chosen`);
    await sleep(800);
    const charts = await evaluate(`document.querySelectorAll("g.chart").length`);
    if (charts !== 9) fail(`the ${range}'s charts: ${charts}, not 9`);
    if (range === "week" && !(await pageText()).includes("ago")) fail("the week's charts say nothing of when");
  }
  if ((await evaluate(`localStorage.getItem("ryven.chart_range")`)) === null) fail("the range chosen is not kept");
  await evaluate(`document.querySelector('[aria-label="Rename this project"]').click()`);
  await waitFor(`!!document.querySelector('input[aria-label="Project name"]')`, "no field to rename the project");
  await evaluate(`(() => { const t = document.querySelector('input[aria-label="Project name"]'); t.focus(); t.select(); })()`);
  await send("Input.insertText", { text: "Shop floor" });
  await press("Enter", "Enter", 13);
  await expectText(["Shop floor"]);
  await send("Page.navigate", { url: site + "/" });
  await sleep(1500);
  await expectText(["Shop floor"]);
  // An empty name goes back to the database's.
  await evaluate(`document.querySelector('[aria-label="Rename this project"]').click()`);
  await waitFor(`!!document.querySelector('input[aria-label="Project name"]')`, "no field to rename the project again");
  await evaluate(`(() => { const t = document.querySelector('input[aria-label="Project name"]'); t.focus(); t.select(); })()`);
  await press("Delete", "Delete", 46);
  await press("Enter", "Enter", 13);
  await waitFor(`!document.body.innerText.includes("Shop floor")`, "clearing the name kept it");
  for (const p of [...new Set(problems)]) fail(p);

  // The header's picker switches to the config file's connections; the
  // page loads again on the one picked, with its own READ_ONLY and its own
  // name in this browser.
  console.log("── switching databases");
  problems.length = 0;
  const picker = `document.getElementById("connection-picker")`;
  const pick = async (label) => {
    await evaluate(`${picker}.click()`);
    if (!(await waitFor(`!!document.querySelector('[aria-label="${label}"]')`, `the picker does not offer ${label}`))) return;
    await evaluate(`document.querySelector('[aria-label="${label}"]').click()`);
    await sleep(2000);
  };
  const shownNow = async () => (await fetch(`${api}/stats/connection`, { headers: { Origin: site } })).json();
  await send("Page.navigate", { url: site + "/sessions" });
  await waitFor(shown(picker), "no database picker in the header");
  await pick("browser-b");
  const b = await shownNow();
  if (b.name !== "browser-b" || !b.read_only) fail(`switched to ${JSON.stringify(b)}, not browser-b, read-only`);
  await expectText(["browser-b", "The dashboard is read-only"]);
  if ((await evaluate(`location.pathname`)) !== "/sessions") fail(`switching left ${await evaluate("location.pathname")}`);
  await send("Page.navigate", { url: site + "/" });
  await sleep(1500);
  await evaluate(`document.querySelector('[aria-label="Rename this project"]').click()`);
  await waitFor(`!!document.querySelector('input[aria-label="Project name"]')`, "no field to rename browser-b");
  await evaluate(`(() => { const t = document.querySelector('input[aria-label="Project name"]'); t.focus(); t.select(); })()`);
  await send("Input.insertText", { text: "Reader" });
  await press("Enter", "Enter", 13);
  await expectText(["Reader"]);
  // Back to the one given as a URL, named by its database.
  await pick(u.pathname.slice(1));
  const back = await shownNow();
  if (back.name !== null || back.read_only) fail(`switched back to ${JSON.stringify(back)}`);
  if ((await pageText()).includes("Reader")) fail("browser-b's name shows on another database");
  for (const p of [...new Set(problems)]) fail(p);

  // The overview asks for its numbers every few seconds while it is shown,
  // and not once another page is. It kept asking before vapor 3.12.1, which
  // ran no destroy hook on a page's root that the next page reused.
  console.log("── /, refreshing only while shown");
  problems.length = 0;
  await evaluate(`performance.setResourceTimingBufferSize(100000); performance.clearResourceTimings()`);
  const statsAsked = `performance.getEntriesByType("resource").filter((e) => e.name.includes("/stats/")).length`;
  const railTo = (label) => `[...${rail}.querySelectorAll('[aria-label="${label}"]')].find((e) => e.getClientRects().length > 0).click()`;
  await evaluate(railTo("Database"));
  await waitFor(`location.pathname === "/database"`, "the rail did not open /database");
  await sleep(500);
  const askedWhenLeft = await evaluate(statsAsked);
  await sleep(6500);
  const askedSince = (await evaluate(statsAsked)) - askedWhenLeft;
  if (askedSince > 0) fail(`the overview asked for its numbers ${askedSince} times after it was left`);
  await evaluate(railTo("Overview"));
  await waitFor(`location.pathname === "/"`, "the rail did not open /");
  const askedOnReturn = await evaluate(statsAsked);
  await sleep(6500);
  if ((await evaluate(statsAsked)) <= askedOnReturn) fail("the overview did not refresh again once it was shown again");
  for (const p of [...new Set(problems)]) fail(p);

  // /database opens on the table it remembers, or on the first one when
  // that is gone. It once assumed a `users` table, which most databases
  // lack.
  for (const [remembered, wanted] of [["ryven_browser", ["first", "never"]], ["ryven_gone", ["Page 1 of"]]]) {
    console.log(`── /database, remembering ${remembered}`);
    problems.length = 0;
    await evaluate(`localStorage.setItem("ryven.current_selected_table", ${JSON.stringify(remembered)})`);
    await send("Page.navigate", { url: site + "/database" });
    await sleep(1500);
    await expectText(wanted);
    await tableShown(`/database, remembering ${remembered}`);
    const text = await pageText();
    if (text.includes("does not exist")) fail(`/database queried a missing table: ${text.slice(0, 300)}`);
    for (const p of [...new Set(problems)]) fail(p);
  }

  // A double-click opens the cell's row in the row editor, read fresh by
  // its primary key. It shows the UPDATE before it runs, saves it, and
  // deletes the row after a second press. Delete and edit once only
  // changed the table on screen.
  console.log("── /database, editing a row");
  problems.length = 0;
  await sql(`DROP TABLE IF EXISTS ryven_edit;
    CREATE TABLE ryven_edit (id bigint PRIMARY KEY, label text NOT NULL, note text);
    INSERT INTO ryven_edit VALUES (1, 'alpha', 'keep'), (2, 'beta', 'drop me')`);
  try {
    await evaluate(`localStorage.setItem("ryven.current_selected_table", "ryven_edit")`);
    await send("Page.navigate", { url: site + "/database" });
    await sleep(1500);
    await expectText(["alpha", "beta"]);
    await doubleClick("alpha");
    await expectText(["Row in ryven_edit", "id = 1"]);
    // The row is read again, by its key, before its fields show.
    await waitFor(`!!document.querySelector('textarea[aria-label="label"]')`, "the row editor showed no fields");
    await evaluate(`(() => { const t = document.querySelector('textarea[aria-label="label"]'); t.value = "it's \\\\ renamed"; t.dispatchEvent(new Event("input", { bubbles: true })); })()`);
    await click("NULL");
    await expectText([`UPDATE "public"."ryven_edit" SET "label" = 'it''s \\ renamed', "note" = NULL WHERE "id" = '1';`]);
    await click("Save 2 changes");
    await expectText(["The row was changed"]);
    const changed = JSON.stringify((await sql("SELECT label, note FROM ryven_edit WHERE id = 1")).rows);
    if (!changed.includes(`"it's \\\\ renamed",null`)) fail(`the save left row 1 as ${changed}`);

    // Once the editor has slid away and the table is read again.
    await sleep(1000);
    await doubleClick("beta");
    await expectText(["Row in ryven_edit", "id = 2"]);
    await click("Delete row");
    await click("Delete? Press again");
    await expectText(["The row was deleted"]);
    const left = JSON.stringify((await sql("SELECT string_agg(id::text, ',') FROM ryven_edit")).rows);
    if (left !== '[["1"]]') fail(`the delete left ${left}`);
  } finally {
    await sql("DROP TABLE IF EXISTS ryven_edit");
  }
  for (const p of [...new Set(problems)]) fail(p);

  // Rows picked by their checkboxes are deleted together, each by its
  // primary key, on a second press. A pick was once lost a frame later
  // (its key lived in the frame's memory), and Delete only hid the rows.
  console.log("── /database, deleting the picked rows");
  problems.length = 0;
  await sql(`DROP TABLE IF EXISTS ryven_picks; CREATE TABLE ryven_picks (id int PRIMARY KEY, label text);
    INSERT INTO ryven_picks VALUES (1, 'keep'), (2, 'pick'), (3, 'pick')`);
  try {
    await evaluate(`localStorage.setItem("ryven.current_selected_table", "ryven_picks")`);
    await send("Page.navigate", { url: site + "/database" });
    await sleep(1500);
    await expectText(["keep", "pick"]);
    const pick = (n) => evaluate(`document.querySelector('button[aria-label="Pick row ${n}"]').click()`);
    await waitFor(`!!document.querySelector('button[aria-label="Pick row 2"]')`, "the rows' checkboxes");
    await pick(2);
    // Frames go by: the pick must last them.
    await sleep(800);
    await pick(3);
    await sleep(500);
    for (const n of [2, 3]) {
      const on = await evaluate(`document.querySelector('button[aria-label="Pick row ${n}"]').getAttribute("aria-pressed")`);
      if (on !== "true") fail(`row ${n} is not shown picked`);
    }
    await click("Delete 2 rows");
    await click("Delete? Press again");
    await expectText(["2 rows deleted"]);
    const left = JSON.stringify((await sql("SELECT string_agg(id::text, ',' ORDER BY id) FROM ryven_picks")).rows);
    if (left !== '[["1"]]') fail(`deleting the picked rows left ${left}`);
  } finally {
    await sql("DROP TABLE IF EXISTS ryven_picks");
  }
  for (const p of [...new Set(problems)]) fail(p);

  // The structure tab adds a column, showing its ALTER first, and drops it
  // on a second press; the rows tab then shows it once, not once per read.
  console.log("── /database, the structure tab");
  problems.length = 0;
  await sql(`DROP TABLE IF EXISTS ryven_struct; CREATE TABLE ryven_struct (id bigint PRIMARY KEY, name text); INSERT INTO ryven_struct VALUES (1, 'one')`);
  const pressButton = async (label) => {
    if (!(await waitFor(`!!document.querySelector('button[aria-label="${label}"]')`, `no button named "${label}"`))) return;
    await evaluate(`document.querySelector('button[aria-label="${label}"]').click()`);
  };
  const columns = async () => JSON.stringify((await sql("SELECT string_agg(column_name, ',' ORDER BY ordinal_position) FROM information_schema.columns WHERE table_name = 'ryven_struct'")).rows);
  try {
    await evaluate(`localStorage.setItem("ryven.current_selected_table", "ryven_struct")`);
    await send("Page.navigate", { url: site + "/database" });
    await sleep(1500);
    await pressButton("structure");
    await expectText(["Columns", "Indexes", "Constraints", "PRIMARY KEY (id)"]);
    await pressButton("Add column");
    await waitFor(`!!document.querySelector('input[aria-label="Name"]')`, "the column form has no name field");
    await evaluate(`(() => { const t = document.querySelector('input[aria-label="Name"]'); t.value = "status"; t.dispatchEvent(new Event("input", { bubbles: true })); })()`);
    // NOT NULL needs a default here: the table has a row.
    await evaluate(`(() => { const t = document.querySelector('input[aria-label="Default"]'); t.value = "'draft'"; t.dispatchEvent(new Event("input", { bubbles: true })); })()`);
    await pressButton("not null");
    await expectText([`ALTER TABLE "public"."ryven_struct" ADD COLUMN "status" text DEFAULT 'draft' NOT NULL;`]);
    await pressButton("Run");
    await expectText(["ryven_struct was changed"]);
    if ((await columns()) !== '[["id,name,status"]]') fail(`adding a column left ${await columns()}`);
    await pressButton("Edit status");
    await pressButton("Drop status");
    await pressButton("Drop? Press again");
    await waitFor(`!document.body.innerText.includes("Drop? Press again")`, "the drop did not run");
    await sleep(500);
    if ((await columns()) !== '[["id,name"]]') fail(`dropping the column left ${await columns()}`);
    await pressButton("rows");
    await sleep(1000);
    await tableShown("the rows tab, back from the structure tab");
    const headers = await pageText();
    if (headers.split("name string").length !== 2) fail(`the rows tab shows its columns more than once: ${headers.slice(0, 200)}`);
  } finally {
    await sql("DROP TABLE IF EXISTS ryven_struct");
  }
  for (const p of [...new Set(problems)]) fail(p);

  // A new table from the structure tab's form: its CREATE TABLE shown
  // first; then, empty, its columns and an Insert; a row inserted with
  // its key and timestamp left to their defaults.
  console.log("── /database, a new table and its first row");
  problems.length = 0;
  await sql("DROP TABLE IF EXISTS ryven_made");
  try {
    await send("Page.navigate", { url: site + "/database" });
    await sleep(1500);
    await pressButton("New table");
    await waitFor(`!!document.querySelector('input[aria-label="Table name"]')`, "the new table form");
    const typeIn = (selector, value) => evaluate(`(() => { const t = document.querySelector(${JSON.stringify(selector)}); t.value = ${JSON.stringify(value)}; t.dispatchEvent(new Event("input", { bubbles: true })); })()`);
    await typeIn('input[aria-label="Table name"]', "ryven_made");
    await pressButton("Add a column");
    await waitFor(`!!document.querySelector('input[aria-label="Column 3 name"]')`, "a third column");
    await typeIn('input[aria-label="Column 3 name"]', "code");
    await pressButton("Column 3 not null");
    await expectText([`CREATE TABLE "public"."ryven_made" ( "id" bigint GENERATED ALWAYS AS IDENTITY, "created_at" timestamptz DEFAULT now() NOT NULL, "code" text NOT NULL, PRIMARY KEY ("id") );`]);
    await pressButton("Run");
    await expectText(["ryven_made was made"]);
    await pressButton("rows");
    await expectText(["No rows in ryven_made yet."]);
    await pressButton("Insert a row");
    await waitFor(`!!document.querySelector('textarea[aria-label="code"]')`, "the new row's fields");
    await evaluate(`(() => { const t = document.querySelector('textarea[aria-label="code"]'); t.value = "GC-1"; t.dispatchEvent(new Event("input", { bubbles: true })); })()`);
    await expectText([`INSERT INTO "public"."ryven_made" ("code") VALUES ('GC-1');`]);
    await pressButton("Insert row");
    await expectText(["The row was added"]);
    await sleep(1000);
    await tableShown("a new table's first row");
    const made = JSON.stringify((await sql("SELECT id, code, created_at IS NOT NULL FROM ryven_made")).rows);
    if (made !== '[[1,"GC-1",true]]') fail(`the insert left ${made}`);
  } finally {
    await sql("DROP TABLE IF EXISTS ryven_made");
  }
  for (const p of [...new Set(problems)]) fail(p);

  // /database reads a table 1,000 rows at a time; past the first batch,
  // the next is a click away. It once showed the first 1,000 and no more.
  console.log("── /database, a table of 2,500 rows");
  problems.length = 0;
  await sql(`DROP TABLE IF EXISTS ryven_many; CREATE TABLE ryven_many AS SELECT g AS n FROM generate_series(1, 2500) g`);
  try {
    await evaluate(`localStorage.setItem("ryven.current_selected_table", "ryven_many")`);
    await send("Page.navigate", { url: site + "/database" });
    await sleep(1500);
    await expectText(["Rows 1–1000; more follow", "Next 1,000"]);
    await click("Next 1,000");
    await expectText(["Rows 1001–2000; more follow", "Previous 1,000"]);
    await click("Next 1,000");
    await expectText(["Rows 2001–2500"]);
    if ((await pageText()).includes("Next 1,000")) fail("the last batch offers a next one");
    await click("Previous 1,000");
    await expectText(["Rows 1001–2000; more follow"]);
    await click("Previous 1,000");
    await expectText(["Rows 1–1000; more follow"]);
    // Two quick presses, the first one's answer coming last: the rows
    // shown are the second's. They once were the first's.
    await evaluate(`(() => {
      const real = window.fetch;
      window.fetch = async (...args) => {
        const answer = await real(...args);
        if (String(args[1]?.body).endsWith("offset 1000")) await new Promise((r) => setTimeout(r, 600));
        return answer;
      };
    })()`);
    await click("Next 1,000");
    await click("Next 1,000");
    await expectText(["Rows 2001–2500"]);
    await sleep(1000);
    await expectText(["Rows 2001–2500"]);
  } finally {
    await sql("DROP TABLE IF EXISTS ryven_many");
  }
  for (const p of [...new Set(problems)]) fail(p);

  // An extension enabled from the available ones, found by a search, then
  // removed on a second press.
  console.log("── /extensions, enabling and removing one");
  problems.length = 0;
  await sql("DROP EXTENSION IF EXISTS citext");
  const hasCitext = async () => (await sql("SELECT count(*) FROM pg_extension WHERE extname = 'citext'")).rows[0][0] === 1;
  try {
    await send("Page.navigate", { url: site + "/extensions" });
    await pressButton("available");
    await waitFor(`!!document.querySelector('input[aria-label="Search extensions"]')`, "no search field");
    await evaluate(`(() => { const t = document.querySelector('input[aria-label="Search extensions"]'); t.value = "citext"; t.dispatchEvent(new Event("input", { bubbles: true })); })()`);
    await expectText(["case-insensitive"]);
    if ((await pageText()).includes("plpgsql")) fail("the available ones list an installed extension");
    await pressButton("Enable citext");
    await expectText(["citext was enabled"]);
    if (!(await hasCitext())) fail("Enable did not make citext");
    await pressButton("installed");
    await pressButton("Remove citext");
    await pressButton("Remove? Press again citext");
    await expectText(["citext was removed"]);
    if (await hasCitext()) fail("Remove did not drop citext");
  } finally {
    await sql("DROP EXTENSION IF EXISTS citext");
  }
  for (const p of [...new Set(problems)]) fail(p);

  // The API tester sends a GET and a POST with a body and a header turned
  // on, and shows each answer. The body once went out as NUL bytes, the
  // headers not at all, and an answer without readable headers showed
  // nothing.
  console.log("── /router, a GET and a POST");
  problems.length = 0;
  {
    await send("Page.navigate", { url: site + "/router" });
    await sleep(1500);
    const typeInto = (selector, value) => evaluate(`(() => { const t = ${selector}; t.focus(); t.value = ${JSON.stringify(value)}; t.dispatchEvent(new Event("input", { bubbles: true })); })()`);
    const urlField = `[...document.querySelectorAll("input")].find((i) => i.placeholder.startsWith("http"))`;
    await typeInto(urlField, `${api}/stats/connection`);
    await click("Send");
    await expectText(['"read_only"', "200"]);
    // POST: pick it, then a body and a header.
    await evaluate(`(() => { const all = [...document.querySelectorAll("button")].filter((b) => b.getClientRects().length && b.innerText.trim() === "GET" && b.getBoundingClientRect().y < 220); all[all.length - 1].click(); })()`);
    await sleep(500);
    await evaluate(`(() => { const all = [...document.querySelectorAll("button, div, span, p")].filter((e) => e.getClientRects().length && e.innerText.trim() === "POST" && e.getBoundingClientRect().y > 160); all[all.length - 1].click(); })()`);
    await sleep(500);
    await typeInto(urlField, `${api}/sql_raw`);
    await typeInto(`document.querySelector('textarea[aria-label="JSON"]')`, "SELECT current_setting('application_name') <> '' AS answered, 41 + 1 AS answer");
    // At once: the editor fits its height on the next layout, and a tab
    // switched within two frames left it measuring an element gone, which
    // threw until vapor 3.12.3.
    await click("{headers}");
    await click("Add Header");
    await waitFor(`!!document.querySelector('input[aria-label="Header 1 name"]')`, "a header's fields");
    await typeInto(`document.querySelector('input[aria-label="Header 1 name"]')`, "X-Ryven-Test");
    await typeInto(`document.querySelector('input[aria-label="Header 1 value"]')`, "on");
    const sent = [];
    const watch = (e) => { const m = JSON.parse(e.data); if (m.method === "Network.requestWillBeSent" && m.params.request.url.endsWith("/sql_raw")) sent.push(m.params.request); };
    ws.addEventListener("message", watch);
    await send("Network.enable");
    await click("Send");
    await expectText(['"answer"', "[[true,42]]"]);
    ws.removeEventListener("message", watch);
    const post = sent.find((r) => r.method === "POST");
    if (!post) fail("the POST was not sent");
    else {
      if (!/41 \+ 1/.test(post.postData ?? "")) fail(`the POST's body was ${JSON.stringify(post.postData)}`);
      if (post.headers["X-Ryven-Test"] !== "on") fail(`the POST's headers were ${JSON.stringify(post.headers)}`);
    }
  }
  for (const p of [...new Set(problems)]) fail(p);

  // A reported request opens in the API tester from its error, to change
  // and send again.
  console.log("── /errors, a request opened in the API tester");
  problems.length = 0;
  await send("Page.navigate", { url: site + "/errors" });
  await sleep(1500);
  await click("TypeError in exporter.download");
  await click("{request}");
  await expectText(["/api/reports/export.csv"]);
  await click("Open in API Tester");
  await waitFor(`location.pathname === "/router"`, "Open in API Tester did not open /router");
  await waitFor(`[...document.querySelectorAll("input")].some((i) => i.value === "/api/reports/export.csv")`, "the API tester did not get the request's URL");
  for (const p of [...new Set(problems)]) fail(p);

  // The error dashboard shows a group's callback arguments, and resolves it.
  console.log("── /errors, a group");
  problems.length = 0;
  await send("Page.navigate", { url: site + "/errors" });
  await sleep(1500);
  // The stack: the path to the crash, the crash site marked, a library
  // frame left out until asked for.
  await click("RuntimeError in drafts.save");
  await expectText(["How it got here", "click save-draft", "1.0 s before", "crashed here", "1 library frame"]);
  // Two ways to that crash: the button, twice, and the autosave timer.
  await expectText(["2 ways here, in its last 3 reports", "2×", "autosave.tick", "drafts.flushPending", "the latest"]);
  await click("show");
  await expectText(["vapor.dispatchEvent", "events.zig:210"]);
  await click("[yours 2]");
  await click("TypeError in exporter.download");
  await click("{metadata}");
  await expectText(['"format": "csv"']);
  await click("Resolve");
  let groupStatus;
  for (let i = 0; i < 20 && groupStatus !== "resolved"; i++) {
    await sleep(100);
    groupStatus = (await sql("SELECT status FROM error_groups WHERE error_type = 'TypeError'")).rows[0][0];
  }
  if (groupStatus !== "resolved") fail(`resolving left the group ${groupStatus}`);
  // Deleting it takes a second press, on the same report.
  const typeErrors = async () => (await sql("SELECT count(*) FROM error_groups WHERE error_type = 'TypeError'")).rows[0][0];
  const trash = `document.querySelector('[aria-label="Delete this error"]')`;
  // The button's own report is the one drawn beside it: a press right after
  // picking another can still land on the last one's.
  const trashOf = (title) => `(() => {
    let box = ${trash};
    while (box && !/(TypeError|RuntimeError) in /.test(box.textContent)) box = box.parentElement;
    return !!box?.textContent.includes(${JSON.stringify(title)});
  })()`;
  await waitFor(trashOf("TypeError in exporter.download"), "a report has no delete button");
  await evaluate(`${trash}?.click()`);
  await expectText(["Delete? Press again"]);
  await click("RuntimeError in drafts.save");
  await waitFor(trashOf("RuntimeError in drafts.save"), "the first press on one report counts for another");
  await click("TypeError in exporter.download");
  await waitFor(trashOf("TypeError in exporter.download"), "the first press outlives showing another report");
  await evaluate(`${trash}?.click()`);
  await sleep(500);
  if ((await typeErrors()) !== 1) fail("one press deleted a report");
  await click("Delete? Press again");
  for (let i = 0; i < 20 && (await typeErrors()) !== 0; i++) await sleep(100);
  if ((await typeErrors()) !== 0) fail("the second press did not delete the report");
  for (const p of [...new Set(problems)]) fail(p);

  // The rail's items are buttons the keyboard reaches, each named, with the
  // current page marked; Tab shows the focus ring and Enter navigates.
  console.log("── the navigation, by keyboard");
  problems.length = 0;
  await send("Page.navigate", { url: site + "/database" });
  await sleep(1500);
  const items = await evaluate(`[...${rail}.querySelectorAll("button")].map((b) => [b.getAttribute("aria-label") ?? b.textContent.trim(), b.getAttribute("aria-current")].join(":")).join(" ")`);
  const wantItems = "Overview:false Queries:false Sessions:false Advisors:false Roles:false WAL:false Errors:false Database:page Extensions:false Sql Editor:false API Tester:false";
  if (items !== wantItems) fail(`the rail's items: ${items}`);
  for (let i = 0; i < 7; i++) await press("Tab", "Tab", 9);
  const focused = await evaluate(`[document.activeElement.getAttribute("aria-label"), getComputedStyle(document.activeElement).outlineStyle].join(" ")`);
  if (focused !== "Errors solid") fail(`seven Tabs: the focus is on "${focused}", not on Errors with its ring`);
  await press("Enter", "Enter", 13);
  await waitFor(`location.pathname === "/errors"`, "Enter on Errors did not open /errors");
  for (const p of [...new Set(problems)]) fail(p);

  // On a phone the rail hides behind the header's menu button. The menu
  // takes the focus, Escape closes it and gives the focus back, and
  // choosing a page closes it.
  console.log("── the navigation, on a phone");
  problems.length = 0;
  await send("Emulation.setDeviceMetricsOverride", { width: 390, height: 844, deviceScaleFactor: 1, mobile: true });
  try {
    await send("Page.navigate", { url: site + "/database" });
    await sleep(1500);
    if (await evaluate(shown(rail))) fail("the rail shows on a phone with its menu closed");
    if (!(await evaluate(shown(menuButton)))) fail("no menu button on a phone");
    const wide = await evaluate(`document.documentElement.scrollWidth`);
    if (wide > 390) fail(`the page is ${wide}px wide on a 390px phone`);
    await evaluate(`${menuButton}.focus()`);
    await press("Enter", "Enter", 13);
    await waitFor(`${shown(rail)} && document.activeElement === ${rail}`, "the menu did not open with the focus in it");
    if ((await evaluate(`${menuButton}.getAttribute("aria-expanded")`)) !== "true") fail("the open menu's button is not aria-expanded");
    await press("Escape", "Escape", 27);
    await waitFor(`!${shown(rail)} && document.activeElement === ${menuButton}`, "Escape did not close the menu and give the focus back");
    await evaluate(`${menuButton}.click()`);
    await waitFor(shown(rail), "the menu did not open again");
    await click("Sql Editor");
    await waitFor(`location.pathname === "/sql_editor" && !${shown(rail)}`, "choosing Sql Editor did not open it and close the menu");

    // Nothing is wider than a phone's screen allows. The page's own width
    // does not show it, as the pages scroll inside panels: a panel that
    // scrolls down scrolls sideways too (overflow-x computes to auto), and
    // others clip. What may be wider: a table that scrolls sideways on
    // purpose (overflow-x: scroll), and text that ends in an ellipsis.
    const tooWide = async (what) => {
      const wide = await evaluate(`(() => {
        const wide = [];
        for (const el of document.querySelectorAll("body *")) {
          if (el.scrollWidth <= el.clientWidth + 1) continue;
          const style = getComputedStyle(el);
          if (!/(auto|hidden|clip)/.test(style.overflowX) || style.textOverflow === "ellipsis") continue;
          wide.push(JSON.stringify((el.innerText || "").replace(/\\s+/g, " ").slice(0, 40)) + " (" + el.scrollWidth + "px in " + el.clientWidth + "px)");
        }
        return wide;
      })()`);
      for (const w of wide) fail(`on a 390px phone, ${what} is too wide at ${w}`);
    };
    for (const path of ["/", "/database", "/errors", "/sql_editor"]) {
      await send("Page.navigate", { url: site + path });
      await sleep(2500);
      await tooWide(path);
    }

    // The errors list and an error's detail take the screen in turn.
    const showsText = (text) => `[...document.querySelectorAll("body *")].some((e) => e.textContent.trim() === ${JSON.stringify(text)} && e.getClientRects().length > 0)`;
    const backToErrors = `document.querySelector('[aria-label="Back to the errors"]')`;
    const errorsList = showsText("[resolved]");
    await send("Page.navigate", { url: site + "/errors" });
    await waitFor(`${errorsList} && !${showsText("Resolve")}`, "on a phone, /errors does not open on the list alone");
    await click("RuntimeError in drafts.save");
    if (await waitFor(`${shown(backToErrors)} && ${showsText("Resolve")} && !${errorsList}`, "tapping an error on a phone does not show its detail alone")) {
      await tooWide("an error's detail");
    }
    await evaluate(`${backToErrors}.click()`);
    await waitFor(`${errorsList} && !${shown(backToErrors)}`, "Back does not return to the errors list");

    // The SQL editor's sidebar takes the screen from a button, and gives
    // it back on Back or a chosen query.
    const sidebarButton = `document.querySelector('[aria-label="Queries, history and schemas"]')`;
    const backToEditor = `document.querySelector('[aria-label="Back to the editor"]')`;
    const sidebar = showsText("[history]");
    const editorShown = showsText("Submit ⌘ + Enter");
    await send("Page.navigate", { url: site + "/sql_editor" });
    await waitFor(`${editorShown} && !${sidebar}`, "on a phone, /sql_editor does not open on the editor alone");
    await evaluate(`${sidebarButton}.click()`);
    if (await waitFor(`${sidebar} && !${editorShown}`, "the sidebar button does not show the sidebar alone")) {
      await tooWide("the SQL editor's sidebar");
    }
    await evaluate(`${backToEditor}.click()`);
    await waitFor(`${editorShown} && !${sidebar}`, "Back does not return to the editor");
    // A long query scrolls in the editor, to where it is typed, and its text
    // area with it.
    await typeSql("SELECT " + "name, ".repeat(30) + "email FROM ryven_browser WHERE last_word");
    await waitFor(`(() => {
      const last = [...document.querySelectorAll("p")].filter((p) => p.textContent.includes("last_word")).pop()?.getBoundingClientRect();
      const area = document.querySelector("textarea");
      return last && last.right <= innerWidth && last.left >= 0 && area.scrollLeft === 0 && area.scrollWidth <= area.clientWidth + 1 && area.getBoundingClientRect().right >= last.right;
    })()`, "on a phone, a long query is not scrolled to where it is typed");
    await tooWide("the SQL editor with a long query");
    await evaluate(`${sidebarButton}.click()`);
    await waitFor(sidebar, "the sidebar did not open again");
    await click("Query #1");
    await waitFor(`${editorShown} && !${sidebar}`, "choosing a query does not return to the editor");
  } finally {
    await send("Emulation.setDeviceMetricsOverride", { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false });
  }
  for (const p of [...new Set(problems)]) fail(p);

  // A page from another origin cannot reach the database, even though the
  // backend listens on loopback and needs no sign-in.
  console.log("── a foreign page");
  const foreign = createServer((_, res) => res.writeHead(200, { "content-type": mime[".html"] }).end("<!doctype html><title>elsewhere</title>"));
  await new Promise((r) => foreign.listen(0, "127.0.0.1", r));
  await send("Page.navigate", { url: `http://127.0.0.1:${foreign.address().port}/` });
  await sleep(300);
  // A text body needs no preflight, so the browser sends it as it is.
  const status = await evaluate(`fetch("${api}/sql_raw", { method: "POST", mode: "no-cors", body: "DROP TABLE ryven_browser" }).then(() => "sent", (e) => String(e))`);
  foreign.close();
  if (status !== "sent") fail(`the request was not sent: ${status}`);
  await sleep(300);
  const left = await sql("SELECT count(*) FROM ryven_browser").catch((e) => e.message);
  if (left?.rows?.[0]?.[0] !== 2) fail(`a foreign page changed the database: ${JSON.stringify(left)}`);

  // DNS rebinding: a hostile page can reach this address and port under its
  // own name, which then arrives as the Host. Its same-origin GET carries
  // no Origin, as the dashboard's own does, so only the Host tells them
  // apart.
  if (single) {
    console.log("── another name for this address");
    const status = (host, method, headers = {}) =>
      new Promise((res, rej) => {
        const req = httpRequest({ host: "127.0.0.1", port: apiPort, path: "/stats/database", method, headers: { Host: host, ...headers } }, (r) => {
          r.resume();
          res(r.statusCode);
        });
        req.on("error", rej);
        req.end();
      });
    for (const [host, method, headers, want] of [
      [`localhost:${apiPort}`, "GET", {}, 200],
      [`evil.test:${apiPort}`, "GET", {}, 403],
      [`evil.test:${apiPort}`, "GET", { Origin: `http://evil.test:${apiPort}` }, 403],
      [`localhost:${apiPort}`, "GET", { Origin: "http://localhost:3000" }, 403],
    ]) {
      const got = await status(host, method, headers);
      if (got !== want) fail(`${method} with Host ${host} ${JSON.stringify(headers)}: ${got}, not ${want}`);
    }
  }
} finally {
  await sql("DROP TABLE IF EXISTS ryven_browser").catch(() => {});
  await sql(dropErrorTables).catch(() => {});
  ws.close();
  chrome.kill();
  backend.kill();
  if (!single) server.close();
  try { rmSync(profile, { recursive: true, force: true }); } catch {}
  try { rmSync(configDir, { recursive: true, force: true }); } catch {}
}

if (failures.length > 0) {
  console.log(`\n${failures.length} failure(s)`);
  process.exit(1);
}
console.log("\nall pages pass");
