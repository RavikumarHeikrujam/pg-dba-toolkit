-- =============================================================================
-- size_growth_tracker.sql — PostgreSQL Database Size Growth Report
-- Author : Ravikumar Heikrujam | PostgreSQL DBA
-- Version: 1.0
-- Usage  : psql -U postgres -d mydb -f size_growth_tracker.sql
--
-- What it does:
--   Section 1 — Current size of all databases
--   Section 2 — Largest tables (top 20) with index overhead
--   Section 3 — Largest indexes (top 20)
--   Section 4 — Table size growth signals (recent inserts/updates)
--   Section 5 — Tablespace usage
--   Section 6 — Toast table sizes (often overlooked)
--   Section 7 — Schema-level size summary
-- =============================================================================

\timing off
\pset border 2
\pset linestyle unicode
\pset null '(null)'

\echo ''
\echo '========================================================'
\echo '  PostgreSQL Size & Growth Report'
\echo '========================================================'


-- ------------------------------------------------------------
-- SECTION 1: All database sizes
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 1 ] All databases — current size'
\echo ''

SELECT
    datname                                         AS database,
    pg_size_pretty(pg_database_size(datname))       AS size,
    pg_database_size(datname)                       AS size_bytes,
    (SELECT count(*) FROM pg_stat_activity
     WHERE datname = d.datname)                     AS active_connections
FROM pg_database d
WHERE datname NOT IN ('template0', 'template1')
ORDER BY pg_database_size(datname) DESC;


-- ------------------------------------------------------------
-- SECTION 2: Top 20 largest tables (with indexes)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 2 ] Top 20 largest tables (table + indexes + toast)'
\echo ''

SELECT
    n.nspname                                       AS schema,
    c.relname                                       AS table_name,
    pg_size_pretty(pg_table_size(c.oid))            AS table_only,
    pg_size_pretty(pg_indexes_size(c.oid))          AS indexes,
    pg_size_pretty(pg_total_relation_size(c.oid))   AS total_size,
    pg_total_relation_size(c.oid)                   AS total_bytes,
    c.reltuples::bigint                             AS est_row_count
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind = 'r'
  AND n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
ORDER BY pg_total_relation_size(c.oid) DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 3: Top 20 largest indexes
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 3 ] Top 20 largest indexes'
\echo ''

SELECT
    n.nspname                                       AS schema,
    t.relname                                       AS table_name,
    ix.relname                                      AS index_name,
    pg_size_pretty(pg_relation_size(ix.oid))        AS index_size,
    pg_relation_size(ix.oid)                        AS size_bytes,
    idx.idx_scan                                    AS times_used,
    indisunique                                     AS is_unique,
    indisprimary                                    AS is_primary
FROM pg_class ix
JOIN pg_index ind   ON ind.indexrelid = ix.oid
JOIN pg_class t     ON t.oid = ind.indrelid
JOIN pg_namespace n ON n.oid = t.relnamespace
JOIN pg_stat_user_indexes idx ON idx.indexrelid = ix.oid
WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
ORDER BY pg_relation_size(ix.oid) DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 4: Growth signals (high write activity)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 4 ] High write activity (growth indicators)'
\echo ''

SELECT
    schemaname                                      AS schema,
    relname                                         AS table_name,
    n_tup_ins                                       AS inserts,
    n_tup_upd                                       AS updates,
    n_tup_del                                       AS deletes,
    n_tup_ins + n_tup_upd + n_tup_del              AS total_writes,
    n_live_tup                                      AS live_rows,
    pg_size_pretty(pg_total_relation_size(schemaname||'.'||relname))
                                                    AS current_size,
    (last_analyze::date)                            AS last_analyze
FROM pg_stat_user_tables
WHERE n_tup_ins + n_tup_upd + n_tup_del > 10000
ORDER BY n_tup_ins + n_tup_upd + n_tup_del DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 5: Tablespace usage
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 5 ] Tablespace sizes'
\echo ''

SELECT
    spcname                                         AS tablespace,
    pg_tablespace_location(oid)                     AS location,
    pg_size_pretty(pg_tablespace_size(oid))         AS size
FROM pg_tablespace
ORDER BY pg_tablespace_size(oid) DESC;


-- ------------------------------------------------------------
-- SECTION 6: TOAST table sizes
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 6 ] Top 10 TOAST tables (stores large text/json/bytea)'
\echo ''

SELECT
    n.nspname                                       AS schema,
    c.relname                                       AS main_table,
    pg_size_pretty(pg_relation_size(t.oid))         AS toast_size,
    pg_size_pretty(pg_relation_size(c.oid))         AS table_size
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN pg_class t     ON t.oid = c.reltoastrelid
WHERE c.relkind = 'r'
  AND c.reltoastrelid <> 0
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
ORDER BY pg_relation_size(t.oid) DESC
LIMIT 10;


-- ------------------------------------------------------------
-- SECTION 7: Schema-level size summary
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 7 ] Size by schema'
\echo ''

SELECT
    n.nspname                                       AS schema,
    count(c.oid)                                    AS table_count,
    pg_size_pretty(
        sum(pg_total_relation_size(c.oid))
    )                                               AS total_size,
    sum(pg_total_relation_size(c.oid))              AS total_bytes
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind = 'r'
  AND n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
GROUP BY n.nspname
ORDER BY sum(pg_total_relation_size(c.oid)) DESC;

\echo ''
\echo '========================================================'
\echo '  Report complete.'
\echo '========================================================'
