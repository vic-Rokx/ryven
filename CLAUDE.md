# ryven

A vapor app: a dashboard for Postgres. It has an overview of the database,
advisors (what is worth fixing), a table browser with row editing, a SQL
editor with EXPLAIN, and an error dashboard. The HTTP request tool
("router"), and the tables, profiles and settings pages, were removed on
2026-11-16: off-topic, broken on most databases (profiles read a `users`
table) or backed by nothing (settings). A hosted copy has lived at
`ryven.kyber.run`; senet.run's docs show it off as the "Ryven SQL Editor".

Written 2026-10-21 from the assembler-backend session, so a session here
starts informed. "Decided" below records what the user has chosen since.

## The goal (from the user)

"Give users the ability to have a self hosted dashboard for their Postgres
instances": it works in tandem with Senet (the toolbox: vapor, reverb,
reverb-auth, pg-orm, metal) and with Postgres. Like assembler-chat, it is
meant to showcase the Senet stack in public GitHub projects. It is not a
company product, so prefer the simplest thing that is honest and secure
over multi-tenant machinery. Users run it themselves, against their own
database.

## Decided (2026-10-21, with the user)

- **Self-hosted, single-tenant.** One backend process connects to one
  Postgres, given by `DATABASE_URL`. You run it beside your app, behind a
  sign-in. Nothing is stored except what Postgres already holds, so there
  is no credential storage. It can later grow into several connections
  listed in a config file.
- **The backend lives in `backend/` in this repo**, as its own Zig package
  (`backend/build.zig`), so one clone runs both halves.
- `../ryven-backend` is the rejected control-plane design (users,
  organizations, projects, encrypted per-project credentials, a
  pool-per-project manager). It stays as a reference; don't build on it.
- The clutter (`web/`, `web_old/`, `static/`, `release/`,
  `combined_code.txt`, tracked `.DS_Store` files, the commented-out
  `/sql_editor` route) was removed in `f6dfc18`.

## The frontend (this repo)

- Zig 0.17 (since 2026-12-28), vapor 3.x (migrated 2026-10-19, `03b71e1`).
  `-Ddev` builds the wasm without LLVM; `metal vapor run` uses it, and
  rebuilds in about 0.2 s after an edit.
- `metal vapor release --mac` makes `zig-out/macos/Ryven.app` (vapor's
  `addMacApp` with `.bundle`; icon in `macos/icon.png`). Never change its
  id, `run.kyber.ryven`: macOS keeps the app's settings and its keychain
  item under it. With a vapor that has `-Dmac-sign` (after 4.3.3) metal also
  signs it, has Apple approve it with the login that `metal.zon` names, and
  makes `Ryven-<version>.zip` to share. The version is the one in
  `build.zig.zon`: set it to the next release's tag.
- Ryven.app has the backend in it, as `Contents/Helpers/ryven-server`
  (`src/mac/`). It asks for a database, keeps the URL in the keychain, and
  runs that server on a free port for as long as it is open
  (`STOP_WITH_STDIN`; log in `~/Library/Logs/Ryven/server.log`). When a
  ryven answers on `backend_base_url` already, it uses that one. Under
  `metal vapor run --mac` the app has no server and needs one running.
- Dependencies are pinned by URL and hash: vapor `v4.3.3`, vaporize
  `2ea073f` (from its `zig-0.17` branch), opaque-ui `v0.1.30`. To develop
  against a sibling checkout, swap one for `.{ .path = "../x" }` for a while, and never commit that.
  - To re-pin, run `zig fetch "git+https://github.com/senet-toolbox/opaque?ref=<tag>#<full commit>"`
    and write the url and hash in by hand. `zig fetch --save` over an
    existing `.path` dep writes the URL into `.path`. Not the tag's
    `.tar.gz`: Zig 0.17 caches that with its top folder, and builds then
    stop with "hash mismatch … N-V-".
  - opaque-ui before `27703c8` panics on every page with a `DynamicTable`
    (`/tables`, `/database`, `/profiles`): `allocBindedCols` left the
    elements undefined.
- Build options:
  - `-Dbackend_base_url` (default `http://localhost:8080`; empty means
    same-origin);
  - `-Dgoogle_client_id` (defaults to the author's client,
    `403015953227-ed9i…`; self-hosters need their own, the same one as
    the backend's `GOOGLE_CLIENT_ID`).
  - `zig build ryven` builds it ReleaseSmall for the same origin and
    gives the backend (a lazy path dependency) the site, for one binary,
    `zig-out/bin/ryven`; `-Dryven-target` cross-compiles it (static musl
    on Linux), `-Dryven-optimize` sets the server's mode (ReleaseSafe).
  Every backend fetch goes through `routes/backend.zig`'s `url()`. Error
  replay keeps `localhost:8080` as the default host for *relative* URLs;
  those aim at the user's own API, not this backend.
- `routes/acorn/Shell.zig` is the layout's nav rail and header, and the
  `Theme` palette the pages share. The sample pages and data it grew out
  of (`Dashboard.zig`, `/dashboard`, `/insights`) were removed in
  `0539f21`.
- `src/main.zig` registers the pages and the layout, and calls
  `KeyStone.init`. `KeyStone.init` has to come after at least one
  `Vapor.Page`: it formats into the frame arena, which panics with no
  route.
- Pages:

  | Route | File | Backend calls |
  |---|---|---|
  | `/` | `routes/acorn/Overview.zig` | `GET /stats/{database,activity,tables,queries,history}`, every 5 s while open; `/stats/connection`, `/stats/advisors` and `/errors/groups` once on opening. The first screen needs no samples: six status boxes (status, size, advisors, errors, top query, WAL archive), the server with its connections and cache hits, and Postgres's running totals since the statistics reset; the hour's charts follow. "Needs attention" is the first of: a critical advisor, connections at 80% of the maximum, a lock waiting, a transaction open 5 minutes, cache hits under 99% |
  | `/database` | `routes/acorn/Database.zig` | `GET /sql_schemas`, `POST /sql_raw`: a table browser, 1,000 rows at a time (`LIMIT 1001 OFFSET n`; the backend's `truncated` says more follow). A double-click on a cell (or "Edit row" on a selection) opens the row editor: the row read again by its whole primary key (`/sql_schemas`' `is_primary_key`) with every column `::text`, edited as text or NULL, the `UPDATE` shown before it runs, and Delete on a second press. The SQL is `sql_edit.zig` (quoted names and literals; `zig test src/routes/acorn/sql_edit.zig`), run through `/sql_raw` as `WITH changed AS (… RETURNING 1) SELECT count(*)`, so 0 says the row went meanwhile. A table without a primary key is not edited here. The [structure] tab (`Structure.zig`) reads the table's columns, indexes, constraints and incoming foreign keys in one query (`sql_edit.structure`, by `kind`), and adds, changes or drops a column, makes or drops an index, or drops a constraint, each shown as SQL before it runs through `/sql_raw` (a drop on a second press; a type or default is put in as written). Edit Column in a header and Insert Column open its forms. New table (beside the tabs) opens a CREATE TABLE form on the structure tab (`sql_edit.createTable`; an `id` identity key and a `created_at` to start), and shows the table once made. A row is inserted through the row editor too, in its insert mode (`openInsert`, `sql_edit.insertCounted`): a column left empty takes its default, so an identity key or `now()` is Postgres's to fill (`/sql_schemas` gives an identity column's default as `generated`). An empty table shows its columns, Insert and its structure (`EmptyTable`), not a box. Rows picked by their checkboxes (opaque-ui 0.1.26's `isSelected`, `selectedCount`) are deleted together by "Delete N rows", pressed twice: one `DELETE … WHERE (key) OR (key)` (`sql_edit.deleteManyCounted`), which says how many went. The table is always drawn, in a column (`TableKept`), hidden while something else shows, and measured again when shown: a table not drawn measured an element from an old frame, and one in a row was laid out 0 px wide. The rows are read only on the rows tab. |
  | `/queries` | `routes/acorn/Queries.zig` | `GET /stats/statements?order=total\|mean\|calls\|rows`: pg_stat_statements' top 100, with each one's share of the time, spread, cache hits and spill; Copy, Open in editor, and Explain (opens `EXPLAIN (GENERIC_PLAN)` for a statement with `$1` on Postgres 16+). The dashboard's own queries lead with `catalog.tag` (`/* ryven */`) and are left out, with session settings and transaction control; a statement counted before the tag keeps its old text until the statistics are reset |
  | `/sessions` | `routes/acorn/Sessions.zig` | `GET /stats/sessions` every 5 s while open: the other sessions on this database (`catalog.sessions`), blockers first with `blocked_by` (pids) and `blocking` (count) from `pg_blocking_pids`, and `waiting_for` a table or a row. `POST /stats/sessions/:pid/cancel` and `/terminate` signal only another session here (`catalog.signalSession`; no row when there is none). A signal is no write, so a read-only transaction would allow it: the handler refuses it under READ_ONLY, and `/stats/connection`'s `read_only` hides the buttons (`Overview.read_only`). Terminate asks for a second press. Above them, `GET /stats/progress` (`catalog.progress`, Postgres 14+: the `pg_stat_progress_*` views) shows the maintenance running, each with its phase over a bar of `done` of `total`; on an older server the section is left out |
  | `/advisors` | `routes/acorn/Advisors.zig` | `GET /stats/advisors`, on opening and on "Check again": read-only checks of the catalogs (`catalog.advisors`), each with its fix as SQL to copy or open in the editor (`QueryStore.addQueryWith`), never run. An API path under `/stats`, since a page's own path answers the page in the one binary |
  | `/roles` | `routes/acorn/Roles.zig` | `GET /stats/roles` on opening and on Refresh (`catalog.roles`): each role but Postgres's own `pg_*`, its login and rights, the roles it is in, its sessions, and how many `public` tables it can read, write and owns (`has_table_privilege`). The one the dashboard connects as is marked; when it is a superuser, the SQL for a read-only `ryven_reader` to copy or open in the editor. Nothing here changes a role |
  | `/wal` | `routes/acorn/Wal.zig` | `GET /stats/wal`, `/stats/replicas` and `/stats/slots` on opening and on Refresh (`catalog.wal`, `catalog.replicas`, `catalog.slots`): whether this server is a replica, archiving (off, failing when the last failure is newer than the last success, or working, with the command), the WAL on disk, the replicas streaming from it or, on a replica, the primary it streams from, and the slots with the WAL each holds; an inactive slot holding 1 GB or more, or a lost one, is called out with its `pg_drop_replication_slot` to open in the editor. Listing the WAL directory needs `pg_monitor`, so it runs through `query_to_xml` only for a role that has it. The Overview's WAL archive box links here. Nothing here changes the server |
  | `/extensions` | `routes/acorn/Extensions.zig` | `GET /stats/extensions` on opening and on Refresh (`catalog.extensions`): every extension the server has, installed first, with its versions, schema, what it needs and what needs it, trusted or superuser-only, and whether the dashboard's role may make or drop it (`can_create`, `can_drop`). Enable, Update and Remove (two presses) run `sql_edit.extension` through `POST /sql_raw`; Remove has no CASCADE. plpgsql and pg_stat_statements are not offered for removal. Read-only: no buttons |
  | `/errors` | `routes/error/*` | `GET /errors/groups`, `/errors/groups/:id/{frames,events,args,request}` (`request`: the latest report's method, URL, body, status and time, or `null`; reverb-errors keeps no headers), `/errors/timeseries`, `POST /errors/groups/:id/status?status=`, `DELETE /errors/groups/:id`, `DELETE /errors/groups/resolved` |
  | `/sql_editor` | `routes/acorn/Sqleditorpage.zig` (+ `SqlPanel`, `ResultStore`, `SchemaPanel`, `HistoryPanel`, `ChartPanel`) | `POST /sql_raw`, `POST /sql_explain`, `GET /sql_schemas`, `GET /dashboard/overview` |
  | `/router` | `routes/router/*` | None of its own: a small HTTP client for the app being built (`Router.zig`, `RequestStore`, `ResponseStore`, `HeadersEditor`, `HistoryPanel`, `Sidebar`). Requests in tabs, each a method, URL (no scheme: `http://localhost:8080`), key/value headers (those turned on are sent) and a JSON body (`acorn/JsonEditor.zig`; none for GET); the answer's status, time, size, body and headers, an error status shown as an answer; a history. From the browser, so the app must allow the dashboard's origin (CORS). An error's request opens here (`ReplayStore.openInRouter`, "Open in API Tester") |
  | `/auth/login`, `/auth/callback` | `routes/auth/*` | Google sign-in through KeyStone, as assembler-chat `a320530` |

- **The SQL editor is `/sql_editor`** (`Sqleditorpage.zig`): the editor,
  results, a chart, `SqlPanel`'s EXPLAIN, history, and a schema sidebar
  fetched on mount. The user disabled it in `0f9391f` and re-enabled it on
  2026-10-21. `tests/browser/pages.mjs` runs a query through it, and
  explains a `DELETE` that must leave the rows in place.
- `POST /sql_raw` sends the SQL as the raw body. `DeSe_rializer.zig`
  parses the backend's `{columns, rows}`, and `ResultStore.putTypedValue`
  turns every value kind into a table cell. A timestamp that isn't Unix
  seconds (`infinity`) stays text.
- `tests/browser/pages.mjs` (Node 22, Chrome) starts the built backend on
  :8080 against `TEST_DATABASE_URL`, serves the site on :5173, and visits
  every page. It fails on a panic, an exception or a vapor `[ERROR]`/`[WARN]`.
  It checks the schema and rows that are shown, and that a page on
  another origin cannot change the database. It fills the error tables
  with `backend/`'s `ryven-seed-errors`, then checks `/errors` shows the
  groups, a stack and a group's callback args, and that Resolve resolves.
  It also walks the nav by keyboard (the rail's items are named buttons
  with `aria-current`; Tab shows the ring from `template.html`'s
  `:focus-visible`), and on a 390px phone, where the rail hides behind the
  header's menu button (`phone_menu_open` in `Dashboard.zig`). Run `zig build && (cd backend && zig build) && node
  tests/browser/pages.mjs`.
  - Run it against `-Doptimize=ReleaseSmall` too, as CI does: that is
    what the Dockerfile ships. The SQL editor once worked only in Debug
    (it freed an `undefined` slice on the first keystroke). A
    ReleaseSafe build names the function when a release build misbehaves.
- `zig-out/bin/vapor.wasm` is tracked (about 14 MB), the same as in
  assembler-chat.

## The backend

### `backend/` (this repo)

A Zig package of its own: `cd backend && zig build test`. It pins reverb
`4cad318`, reverb-auth `8dec48e`, pg-orm `3cb3445` and reverb-errors
`d81c2d2` by URL, from their `zig-0.17` branches. `.env.example` lists every setting.

- To pin a commit before it is pushed, take its hash from `git archive`
  of the commit into a folder and `zig fetch <folder>`: it is the hash a
  fetch from GitHub gives (checked on pg-orm `ab43c54` and `34d5d2f`, and
  reverb-errors `cbe52c8`). CI cannot fetch it until it is pushed.

- **pg-orm `ab43c54` (2026-10-22) moved pg.zig to `2e08f98`.** Before it,
  `Pool.initUri` freed the URL's host, user, password and database as it
  returned. Every connection the pool opened later (replacing one a query
  left in a transaction, or reconnecting) read freed memory. Linux CI
  segfaulted; macOS happened to pass. `2e08f98` is the last pg.zig commit
  before upstream moved to Zig 0.17. assembler-backend still pins pg-orm
  `0d83ad8` and calls `initUri`, so it has the same bug until re-pinned.
- To run the backend tests on Linux from macOS: `docker build --target
  build -t ryven-backend-build backend`, then run `zig build test` in it
  with the repo mounted. `TEST_DATABASE_URL` needs an IP, not a host
  name; `getent ahostsv4 host.docker.internal` gives one.

- `Settings.zig`: the environment, `.env`, and the config file
  (`Settings.Config`: `~/.config/ryven/config`, `$XDG_CONFIG_HOME/ryven/config`
  or `RYVEN_CONFIG`; `.env` lines, then a `[name]` section per saved
  connection). `main` picks the connection: `ryven NAME` (its
  `DATABASE_URL` wins over all), else the environment's or `.env`'s
  `DATABASE_URL`, else the only section, else it asks which. Precedence:
  argument, environment, `.env`, the section, the file's shared lines. The
  name reaches the dashboard as `/stats/connection`'s `name`, its default
  title. A config file others can read is warned of. `check` refuses to
  start with no `DATABASE_URL`, with sign-in on and no `ALLOWED_EMAILS`,
  or with sign-in off on a host that is not loopback.
- `query.zig`: runs SQL text over Postgres's **simple query protocol**
  (pg.zig's `Conn.write` and `Conn.read`), not prepared statements. The
  text may hold several statements, and every value arrives as text; the
  prepared path returns binary that pg.zig decodes only for types it knows.
  - Before each query: `DISCARD ALL`, then `SET statement_timeout`,
    `TimeZone = 'UTC'`, `DateStyle = 'ISO, YMD'`, `IntervalStyle =
    'iso_8601'`. Nothing one query sets reaches the next on a pooled
    connection. pg.zig has no client-side timeout (its `startFlow` timeout
    is a stub), so `statement_timeout` is the only one.
  - The answer is the frontend's shape plus two fields:
    `{"columns":[{name,type,oid}],"rows":[[...]],"command":"SELECT 2","truncated":false}`.
    It describes the last statement. Timestamps are Unix seconds in a
    string, bytea is base64, and NaN/Infinity are strings. Rows past
    `max_rows` (1000) are dropped and flagged.
  - Errors are Postgres's fields as JSON. 23505 → 409, other class 23 →
    422, classes 08/53/58/XX → 500, anything else → 400 (a statement
    timeout too).
  - A connection left in a transaction is replaced by the pool. `COPY FROM
    STDIN` is answered with CopyFail.
  - `explain` sends `EXPLAIN (ANALYZE) <sql>` between `BEGIN` and
    `ROLLBACK`, and answers `{"lines": [...]}`.
  - `READ_ONLY=1` sets `default_transaction_read_only`. That guards
    against mistakes, but SQL can turn it off; the role in `DATABASE_URL`
    is the real boundary.
- `cli.zig`: the command line (`cli.parse` into `cli.Command`): `ryven
  [NAME | URL] [--open]` starts (`--open` runs `open`/`xdg-open` on the one
  binary's address), and `add`, `list`, `remove`, `doctor` are commands,
  so no connection may take those names. `add` and `remove` edit the
  config file as text (`Config.added`, `Config.removed`, comments kept)
  and write it whole through a renamed temporary file, mode 600; `add`
  connects first unless `--no-check`. `doctor` resolves the database as a
  start does, then reports server, TLS, `pg_monitor`, pg_stat_statements
  (installed, and loaded: a probe of the view) and `READ_ONLY`, as `ok`,
  `note` or `fix` lines; it exits 1 when there is something to fix.
  Output goes to stdout through `writerStreaming` (a positional writer
  writes at offset 0 of a redirected file).
  `version` prints `cli.version`, the build's `-Dversion` (the release
  workflow passes the tag without its `v`; a local build says `dev`).
  `upgrade` is metal's: it refuses a Homebrew, `zig-out` or renamed
  binary and an unwritable directory, compares with the latest release
  (the `releases/latest` redirect), then runs install.sh with
  `RYVEN_INSTALL_DIR` = its own directory, `RYVEN_VERSION` and
  `RYVEN_UPGRADE=1`, and asks the new binary its version.
  `RYVEN_INSTALL_SCRIPT` and `RYVEN_DOWNLOAD_BASE` (file:// works) test
  it against a local mirror.
- `main.zig` takes `DATABASE_URL` as its one argument too, and runs the
  event loop on a thread of `app.loop_stack_size` (64 MB): the reverb
  pinned here keeps two receive buffers of `max_body_size` (8 MB, since
  the wasm is a response that size bounds) on the loop's stack. Reverb
  `5211e50` moved them to the heap; pinning it means re-pinning
  reverb-auth and reverb-errors too (they share reverb's `Context`), and
  then the thread can go.
- `-Dsite=<dir>` (from the root's `zig build ryven`) builds the frontend
  into the binary: `tools/embed_site.zig` writes a `site` module that
  `@embedFile`s every file. `app.zig` then serves each file, answers the
  pages in `app.pages` with `template.html` (a page added to the frontend
  needs its route there), and `GET /` is the overview instead of the
  ping. `fromDashboard` lets in, from a loopback `Host` only (DNS
  rebinding arrives under the attacker's name), the page's own `Origin`,
  or a GET with no `Origin`, which is how browsers send a same-origin
  GET; the GET routes only read.
- pg.zig is built without OpenSSL (pg-orm passes no `openssl` option).
  TLS to Postgres is pg-orm's patch to its vendored pg.zig
  (`vendor/pg/PATCHES.md`): Zig's own TLS client, for `sslmode=require`
  and `verify-full` (`sslrootcert=` for a private CA; names only, not IP
  addresses). `main` explains each TLS failure. No OpenSSL is also why the
  binary links no C library but the system's.
- `app.zig`: the routes are `GET /`, `GET /sql_schemas`,
  `GET /dashboard/overview`, `GET /stats/*`, `POST /sql_raw` (the body is the SQL),
  `POST /sql_explain` (the body is the SQL, **without** `EXPLAIN`), and
  the `/errors` routes in the pages table. They run on `reverb.Workers`
  behind `ctx.deferReply()`, one worker per pooled connection. `admit`
  gates every data route:
  - with sign-in on: a KeyStone session whose email is still on
    `ALLOWED_EMAILS`, and a matching `Origin` when one is sent;
  - with sign-in off: `Origin` must equal `ALLOWED_ORIGIN`, because a
    cross-origin text POST needs no preflight.
  - `onSignIn` refuses unverified or unlisted Google accounts.
  - The `/errors` routes call `reverb_errors.read` on a connection
    `query.reset` set up first, so a `search_path` an earlier query set
    is not used. Under `READ_ONLY=1` the ones that write answer 403.
  - Reverb puts a query string's pairs in `ctx.param()`, with the path's
    parameters; `ctx.queryParam()` sees only path parameters.
- `seed_errors.zig` (`zig build seed-errors`, `ryven-seed-errors` in the
  image): fills `DATABASE_URL`'s error tables with sample reports.
- `catalog.zig`: the `/sql_schemas`, `/dashboard/overview` and
  `/stats/*` SQL. `query.reset` names every pooled connection
  `application_name = 'ryven'`, so the stats leave the dashboard's own
  sessions out. Ages are seconds (`seconds_since_vacuum`), not
  timestamps.
- `history.zig`: a thread reads `pg_stat_database`'s totals every 10 s
  and keeps a week of rates, for the overview's charts, dated in Unix
  seconds. With `Settings.history_dir` (`main` defaults it to
  `$XDG_STATE_HOME/ryven` or `~/.local/state/ryven`; `HISTORY_DIR=` empty
  turns it off) each sample is also a line of `<dir>/<URL without the
  password>.history` (`fileFor`), mode 600: read back at the start, a
  week of them kept, and the file written whole then and every six hours
  through a renamed temporary file. `GET /stats/history?range=hour|day|week`
  sends at most 360 samples, a day's and a week's merged in buckets (rates
  averaged, gauges at their highest, deadlocks added); `GET
  /stats/connection` (`DATABASE_URL` without its password) answers on the
  loop, from memory, behind `admit`. The overview's [hour] [day] [week]
  is kept in `localStorage` `ryven.chart_range`. Where samples are missing
  for over two intervals (ryven was not running), `drawLines` puts a point
  with a NaN y, which breaks the line (opaque-ui 0.1.27); the bars leave
  those buckets empty.
- The overview's project name is the browser's, one per database
  (`localStorage` `ryven.project_name.<connection name, else its URL>`);
  empty is the connection's name, else the database's.
- Switching databases: `app.Connection` is a database the dashboard can
  show (its pool, history, label, `READ_ONLY` and statement timeout).
  `register` takes `Saved` (the config path, and the environment cloned
  before any section went in); `GET /connections` reads the config file
  again and lists the one given as a URL (`name` null) and each section,
  `current` marked; `POST /connections/use` (the body is the name, empty
  for the URL one) runs on a worker, under `switching`: it reuses one
  opened before, or resolves the section with `Config.settingsFor` (as
  `ryven NAME` would), opens a pool and starts its history. Connections
  are kept until `deinit`, and each `Job` carries the one it was submitted
  on, so a switch never frees a pool under a query. The header's picker
  (`Shell.Picker`, shown with two or more) reloads the page after a
  switch (`Vapor.redirect`), so no page keeps the old database's data.
- `tests.zig` uses `TEST_DATABASE_URL`, defaulting to the 54329
  container's `assembler_test`. It creates and drops `ryven_probe` there,
  and skips when no database answers.

### The old backend (`../ryven-backend`, reference only)

- It is **not a git repository**; leave it as it is. It has a `.env`: never
  print its values; compare names only. The names are:
  - `CONTROL_PLANE_DB_*` and `CREDENTIAL_MASTER_KEY`;
  - `PG_HOST`, `PG_PORT`, `PG_USER`, `PG_PASSWORD`, `PG_DB`,
    `PG_TIMEOUT_MS` and `PG_POOL_SIZE`.
- It **does not build** against current reverb: `src/main.zig:171`,
  `server.new` takes 2 arguments now. It is a path dep on `../reverb`.
- `src/pg/` is an old vendored copy of pg-orm. Use pg-orm itself, pinned by
  URL. Since `0d83ad8` (2026-10-20), its builders map rows back
  (`RETURNING`, `SELECT *`, renamed columns), `Connection.init` takes an
  `Io`, and `src/live_test.zig` runs against Postgres when `PG_DB` is set.
  The old `CRUD.rawQuery` / `toJson` / `PgError` helpers that ryven's JSON
  shapes come from are in pg-orm's `src/crud.zig`.
- **Routes:**
  - `/dashboard/overview` and `/sql_schemas` are catalog queries, against
    the `public` schema only.
  - `/sql_raw` runs arbitrary SQL.
  - `/users`, `/organizations` and `/projects` are control-plane inserts.
  - `/errors/*` is error tracking.
  - `projectRawSQL` (per project, through the pool manager) is a stub that
    returns no rows.
- `control-plane/migrations/001_initial_schema.sql` is the control-plane
  schema. `docker-compose.yml` runs it as container `control_plane_db`.
  **The containers on ports 5432 and 5433 on this machine belong to it, or
  to other projects. Leave them alone.** For your own Postgres, use another
  port. assembler-backend uses `assembler-pg` on 54329, which has
  `assembler`, `assembler_test` and `pg_orm_test` databases you may reuse
  for tests.

### Error tracking (the "in tandem with Senet" part, unfinished)

- The error dashboard reads `error_groups`, `error_reports` and
  `stack_frames`. The schema is in `../reverb/src/store/queries/*.sql`, and
  the `errors/` module exists in both `../ryven-backend` and reverb's `src/`.
  - In reverb it is dead code: it imports `pg/crud.zig`, which moved to
    pg-orm.
  - The columns (`is_wasm_trap`, `callback_args`, `element_type`, `route`)
    describe **vapor app crashes**, posted to `POST /recordError`.
- **Nothing reports those today.** vapor 3.x has no reporter, and
  `reverb/src/lib/Tripwire.zig` pushes server errors to a Redis list
  (`tripwire_error_logs`), not to this endpoint.
- Wiring a vapor app (and reverb) to report into a ryven backend is real
  Senet integration work. Design it with the user. Any vapor change follows
  vapor's rules: a browser test, all four modes, and a release.

### The old code

The original handlers are in reverb's history: `git -C ../reverb show
dbb7235:src/example.zig`.
- The routes are at lines ~715-750.
- `rawSQL` is at ~357, `getDashboardOverview` at ~392, `getSchemas` at ~462,
  `explainAnalyze` at ~498 and `getErrorCallbackArgs` at ~323.
- They share a PG-error-to-HTTP mapping: unique → 409, FK / not-null → 422,
  syntax / undefined table → 400.

Re-derive them against current reverb and pg-orm, rather than copying them.

## Security (a dashboard that runs SQL)

`/sql_raw` is remote code execution against the database by design, so the
whole backend is only as safe as its gate:

- **Sign-in is required on every route** except `GET /`.
  - reverb-auth's `KeyStone.install` gives Google sign-in with `HttpOnly`,
    `SameSite=Lax` cookies. See assembler-backend's `src/app.zig`
    `registerSignIn`, and its README's notes on hosting.
  - Add an allow-list of who may sign in (for example
    `ALLOWED_EMAILS`); otherwise any Google account gets a SQL prompt on
    your database.
- **Listen on 127.0.0.1 by default.**
  - CORS names exactly one origin.
  - Refuse to start with sign-in off unless the host is loopback.
- Consider a read-only mode: a role with only `SELECT`, or
  `SET default_transaction_read_only`, plus `statement_timeout` on every
  query.
- **pg.zig calls block.** Run every query on a `reverb.Workers` pool behind
  `ctx.deferReply()`, as assembler-backend does for builds and sign-in, so
  one slow query can't stall the event loop for everyone.

## Reuse from assembler-backend (`../assembler-backend`)

It is the reference for a current Senet backend; copy its patterns, not its
files.

- **Settings:** `src/Settings.zig` gives every environment variable a
  default, loads a git-ignored `.env` (the real environment wins), and has
  tests.
- **Slow work:** `reverb.Workers(Job, run)` with `ctx.deferReply()` and
  `reply.send` / `reply.sendWithCookies`. A full queue answers 503.
- **Sign-in and database:**
  - reverb-auth sign-in with an optional `on_sign_in` hook.
  - The Postgres pool is built from `DATABASE_URL`.
  - The DDL comes from `pg_orm.schema.createTableSql`.
- **Tests:** `src/tests.zig` drives the real routes over a socket. Its
  `TestDb` probes TCP first and skips, saying so, when no database answers;
  it uses `TEST_DATABASE_URL`, defaulting to the 54329 container.
- **Browser tests:** `tests/browser/*.mjs` run headless Chrome over CDP and
  serve the built site themselves.
- **CI** (`.github/workflows/ci.yml`) has a `postgres:17` service, an
  end-to-end job that checks out the frontend repo, and a Docker build. The
  `Dockerfile` is Debian slim plus the Zig 0.17 tarball, and needs
  `libssl-dev` and `libc6-dev` for pg.zig.
- **Pins:** everything is pinned by URL and hash:
  - reverb `7862f54`;
  - reverb-auth `83a8e05`;
  - pg-orm `0d83ad8`;
  - claude-zig `5396745`.

  To develop against a sibling checkout, switch one to
  `.{ .path = "../x" }` temporarily, and never commit that.

## The plan

1. ~~Pick the design and where the backend lives.~~ Done; see "Decided".
2. ~~Backend skeleton: settings, CORS, one pool, the catalog routes on
   workers, tests against the 54329 container.~~ Done; see "`backend/`".
3. ~~`/sql_raw` and `/sql_explain` behind the gate, with a statement
   timeout and an optional read-only mode.~~ Done.
4. ~~Frontend: every fetch through `backend.url()`, pins by URL, a
   Google-only login page, the dead `/api/users` / `/checkout` calls
   dropped, a browser test.~~ Done.
5. ~~Error tracking.~~ Done and published 2026-10-22. Designed with the
   user that day:
   - **The app's own backend writes reports.** A vapor app reports its
     crashes to its own reverb backend, which writes them into `error_*`
     tables in its Postgres. ryven only reads those tables: no public
     endpoint and no ingest keys, and the backend stays behind its gate.
   - **vapor crashes come first** (wasm traps and panics: the stack, route,
     element and callback args). reverb's own handler errors come later.
   - **The schema is reverb's `src/store/queries/001` + `002`**, unchanged,
     as pg-orm models with their DDL from `createTableSql`.
   - **The writer is a new package, `senet-toolbox/reverb-errors`
     (public)**, like reverb-auth. It depends on reverb and pg-orm, and
     holds the models, a migration, the fingerprint, `record` and the POST
     route vapor reports to, plus the read queries ryven's `/errors/*` use.
     Apps and ryven's backend pin it by URL. It is developed in
     `../reverb-errors`, and its GitHub repo is created once ryven is ready
     to pin it.
   - The steps:
     1. pg-orm: foreign keys (`ON DELETE CASCADE`) and indexes in its DDL.
     2. reverb-errors: the models and migration, the fingerprint (from
        reverb's `src/errors/fingerprint.zig`), `record` in one
        transaction, and the POST route on workers. Tests against the
        54329 container.
     3. ryven's backend: the `/errors/*` routes the frontend calls (listed
        in the pages table), behind `admit`, and returning empty lists
        when the tables don't exist. The browser test seeds a report
        through `record`.
     4. vapor: a reporter that posts a crash to a URL the app configures.
        It needs a browser test, all four modes, and a release.
     5. Create the GitHub repo, pin it everywhere, and run CI.
   - Progress:
     - 5.1 done: pg-orm `38ff7b7` (`.references`, `.on_delete`,
       `orm.indexes`, `createIndexesSql`) and `34d5d2f` (DDL for models
       of 20+ fields). Local, not pushed.
     - 5.2 done: `../reverb-errors` `cbe52c8`, 17 tests (8 mutations
       checked), on macOS and Linux. Its reads take a `*pg.Conn`. One test
       records a report captured from vapor's browser test, so the two
       agree on the JSON.
     - 5.3 done: ryven's routes, `seed-errors`, and the browser test; the
       args fetch is `GET /errors/groups/:id/args` now, not SQL posted to
       `/sql_get_callback_args`.
     - 5.4 done, not released: vapor `a808882`, `Vapor.reportErrors(.{
       .url, .release, .environment })`. The JS runtime builds and posts
       the report (never the crashed wasm), once per crash, at most 10 per
       page. WASI `fd_write` now logs stdout/stderr (it dropped them,
       panic messages included). Browser test `/crash` in all four modes.
       It is `[Unreleased]` in vapor's CHANGELOG (3.2.0, a minor: one
       addition, and the `recordState` export removed).
     - 5.5 done: pg-orm `34d5d2f` pushed; `senet-toolbox/reverb-errors`
       created (public, CI green); vapor 3.2.0 released (`5f5e35d`, tag
       `v3.2.0`); ryven pushed, CI green, and the backend image builds
       from the published packages.
     - vapor's CI had failed on x86_64 Linux since at least 3.1.0. Fixed
       2026-10-22 in vapor `0f8258a` (memory read before it was set: the
       static generator's hover position, a unit test's `undefined`
       `Element`s) and `98468ed` (the browser runner lets Chrome pick its
       DevTools port). Green since `98468ed`; released as vapor 3.2.1 (`94007ed`, tag `v3.2.1`).
   - pg-orm's `crud.zig:666` (`updateErrorGroupStatus`'s error path)
     acquires a connection it never releases. Nothing here uses it now.
6. ~~README, `.env.example`, Dockerfiles, compose, CI, MIT license.~~
   Done; ryven is pushed to `vic-Rokx/ryven` and CI runs on it. The README's
   screenshots (`docs/`) are of `compose.yml` with a small seeded shop
   schema (customers, products, orders). The files:
   - `Dockerfile` builds `zig build ryven` for `<arch>-linux-musl` and
     ships it (and `ryven-seed-errors`) on Alpine; `GOOGLE_CLIENT_ID` is
     a build arg. It fetches with retries first: Docker Desktop's network
     here drops some of the dozen parallel fetches. (Until `0539f21`+ it
     was an nginx frontend image beside `backend/Dockerfile`.)
   - `backend/Dockerfile` builds the API alone (ReleaseSafe);
   - `compose.yml` runs Postgres 17 and ryven on `127.0.0.1:8080`, with
     sign-in off through `ALLOW_ANY_HOST_WITHOUT_SIGN_IN=1`;
   - `scripts/serve.mjs` is the dev server on :5173. It serves only
     `zig-out/bin/`, `assets/` and the shell, never the rest of the repo.
   - `.github/workflows/ci.yml` has backend tests on a `postgres:17`
     service, a frontend check, `tests/browser/pages.mjs` (Debug,
     ReleaseSmall, and the one binary with `RYVEN=`), and
     `docker compose` up with curl checks.
   - `.github/workflows/release.yml`: a `v*` tag builds the binary for
     x86_64/aarch64 Linux (musl) and macOS from one Ubuntu runner and
     publishes them as the tag's release. Tag only when the user asks.
7. ~~Download and run.~~ Done 2026-11-11: `zig build ryven`, the overview
   on real `pg_stat_*` numbers, the fake header controls gone. TLS to
   Postgres done 2026-11-11 (pg-orm's std TLS). Not done: macOS signing,
   and the page layouts on phones.

## Rules (from the user, carried over)

- **Committing and pushing:**
  - Commit locally as you go, ending messages with the session's
    Co-Authored-By line.
  - **Never push, tag, create remotes, or rename repos without asking.**
- **Other people's work:**
  - Ask before writing into a repo with uncommitted user work.
  - pg-orm's `README.md` has the user's uncommitted edit; leave it.
  - reverb's untracked `wasm/` is the user's; never touch it.
- **Secrets:**
  - Never print `.env` values; compare names or ids only.
  - Never send the user's email address to a service.
- **Vapor changes:**
  - Add a browser test in `../vapor/tests/browser`.
  - Show it fails without the fix, then run `zig build browser-test` in all
    four modes (`-Dbrowser-optimize=Debug|ReleaseSmall` ×
    `-Dbrowser-static=false|true`).
  - After editing `vapor/js/src`, run `zig build runtime`.
- **Shell:** the shell is zsh. Never take an exit code through `| tail`;
  use `${pipestatus[1]}`.
- **Code:** write like the surrounding code, and leave no dead or
  commented-out code.
- **Reporting:** say what was verified and how, and what wasn't. Prove
  each test by putting the bug back and watching it fail.
