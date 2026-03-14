#!/bin/bash
# =============================================================================
# kill_idle_connections.sh — PostgreSQL Idle Connection Terminator
# Author : Ravikumar Heikrujam | PostgreSQL DBA
# Version: 1.0
# Usage  : ./kill_idle_connections.sh [--idle-minutes 30] [--dry-run]
#
# What it does:
#   - Lists all idle connections older than threshold
#   - Supports --dry-run mode (shows what WOULD be killed, safe to test)
#   - Protects superuser and replication connections
#   - Excludes specific users/apps from termination (whitelist)
#   - Logs all terminations with timestamp
#   - Reports before/after connection counts
# =============================================================================

set -euo pipefail

PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-postgres}"
IDLE_MINUTES="${IDLE_MINUTES:-30}"
DRY_RUN=false
LOG_FILE="/var/log/postgresql/idle_killer.log"

# Users/apps to NEVER kill (whitelist)
PROTECTED_USERS="'postgres','replicator','monitoring','pgbouncer'"
PROTECTED_APPS="'pgAdmin','DBeaver','pg_basebackup'"

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host)         PG_HOST="$2";      shift 2 ;;
    --port)         PG_PORT="$2";      shift 2 ;;
    --user)         PG_USER="$2";      shift 2 ;;
    --idle-minutes) IDLE_MINUTES="$2"; shift 2 ;;
    --dry-run)      DRY_RUN=true;      shift   ;;
    *) echo "Unknown: $1"; exit 1 ;;
  esac
done

PSQL="psql -h $PG_HOST -p $PG_PORT -U $PG_USER -d $PG_DB -tAX"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}${CYAN}   PostgreSQL Idle Connection Manager${RESET}"
echo -e "${CYAN}   ${PG_HOST}:${PG_PORT} — $TIMESTAMP${RESET}"
if $DRY_RUN; then
  echo -e "   ${YELLOW}${BOLD}DRY RUN MODE — no connections will be terminated${RESET}"
fi
echo -e "${BOLD}${CYAN}================================================================${RESET}"

# Connectivity check
if ! $PSQL -c "SELECT 1;" > /dev/null 2>&1; then
  echo -e "${RED}[ERROR] Cannot connect to ${PG_HOST}:${PG_PORT}${RESET}"
  exit 2
fi

# ── Before stats ─────────────────────────────────────────────────────────────
TOTAL_BEFORE=$($PSQL -c "SELECT count(*) FROM pg_stat_activity WHERE pid <> pg_backend_pid();")
IDLE_BEFORE=$($PSQL -c "SELECT count(*) FROM pg_stat_activity WHERE state = 'idle' AND pid <> pg_backend_pid();")
MAX_CONN=$($PSQL -c "SHOW max_connections;")

echo ""
echo -e "${BOLD}  BEFORE:${RESET}"
printf "  Total connections : %s / %s\n" "$TOTAL_BEFORE" "$MAX_CONN"
printf "  Idle connections  : %s\n" "$IDLE_BEFORE"

# ── Show idle candidates ─────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}  IDLE CONNECTIONS > ${IDLE_MINUTES} minutes:${RESET}"
printf "  %-8s %-15s %-20s %-25s %-15s\n" "PID" "USER" "DATABASE" "CLIENT" "IDLE_TIME"
printf '  %s\n' "$(printf '─%.0s' {1..85})"

CANDIDATES=$($PSQL -c "
  SELECT
    pid::text,
    usename,
    datname,
    COALESCE(client_addr::text, 'local'),
    now() - state_change AS idle_time,
    application_name
  FROM pg_stat_activity
  WHERE state = 'idle'
    AND pid <> pg_backend_pid()
    AND state_change < now() - interval '${IDLE_MINUTES} minutes'
    AND usename NOT IN (${PROTECTED_USERS})
    AND application_name NOT IN (${PROTECTED_APPS})
    AND NOT EXISTS (
      SELECT 1 FROM pg_roles
      WHERE rolname = usename AND rolsuper
    )
  ORDER BY idle_time DESC;")

if [[ -z "$CANDIDATES" ]]; then
  echo -e "  ${GREEN}No idle connections older than ${IDLE_MINUTES} minutes found.${RESET}"
  echo ""
  exit 0
fi

KILL_COUNT=0
KILLED_LOG=""

while IFS='|' read -r pid user db client idle_time app; do
  pid="${pid// /}"; user="${user// /}"; db="${db// /}"
  client="${client// /}"; idle_time="${idle_time// /}"
  printf "  %-8s %-15s %-20s %-25s %-15s\n" "$pid" "$user" "$db" "$client" "$idle_time"

  if ! $DRY_RUN; then
    RESULT=$($PSQL -c "SELECT pg_terminate_backend(${pid});" 2>/dev/null || echo "f")
    if [[ "$RESULT" == "t" ]]; then
      (( KILL_COUNT++ )) || true
      KILLED_LOG+="[$TIMESTAMP] KILLED pid=$pid user=$user db=$db client=$client idle=${idle_time}\n"
    fi
  else
    (( KILL_COUNT++ )) || true
  fi
done <<< "$CANDIDATES"

# ── Log results ───────────────────────────────────────────────────────────────
if ! $DRY_RUN && [[ -n "$KILLED_LOG" ]]; then
  echo -e "$KILLED_LOG" >> "$LOG_FILE" 2>/dev/null || true
fi

# ── After stats ───────────────────────────────────────────────────────────────
if ! $DRY_RUN; then
  sleep 1
  TOTAL_AFTER=$($PSQL -c "SELECT count(*) FROM pg_stat_activity WHERE pid <> pg_backend_pid();")
  IDLE_AFTER=$($PSQL -c "SELECT count(*) FROM pg_stat_activity WHERE state = 'idle' AND pid <> pg_backend_pid();")
  echo ""
  echo -e "${BOLD}  AFTER:${RESET}"
  printf "  Total connections : %s / %s\n" "$TOTAL_AFTER" "$MAX_CONN"
  printf "  Idle connections  : %s\n" "$IDLE_AFTER"
fi

echo ""
if $DRY_RUN; then
  echo -e "  ${YELLOW}DRY RUN: ${KILL_COUNT} connection(s) WOULD be terminated.${RESET}"
  echo    "  Re-run without --dry-run to actually terminate them."
else
  echo -e "  ${GREEN}${BOLD}Terminated: ${KILL_COUNT} idle connection(s).${RESET}"
fi
echo ""
