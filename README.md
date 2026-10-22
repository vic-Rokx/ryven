# Ryven

A self-hosted dashboard for your Postgres: a schema and table browser, a
table overview with sizes and counts, SQL with `EXPLAIN ANALYZE`, the
crashes your vapor app reports, and an HTTP request tool. You run it
beside your app, against your own database.

![The SQL editor, with a query's results](docs/sql-editor.png)

| Rows of any table | `EXPLAIN ANALYZE`, rolled back |
|---|---|
| ![The table browser](docs/database.png) | ![A query plan with timings](docs/explain.png) |

It is written in Zig on the [Senet](https://github.com/senet-toolbox)
stack:
- [vapor](https://github.com/senet-toolbox/vapor), the WebAssembly UI;
- [opaque](https://github.com/senet-toolbox/opaque), its components;
- [reverb](https://github.com/senet-toolbox/reverb), the HTTP server;
- [reverb-auth](https://github.com/senet-toolbox/reverb-auth), Google sign-in;
- [pg-orm](https://github.com/senet-toolbox/pg-orm), for its Postgres client;
- [reverb-errors](https://github.com/senet-toolbox/reverb-errors), the
  crash reports' tables.

| Path | What |
|---|---|
| `src/`, `template.html`, `assets/` | the frontend, a vapor app |
| `backend/` | the backend, a reverb server for one Postgres |
| `tests/browser/` | headless-Chrome tests of both together |

## Security, first

The dashboard runs whatever SQL it is sent, so it is as safe as the
backend's gate.

- **Sign-in.** With `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` and
  `SESSION_SECRET` set, every data route needs a session. Sessions go only
  to the Google accounts in `ALLOWED_EMAILS`, which is required. The list
  is checked again on every request.
- **Without sign-in**, the backend listens on loopback only, and refuses
  to start on any other host. On loopback, any web page you open can
  still send requests to it, so it also answers only requests whose
  `Origin` is the frontend's (`ALLOWED_ORIGIN`).
- **Use a role with only the rights the dashboard needs.**
  - `READ_ONLY=1` makes transactions read-only by default. That stops
    mistakes, but SQL can turn it back off.
  - A role that can only `SELECT` cannot be talked out of it.
- **Every statement has a timeout:** `STATEMENT_TIMEOUT_MS`, 30 s by
  default.
- **Nothing outlives a query.** Each one starts with `DISCARD ALL` on its
  pooled connection, so settings, temporary tables and roles set by one
  query never reach the next.
- **`EXPLAIN ANALYZE` runs the statement in a transaction that is rolled
  back**, so explaining a `DELETE` deletes nothing.

## Try it

```sh
docker compose up --build
open http://localhost:5173
```

This runs Postgres 17, the backend and the frontend. Both ports are
published on `127.0.0.1` only, and sign-in is off. To show your own
database instead, set `DATABASE_URL` on the `backend` service.

The errors page is empty until an app reports a crash. To see it with
sample reports: `docker compose exec backend ryven-seed-errors`.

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

## Run it from source

You need Zig 0.16 and Node 18 or newer. The backend also needs OpenSSL's
headers (`libssl-dev`).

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

The frontend is built for a backend at `http://localhost:8080`. Pass
`-Dbackend_base_url=https://api.example.com` for another one, or leave it
empty for the same origin.

## Configuration

The backend reads its environment, and a `.env` file in its working
directory. The real environment wins. `backend/.env.example` lists every
setting.

| Variable | Default | |
|---|---|---|
| `DATABASE_URL` | (required) | `postgres://user:pass@host:5432/db`. Add `?sslmode=require` for TLS. |
| `HOST`, `PORT` | `127.0.0.1`, `8080` | Any host other than loopback needs sign-in. |
| `ALLOWED_ORIGIN` | `http://localhost:5173` | The frontend's origin, exactly. |
| `POOL_SIZE` | `4` | Connections, and so the most queries at once. |
| `QUERY_QUEUE` | `32` | Queries that may wait for a connection. Past this, a query answers 503. |
| `STATEMENT_TIMEOUT_MS` | `30000` | |
| `READ_ONLY` | off | `1` makes transactions read-only by default. |
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` | | Your OAuth client. |
| `SESSION_SECRET` | | 32+ random bytes (`openssl rand -hex 32`). |
| `ALLOWED_EMAILS` | | Comma-separated. Required with sign-in. |
| `OAUTH_REDIRECT_URI` | `http://localhost:5173/auth/callback` | Must be listed on the OAuth client. |
| `SECURE_COOKIES`, `COOKIE_SAMESITE` | off, `lax` | Turn on `SECURE_COOKIES` behind HTTPS. `none` needs it. |
| `ALLOW_ANY_HOST_WITHOUT_SIGN_IN` | off | For a container published on `127.0.0.1` only, as in `compose.yml`. |

### Google sign-in

1. In Google Cloud, create an OAuth client of the "Web application" type.
   List your frontend's `/auth/callback` as a redirect URI.
2. Give the backend the client id and secret, a `SESSION_SECRET` and your
   `ALLOWED_EMAILS`.
3. Build the frontend with the same client:
   `zig build -Dgoogle_client_id=<id>`, or the `GOOGLE_CLIENT_ID` build
   argument of the `Dockerfile`.

## Tests

```sh
# the backend's routes over a socket, against a real Postgres
cd backend && TEST_DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/ryven_test zig build test

# every page in headless Chrome, against the real backend (ports 8080 and 5173)
zig build && (cd backend && zig build) && node tests/browser/pages.mjs
```

The backend's tests skip, and say so, when no database answers.

## License

MIT
