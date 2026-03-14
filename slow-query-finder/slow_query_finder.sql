-- =============================================================================
-- slow_query_finder.sql — PostgreSQL Slow Query Analyzer
-- Author : Ravi | PostgreSQL DBA
-- Version: 1.0
-- Requires: pg_stat_statements extension enabled
--
-- Usage:
--   psql -U postgres -d mydb -f slow_query_finder.sql
--   psql -U postgres -d mydb -f slow_query_finder.sql -o slow_queries.txt
--
-- What it does:
--   Section 1 — Currently running long queries (live view)
--   Section 2 — Top 20 slowest queries by average execution time
--   Section 3 — Top 20 most time-consuming queries (total time)
--   Section 4 — Queries with high I/O (blocks read)
--   Section 5 — Lock waits (queries blocked right now)
--   Section 6 — Cache hit ratio (should be > 99%)
--   Section 7 — Index usage report (unused or low-usage indexes)
-- =============================================================================

\timing off
\pset border 2
\pset linestyle unicode
\pset null '(null)'

\echo ''
\echo '========================================================'
\echo '  PostgreSQL Slow Query & Performance Finder'
\echo '========================================================'


-- ------------------------------------------------------------
-- SECTION 1: Currently running queries > 5 seconds
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 1 ] Queries running RIGHT NOW longer than 5 seconds'
\echo ''

SELECT
    pid,
    usename                                 AS user,
    application_name                        AS app,
    client_addr,
    state,
    wait_event_type,
    wait_event,
    now() - query_start                     AS duration,
    LEFT(query, 120)                        AS query_snippet
FROM pg_stat_activity
WHERE state <> 'idle'
  AND query_start < now() - interval '5 seconds'
  AND query NOT LIKE '%pg_stat_activity%'
ORDER BY duration DESC;


-- ------------------------------------------------------------
-- SECTION 2: Top 20 slowest queries (avg execution time)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 2 ] Top 20 queries by AVERAGE execution time (pg_stat_statements)'
\echo ''

SELECT
    ROUND(mean_exec_time::numeric, 2)       AS avg_ms,
    ROUND(max_exec_time::numeric, 2)        AS max_ms,
    calls,
    ROUND(total_exec_time::numeric, 2)      AS total_ms,
    ROUND(rows::numeric / NULLIF(calls,0), 1) AS rows_per_call,
    LEFT(query, 150)                        AS query_snippet
FROM pg_stat_statements
WHERE calls > 5
ORDER BY mean_exec_time DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 3: Top 20 queries by TOTAL time (biggest overall cost)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 3 ] Top 20 queries by TOTAL execution time consumed'
\echo ''

SELECT
    ROUND(total_exec_time::numeric / 1000, 2)  AS total_sec,
    calls,
    ROUND(mean_exec_time::numeric, 2)           AS avg_ms,
    ROUND(stddev_exec_time::numeric, 2)         AS stddev_ms,
    LEFT(query, 150)                             AS query_snippet
FROM pg_stat_statements
WHERE calls > 5
ORDER BY total_exec_time DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 4: I/O heavy queries (shared block reads)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 4 ] Queries with highest disk I/O (shared blocks read)'
\echo ''

SELECT
    calls,
    ROUND(mean_exec_time::numeric, 2)       AS avg_ms,
    shared_blks_read,
    shared_blks_hit,
    ROUND(
        100.0 * shared_blks_hit
        / NULLIF(shared_blks_hit + shared_blks_read, 0), 2
    )                                       AS cache_hit_pct,
    temp_blks_written,
    LEFT(query, 150)                        AS query_snippet
FROM pg_stat_statements
WHERE shared_blks_read > 1000
ORDER BY shared_blks_read DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 5: Lock waits — blocked queries right now
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 5 ] Blocked queries and their blockers'
\echo ''

SELECT
    blocked.pid                             AS blocked_pid,
    blocked.usename                         AS blocked_user,
    now() - blocked.query_start             AS blocked_duration,
    LEFT(blocked.query, 100)                AS blocked_query,
    blocker.pid                             AS blocker_pid,
    blocker.usename                         AS blocker_user,
    now() - blocker.query_start             AS blocker_duration,
    LEFT(blocker.query, 100)                AS blocker_query
FROM pg_stat_activity AS blocked
JOIN pg_stat_activity AS blocker
     ON blocker.pid = ANY(pg_blocking_pids(blocked.pid))
WHERE cardinality(pg_blocking_pids(blocked.pid)) > 0;


-- ------------------------------------------------------------
-- SECTION 6: Database cache hit ratio
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 6 ] Cache hit ratio per database (target: > 99%)'
\echo ''

SELECT
    datname                                 AS database,
    blks_hit                                AS cache_hits,
    blks_read                               AS disk_reads,
    ROUND(
        100.0 * blks_hit
        / NULLIF(blks_hit + blks_read, 0), 4
    )                                       AS cache_hit_pct,
    CASE
        WHEN blks_hit / NULLIF(blks_hit + blks_read, 0.0) >= 0.99 THEN 'OK'
        WHEN blks_hit / NULLIF(blks_hit + blks_read, 0.0) >= 0.95 THEN 'WARNING — consider more shared_buffers'
        ELSE '!! CRITICAL — very low cache hit rate'
    END                                     AS verdict
FROM pg_stat_database
WHERE datname NOT IN ('template0', 'template1')
ORDER BY cache_hit_pct ASC;


-- ------------------------------------------------------------
-- SECTION 7: Unused or rarely used indexes
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 7 ] Indexes never or rarely used (candidates for removal)'
\echo ''

SELECT
    schemaname                              AS schema,
    tablename                               AS table_name,
    indexname                               AS index_name,
    pg_size_pretty(pg_relation_size(indexrelid))  AS index_size,
    idx_scan                                AS times_used,
    idx_tup_read,
    idx_tup_fetch
FROM pg_stat_user_indexes
JOIN pg_index USING (indexrelid)
WHERE idx_scan < 50
  AND NOT indisprimary
  AND NOT indisunique
  AND pg_relation_size(indexrelid) > 1048576
ORDER BY pg_relation_size(indexrelid) DESC
LIMIT 25;

\echo ''
\echo '========================================================'
\echo '  Report complete. Review each section for action items.'
\echo '========================================================'
