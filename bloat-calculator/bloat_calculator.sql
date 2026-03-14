-- =============================================================================
-- bloat_calculator.sql — PostgreSQL Table & Index Bloat Estimator
-- Author : Ravikumar Heikrujam | PostgreSQL DBA
-- Version: 1.0
-- Usage  : psql -U postgres -d mydb -f bloat_calculator.sql
--
-- What it does:
--   Section 1 — Top 20 bloated tables with estimated wasted space
--   Section 2 — Top 20 bloated indexes
--   Section 3 — Bloat summary (total wasted space per schema)
--   Section 4 — VACUUM FULL / REINDEX recommendations
--
-- Note: Uses statistical estimates from pg_stats — not 100% exact
--       but accurate enough for operational decisions.
-- =============================================================================

\timing off
\pset border 2
\pset linestyle unicode
\pset null '(null)'

\echo ''
\echo '========================================================'
\echo '  PostgreSQL Table & Index Bloat Report'
\echo '========================================================'


-- ------------------------------------------------------------
-- SECTION 1: Table bloat estimates (top 20)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 1 ] Top 20 bloated tables (estimated wasted space)'
\echo ''

SELECT
    schemaname                                      AS schema,
    tablename                                       AS table_name,
    pg_size_pretty(real_size)                       AS real_size,
    pg_size_pretty(bloat_size)                      AS bloat_size,
    ROUND(bloat_pct::numeric, 1)                    AS bloat_pct,
    CASE
        WHEN bloat_pct > 50 THEN '!! VACUUM FULL recommended'
        WHEN bloat_pct > 30 THEN '!  Monitor — schedule VACUUM'
        WHEN bloat_pct > 10 THEN '   Normal bloat'
        ELSE                     '   OK'
    END                                             AS recommendation
FROM (
    SELECT
        schemaname,
        tablename,
        cc.relpages::bigint * 8192                  AS real_size,
        GREATEST(
            (cc.relpages - CEIL(
                cc.reltuples * (
                    nullhdr + ma - CASE WHEN nullhdr % ma = 0 THEN ma ELSE nullhdr % ma END
                    + datahdr + 24
                ) / (8192 - 20::float)
            ))::bigint * 8192,
            0
        )                                           AS bloat_size,
        CASE WHEN cc.relpages > 0 THEN
            100 * (1 - CEIL(
                cc.reltuples * (
                    nullhdr + ma - CASE WHEN nullhdr % ma = 0 THEN ma ELSE nullhdr % ma END
                    + datahdr + 24
                ) / (8192 - 20::float)
            ) / cc.relpages::float)
        ELSE 0 END                                  AS bloat_pct
    FROM (
        SELECT
            schemaname, tablename,
            hdr, ma, bs,
            SUM((1 - null_frac) * avg_width) + hdr - ma     AS datahdr,
            MAX(null_frac)                                    AS maxfracsum,
            hdr + (
                SELECT 1 + count(*) / 8
                FROM pg_stats s2
                WHERE null_frac <> 0
                  AND s2.schemaname = s.schemaname
                  AND s2.tablename = s.tablename
            )                                                 AS nullhdr
        FROM pg_stats s
        CROSS JOIN (
            SELECT
                (SELECT current_setting('block_size')::numeric) AS bs,
                CASE WHEN substring(v,12,3) IN ('8.0','8.1','8.2') THEN 27
                     ELSE 23 END                               AS hdr,
                CASE WHEN v ~ 'mingw32' OR v ~ '64-bit' THEN 8 ELSE 4 END AS ma
            FROM (SELECT version() AS v) v
        ) AS constants
        WHERE schemaname NOT IN ('pg_catalog','information_schema','pg_toast')
        GROUP BY 1,2,3,4,5
    ) AS foo
    JOIN pg_class cc ON cc.relname = tablename
    JOIN pg_namespace nn ON cc.relnamespace = nn.oid
      AND nn.nspname = schemaname
      AND cc.relkind = 'r'
) AS bloat_data
ORDER BY bloat_size DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 2: Index bloat estimates (top 20)
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 2 ] Top 20 bloated indexes'
\echo ''

SELECT
    schemaname                                      AS schema,
    tablename                                       AS table_name,
    indexname                                       AS index_name,
    pg_size_pretty(index_size)                      AS index_size,
    pg_size_pretty(bloat_size)                      AS est_bloat,
    ROUND(bloat_pct::numeric, 1)                    AS bloat_pct,
    CASE
        WHEN bloat_pct > 50 THEN '!! REINDEX recommended'
        WHEN bloat_pct > 30 THEN '!  Monitor'
        ELSE                     '   OK'
    END                                             AS recommendation
FROM (
    SELECT
        nspname                                     AS schemaname,
        t.relname                                   AS tablename,
        ix.relname                                  AS indexname,
        ix.relpages::bigint * 8192                  AS index_size,
        GREATEST(ix.relpages - ceil(
            CASE WHEN ind.indisunique THEN
                (ix.reltuples * (datahdr + 4 + nullhdr)) / (8192 - 20)
            ELSE
                (ix.reltuples * (datahdr + 4 + nullhdr)) / (8192 - 20) * 0.7
            END
        ), 0)::bigint * 8192                        AS bloat_size,
        CASE WHEN ix.relpages > 0 THEN
            100 * (1 - ceil(
                CASE WHEN ind.indisunique THEN
                    (ix.reltuples * (datahdr + 4 + nullhdr)) / (8192 - 20)
                ELSE
                    (ix.reltuples * (datahdr + 4 + nullhdr)) / (8192 - 20) * 0.7
                END
            ) / ix.relpages::float)
        ELSE 0 END                                  AS bloat_pct
    FROM (
        SELECT
            schemaname, tablename,
            23 + SUM((1 - null_frac) * avg_width)  AS datahdr,
            1 + count(*) / 8                        AS nullhdr
        FROM pg_stats
        WHERE schemaname NOT IN ('pg_catalog','information_schema')
        GROUP BY 1,2
    ) AS s
    JOIN pg_class t  ON t.relname = tablename
    JOIN pg_namespace n ON n.oid = t.relnamespace AND n.nspname = schemaname
    JOIN pg_index ind   ON ind.indrelid = t.oid
    JOIN pg_class ix    ON ix.oid = ind.indexrelid
    WHERE t.relkind = 'r'
) AS idx_bloat
ORDER BY bloat_size DESC
LIMIT 20;


-- ------------------------------------------------------------
-- SECTION 3: Bloat summary by schema
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 3 ] Total estimated wasted space by schema'
\echo ''

SELECT
    schemaname                                      AS schema,
    count(*)                                        AS table_count,
    pg_size_pretty(sum(pg_total_relation_size(schemaname||'.'||tablename)))
                                                    AS total_size,
    pg_size_pretty(sum(n_dead_tup * 100))           AS est_dead_bytes,
    sum(n_dead_tup)                                 AS total_dead_rows,
    ROUND(AVG(
        100.0 * n_dead_tup / NULLIF(n_live_tup + n_dead_tup, 0)
    )::numeric, 2)                                  AS avg_dead_pct
FROM pg_stat_user_tables
GROUP BY schemaname
ORDER BY sum(n_dead_tup) DESC;


-- ------------------------------------------------------------
-- SECTION 4: Actionable recommendations
-- ------------------------------------------------------------
\echo ''
\echo '[ SECTION 4 ] Recommended actions'
\echo ''

SELECT
    'VACUUM FULL ' || schemaname||'.'||relname || ';'  AS recommended_command,
    n_dead_tup                                          AS dead_rows,
    pg_size_pretty(pg_total_relation_size(schemaname||'.'||relname))
                                                        AS current_size,
    last_autovacuum::date                               AS last_autovacuum
FROM pg_stat_user_tables
WHERE n_dead_tup > 100000
ORDER BY n_dead_tup DESC
LIMIT 10;

\echo ''
\echo '  NOTE: VACUUM FULL requires an exclusive lock and blocks all access.'
\echo '  For production, prefer pg_repack extension for online bloat removal.'
\echo ''
\echo '========================================================'
\echo '  Report complete.'
\echo '========================================================'
