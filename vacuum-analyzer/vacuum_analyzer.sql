-- =============================================================================
-- vacuum_analyzer.sql — PostgreSQL Autovacuum Health Analyzer
-- Author : Ravi | PostgreSQL DBA
-- Version: 1.0
-- Usage  : psql -U postgres -d mydb -f vacuum_analyzer.sql
--          psql -U postgres -d mydb -f vacuum_analyzer.sql > report.txt
--
-- What it does:
--   Section 1 — Tables urgently needing manual VACUUM (bloat risk)
--   Section 2 — Tables with autovacuum disabled (dangerous oversight)
--   Section 3 — Autovacuum worker activity (is it running right now?)
--   Section 4 — Tables nearing transaction ID wraparound (critical!)
--   Section 5 — Last vacuum/analyze timestamps per table
--   Section 6 — Dead tuple hotspots (top 20 by dead_tup count)
--   Section 7 — Server-wide autovacuum configuration summary
-- =============================================================================

\timing off
\pset border 2
\pset linestyle unicode
\pset null '(null)'

\echo ''
\echo '========================================================'
\echo '  PostgreSQL Autovacuum Health Report'
\echo '  Run on: ' :DBNAME ' at ' `date`
\echo '========================================================'


-- ------------------------------------------------------------
-- SECTION 1: Tables urgently needing VACUUM (high dead tuples)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 1 ] Tables with HIGH dead tuple count (vacuum overdue)'
\echo ''

SELECT
    schemaname                              AS schema,
    relname                                 AS table_name,
    n_live_tup                              AS live_rows,
    n_dead_tup                              AS dead_rows,
    ROUND(
        100.0 * n_dead_tup
        / NULLIF(n_live_tup + n_dead_tup, 0), 2
    )                                       AS dead_pct,
    last_vacuum::date                       AS last_vacuum,
    last_autovacuum::date                   AS last_autovacuum,
    CASE
        WHEN n_dead_tup > 1000000 THEN '!! CRITICAL — vacuum now'
        WHEN n_dead_tup > 100000  THEN '!  WARNING  — schedule vacuum'
        ELSE                           'OK'
    END                                     AS action
FROM pg_stat_user_tables
WHERE n_dead_tup > 1000
ORDER BY n_dead_tup DESC
LIMIT 25;


-- ------------------------------------------------------------
-- SECTION 2: Tables with autovacuum explicitly DISABLED
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 2 ] Tables with autovacuum disabled (risk: bloat + wraparound)'
\echo ''

SELECT
    n.nspname                               AS schema,
    c.relname                               AS table_name,
    pg_size_pretty(pg_total_relation_size(c.oid))  AS total_size,
    s.n_dead_tup                            AS dead_rows,
    s.last_autovacuum::date                 AS last_autovacuum
FROM pg_class c
JOIN pg_namespace n         ON n.oid = c.relnamespace
JOIN pg_stat_user_tables s  ON s.relid = c.oid
WHERE c.reloptions::text LIKE '%autovacuum_enabled=false%'
  AND c.relkind = 'r'
ORDER BY pg_total_relation_size(c.oid) DESC;


-- ------------------------------------------------------------
-- SECTION 3: Currently running autovacuum workers
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 3 ] Active autovacuum workers right now'
\echo ''

SELECT
    pid,
    now() - pg_stat_activity.query_start   AS duration,
    query,
    state
FROM pg_stat_activity
WHERE query LIKE 'autovacuum:%'
ORDER BY duration DESC;


-- ------------------------------------------------------------
-- SECTION 4: Transaction ID wraparound risk
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 4 ] Transaction ID wraparound risk (top 20 — critical if > 1.5B)'
\echo ''

SELECT
    n.nspname                               AS schema,
    c.relname                               AS table_name,
    c.relfrozenxid                          AS frozen_xid,
    age(c.relfrozenxid)                     AS xid_age,
    pg_size_pretty(pg_total_relation_size(c.oid))  AS table_size,
    CASE
        WHEN age(c.relfrozenxid) > 1500000000 THEN '!! CRITICAL — emergency vacuum'
        WHEN age(c.relfrozenxid) > 1000000000 THEN '!  WARNING  — vacuum soon'
        WHEN age(c.relfrozenxid) > 500000000  THEN '   MONITOR  — watch this'
        ELSE                                       '   OK'
    END                                     AS risk_level
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind IN ('r', 't')
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
ORDER BY age(c.relfrozenxid) DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 5: Last vacuum / analyze per table
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 5 ] Last vacuum and analyze timestamps (tables not touched in 7+ days)'
\echo ''

SELECT
    schemaname                              AS schema,
    relname                                 AS table_name,
    last_vacuum::date                       AS last_manual_vacuum,
    last_autovacuum::date                   AS last_auto_vacuum,
    last_analyze::date                      AS last_manual_analyze,
    last_autoanalyze::date                  AS last_auto_analyze,
    vacuum_count,
    autovacuum_count,
    n_live_tup                              AS live_rows
FROM pg_stat_user_tables
WHERE
    (last_autovacuum < now() - interval '7 days' OR last_autovacuum IS NULL)
  AND n_live_tup > 10000
ORDER BY last_autovacuum ASC NULLS FIRST
LIMIT 30;


-- ------------------------------------------------------------
-- SECTION 6: Dead tuple hotspots
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 6 ] Top 20 tables by dead tuple count'
\echo ''

SELECT
    schemaname                              AS schema,
    relname                                 AS table_name,
    n_live_tup                              AS live_rows,
    n_dead_tup                              AS dead_rows,
    ROUND(100.0 * n_dead_tup / NULLIF(n_live_tup + n_dead_tup, 0), 2)
                                            AS dead_pct,
    pg_size_pretty(pg_total_relation_size(schemaname||'.'||relname))
                                            AS total_size,
    autovacuum_count,
    last_autovacuum::date                   AS last_autovacuum
FROM pg_stat_user_tables
ORDER BY n_dead_tup DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 7: Autovacuum configuration summary
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 7 ] Autovacuum server configuration'
\echo ''

SELECT
    name,
    setting,
    unit,
    short_desc
FROM pg_settings
WHERE name IN (
    'autovacuum',
    'autovacuum_max_workers',
    'autovacuum_naptime',
    'autovacuum_vacuum_threshold',
    'autovacuum_vacuum_scale_factor',
    'autovacuum_analyze_threshold',
    'autovacuum_analyze_scale_factor',
    'autovacuum_vacuum_cost_delay',
    'autovacuum_vacuum_cost_limit',
    'autovacuum_freeze_max_age',
    'vacuum_cost_delay',
    'maintenance_work_mem'
)
ORDER BY name;

\echo ''
\echo '========================================================'
\echo '  Report complete.'
\echo '========================================================'
