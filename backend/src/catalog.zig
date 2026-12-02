//! The catalog queries behind the schema panel and the table overview,
//! both over the `public` schema, and the statistics behind the overview
//! page, from Postgres's own `pg_stat_*` views.

/// Leads every query the dashboard sends of its own, so pg_stat_statements
/// shows it with this comment and the statement lists can leave it out.
/// A statement keeps the text it was first seen with, so one counted
/// before this tag shows until the statistics are reset.
pub const tag = "/* ryven */ ";

/// The statements pg_stat_statements counted in this database, without
/// the dashboard's own (`tag`) and without the session settings and
/// transaction control every query brings (`SET`, `DISCARD`, `BEGIN`...).
const counted_statements =
    \\FROM pg_stat_statements
    \\WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
    \\  AND query NOT LIKE '/* ryven */%'
    \\  AND query !~* '^\s*(SET|RESET|SHOW|DISCARD|BEGIN|START|COMMIT|ROLLBACK|SAVEPOINT|RELEASE|DEALLOCATE|PREPARE TRANSACTION)\y'
;

/// `GET /sql_schemas`: every column of every table, in order, and whether
/// it is part of the table's primary key (the row editor finds a row by
/// all of them). An identity column's default reads `generated`.
pub const schemas = tag ++
    \\SELECT c.table_name, c.column_name, c.data_type, c.is_nullable,
    \\  coalesce(c.column_default, CASE WHEN c.is_identity = 'YES' THEN 'generated' END) AS column_default,
    \\  EXISTS (
    \\    SELECT 1 FROM information_schema.table_constraints tc
    \\    JOIN information_schema.key_column_usage k
    \\      ON k.constraint_schema = tc.constraint_schema AND k.constraint_name = tc.constraint_name
    \\    WHERE tc.constraint_type = 'PRIMARY KEY' AND tc.table_schema = c.table_schema
    \\      AND tc.table_name = c.table_name AND k.column_name = c.column_name
    \\  ) AS is_primary_key
    \\FROM information_schema.columns c
    \\WHERE c.table_schema = 'public'
    \\ORDER BY c.table_name, c.ordinal_position
;

/// `GET /dashboard/overview`: per table, its estimated rows, sizes, and
/// counts of columns, nullable columns, indexes and foreign keys; largest
/// first.
pub const overview = tag ++
    \\SELECT
    \\  t.table_name,
    \\  s.n_live_tup AS estimated_row_count,
    \\  pg_total_relation_size(s.relid) AS total_size,
    \\  pg_table_size(s.relid) AS table_size,
    \\  pg_indexes_size(s.relid) AS index_size,
    \\  t.column_count,
    \\  t.nullable_columns,
    \\  idx.index_count,
    \\  fk.fk_count
    \\FROM (
    \\  SELECT table_name,
    \\         count(*) AS column_count,
    \\         count(*) FILTER (WHERE is_nullable = 'YES') AS nullable_columns
    \\  FROM information_schema.columns
    \\  WHERE table_schema = 'public'
    \\  GROUP BY table_name
    \\) t
    \\LEFT JOIN pg_stat_user_tables s
    \\  ON s.schemaname = 'public' AND s.relname = t.table_name
    \\LEFT JOIN (
    \\  SELECT tablename, count(*) AS index_count
    \\  FROM pg_indexes
    \\  WHERE schemaname = 'public'
    \\  GROUP BY tablename
    \\) idx ON idx.tablename = t.table_name
    \\LEFT JOIN (
    \\  SELECT table_name, count(*) AS fk_count
    \\  FROM information_schema.table_constraints
    \\  WHERE constraint_type = 'FOREIGN KEY' AND table_schema = 'public'
    \\  GROUP BY table_name
    \\) fk ON fk.table_name = t.table_name
    \\ORDER BY s.n_live_tup DESC NULLS LAST, t.table_name
;

/// `GET /stats/database`: one row about the database and its server.
/// Times are ages in seconds, so the page needs no clock of its own.
/// The running totals (commits, rows, deadlocks...) count from
/// `seconds_since_stats_reset` ago, null when never reset. WAL archiving
/// is the nearest Postgres knows of a backup: whether it is on, and when
/// it last archived or failed.
/// Connections count this database's sessions, the dashboard's own
/// (`application_name = 'ryven'`) left out.
pub const stats_database = tag ++
    \\SELECT
    \\  current_database() AS database,
    \\  current_setting('server_version') AS version,
    \\  pg_database_size(current_database()) AS size_bytes,
    \\  extract(epoch FROM now() - pg_postmaster_start_time())::bigint AS uptime_seconds,
    \\  a.connections,
    \\  a.active,
    \\  a.idle_in_transaction,
    \\  current_setting('max_connections')::int AS max_connections,
    \\  round(d.blks_hit::numeric / nullif(d.blks_hit + d.blks_read, 0), 4)::float8 AS cache_hit_ratio,
    \\  d.xact_commit AS commits,
    \\  d.xact_rollback AS rollbacks,
    \\  d.deadlocks,
    \\  d.temp_bytes,
    \\  (SELECT count(*) FROM pg_locks l WHERE NOT l.granted) AS waiting_locks,
    \\  (SELECT count(*) FROM pg_stat_user_tables) AS tables,
    \\  extract(epoch FROM now() - d.stats_reset)::bigint AS seconds_since_stats_reset,
    \\  d.tup_returned AS rows_read,
    \\  d.tup_inserted + d.tup_updated + d.tup_deleted AS rows_written,
    \\  a.longest_transaction_seconds,
    \\  current_setting('archive_mode') AS archive_mode,
    \\  extract(epoch FROM now() - w.last_archived_time)::bigint AS seconds_since_archived,
    \\  w.failed_count AS archive_failures,
    \\  extract(epoch FROM now() - w.last_failed_time)::bigint AS seconds_since_archive_failure
    \\FROM pg_stat_database d, pg_stat_archiver w,
    \\  (SELECT count(*) AS connections,
    \\          count(*) FILTER (WHERE state = 'active') AS active,
    \\          count(*) FILTER (WHERE state LIKE 'idle in transaction%') AS idle_in_transaction,
    \\          extract(epoch FROM max(now() - xact_start))::bigint AS longest_transaction_seconds
    \\   FROM pg_stat_activity
    \\   WHERE datname = current_database() AND application_name <> 'ryven') a
    \\WHERE d.datname = current_database()
;

/// `GET /stats/activity`: the other sessions on this database, what each
/// is running and for how long; the longest first. A role without
/// `pg_read_all_stats` sees only its own sessions' queries.
pub const stats_activity = tag ++
    \\SELECT
    \\  pid,
    \\  usename AS user_name,
    \\  application_name,
    \\  client_addr::text AS client,
    \\  state,
    \\  wait_event_type,
    \\  wait_event,
    \\  round(extract(epoch FROM now() - coalesce(query_start, backend_start))::numeric, 3)::float8 AS seconds,
    \\  left(query, 500) AS query
    \\FROM pg_stat_activity
    \\WHERE datname = current_database() AND application_name <> 'ryven' AND backend_type = 'client backend'
    \\ORDER BY state = 'active' DESC, seconds DESC
    \\LIMIT 100
;

/// `GET /stats/sessions`: every other session on this database, with
/// what blocks it and how many it blocks. `blocked_by` is the pids that
/// hold what it waits for, comma-separated (empty when none), and
/// `waiting_for` what it waits on: a table, or a row another transaction
/// changed. The head of each lock chain first (it blocks, and waits on no
/// one), then the other blockers, the blocked, the busy, and the longest
/// transaction. Times are
/// seconds ago, null when there is none (no transaction open).
pub const sessions = tag ++
    \\WITH s AS (
    \\  SELECT a.*, pg_blocking_pids(a.pid) AS blockers
    \\  FROM pg_stat_activity a
    \\  WHERE a.datname = current_database() AND a.backend_type = 'client backend'
    \\)
    \\SELECT
    \\  s.pid,
    \\  s.usename AS user_name,
    \\  s.application_name,
    \\  s.client_addr::text AS client,
    \\  s.state,
    \\  s.wait_event_type,
    \\  s.wait_event,
    \\  extract(epoch FROM now() - s.state_change)::bigint AS seconds_in_state,
    \\  extract(epoch FROM now() - s.xact_start)::bigint AS transaction_seconds,
    \\  extract(epoch FROM now() - s.backend_start)::bigint AS connected_seconds,
    \\  array_to_string(s.blockers, ',') AS blocked_by,
    \\  (SELECT count(*) FROM s b WHERE s.pid = ANY (b.blockers)) AS blocking,
    \\  (SELECT string_agg(DISTINCT CASE
    \\     WHEN l.locktype = 'relation' THEN l.relation::regclass::text
    \\     WHEN l.locktype = 'tuple' THEN 'a row of ' || l.relation::regclass::text
    \\     WHEN l.locktype = 'transactionid' THEN 'rows another transaction changed'
    \\     ELSE l.locktype END, ', ')
    \\   FROM pg_locks l WHERE l.pid = s.pid AND NOT l.granted) AS waiting_for,
    \\  left(s.query, 2000) AS query
    \\FROM s
    \\WHERE s.application_name <> 'ryven'
    \\ORDER BY (cardinality(s.blockers) = 0 AND EXISTS (SELECT 1 FROM s b WHERE s.pid = ANY (b.blockers))) DESC,
    \\  blocking DESC, cardinality(s.blockers) DESC, s.state = 'active' DESC,
    \\  s.state LIKE 'idle in transaction%' DESC, s.xact_start NULLS LAST, s.pid
    \\LIMIT 500
;

/// `GET /stats/progress`: the maintenance running now, from Postgres's
/// `pg_stat_progress_*` views (14 and later): VACUUM (autovacuum's too),
/// ANALYZE, CREATE INDEX and REINDEX, CLUSTER and VACUUM FULL, and COPY on
/// this database, and base backups of the server. Each has its phase, and
/// how far it is as `done` of `total` (null when Postgres cannot know, a
/// COPY from a client) in `unit`: blocks, rows or bytes. The longest
/// running first.
pub const progress = tag ++
    \\WITH here AS (SELECT oid FROM pg_database WHERE datname = current_database()),
    \\p AS (
    \\  SELECT pid, relid, 'VACUUM' AS command, phase,
    \\    CASE WHEN phase = 'vacuuming heap' THEN heap_blks_vacuumed ELSE heap_blks_scanned END AS done,
    \\    heap_blks_total AS total, 'blocks' AS unit
    \\  FROM pg_stat_progress_vacuum WHERE datid = (SELECT oid FROM here)
    \\  UNION ALL
    \\  SELECT pid, relid, 'ANALYZE', phase, sample_blks_scanned, sample_blks_total, 'blocks'
    \\  FROM pg_stat_progress_analyze WHERE datid = (SELECT oid FROM here)
    \\  UNION ALL
    \\  SELECT pid, relid, command, phase,
    \\    CASE WHEN blocks_total > 0 THEN blocks_done ELSE tuples_done END,
    \\    CASE WHEN blocks_total > 0 THEN blocks_total ELSE tuples_total END,
    \\    CASE WHEN blocks_total > 0 THEN 'blocks' ELSE 'rows' END
    \\  FROM pg_stat_progress_create_index WHERE datid = (SELECT oid FROM here)
    \\  UNION ALL
    \\  SELECT pid, relid, command, phase, heap_blks_scanned, heap_blks_total, 'blocks'
    \\  FROM pg_stat_progress_cluster WHERE datid = (SELECT oid FROM here)
    \\  UNION ALL
    \\  SELECT pid, relid, command, lower(type), bytes_processed, bytes_total, 'bytes'
    \\  FROM pg_stat_progress_copy WHERE datid = (SELECT oid FROM here)
    \\  UNION ALL
    \\  SELECT pid, 0, 'BASE BACKUP', phase, backup_streamed, backup_total, 'bytes'
    \\  FROM pg_stat_progress_basebackup
    \\)
    \\SELECT p.pid, p.command,
    \\  CASE WHEN p.relid <> 0 THEN p.relid::regclass::text END AS relation,
    \\  p.phase, p.done, nullif(p.total, 0) AS total, p.unit,
    \\  coalesce(a.backend_type = 'autovacuum worker', false) AS automatic,
    \\  a.usename AS user_name,
    \\  extract(epoch FROM now() - coalesce(a.query_start, a.backend_start))::bigint AS seconds,
    \\  left(a.query, 500) AS query
    \\FROM p LEFT JOIN pg_stat_activity a ON a.pid = p.pid
    \\ORDER BY seconds DESC NULLS LAST, p.pid
;

/// `POST /stats/sessions/:pid/cancel` and `/terminate`: signals `pid` when
/// it is another session on this database (not the dashboard's own), and
/// answers one row, `signalled`, or none when there is no such session.
/// A format string: the pid is its `{d}`.
pub fn signalSession(comptime function: []const u8) []const u8 {
    return tag ++ "SELECT " ++ function ++ "(pid) AS signalled FROM pg_stat_activity " ++
        "WHERE pid = {d} AND datname = current_database() AND application_name <> 'ryven' AND backend_type = 'client backend'";
}

/// `GET /stats/extensions`: every extension this server has, installed
/// first: its versions (the newest available, and the one installed), the
/// schema it is in, whether making it needs a superuser or is trusted (a
/// role with CREATE on the database may make it), what it needs and what
/// needs it, and whether the role the dashboard connects as may make it or
/// drop it.
pub const extensions = tag ++
    \\SELECT a.name, a.default_version, e.extversion AS installed_version,
    \\  e.extname IS NOT NULL AS installed,
    \\  n.nspname AS schema,
    \\  coalesce(v.superuser, true) AS needs_superuser,
    \\  coalesce(v.trusted, false) AS trusted,
    \\  coalesce(array_to_string(v.requires, ', '), '') AS requires,
    \\  coalesce((SELECT string_agg(o.extname, ', ' ORDER BY o.extname) FROM pg_extension o
    \\    JOIN pg_depend d ON d.objid = o.oid AND d.classid = 'pg_extension'::regclass AND d.refclassid = 'pg_extension'::regclass
    \\    WHERE d.refobjid = e.oid), '') AS required_by,
    \\  coalesce(a.comment, '') AS comment,
    \\  (SELECT rolsuper FROM pg_roles WHERE rolname = current_user)
    \\    OR (coalesce(v.trusted, false) AND has_database_privilege(current_database(), 'CREATE')) AS can_create,
    \\  e.extname IS NOT NULL AND pg_has_role(e.extowner, 'USAGE') AS can_drop
    \\FROM pg_available_extensions a
    \\LEFT JOIN pg_extension e ON e.extname = a.name
    \\LEFT JOIN pg_namespace n ON n.oid = e.extnamespace
    \\LEFT JOIN pg_available_extension_versions v ON v.name = a.name AND v.version = a.default_version
    \\ORDER BY e.extname IS NULL, a.name
;

/// `GET /stats/wal`: where this server's write-ahead log goes. Whether it
/// is a replica, its WAL settings, the archiver's counts and when it last
/// archived and failed, the WAL on disk, and on a replica, the primary it
/// streams from and how far its replay is behind. One row.
///
/// Listing the WAL directory takes `pg_monitor`, and Postgres checks a
/// function's privilege when it plans the query, so the listing runs
/// through `query_to_xml` only for a role that has it; for one without,
/// `wal_bytes` is null and `can_monitor` false. `archive_command` is null
/// where Postgres hides it from this role.
pub const wal = tag ++
    \\SELECT
    \\  pg_is_in_recovery() AS in_recovery,
    \\  current_setting('wal_level') AS wal_level,
    \\  current_setting('archive_mode') AS archive_mode,
    \\  (SELECT nullif(setting, '') FROM pg_settings WHERE name = 'archive_command') AS archive_command,
    \\  (SELECT nullif(setting, '') FROM pg_settings WHERE name = 'archive_library') AS archive_library,
    \\  current_setting('archive_timeout') AS archive_timeout,
    \\  current_setting('max_wal_senders')::int AS max_wal_senders,
    \\  current_setting('max_slot_wal_keep_size') AS max_slot_wal_keep_size,
    \\  a.archived_count,
    \\  a.last_archived_wal,
    \\  extract(epoch FROM now() - a.last_archived_time)::bigint AS seconds_since_archived,
    \\  a.failed_count,
    \\  a.last_failed_wal,
    \\  extract(epoch FROM now() - a.last_failed_time)::bigint AS seconds_since_failure,
    \\  extract(epoch FROM now() - a.stats_reset)::bigint AS seconds_since_reset,
    \\  pg_has_role('pg_monitor', 'MEMBER') AS can_monitor,
    \\  w.wal_bytes,
    \\  w.wal_files,
    \\  (SELECT status FROM pg_stat_wal_receiver) AS receiver_status,
    \\  (SELECT sender_host FROM pg_stat_wal_receiver) AS primary_host,
    \\  (SELECT slot_name FROM pg_stat_wal_receiver)::text AS primary_slot,
    \\  CASE WHEN pg_is_in_recovery() THEN pg_wal_lsn_diff(pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn()) END::bigint AS replay_behind_bytes,
    \\  CASE WHEN pg_is_in_recovery() THEN extract(epoch FROM now() - pg_last_xact_replay_timestamp()) END::bigint AS seconds_since_replay
    \\FROM pg_stat_archiver a,
    \\  LATERAL (
    \\    SELECT (xpath('/row/b/text()', x))[1]::text::bigint AS wal_bytes,
    \\           (xpath('/row/n/text()', x))[1]::text::bigint AS wal_files
    \\    FROM (SELECT CASE WHEN pg_has_role('pg_monitor', 'MEMBER')
    \\      THEN query_to_xml('SELECT sum(size) AS b, count(*) AS n FROM pg_ls_waldir()', false, true, '') END AS x) q
    \\  ) w
;

/// `GET /stats/replicas`: the servers streaming this one's WAL, from
/// `pg_stat_replication`: each one's name, address, state, whether it is
/// synchronous, and how far behind its replay is, in bytes and time. A
/// role without `pg_monitor` (or `pg_read_all_stats`) sees only the names;
/// the rest is null.
pub const replicas = tag ++
    \\SELECT
    \\  r.application_name::text AS name,
    \\  host(r.client_addr) AS address,
    \\  r.usename::text AS role,
    \\  r.state,
    \\  r.sync_state,
    \\  pg_wal_lsn_diff(CASE WHEN pg_is_in_recovery() THEN pg_last_wal_replay_lsn() ELSE pg_current_wal_lsn() END, r.replay_lsn)::bigint AS behind_bytes,
    \\  extract(epoch FROM r.replay_lag)::float8 AS replay_lag_seconds,
    \\  extract(epoch FROM now() - r.reply_time)::bigint AS seconds_since_reply
    \\FROM pg_stat_replication r
    \\ORDER BY r.application_name, r.client_addr
    \\LIMIT 100
;

/// `GET /stats/slots`: the replication slots, from `pg_replication_slots`.
/// Each keeps the WAL its consumer has not had yet; `retained_bytes` is how
/// much, and `wal_status` whether it is still within bounds (`lost` once
/// Postgres gave up on it). The most held first.
pub const slots = tag ++
    \\SELECT
    \\  s.slot_name::text AS name,
    \\  s.slot_type AS type,
    \\  s.plugin::text AS plugin,
    \\  s.database::text AS database,
    \\  s.active,
    \\  s.temporary,
    \\  s.wal_status,
    \\  pg_wal_lsn_diff(CASE WHEN pg_is_in_recovery() THEN pg_last_wal_receive_lsn() ELSE pg_current_wal_lsn() END, s.restart_lsn)::bigint AS retained_bytes,
    \\  s.safe_wal_size AS safe_bytes
    \\FROM pg_replication_slots s
    \\ORDER BY retained_bytes DESC NULLS LAST, s.slot_name
    \\LIMIT 100
;

/// `GET /stats/roles`: each role (Postgres's own `pg_*` left out), what it
/// may do, which roles it is in, its sessions now, and how many of this
/// database's `public` tables it can read, write and owns, of how many.
/// The role the dashboard connects as is `is_current`; logins first.
pub const roles = tag ++
    \\WITH t AS (
    \\  SELECT c.oid, c.relowner FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    \\  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    \\)
    \\SELECT
    \\  r.rolname::text AS name,
    \\  r.rolname = current_user AS is_current,
    \\  r.rolcanlogin AS can_login,
    \\  r.rolsuper AS superuser,
    \\  r.rolcreatedb AS create_db,
    \\  r.rolcreaterole AS create_role,
    \\  r.rolreplication AS replication,
    \\  r.rolbypassrls AS bypass_rls,
    \\  r.rolconnlimit AS connection_limit,
    \\  r.rolvaliduntil::text AS valid_until,
    \\  has_database_privilege(r.oid, current_database(), 'CONNECT') AS can_connect,
    \\  (SELECT string_agg(g.rolname, ', ' ORDER BY g.rolname) FROM pg_auth_members m JOIN pg_roles g ON g.oid = m.roleid
    \\   WHERE m.member = r.oid) AS member_of,
    \\  (SELECT count(*) FROM pg_stat_activity a WHERE a.usename = r.rolname AND a.datname = current_database()) AS sessions,
    \\  (SELECT count(*) FROM t) AS tables,
    \\  (SELECT count(*) FROM t WHERE has_table_privilege(r.oid, t.oid, 'SELECT')) AS tables_read,
    \\  (SELECT count(*) FROM t WHERE has_table_privilege(r.oid, t.oid, 'INSERT, UPDATE, DELETE')) AS tables_written,
    \\  (SELECT count(*) FROM t WHERE t.relowner = r.oid) AS tables_owned,
    \\  current_database()::text AS database
    \\FROM pg_roles r
    \\WHERE r.rolname !~ '^pg_'
    \\ORDER BY r.rolcanlogin DESC, r.rolsuper DESC, r.rolname
    \\LIMIT 500
;

/// `GET /stats/tables`: each user table's upkeep: rows live and dead,
/// sequential and index scans, and when it was last vacuumed and
/// analyzed, by hand or by autovacuum (seconds ago, null for never); the
/// largest first.
pub const stats_tables = tag ++
    \\SELECT
    \\  schemaname AS schema,
    \\  relname AS table_name,
    \\  n_live_tup AS live_rows,
    \\  n_dead_tup AS dead_rows,
    \\  seq_scan,
    \\  idx_scan,
    \\  pg_total_relation_size(relid) AS total_size,
    \\  extract(epoch FROM now() - greatest(last_vacuum, last_autovacuum))::bigint AS seconds_since_vacuum,
    \\  extract(epoch FROM now() - greatest(last_analyze, last_autoanalyze))::bigint AS seconds_since_analyze
    \\FROM pg_stat_user_tables
    \\ORDER BY pg_total_relation_size(relid) DESC, relname
    \\LIMIT 100
;

/// `GET /stats/queries`: the statements that took the most time in all,
/// each with its share of all of it, from `pg_stat_statements` (Postgres 13 and later). Without the
/// extension this answers Postgres's 42P01 (undefined table).
pub const stats_queries = tag ++
    \\SELECT
    \\  calls,
    \\  round(total_exec_time::numeric, 2)::float8 AS total_ms,
    \\  round(mean_exec_time::numeric, 2)::float8 AS mean_ms,
    \\  rows,
    \\  round((100 * total_exec_time / nullif(sum(total_exec_time) OVER (), 0))::numeric, 1)::float8 AS percent_of_time,
    \\  (shared_blks_hit + shared_blks_read) * current_setting('block_size')::bigint / nullif(calls, 0) AS bytes_per_call,
    \\  current_setting('server_version_num')::int AS server_version_num,
    \\  left(query, 500) AS query
    \\
++ counted_statements ++
    \\
    \\ORDER BY total_exec_time DESC
    \\LIMIT 20
;

/// `GET /stats/advisors`: what is worth fixing, from the catalogs and
/// statistics alone (no extension, nothing written). One row per finding:
/// its level (`critical`, `warning` or `info`), the check, a title, the
/// object, a sentence on why, and, where there is one, the SQL that fixes
/// it, for the user to read and run in the editor. The most urgent first.
pub const advisors = tag ++
    \\WITH findings AS (
    \\  -- An index of 1 MB or more that nothing has read in the day or more the
    \\  -- statistics cover: every write pays for it.
    \\  SELECT 'warning' AS level, 'unused_index' AS check_name, 'Unused index' AS title,
    \\    format('%I.%I', s.schemaname, s.indexrelname) AS object,
    \\    format('Not read once in the %s days the statistics cover; %s on disk, kept up on every write to %I.',
    \\      extract(day FROM now() - st.since)::int, pg_size_pretty(pg_relation_size(s.indexrelid)), s.relname) AS detail,
    \\    format('DROP INDEX CONCURRENTLY %I.%I;', s.schemaname, s.indexrelname) AS fix
    \\  FROM pg_stat_user_indexes s
    \\  JOIN pg_index i ON i.indexrelid = s.indexrelid
    \\  CROSS JOIN (SELECT coalesce(stats_reset, pg_postmaster_start_time()) AS since
    \\              FROM pg_stat_database WHERE datname = current_database()) st
    \\  WHERE s.idx_scan = 0 AND NOT i.indisunique AND NOT i.indisprimary
    \\    AND NOT EXISTS (SELECT 1 FROM pg_constraint con WHERE con.conindid = s.indexrelid)
    \\    AND pg_relation_size(s.indexrelid) >= 1024 * 1024
    \\    AND now() - st.since >= interval '1 day'
    \\  UNION ALL
    \\  -- Two indexes over the same columns, expressions and predicate.
    \\  SELECT 'warning', 'duplicate_index', 'Duplicate index',
    \\    format('%I.%I', n.nspname, ci.relname),
    \\    format('Indexes the same as %s on %I; one of them is enough.', d.first, ct.relname),
    \\    format('DROP INDEX CONCURRENTLY %I.%I;', n.nspname, ci.relname)
    \\  FROM (
    \\    SELECT i.indexrelid, i.indrelid,
    \\      first_value(i.indexrelid::regclass::text) OVER w AS first,
    \\      row_number() OVER w AS nth
    \\    FROM pg_index i
    \\    JOIN pg_class c ON c.oid = i.indrelid
    \\    JOIN pg_namespace n ON n.oid = c.relnamespace
    \\    WHERE n.nspname NOT IN ('pg_catalog', 'information_schema') AND n.nspname NOT LIKE 'pg_toast%'
    \\    WINDOW w AS (PARTITION BY i.indrelid, i.indkey::text, i.indclass::text, coalesce(i.indexprs::text, ''), coalesce(i.indpred::text, '')
    \\                 ORDER BY i.indisprimary DESC, i.indisunique DESC, i.indexrelid)
    \\  ) d
    \\  JOIN pg_class ci ON ci.oid = d.indexrelid
    \\  JOIN pg_class ct ON ct.oid = d.indrelid
    \\  JOIN pg_namespace n ON n.oid = ci.relnamespace
    \\  JOIN pg_index i ON i.indexrelid = d.indexrelid
    \\  WHERE d.nth > 1 AND NOT i.indisprimary
    \\  UNION ALL
    \\  -- A foreign key whose columns lead no index: deleting a referenced row scans this table.
    \\  SELECT 'warning', 'unindexed_foreign_key', 'Foreign key without an index',
    \\    format('%I.%I', n.nspname, c.relname),
    \\    format('%s (%s) has no index; a delete or key change in %s scans all of %I.', con.conname, cols.list, con.confrelid::regclass, c.relname),
    \\    format('CREATE INDEX CONCURRENTLY ON %I.%I (%s);', n.nspname, c.relname, cols.list)
    \\  FROM pg_constraint con
    \\  JOIN pg_class c ON c.oid = con.conrelid
    \\  JOIN pg_namespace n ON n.oid = c.relnamespace
    \\  CROSS JOIN LATERAL (
    \\    SELECT string_agg(quote_ident(a.attname), ', ' ORDER BY k.ord) AS list
    \\    FROM unnest(con.conkey) WITH ORDINALITY k(attnum, ord)
    \\    JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = k.attnum
    \\  ) cols
    \\  WHERE con.contype = 'f'
    \\    AND n.nspname NOT IN ('pg_catalog', 'information_schema')
    \\    AND NOT EXISTS (
    \\      SELECT 1 FROM pg_index i
    \\      WHERE i.indrelid = con.conrelid
    \\        AND (i.indkey::int2[])[0:cardinality(con.conkey) - 1] @> con.conkey
    \\    )
    \\  UNION ALL
    \\  -- A table with no primary key: rows can't be told apart, and logical replication refuses its updates.
    \\  SELECT 'info', 'no_primary_key', 'Table without a primary key',
    \\    format('%I.%I', s.schemaname, s.relname),
    \\    'Rows cannot be told apart for editing, and logical replication cannot send its updates or deletes.',
    \\    NULL
    \\  FROM pg_stat_user_tables s
    \\  WHERE NOT EXISTS (SELECT 1 FROM pg_constraint con WHERE con.conrelid = s.relid AND con.contype = 'p')
    \\  UNION ALL
    \\  -- A large table read mostly by sequential scans.
    \\  SELECT 'info', 'sequential_scans', 'Read mostly by full scans',
    \\    format('%I.%I', s.schemaname, s.relname),
    \\    format('%s sequential scans and %s index scans over %s rows; a query on it may want an index. The Queries on the overview show which.', s.seq_scan, coalesce(s.idx_scan, 0), s.n_live_tup),
    \\    NULL
    \\  FROM pg_stat_user_tables s
    \\  WHERE s.n_live_tup >= 10000 AND s.seq_scan >= 100 AND s.seq_scan > 10 * coalesce(s.idx_scan, 0)
    \\  UNION ALL
    \\  -- Dead rows waiting for a vacuum.
    \\  SELECT 'warning', 'dead_rows', 'Dead rows piling up',
    \\    format('%I.%I', s.schemaname, s.relname),
    \\    format('%s dead rows beside %s live; last vacuumed %s.', s.n_dead_tup, s.n_live_tup,
    \\      coalesce(to_char(greatest(s.last_vacuum, s.last_autovacuum), 'YYYY-MM-DD HH24:MI'), 'never')),
    \\    format('VACUUM (ANALYZE) %I.%I;', s.schemaname, s.relname)
    \\  FROM pg_stat_user_tables s
    \\  WHERE s.n_dead_tup >= 1000 AND s.n_dead_tup > 0.2 * s.n_live_tup
    \\  UNION ALL
    \\  -- Never analyzed: the planner guesses its sizes.
    \\  SELECT 'info', 'never_analyzed', 'Never analyzed',
    \\    format('%I.%I', s.schemaname, s.relname),
    \\    format('The planner has no statistics for its %s rows, so it guesses.', s.n_live_tup),
    \\    format('ANALYZE %I.%I;', s.schemaname, s.relname)
    \\  FROM pg_stat_user_tables s
    \\  WHERE s.last_analyze IS NULL AND s.last_autoanalyze IS NULL AND s.n_live_tup >= 1000
    \\  UNION ALL
    \\  -- A sequence past three quarters of its range: inserts fail when it runs out.
    \\  SELECT CASE WHEN q.last_value::numeric / q.max_value >= 0.9 THEN 'critical' ELSE 'warning' END,
    \\    'sequence_running_out', 'Sequence running out',
    \\    format('%I.%I', q.schemaname, q.sequencename),
    \\    format('At %s of %s (%s%%); inserts fail when it runs out.', q.last_value, q.max_value, round(100 * q.last_value::numeric / q.max_value, 1)),
    \\    format('ALTER SEQUENCE %I.%I AS bigint;  -- and the column it fills: ALTER TABLE … ALTER COLUMN … TYPE bigint;', q.schemaname, q.sequencename)
    \\  FROM pg_sequences q
    \\  WHERE q.last_value IS NOT NULL AND q.last_value::numeric / q.max_value >= 0.75
    \\  UNION ALL
    \\  -- A session that opened a transaction and went quiet: it holds its locks and stops vacuum.
    \\  SELECT 'warning', 'idle_in_transaction', 'Idle in a transaction',
    \\    format('pid %s', a.pid),
    \\    format('%s from %s, idle in a transaction for %s; it holds its locks and keeps vacuum from cleaning up.',
    \\      coalesce(nullif(a.usename, ''), '?'), coalesce(nullif(a.application_name, ''), a.client_addr::text, 'a local client'),
    \\      date_trunc('second', now() - a.state_change)),
    \\    format('SELECT pg_terminate_backend(%s);', a.pid)
    \\  FROM pg_stat_activity a
    \\  WHERE a.datname = current_database() AND a.state LIKE 'idle in transaction%'
    \\    AND now() - a.state_change > interval '5 minutes'
    \\  UNION ALL
    \\  -- Transaction IDs used up since the last freeze: at two billion Postgres stops taking writes.
    \\  SELECT CASE WHEN age(d.datfrozenxid) >= 1500000000 THEN 'critical' ELSE 'warning' END,
    \\    'transaction_id_age', 'Transaction IDs ageing',
    \\    d.datname,
    \\    format('%s transactions since the oldest freeze; Postgres stops taking writes near 2 billion.', age(d.datfrozenxid)),
    \\    'VACUUM (FREEZE);'
    \\  FROM pg_database d
    \\  WHERE d.datname = current_database() AND age(d.datfrozenxid) >= 500000000
    \\  UNION ALL
    \\  -- No pg_stat_statements: the overview cannot show the slowest statements.
    \\  SELECT 'info', 'no_pg_stat_statements', 'pg_stat_statements is not installed',
    \\    current_database(),
    \\    'Without it the overview cannot show which statements take the time. It needs shared_preload_libraries = ''pg_stat_statements'' and a restart first.',
    \\    'CREATE EXTENSION pg_stat_statements;'
    \\  WHERE NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_stat_statements')
    \\  UNION ALL
    \\  -- The dashboard connects as a superuser: anything typed in the editor runs with every right.
    \\  SELECT 'info', 'superuser', 'Connected as a superuser',
    \\    current_user::text,
    \\    'Every statement from the SQL editor runs with every right. A role of its own, with only what you need (or READ_ONLY=1), is safer.',
    \\    NULL
    \\  FROM pg_roles r
    \\  WHERE r.rolname = current_user AND r.rolsuper
    \\)
    \\SELECT level, check_name AS "check", title, object, detail, fix
    \\FROM findings
    \\ORDER BY CASE level WHEN 'critical' THEN 0 WHEN 'warning' THEN 1 ELSE 2 END, check_name, object
    \\LIMIT 200
;

/// `GET /stats/statements?order=`: the 100 statements first by `order`
/// (`total`, the default, `mean`, `calls` or `rows`), each with its time
/// (total, mean, slowest, spread), rows, share of all the statements'
/// time, cache hits and spill to disk; from pg_stat_statements, as
/// `counted_statements`. The server's version number is on every row: a
/// statement with `$1` can be explained without values from 16 on
/// (`EXPLAIN (GENERIC_PLAN)`). Without the extension this answers 42P01.
fn statements(comptime order: []const u8) []const u8 {
    return tag ++
        \\SELECT
        \\  queryid::text AS id,
        \\  calls,
        \\  round(total_exec_time::numeric, 2)::float8 AS total_ms,
        \\  round(mean_exec_time::numeric, 3)::float8 AS mean_ms,
        \\  round(max_exec_time::numeric, 2)::float8 AS max_ms,
        \\  round(stddev_exec_time::numeric, 2)::float8 AS stddev_ms,
        \\  rows,
        \\  round((100 * total_exec_time / nullif(sum(total_exec_time) OVER (), 0))::numeric, 1)::float8 AS percent_of_time,
        \\  round(shared_blks_hit::numeric / nullif(shared_blks_hit + shared_blks_read, 0), 4)::float8 AS cache_hit_ratio,
        \\  temp_blks_written * current_setting('block_size')::bigint AS temp_bytes,
        \\  (shared_blks_hit + shared_blks_read) * current_setting('block_size')::bigint / nullif(calls, 0) AS bytes_per_call,
        \\  current_setting('server_version_num')::int AS server_version_num,
        \\  query
        \\
    ++ counted_statements ++
        \\
        \\ORDER BY
    ++ " " ++ order ++
        \\ DESC
        \\LIMIT 100
    ;
}

/// `statements`, for each `?order=`.
pub const Order = enum { total, mean, calls, rows };
pub fn statementsBy(order: Order) []const u8 {
    return switch (order) {
        .total => comptime statements("total_exec_time"),
        .mean => comptime statements("mean_exec_time"),
        .calls => comptime statements("calls"),
        .rows => comptime statements("rows"),
    };
}
