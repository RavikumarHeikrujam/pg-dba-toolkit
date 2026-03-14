#!/bin/bash
# =============================================================================
# db_health_dashboard.sh — PostgreSQL HTML Health Dashboard Generator
# Author : Ravi | PostgreSQL DBA
# Version: 1.0
# Usage  : ./db_health_dashboard.sh [--host localhost] [--port 5432] [--user postgres]
#          Opens/saves a self-contained HTML report you can share with anyone.
#
# What it does:
#   Connects to PostgreSQL, collects key health metrics, and generates
#   a clean HTML dashboard showing:
#   - Database size and growth
#   - Connection stats
#   - Cache hit ratio
#   - Top 10 largest tables
#   - Replication status
#   - Long-running queries
#   - Bloat summary
#   - Transaction ID wraparound proximity
# =============================================================================

set -euo pipefail

PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-postgres}"
PGPASSWORD="${PGPASSWORD:-}"
OUTPUT_FILE="${OUTPUT_FILE:-pg_health_$(date '+%Y%m%d_%H%M').html}"

PSQL="psql -h $PG_HOST -p $PG_PORT -U $PG_USER -d $PG_DB"
export PGPASSWORD

echo "Collecting metrics from ${PG_HOST}:${PG_PORT}/${PG_DB} ..."

# ── Collect data ──────────────────────────────────────────────────────────────
PG_VERSION=$($PSQL -tAX -c "SELECT version();")
PG_START=$($PSQL -tAX -c "SELECT pg_postmaster_start_time()::timestamp(0);")
UPTIME=$($PSQL -tAX -c "SELECT age(now(), pg_postmaster_start_time())::text;")
MAX_CONN=$($PSQL -tAX -c "SHOW max_connections;")
CURR_CONN=$($PSQL -tAX -c "SELECT count(*) FROM pg_stat_activity;")
ACTIVE_CONN=$($PSQL -tAX -c "SELECT count(*) FROM pg_stat_activity WHERE state='active';")
IDLE_CONN=$($PSQL -tAX -c "SELECT count(*) FROM pg_stat_activity WHERE state='idle';")
IS_STANDBY=$($PSQL -tAX -c "SELECT pg_is_in_recovery();")

CACHE_HIT=$($PSQL -tAX -c "
  SELECT ROUND(100.0 * sum(blks_hit) / NULLIF(sum(blks_hit)+sum(blks_read),0), 2)
  FROM pg_stat_database WHERE datname NOT IN ('template0','template1');")

TOTAL_DB_SIZE=$($PSQL -tAX -c "
  SELECT pg_size_pretty(sum(pg_database_size(datname)))
  FROM pg_database WHERE datname NOT IN ('template0','template1');")

DEAD_ROWS=$($PSQL -tAX -c "SELECT sum(n_dead_tup) FROM pg_stat_user_tables;")
LIVE_ROWS=$($PSQL -tAX -c "SELECT sum(n_live_tup) FROM pg_stat_user_tables;")

LONG_QUERY_COUNT=$($PSQL -tAX -c "
  SELECT count(*) FROM pg_stat_activity
  WHERE state <> 'idle' AND query_start < now()-interval '5 min'
    AND query NOT LIKE '%pg_stat_activity%';")

# Top 10 tables
TOP_TABLES=$($PSQL -tA --csv -c "
  SELECT schemaname||'.'||relname, pg_size_pretty(pg_total_relation_size(schemaname||'.'||relname)),
         n_live_tup, n_dead_tup
  FROM pg_stat_user_tables
  ORDER BY pg_total_relation_size(schemaname||'.'||relname) DESC LIMIT 10;")

# Wraparound proximity
WRAPAROUND_TOP=$($PSQL -tA --csv -c "
  SELECT n.nspname||'.'||c.relname, age(c.relfrozenxid),
  pg_size_pretty(pg_total_relation_size(c.oid))
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE c.relkind='r' AND n.nspname NOT IN ('pg_catalog','information_schema')
  ORDER BY age(c.relfrozenxid) DESC LIMIT 5;")

REPORT_TIME=$(date '+%Y-%m-%d %H:%M:%S')
CONN_PCT=$(echo "$CURR_CONN $MAX_CONN" | awk '{printf "%d", $1*100/$2}')
CACHE_COLOR="green"
[[ $(echo "$CACHE_HIT < 95" | bc -l 2>/dev/null || echo 0) -eq 1 ]] && CACHE_COLOR="red"
LONG_COLOR="green"; (( LONG_QUERY_COUNT > 0 )) && LONG_COLOR="orange"
CONN_COLOR="green"; (( CONN_PCT > 80 )) && CONN_COLOR="red"; (( CONN_PCT > 60 && CONN_PCT <= 80 )) && CONN_COLOR="orange"

# ── Build TOP TABLES HTML rows ────────────────────────────────────────────────
TABLE_ROWS=""
while IFS=',' read -r tname tsize live dead; do
  TABLE_ROWS+="<tr><td>${tname}</td><td>${tsize}</td><td>$(printf "%'d" "${live:-0}" 2>/dev/null || echo ${live})</td><td>$(printf "%'d" "${dead:-0}" 2>/dev/null || echo ${dead})</td></tr>"$'\n'
done <<< "$TOP_TABLES"

WRAP_ROWS=""
while IFS=',' read -r tname xage tsize; do
  WRAP_COLOR="green"
  [[ $(echo "${xage:-0} > 1000000000" | bc -l 2>/dev/null || echo 0) -eq 1 ]] && WRAP_COLOR="red"
  [[ $(echo "${xage:-0} > 500000000" | bc -l 2>/dev/null || echo 0) -eq 1 ]] && WRAP_COLOR="orange"
  WRAP_ROWS+="<tr><td>${tname}</td><td style='color:${WRAP_COLOR};font-weight:600'>${xage}</td><td>${tsize}</td></tr>"$'\n'
done <<< "$WRAPAROUND_TOP"

# ── Generate HTML ─────────────────────────────────────────────────────────────
cat > "$OUTPUT_FILE" <<HTML
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>PostgreSQL Health Dashboard — ${PG_HOST}</title>
<style>
  *{box-sizing:border-box;margin:0;padding:0}
  body{font-family:'Segoe UI',system-ui,sans-serif;background:#0a0e17;color:#c9d4e8;font-size:14px}
  header{background:#0e1423;border-bottom:1px solid #1e2d45;padding:1.5rem 2rem;display:flex;justify-content:space-between;align-items:center}
  header h1{color:#00e5a0;font-size:1.4rem;font-weight:700}
  header .meta{font-size:12px;color:#5a7090;font-family:monospace}
  .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:1rem;padding:1.5rem 2rem}
  .card{background:#0e1423;border:1px solid #1a2a40;border-radius:8px;padding:1.25rem}
  .card h3{font-size:11px;color:#5a7090;text-transform:uppercase;letter-spacing:.1em;margin-bottom:.5rem}
  .card .value{font-size:2rem;font-weight:700;line-height:1;color:#e0eaf8}
  .card .sub{font-size:11px;color:#5a7090;margin-top:.4rem}
  .green{color:#00e5a0!important}.orange{color:#ffb347!important}.red{color:#ff5e5e!important}
  section{padding:0 2rem 2rem}
  section h2{font-size:13px;color:#5a7090;text-transform:uppercase;letter-spacing:.12em;margin-bottom:1rem;padding-top:1.5rem;border-top:1px solid #1a2a40}
  table{width:100%;border-collapse:collapse;font-size:13px}
  th{text-align:left;padding:8px 12px;color:#5a7090;font-size:11px;text-transform:uppercase;letter-spacing:.08em;border-bottom:1px solid #1a2a40}
  td{padding:8px 12px;border-bottom:1px solid #141d2e;color:#b0c4de}
  tr:hover td{background:#111d30}
  .badge{display:inline-block;padding:2px 8px;border-radius:100px;font-size:11px;font-weight:600}
  .badge-ok{background:rgba(0,229,160,.1);color:#00e5a0}
  .badge-warn{background:rgba(255,179,71,.1);color:#ffb347}
  .badge-crit{background:rgba(255,94,94,.1);color:#ff5e5e}
  footer{text-align:center;padding:2rem;color:#2a3f5a;font-size:12px;font-family:monospace;border-top:1px solid #141d2e}
</style>
</head>
<body>
<header>
  <div>
    <h1>PostgreSQL Health Dashboard</h1>
    <div class="meta">${PG_VERSION}</div>
  </div>
  <div class="meta" style="text-align:right">
    ${PG_HOST}:${PG_PORT}/${PG_DB}<br>
    Report: ${REPORT_TIME}<br>
    Uptime: ${UPTIME}
  </div>
</header>

<div class="grid">
  <div class="card">
    <h3>Total DB Size</h3>
    <div class="value">${TOTAL_DB_SIZE}</div>
    <div class="sub">across all databases</div>
  </div>
  <div class="card">
    <h3>Connections</h3>
    <div class="value ${CONN_COLOR}">${CURR_CONN}<span style="font-size:1rem;color:#5a7090">/${MAX_CONN}</span></div>
    <div class="sub">Active: ${ACTIVE_CONN} · Idle: ${IDLE_CONN}</div>
  </div>
  <div class="card">
    <h3>Cache Hit Ratio</h3>
    <div class="value ${CACHE_COLOR}">${CACHE_HIT}%</div>
    <div class="sub">target &gt; 99%</div>
  </div>
  <div class="card">
    <h3>Long Queries (&gt;5m)</h3>
    <div class="value ${LONG_COLOR}">${LONG_QUERY_COUNT}</div>
    <div class="sub">currently running</div>
  </div>
  <div class="card">
    <h3>Dead Rows</h3>
    <div class="value">${DEAD_ROWS}</div>
    <div class="sub">Live: ${LIVE_ROWS}</div>
  </div>
  <div class="card">
    <h3>Role</h3>
    <div class="value" style="font-size:1.4rem">$([ "$IS_STANDBY" = "t" ] && echo "STANDBY" || echo "PRIMARY")</div>
    <div class="sub">replication role</div>
  </div>
</div>

<section>
  <h2>Top 10 Tables by Size</h2>
  <table>
    <thead><tr><th>Table</th><th>Total Size</th><th>Live Rows</th><th>Dead Rows</th></tr></thead>
    <tbody>
${TABLE_ROWS}
    </tbody>
  </table>
</section>

<section>
  <h2>Transaction ID Wraparound Risk (Top 5)</h2>
  <table>
    <thead><tr><th>Table</th><th>XID Age</th><th>Size</th></tr></thead>
    <tbody>
${WRAP_ROWS}
    </tbody>
  </table>
  <p style="font-size:11px;color:#5a7090;margin-top:.5rem">Critical threshold: 2,147,483,648 · Warning: &gt; 1,000,000,000 · Monitor: &gt; 500,000,000</p>
</section>

<footer>
  Generated by pg-dba-toolkit · Ravi · PostgreSQL DBA<br>
  github.com/RavikumarHeikrujam/pg-dba-toolkit
</footer>
</body>
</html>
HTML

echo "Dashboard saved: ${OUTPUT_FILE}"
echo "Open in any browser to view."
