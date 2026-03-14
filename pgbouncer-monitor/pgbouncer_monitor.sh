#!/bin/bash
# =============================================================================
# pgbouncer_monitor.sh — pgBouncer Connection Pool Monitor
# Author : Ravikumar Heikrujam | PostgreSQL DBA
# Version: 1.0
# Usage  : ./pgbouncer_monitor.sh [--host localhost] [--port 6432] [--user pgbouncer]
#
# What it does:
#   - Shows pool utilization per database
#   - Active, idle, waiting client connections
#   - Server connections (active, idle, used, tested)
#   - Avg query/wait time per pool
#   - Alerts when wait queue > 0 or pool nearly full
# =============================================================================

set -euo pipefail

PGB_HOST="${PGB_HOST:-localhost}"
PGB_PORT="${PGB_PORT:-6432}"
PGB_USER="${PGB_USER:-pgbouncer}"
WARN_POOL_PCT=70
CRIT_POOL_PCT=90

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

PSQL="psql -h $PGB_HOST -p $PGB_PORT -U $PGB_USER pgbouncer -tAX"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) PGB_HOST="$2"; shift 2 ;;
    --port) PGB_PORT="$2"; shift 2 ;;
    --user) PGB_USER="$2"; shift 2 ;;
    --warn) WARN_POOL_PCT="$2"; shift 2 ;;
    --crit) CRIT_POOL_PCT="$2"; shift 2 ;;
    *) echo "Unknown: $1"; exit 1 ;;
  esac
done

TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}${CYAN}   pgBouncer Pool Monitor — ${PGB_HOST}:${PGB_PORT}${RESET}"
echo -e "${CYAN}   $TIMESTAMP${RESET}"
echo -e "${BOLD}${CYAN}================================================================${RESET}"

# Check connectivity
if ! $PSQL -c "SHOW VERSION;" > /dev/null 2>&1; then
  echo -e "${RED}[ERROR] Cannot connect to pgBouncer at ${PGB_HOST}:${PGB_PORT}${RESET}"
  echo "  Check: pgbouncer is running, pg_hba allows connection, user is correct"
  exit 2
fi

PGB_VERSION=$($PSQL -c "SHOW VERSION;" 2>/dev/null || echo "unknown")
echo -e "\n  ${CYAN}${PGB_VERSION}${RESET}"

# ── POOLS ────────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}  CLIENT POOLS${RESET}"
printf "  %-20s %-8s %-8s %-8s %-8s %-8s %-10s\n" \
  "DATABASE" "cl_act" "cl_wait" "sv_act" "sv_idle" "maxconn" "STATUS"
printf '  %s\n' "$(printf '─%.0s' {1..80})"

$PSQL -c "SHOW POOLS;" 2>/dev/null | while IFS='|' read -r database user cl_active cl_waiting sv_active sv_idle sv_used sv_tested sv_login maxwait maxwait_us pool_mode; do
  database="${database// /}"
  [[ "$database" == "database" || -z "$database" ]] && continue

  cl_active="${cl_active// /}"
  cl_waiting="${cl_waiting// /}"
  sv_active="${sv_active// /}"
  sv_idle="${sv_idle// /}"

  STATUS="OK"; COLOR=$GREEN
  (( cl_waiting > 0 )) && { STATUS="WAITING!"; COLOR=$RED; }

  printf "  %-20s %-8s " "$database" "$cl_active"
  if (( cl_waiting > 0 )); then
    printf "${RED}%-8s${RESET} " "$cl_waiting"
  else
    printf "%-8s " "$cl_waiting"
  fi
  printf "%-8s %-8s %-8s ${COLOR}%-10s${RESET}\n" \
    "$sv_active" "$sv_idle" "-" "$STATUS"
done

# ── DATABASES ────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}  DATABASE CONFIG${RESET}"
printf "  %-20s %-8s %-8s %-12s\n" "NAME" "port" "pool_size" "pool_mode"
printf '  %s\n' "$(printf '─%.0s' {1..60})"
$PSQL -c "SHOW DATABASES;" 2>/dev/null | while IFS='|' read -r name host port database force_user pool_size min_pool_size reserve_pool pool_mode max_connections current_connections paused disabled; do
  name="${name// /}"
  [[ "$name" == "name" || -z "$name" ]] && continue
  printf "  %-20s %-8s %-8s %-12s\n" \
    "${name}" "${port// /}" "${pool_size// /}" "${pool_mode// /}"
done

# ── STATS ────────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}  REQUEST STATS (since last reset)${RESET}"
printf "  %-20s %-12s %-14s %-14s\n" "DATABASE" "total_req" "avg_query_us" "avg_wait_us"
printf '  %s\n' "$(printf '─%.0s' {1..65})"
$PSQL -c "SHOW STATS;" 2>/dev/null | while IFS='|' read -r database total_xact_count total_query_count total_received total_sent total_xact_time total_query_time total_wait_time avg_xact_count avg_query_count avg_recv avg_sent avg_xact_time avg_query_time avg_wait_time; do
  database="${database// /}"
  [[ "$database" == "database" || -z "$database" ]] && continue
  printf "  %-20s %-12s %-14s %-14s\n" \
    "$database" "${total_query_count// /}" "${avg_query_time// /}" "${avg_wait_time// /}"
done

echo ""
