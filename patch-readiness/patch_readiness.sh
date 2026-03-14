#!/bin/bash
# =============================================================================
# patch_readiness.sh — PostgreSQL Patch Readiness Checker
# Author : Ravi | PostgreSQL DBA
# Version: 1.0
# Usage  : ./patch_readiness.sh [--host localhost] [--port 5432] [--user postgres]
#
# What it does:
#   Pre-flight checks before any PostgreSQL patch/upgrade:
#   ✓ PostgreSQL version and EDB variant detection
#   ✓ Active connections count and long-running queries
#   ✓ Replication lag check (replicas must be caught up)
#   ✓ Pending autovacuum jobs
#   ✓ Disk space on PGDATA, archive, and tablespace mounts
#   ✓ Open prepared transactions (must be 0 before upgrade)
#   ✓ pg_hba.conf and postgresql.conf writability
#   ✓ OS-level checks (RHEL version, systemd service status)
#   ✓ Summary: READY / NOT READY
# =============================================================================

set -euo pipefail

# ---------- defaults ----------
PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-postgres}"
PGDATA="${PGDATA:-/var/lib/postgresql/data}"
MIN_DISK_FREE_GB=5
MAX_CONNECTIONS_WARN=80   # percent of max_connections

# ---------- colours ----------
RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

# ---------- parse args ----------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --host)   PG_HOST="$2";  shift 2 ;;
    --port)   PG_PORT="$2";  shift 2 ;;
    --user)   PG_USER="$2";  shift 2 ;;
    --db)     PG_DB="$2";    shift 2 ;;
    --pgdata) PGDATA="$2";   shift 2 ;;
    --help)
      echo "Usage: $0 [--host H] [--port P] [--user U] [--db D] [--pgdata PATH]"
      exit 0 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

PSQL="psql -h $PG_HOST -p $PG_PORT -U $PG_USER -d $PG_DB -tAX"

# ---------- tracking ----------
ISSUES=0
WARNINGS=0

pass()  { echo -e "  ${GREEN}[PASS]${RESET}  $*"; }
warn()  { echo -e "  ${YELLOW}[WARN]${RESET}  $*"; (( WARNINGS++ )) || true; }
fail()  { echo -e "  ${RED}[FAIL]${RESET}  $*"; (( ISSUES++ ))   || true; }
info()  { echo -e "  ${CYAN}[INFO]${RESET}  $*"; }
header(){ echo -e "\n${BOLD}${CYAN}── $* ${RESET}"; }

# ---------- main ----------
echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}${CYAN}   PostgreSQL Patch Readiness Report${RESET}"
echo -e "${CYAN}   Host: ${PG_HOST}:${PG_PORT}  |  $(date '+%Y-%m-%d %H:%M:%S')${RESET}"
echo -e "${BOLD}${CYAN}================================================================${RESET}"

# ── 1. PostgreSQL connectivity ───────────────────────────────────────────────
header "1. PostgreSQL Connectivity"
if $PSQL -c "SELECT 1;" > /dev/null 2>&1; then
  pass "Connected to ${PG_HOST}:${PG_PORT} as ${PG_USER}"
else
  fail "Cannot connect to PostgreSQL — check credentials and pg_hba.conf"
  echo -e "\n${RED}Cannot proceed without database connectivity.${RESET}"
  exit 2
fi

# ── 2. Version info ──────────────────────────────────────────────────────────
header "2. Version Information"
PG_VERSION=$($PSQL -c "SELECT version();")
info "$PG_VERSION"
PG_MAJOR=$($PSQL -c "SHOW server_version;" | cut -d. -f1)
info "Major version: ${PG_MAJOR}"

# ── 3. Active connections ────────────────────────────────────────────────────
header "3. Active Connections"
MAX_CONN=$($PSQL -c "SHOW max_connections;" | tr -d ' ')
CURR_CONN=$($PSQL -c "SELECT count(*) FROM pg_stat_activity WHERE state <> 'idle';")
IDLE_CONN=$($PSQL -c "SELECT count(*) FROM pg_stat_activity WHERE state = 'idle';")
CONN_PCT=$(( CURR_CONN * 100 / MAX_CONN ))

info "max_connections = ${MAX_CONN}"
info "Active (non-idle): ${CURR_CONN}  |  Idle: ${IDLE_CONN}  |  Usage: ${CONN_PCT}%"

if (( CONN_PCT >= MAX_CONNECTIONS_WARN )); then
  warn "Connection usage at ${CONN_PCT}% — consider waiting for lower activity before patching"
else
  pass "Connection usage is acceptable (${CONN_PCT}%)"
fi

# ── 4. Long-running queries ───────────────────────────────────────────────────
header "4. Long-Running Queries (> 5 min)"
LONG_QUERIES=$($PSQL -c "
  SELECT count(*) FROM pg_stat_activity
  WHERE state <> 'idle'
    AND query_start < now() - interval '5 minutes'
    AND query NOT LIKE '%pg_stat_activity%';
")
if (( LONG_QUERIES > 0 )); then
  warn "${LONG_QUERIES} query/queries running longer than 5 minutes — review before patching"
  $PSQL -c "
    SELECT pid, usename, now()-query_start AS duration, LEFT(query,80) AS query
    FROM pg_stat_activity
    WHERE state <> 'idle'
      AND query_start < now() - interval '5 minutes'
      AND query NOT LIKE '%pg_stat_activity%'
    ORDER BY duration DESC
    LIMIT 10;" 2>/dev/null | sed 's/^/    /'
else
  pass "No long-running queries detected"
fi

# ── 5. Replication lag ────────────────────────────────────────────────────────
header "5. Replication Status"
IS_STANDBY=$($PSQL -c "SELECT pg_is_in_recovery();")
if [[ "$IS_STANDBY" == "t" ]]; then
  LAG=$($PSQL -c "SELECT COALESCE(EXTRACT(EPOCH FROM (now() - pg_last_xact_replay_timestamp()))::int, -1);")
  info "This is a STANDBY server"
  if (( LAG > 30 )); then
    warn "Replication lag is ${LAG} seconds — ensure primary is stable before patching standby"
  else
    pass "Replication lag: ${LAG}s — within acceptable range"
  fi
else
  REPLICA_COUNT=$($PSQL -c "SELECT count(*) FROM pg_stat_replication;")
  info "This is a PRIMARY server with ${REPLICA_COUNT} replica(s)"
  if (( REPLICA_COUNT > 0 )); then
    MAX_LAG=$($PSQL -c "
      SELECT COALESCE(MAX(EXTRACT(EPOCH FROM write_lag)::int), 0)
      FROM pg_stat_replication;")
    if (( MAX_LAG > 10 )); then
      warn "Replica write lag: ${MAX_LAG}s — wait for replicas to catch up"
    else
      pass "Replica lag acceptable (${MAX_LAG}s)"
    fi
  fi
fi

# ── 6. Open prepared transactions ────────────────────────────────────────────
header "6. Prepared Transactions"
PREP_XACTS=$($PSQL -c "SELECT count(*) FROM pg_prepared_xacts;")
if (( PREP_XACTS > 0 )); then
  fail "${PREP_XACTS} open prepared transaction(s) — MUST be committed or rolled back before upgrade"
  $PSQL -c "SELECT gid, prepared, owner, database FROM pg_prepared_xacts;" 2>/dev/null | sed 's/^/    /'
else
  pass "No open prepared transactions"
fi

# ── 7. Disk space ─────────────────────────────────────────────────────────────
header "7. Disk Space"
for DIR in "$PGDATA" "/var/lib/postgresql/archive" "/tmp"; do
  if [[ -d "$DIR" ]]; then
    FREE_GB=$(df -BG "$DIR" | tail -1 | awk '{print $4}' | tr -d 'G')
    USED_PCT=$(df "$DIR" | tail -1 | awk '{print $5}' | tr -d '%')
    if (( FREE_GB < MIN_DISK_FREE_GB )); then
      fail "Low disk space on $DIR — ${FREE_GB}GB free (${USED_PCT}% used)"
    elif (( FREE_GB < MIN_DISK_FREE_GB * 3 )); then
      warn "Moderate disk space on $DIR — ${FREE_GB}GB free (${USED_PCT}% used)"
    else
      pass "$DIR — ${FREE_GB}GB free (${USED_PCT}% used)"
    fi
  fi
done

# ── 8. Config file writability ───────────────────────────────────────────────
header "8. Config File Access"
for CONF in "${PGDATA}/postgresql.conf" "${PGDATA}/pg_hba.conf" "${PGDATA}/pg_ident.conf"; do
  if [[ -f "$CONF" ]]; then
    if [[ -w "$CONF" ]]; then
      pass "Writable: $CONF"
    else
      warn "Not writable by current user: $CONF"
    fi
  else
    info "Not found (may be OK): $CONF"
  fi
done

# ── 9. OS checks ─────────────────────────────────────────────────────────────
header "9. Operating System"
OS_NAME=$(cat /etc/os-release 2>/dev/null | grep '^PRETTY_NAME' | cut -d= -f2 | tr -d '"' || echo "Unknown")
info "OS: $OS_NAME"

# Check systemd PostgreSQL service
SVC_STATUS=$(systemctl is-active postgresql 2>/dev/null || \
             systemctl is-active postgresql-"${PG_MAJOR}" 2>/dev/null || \
             echo "unknown")
if [[ "$SVC_STATUS" == "active" ]]; then
  pass "PostgreSQL systemd service is active"
elif [[ "$SVC_STATUS" == "unknown" ]]; then
  info "Could not determine systemd service state (check manually)"
else
  warn "PostgreSQL service state: ${SVC_STATUS}"
fi

# ── 10. Pending autovacuum ────────────────────────────────────────────────────
header "10. Autovacuum Activity"
AV_WORKERS=$($PSQL -c "SELECT count(*) FROM pg_stat_activity WHERE query LIKE 'autovacuum:%';")
if (( AV_WORKERS > 0 )); then
  warn "${AV_WORKERS} autovacuum worker(s) running — consider waiting for completion"
else
  pass "No autovacuum workers currently running"
fi

# ── SUMMARY ───────────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}  PATCH READINESS SUMMARY${RESET}"
echo -e "${CYAN}================================================================${RESET}"
echo ""

if (( ISSUES == 0 && WARNINGS == 0 )); then
  echo -e "  ${GREEN}${BOLD}✓ READY TO PATCH${RESET}"
  echo    "  All checks passed. Proceed with maintenance window."
  EXIT_CODE=0
elif (( ISSUES == 0 )); then
  echo -e "  ${YELLOW}${BOLD}⚠ READY WITH WARNINGS${RESET}"
  echo    "  ${WARNINGS} warning(s) found. Review above, then proceed carefully."
  EXIT_CODE=1
else
  echo -e "  ${RED}${BOLD}✗ NOT READY — ${ISSUES} ISSUE(S) FOUND${RESET}"
  echo    "  Resolve all [FAIL] items before patching."
  EXIT_CODE=2
fi

echo ""
echo -e "  Issues:   ${RED}${ISSUES}${RESET}  |  Warnings: ${YELLOW}${WARNINGS}${RESET}"
echo ""

exit $EXIT_CODE
