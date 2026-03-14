-- =============================================================================
-- index_recommender.sql — PostgreSQL Index Recommendation Report
-- Author : Ravikumar Heikrujam | PostgreSQL DBA
-- Version: 1.0
-- Usage  : psql -U postgres -d mydb -f index_recommender.sql
--
-- What it does:
--   Section 1 — Unused indexes (safe removal candidates)
--   Section 2 — Duplicate indexes (exact same columns, different names)
--   Section 3 — Low-efficiency indexes (high scans, low hits)
--   Section 4 — Sequential scans on large tables (missing index signals)
--   Section 5 — Index hit rate per table (should be > 99%)
--   Section 6 — Suggested DROP statements for unused indexes
-- =============================================================================

\timing off
\pset border 2
\pset linestyle unicode
\pset null '(null)'

\echo ''
\echo '========================================================'
\echo '  PostgreSQL Index Recommendation Report'
\echo '========================================================'
\echo '  Note: Reset pg_stat_user_indexes after any major schema change.'
\echo '  Low scan counts on new indexes may be misleading.'
\echo '========================================================'


-- ------------------------------------------------------------
-- SECTION 1: Unused indexes (never or rarely scanned)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 1 ] Unused indexes — safe removal candidates'
\echo ''

SELECT
    schemaname                                      AS schema,
    tablename                                       AS table_name,
    indexname                                       AS index_name,
    pg_size_pretty(pg_relation_size(indexrelid))    AS index_size,
    idx_scan                                        AS total_scans,
    pg_get_indexdef(indexrelid)                     AS index_definition,
    CASE
        WHEN idx_scan = 0         THEN '!! Never used — strong DROP candidate'
        WHEN idx_scan < 10        THEN '!  Rarely used — review before dropping'
        ELSE                           '   Low use — monitor further'
    END                                             AS recommendation
FROM pg_stat_user_indexes
JOIN pg_index USING (indexrelid)
WHERE idx_scan < 50
  AND NOT indisprimary
  AND NOT indisunique
  AND pg_relation_size(indexrelid) > 524288
ORDER BY pg_relation_size(indexrelid) DESC
LIMIT 25;


-- ------------------------------------------------------------
-- SECTION 2: Duplicate / redundant indexes
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 2 ] Duplicate indexes (same table + same columns)'
\echo ''

SELECT
    a.schemaname                                    AS schema,
    a.tablename                                     AS table_name,
    a.indexname                                     AS index_1,
    b.indexname                                     AS index_2,
    pg_size_pretty(pg_relation_size(a.indexrelid))  AS size_1,
    pg_size_pretty(pg_relation_size(b.indexrelid))  AS size_2,
    pg_get_indexdef(a.indexrelid)                   AS definition
FROM pg_stat_user_indexes a
JOIN pg_stat_user_indexes b
     ON a.tablename = b.tablename
    AND a.schemaname = b.schemaname
    AND a.indexrelid < b.indexrelid
WHERE pg_get_indexdef(a.indexrelid) = pg_get_indexdef(b.indexrelid)
ORDER BY a.tablename;


-- ------------------------------------------------------------
-- SECTION 3: Low-efficiency indexes
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 3 ] Low tuple fetch efficiency (high scan, low returns)'
\echo ''

SELECT
    schemaname                                      AS schema,
    tablename                                       AS table_name,
    indexname                                       AS index_name,
    idx_scan                                        AS scans,
    idx_tup_read                                    AS tuples_read,
    idx_tup_fetch                                   AS tuples_fetched,
    CASE WHEN idx_tup_read > 0
         THEN ROUND(100.0 * idx_tup_fetch / idx_tup_read, 2)
         ELSE 0 END                                 AS fetch_efficiency_pct,
    pg_size_pretty(pg_relation_size(indexrelid))    AS index_size
FROM pg_stat_user_indexes
WHERE idx_scan > 100
  AND idx_tup_read > 0
  AND (idx_tup_fetch::float / idx_tup_read) < 0.1
ORDER BY idx_scan DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 4: Sequential scans on large tables (missing indexes)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 4 ] Large tables with high sequential scan rate (possible missing indexes)'
\echo ''

SELECT
    schemaname                                      AS schema,
    relname                                         AS table_name,
    seq_scan                                        AS seq_scans,
    idx_scan                                        AS index_scans,
    CASE WHEN seq_scan + idx_scan > 0
         THEN ROUND(100.0 * seq_scan / (seq_scan + idx_scan), 2)
         ELSE 0 END                                 AS seq_scan_pct,
    n_live_tup                                      AS live_rows,
    pg_size_pretty(pg_total_relation_size(schemaname||'.'||relname))
                                                    AS table_size,
    CASE
        WHEN seq_scan > 1000 AND n_live_tup > 10000 THEN '!! Consider adding index'
        WHEN seq_scan > 100  AND n_live_tup > 50000 THEN '!  Review query patterns'
        ELSE '   OK'
    END                                             AS recommendation
FROM pg_stat_user_tables
WHERE n_live_tup > 5000
  AND seq_scan > 100
ORDER BY seq_scan DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 5: Index hit rate per table
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 5 ] Index vs heap hit rate per table (target: index_hit_rate > 99%)'
\echo ''

SELECT
    schemaname                                      AS schema,
    relname                                         AS table_name,
    heap_blks_hit + heap_blks_read                  AS total_heap_reads,
    ROUND(100.0 * heap_blks_hit
        / NULLIF(heap_blks_hit + heap_blks_read, 0), 2)
                                                    AS heap_hit_pct,
    idx_blks_hit + idx_blks_read                    AS total_idx_reads,
    ROUND(100.0 * idx_blks_hit
        / NULLIF(idx_blks_hit + idx_blks_read, 0), 2)
                                                    AS index_hit_pct,
    CASE
        WHEN (idx_blks_hit + idx_blks_read) > 0
          AND idx_blks_hit::float / (idx_blks_hit + idx_blks_read) < 0.95
        THEN '!! Low index cache — increase shared_buffers?'
        ELSE 'OK'
    END                                             AS verdict
FROM pg_statio_user_tables
WHERE heap_blks_hit + heap_blks_read > 1000
ORDER BY index_hit_pct ASC NULLS FIRST
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 6: Ready-to-use DROP statements for never-used indexes
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 6 ] DROP statements for never-used indexes (REVIEW before running!)'
\echo ''

SELECT
    '-- Size: ' || pg_size_pretty(pg_relation_size(indexrelid))
    || ' | Scans: ' || idx_scan                     AS comment,
    'DROP INDEX CONCURRENTLY ' || schemaname || '.' || indexname || ';'
                                                    AS drop_statement
FROM pg_stat_user_indexes
JOIN pg_index USING (indexrelid)
WHERE idx_scan = 0
  AND NOT indisprimary
  AND NOT indisunique
  AND pg_relation_size(indexrelid) > 1048576
ORDER BY pg_relation_size(indexrelid) DESC
LIMIT 15;

\echo ''
\echo '  SAFETY: Always use CONCURRENTLY to avoid locking. Verify with EXPLAIN first.'
\echo ''
\echo '========================================================'
\echo '  Report complete.'
\echo '========================================================'
