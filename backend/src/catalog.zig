//! The catalog queries behind the schema panel and the overview, both over
//! the `public` schema.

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
