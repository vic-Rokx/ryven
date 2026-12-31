# Ryven

A dashboard for your Postgres that you run yourself: one binary, pointed
at your database, in your browser. It shows at once whether the database
is healthy (its size, connections and cache hits, what the advisors found,
your app's open errors, the statement taking the most time, WAL
archiving), then the last hour of its activity in charts. It lists the
statements that take its time (from pg_stat_statements, each with what
its time suggests and an EXPLAIN a click away), shows who is connected
and who is blocking whom (and can cancel or close a session) and how far
a VACUUM or an index build has got, and points
out what is worth fixing (unused and duplicate indexes, foreign keys
without one, dead rows, sequences running out, sessions idle in a
transaction). It shows who can reach the database and what each role may
do, and enables, updates or removes extensions. It reads and changes rows
and a table's structure, each change shown as SQL before it runs, runs
SQL with `EXPLAIN ANALYZE`, and shows the crashes your vapor app reports,
with the path to each.

![The overview: the database's health at a glance](docs/overview.png)

| The statements that take the time | Who is blocking whom |
|---|---|
| ![The queries page](docs/queries.png) | ![The sessions page, with a session waiting on a lock](docs/sessions.png) |
| **A row, changed: the UPDATE shown first** | **A table's structure, changed the same way** |
| ![The row editor](docs/row-editor.png) | ![The structure tab, with a column being added](docs/structure.png) |
| **The SQL editor** | **`EXPLAIN ANALYZE`, rolled back** |
| ![The SQL editor, with a query's results](docs/sql-editor.png) | ![A query plan with timings](docs/explain.png) |
| **Who can reach it, and what each may do** | **Extensions, enabled here** |
| ![The roles page](docs/roles.png) | ![The extensions page](docs/extensions.png) |

It is written in Zig on the [Senet](https://github.com/senet-toolbox)
stack:
- [vapor](https://github.com/senet-toolbox/vapor), the WebAssembly UI;
- [opaque](https://github.com/senet-toolbox/opaque), its components;
- [reverb](https://github.com/senet-toolbox/reverb), the HTTP server;
- [reverb-auth](https://github.com/senet-toolbox/reverb-auth), Google sign-in;
- [pg-orm](https://github.com/senet-toolbox/pg-orm), for its Postgres client;
- [reverb-errors](https://github.com/senet-toolbox/reverb-errors), the
  crash reports' tables.

## Run it

```sh
curl -fsSL https://raw.githubusercontent.com/vic-Rokx/ryven/main/install.sh | sh
ryven postgres://user:password@localhost:5432/mydb --open
# ryven is at http://localhost:8080
```

The installer puts the binary for your machine in `~/.local/bin`, checks
its checksum, and adds that directory to your PATH if it is not there.
`ryven upgrade` replaces it with the latest release, as running the
installer again does; `ryven version` says which one you have.
`RYVEN_VERSION`, `RYVEN_INSTALL_DIR` and the rest are at the top of
[install.sh](install.sh).

That is all: the dashboard and its API are one process, listening on this
machine only. To keep your databases by name:

```sh
ryven add staging postgres://reader:secret@db.example.com/app --read-only
ryven staging --open      # starts on it, and opens it in the browser
ryven list                # the databases kept, without their passwords
ryven doctor staging      # what ryven can and cannot see of it, and how to fix it
ryven remove staging
```

`add` connects first, and keeps it only if that works (`--no-check` keeps
it anyway). They go in a config file (see [Configuration](#configuration)).
With more than one kept, the dashboard's header has a picker: switch
between them without restarting, each with its own settings. The
overview's charts show the last hour, day or week, and are kept on disk
(`~/.local/state/ryven`), so they survive a restart.
`doctor` checks TLS, whether the role is in `pg_monitor` (else Activity
shows only its own sessions), and whether `pg_stat_statements` is loaded
and installed (else Queries stays empty), and says what to run for each.

**Or as a Mac app**, in a window of its own with its server inside: get
`Ryven-<version>.zip` from the
[releases](https://github.com/vic-Rokx/ryven/releases), unzip it and drag it to
Applications. It asks for your database's URL and keeps it in the keychain. For
Macs with an Apple chip, on macOS 14.2.1 or later.

**Or download** a binary for Linux or macOS from the
[releases](https://github.com/vic-Rokx/ryven/releases), and unpack it:

```sh
tar -xzf ryven-*.tar.gz
# macOS quarantines a browser's download, and the binary is not signed:
xattr -d com.apple.quarantine ryven
```

**Or build it** with [Zig 0.17](https://ziglang.org/download/):

```sh
git clone https://github.com/vic-Rokx/ryven && cd ryven
zig build ryven                 # zig-out/bin/ryven
zig build ryven -Dryven-target=x86_64-linux-musl   # or for another machine
```

**Or run its image**, for Linux on x86_64 or arm64, from each release:

```sh
docker run -p 127.0.0.1:8080:8080 -e ALLOW_ANY_HOST_WITHOUT_SIGN_IN=1 \
  -e DATABASE_URL=postgres://user:password@host:5432/mydb ghcr.io/vic-rokx/ryven
```

It listens on the machine's loopback alone, as above, or needs sign-in.
Mount a volume on `/home/app/.local/state/ryven` to keep the charts when
the container is replaced.

**Or try it in Docker**, with a Postgres of its own:

```sh
docker compose up --build
open http://localhost:8080
```

The port is published on `127.0.0.1` only, and sign-in is off. To show
your own database, set `DATABASE_URL` on the `ryven` service. The errors
page is empty until an app reports a crash; to see it with sample
reports, run `docker compose exec ryven ryven-seed-errors`.

**Or try it on a sandbox**: `scripts/sandbox.sh` starts Postgres 17 in
Docker on `127.0.0.1:54330`, with `pg_stat_statements` on, a small shop
in it and some traffic, and prints the URL to give ryven.
`scripts/sandbox.sh down` removes it.

**TLS to Postgres** is `sslmode` on the URL, as for `psql`:

- `?sslmode=require` encrypts, and trusts any certificate. Most hosted
  Postgres (Supabase, Neon, RDS) takes this.
- `?sslmode=verify-full` also checks that the certificate names the host
  and chains to a root this machine trusts; add
  `&sslrootcert=/path/to/ca.pem` for a CA of your own. It checks names,
  not IP addresses, so give the host by name.
- Without `sslmode`, ryven connects without TLS.

The TLS is Zig's own, so the binary still needs no OpenSSL.

The slowest statements come from
[`pg_stat_statements`](https://www.postgresql.org/docs/current/pgstatstatements.html).
Without it the overview says how to turn it on: add it to
`shared_preload_libraries`, restart Postgres, and run
`CREATE EXTENSION pg_stat_statements`.

## Security, first

The dashboard runs whatever SQL it is sent, so it is as safe as its gate.

- **Without sign-in**, ryven listens on loopback only, and refuses to
  start on any other host. Any web page you open could still send it
  requests, so it answers only its own page:
  - a request whose `Origin` is the dashboard's;
  - or a GET with no `Origin`, which is how a browser sends a same-origin
    GET. The GET routes only read, and a page elsewhere cannot read their
    answers.
  - Either way, only under a loopback name (`localhost`, `127.0.0.1`). A
    page that reaches the port by DNS rebinding arrives under its own
    name, and is refused.
- **Sign-in.** With `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` and
  `SESSION_SECRET` set, every data route needs a session. Sessions go only
  to the Google accounts in `ALLOWED_EMAILS`, which is required. The list
  is checked again on every request.
- **Use a role with only the rights the dashboard needs.**
  - `READ_ONLY=1` makes transactions read-only by default. That stops
    mistakes, but SQL can turn it back off. It also refuses the Sessions
    page's Cancel and Terminate.
  - Cancel and Terminate work on another role's sessions only for a
    superuser or a member of `pg_signal_backend`.
  - A role that can only `SELECT` cannot be talked out of it.
- **Every statement has a timeout:** `STATEMENT_TIMEOUT_MS`, 30 s by
  default.
- **Nothing outlives a query.** Each one starts with `DISCARD ALL` on its
  pooled connection, so settings, temporary tables and roles set by one
  query never reach the next.
- **`EXPLAIN ANALYZE` runs the statement in a transaction that is rolled
  back**, so explaining a `DELETE` deletes nothing.

## Errors from your app

ryven shows the crashes your vapor app reports, but never receives them
itself: your app's own reverb backend does, with
[reverb-errors](https://github.com/senet-toolbox/reverb-errors), and
writes them into your Postgres. ryven reads those tables (`error_groups`,
`error_reports`, `stack_frames`, `trace_events`), so it stays private, and
nothing about your users' crashes leaves your database.

```zig
// In your app's backend, after opening its pool:
try reverb_errors.migrate(pool);
try reverb_errors.install(&server, pool, .{ .allowed_origin = "https://your.app" }, gpa, io);
```

From the errors page you can resolve, ignore and delete groups; a
resolved group that crashes again comes back as regressed. With
`READ_ONLY=1` the page only reads.

## Configuration

ryven reads a config file, its environment, and a `.env` file in its
working directory. `backend/.env.example` lists every setting.

**The config file**, `~/.config/ryven/config` (or `$XDG_CONFIG_HOME/ryven/config`,
or wherever `RYVEN_CONFIG` names), keeps your databases by name: a
`[name]` section for each, with its `DATABASE_URL` and any other setting,
after the settings every one shares. It holds passwords, so ryven warns
unless only you can read it (`chmod 600`).

```ini
PORT=8080

[local]
DATABASE_URL=postgres://postgres@127.0.0.1:5432/app

[staging]
DATABASE_URL=postgres://ryven_reader:secret@db.staging.example.com/app?sslmode=verify-full
READ_ONLY=1
```

`ryven add` and `ryven remove` write it for you, readable by you alone.
`ryven staging` starts on that one, and the dashboard calls it `staging`.
`ryven` alone takes the only one there is, or asks which; `ryven list`
lists them. The header's picker switches the dashboard to another one
while it runs, with that one's own `DATABASE_URL`, `READ_ONLY` and
`STATEMENT_TIMEOUT_MS`, as `ryven NAME` would start it; one kept since it
started is there too. Each opened stays connected until ryven stops. A connection cannot be named after a command (`add`, `list`,
`remove`, `doctor`, `help`, `version`, `upgrade`).

**What wins**: a database named or given as the argument, then the
environment, then `.env`, then the connection's section, then the config
file's shared settings.

| Variable | Default | |
|---|---|---|
| `DATABASE_URL` | (required) | `postgres://user:pass@host:5432/db`, or the first argument. |
| `HOST`, `PORT` | `127.0.0.1`, `8080` | Any host other than loopback needs sign-in. |
| `POOL_SIZE` | `4` | Connections, and so the most queries at once. |
| `QUERY_QUEUE` | `32` | Queries that may wait for a connection. Past this, a query answers 503. |
| `STATEMENT_TIMEOUT_MS` | `30000` | |
| `READ_ONLY` | off | `1` makes transactions read-only by default, and refuses cancelling or terminating a session. |
| `HISTORY_DIR` | `~/.local/state/ryven` | Where each database's charts are kept between runs: a week of samples, about 7 MB, readable by you alone. Empty keeps them in memory only. `$XDG_STATE_HOME/ryven` when that is set. |
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` | | Your OAuth client. |
| `SESSION_SECRET` | | 32+ random bytes (`openssl rand -hex 32`). |
| `ALLOWED_EMAILS` | | Comma-separated. Required with sign-in. |
| `OAUTH_REDIRECT_URI` | `http://localhost:5173/auth/callback` | The dashboard's `/auth/callback`; must be listed on the OAuth client. |
| `SECURE_COOKIES`, `COOKIE_SAMESITE` | off, `lax` | Turn on `SECURE_COOKIES` behind HTTPS. `none` needs it. |
| `ALLOWED_ORIGIN` | `http://localhost:5173` | A frontend served from somewhere else, such as the dev server below. |
| `ALLOW_ANY_HOST_WITHOUT_SIGN_IN` | off | For a container published on `127.0.0.1` only, as in `compose.yml`. |

### Google sign-in

1. In Google Cloud, create an OAuth client of the "Web application" type.
   List the dashboard's `/auth/callback` as a redirect URI.
2. Give ryven the client id and secret, a `SESSION_SECRET`, your
   `ALLOWED_EMAILS`, and that `OAUTH_REDIRECT_URI`.
3. Build it with the same client:
   `zig build ryven -Dgoogle_client_id=<id>`, or the `GOOGLE_CLIENT_ID`
   build argument of the `Dockerfile`.

## Working on it

| Path | What |
|---|---|
| `src/`, `template.html`, `assets/` | the frontend, a vapor app |
| `backend/` | the server: the API for one Postgres, and with `-Dsite` the frontend too |
| `tests/browser/` | headless-Chrome tests of both together |

While working on the frontend, run the two halves apart, so a change to
the frontend needs no backend build. You need Node 18 or newer.

```sh
# the backend, on http://localhost:8080
cd backend
cp .env.example .env        # set DATABASE_URL
zig build run

# the frontend, on http://localhost:5173
zig build
node scripts/serve.mjs

# optional: sample crash reports for the errors page
cd backend && DATABASE_URL=postgres://... zig build seed-errors
```

Built this way, the frontend calls a backend at `http://localhost:8080`;
pass `-Dbackend_base_url=https://api.example.com` for another one, or
leave it empty for the same origin. `zig build ryven` builds it for the
same origin.

## Tests

```sh
# the backend's routes over a socket, against a real Postgres
cd backend && TEST_DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/ryven_test zig build test

# every page in headless Chrome, against the real backend (ports 8080 and 5173;
# SITE_PORT=5174 if something else has 5173)
zig build && (cd backend && zig build) && node tests/browser/pages.mjs

# the same against the one binary (port 8080)
zig build ryven && (cd backend && zig build) && RYVEN=zig-out/bin/ryven node tests/browser/pages.mjs
```

The backend's tests skip, and say so, when no database answers.

## License

MIT
