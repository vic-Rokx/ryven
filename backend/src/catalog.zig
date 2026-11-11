//! The catalog queries behind the schema panel and the table overview,
//! both over the `public` schema, and the statistics behind the overview
//! page, from Postgres's own `pg_stat_*` views.

/// `GET /sql_schemas`: every column of every table, in order.
pub const schemas =
    \\SELECT table_name, column_name, data_type, is_nullable, column_default
    \\FROM information_schema.columns
    \\WHERE table_schema = 'public'
    \\ORDER BY table_name, ordinal_position
;

/// `GET /dashboard/overview`: per table, its estimated rows, sizes, and
/// counts of columns, nullable columns, indexes and foreign keys; largest
/// first.
pub const overview =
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
/// Connections count this database's sessions, the dashboard's own
/// (`application_name = 'ryven'`) left out.
pub const stats_database =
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
    \\  extract(epoch FROM now() - d.stats_reset)::bigint AS seconds_since_stats_reset
    \\FROM pg_stat_database d,
    \\  (SELECT count(*) AS connections,
    \\          count(*) FILTER (WHERE state = 'active') AS active,
    \\          count(*) FILTER (WHERE state LIKE 'idle in transaction%') AS idle_in_transaction
    \\   FROM pg_stat_activity
    \\   WHERE datname = current_database() AND application_name <> 'ryven') a
    \\WHERE d.datname = current_database()
;

/// `GET /stats/activity`: the other sessions on this database, what each
/// is running and for how long; the longest first. A role without
/// `pg_read_all_stats` sees only its own sessions' queries.
pub const stats_activity =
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

/// `GET /stats/tables`: each user table's upkeep: rows live and dead,
/// sequential and index scans, and when it was last vacuumed and
/// analyzed, by hand or by autovacuum (seconds ago, null for never); the
/// largest first.
pub const stats_tables =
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
/// from `pg_stat_statements` (Postgres 13 and later). Without the
/// extension this answers Postgres's 42P01 (undefined table).
pub const stats_queries =
    \\SELECT
    \\  calls,
    \\  round(total_exec_time::numeric, 2)::float8 AS total_ms,
    \\  round(mean_exec_time::numeric, 2)::float8 AS mean_ms,
    \\  rows,
    \\  left(query, 500) AS query
    \\FROM pg_stat_statements
    \\WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
    \\ORDER BY total_exec_time DESC
    \\LIMIT 20
;
