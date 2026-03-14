#!/bin/bash
# =============================================================================
# replication_lag_alerter.sh — PostgreSQL Replication Lag Monitor
# Author : Ravikumar Heikrujam | PostgreSQL DBA
# Version: 1.0
# Usage  : ./replication_lag_alerter.sh [--host localhost] [--warn 30] [--crit 120]
#
# What it does:
#   - Detects if server is primary or standby
#   - On PRIMARY: shows all replicas, their lag in bytes and seconds
#   - On STANDBY: shows lag from primary, replay delay, streaming state
#   - Alerts on lag threshold breach
#   - Nagios-compatible exit codes
# =============================================================================

set -euo pipefail

PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-postgres}"
WARN_LAG_SEC=30
CRIT_LAG_SEC=120

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) PG_HOST="$2"; shift 2 ;;
    --port) PG_PORT="$2"; shift 2 ;;
    --user) PG_USER="$2"; shift 2 ;;
    --warn) WARN_LAG_SEC="$2"; shift 2 ;;
    --crit) CRIT_LAG_SEC="$2"; shift 2 ;;
    *) echo "Unknown: $1"; exit 1 ;;
  esac
done

PSQL="psql -h $PG_HOST -p $PG_PORT -U $PG_USER -d $PG_DB -tAX"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
EXIT_CODE=0

echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}${CYAN}   PostgreSQL Replication Lag Monitor${RESET}"
echo -e "${CYAN}   ${PG_HOST}:${PG_PORT} — $TIMESTAMP${RESET}"
echo -e "${BOLD}${CYAN}================================================================${RESET}"

# Connectivity check
if ! $PSQL -c "SELECT 1;" > /dev/null 2>&1; then
  echo -e "${RED}[ERROR] Cannot connect to ${PG_HOST}:${PG_PORT}${RESET}"
  exit 2
fi

IS_STANDBY=$($PSQL -c "SELECT pg_is_in_recovery();")
PG_VERSION=$($PSQL -c "SHOW server_version;")
echo -e "\n  Version : ${PG_VERSION}"

# ── PRIMARY MODE ─────────────────────────────────────────────────────────────
if [[ "$IS_STANDBY" == "f" ]]; then
  echo -e "  Role    : ${GREEN}${BOLD}PRIMARY${RESET}\n"

  REPLICA_COUNT=$($PSQL -c "SELECT count(*) FROM pg_stat_replication;")
  echo -e "  Connected replicas: ${BOLD}${REPLICA_COUNT}${RESET}\n"

  if (( REPLICA_COUNT == 0 )); then
    echo -e "  ${YELLOW}No replicas connected. Standalone primary or replicas offline.${RESET}"
  else
    printf "  %-20s %-12s %-10s %-14s %-14s %-10s\n" \
      "CLIENT_ADDR" "APP_NAME" "STATE" "SENT_LAG" "WRITE_LAG" "SYNC"
    printf '  %s\n' "$(printf '─%.0s' {1..85})"

    $PSQL -c "
      SELECT
        client_addr::text,
        application_name,
        state,
        pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), sent_lsn)) AS sent_lag,
        COALESCE(EXTRACT(EPOCH FROM write_lag)::int::text, '0') || 's' AS write_lag_sec,
        sync_state
      FROM pg_stat_replication
      ORDER BY client_addr;" 2>/dev/null | while IFS='|' read -r addr app state sent_lag write_lag sync; do
      addr="${addr// /}"; app="${app// /}"; state="${state// /}"
      sent_lag="${sent_lag// /}"; write_lag="${write_lag// /}"; sync="${sync// /}"

      LAG_NUM=$(echo "$write_lag" | tr -d 's')
      COLOR=$GREEN
      STATUS=""
      if (( LAG_NUM >= CRIT_LAG_SEC )); then
        COLOR=$RED; STATUS=" !! CRITICAL"; EXIT_CODE=2
      elif (( LAG_NUM >= WARN_LAG_SEC )); then
        COLOR=$YELLOW; STATUS=" ! WARNING"; [[ $EXIT_CODE -lt 1 ]] && EXIT_CODE=1
      fi

      printf "  %-20s %-12s %-10s %-14s ${COLOR}%-14s${RESET} %-10s%s\n" \
        "$addr" "$app" "$state" "$sent_lag" "$write_lag" "$sync" "$STATUS"
    done
  fi

  # Current WAL LSN
  WAL_LSN=$($PSQL -c "SELECT pg_current_wal_lsn();")
  echo -e "\n  Current WAL LSN : ${WAL_LSN}"

# ── STANDBY MODE ─────────────────────────────────────────────────────────────
else
  echo -e "  Role    : ${YELLOW}${BOLD}STANDBY${RESET}\n"

  LAST_RECV=$($PSQL -c "SELECT pg_last_wal_receive_lsn();")
  LAST_REPLAY=$($PSQL -c "SELECT pg_last_wal_replay_lsn();")
  REPLAY_TS=$($PSQL -c "SELECT pg_last_xact_replay_timestamp();")
  IS_PAUSED=$($PSQL -c "SELECT pg_is_wal_replay_paused();")

  LAG_SEC=$($PSQL -c "
    SELECT COALESCE(
      EXTRACT(EPOCH FROM (now() - pg_last_xact_replay_timestamp()))::int,
      -1
    );")

  LAG_BYTES=$($PSQL -c "
    SELECT COALESCE(
      pg_wal_lsn_diff(pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn()),
      0
    );")

  LAG_BYTES_H=$($PSQL -c "
    SELECT pg_size_pretty(COALESCE(
      pg_wal_lsn_diff(pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn()),
      0
    ));")

  # Status color
  LAG_COLOR=$GREEN
  LAG_STATUS="OK"
  if (( LAG_SEC >= CRIT_LAG_SEC )); then
    LAG_COLOR=$RED; LAG_STATUS="CRITICAL"; EXIT_CODE=2
  elif (( LAG_SEC >= WARN_LAG_SEC )); then
    LAG_COLOR=$YELLOW; LAG_STATUS="WARNING"; EXIT_CODE=1
  fi

  echo -e "  Last receive LSN  : ${LAST_RECV}"
  echo -e "  Last replay LSN   : ${LAST_REPLAY}"
  echo -e "  Last replay time  : ${REPLAY_TS}"
  echo -e "  Replay paused     : ${IS_PAUSED}"
  echo ""
  echo -e "  Replay lag (bytes): ${LAG_BYTES_H}"
  echo -e "  Replay lag (time) : ${LAG_COLOR}${BOLD}${LAG_SEC}s — ${LAG_STATUS}${RESET}"
  echo -e "  Thresholds        : warn=${WARN_LAG_SEC}s  crit=${CRIT_LAG_SEC}s"

  if [[ "$IS_PAUSED" == "t" ]]; then
    echo -e "\n  ${RED}[!] WAL replay is PAUSED — run: SELECT pg_wal_replay_resume();${RESET}"
  fi
fi

echo ""
case $EXIT_CODE in
  0) echo -e "  ${GREEN}${BOLD}[ OK ]${RESET} Replication healthy." ;;
  1) echo -e "  ${YELLOW}${BOLD}[ WARNING ]${RESET} Lag above warning threshold." ;;
  2) echo -e "  ${RED}${BOLD}[ CRITICAL ]${RESET} Lag above critical threshold — investigate immediately." ;;
esac
echo ""

exit $EXIT_CODE
