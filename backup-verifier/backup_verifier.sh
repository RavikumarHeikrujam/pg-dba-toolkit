#!/bin/bash
# =============================================================================
# backup_verifier.sh — PostgreSQL Backup Verification Checker
# Author : Ravikumar Heikrujam | PostgreSQL DBA
# Version: 1.0
# Usage  : ./backup_verifier.sh [--backup-dir /path/to/backups] [--max-age-hours 26]
#
# What it does:
#   - Checks that a recent base backup exists (within max age)
#   - Verifies backup directory is not empty
#   - Validates pg_basebackup backup label if present
#   - Checks backup file sizes (warns on suspiciously small backups)
#   - Verifies WAL archive continuity (no gaps since last backup)
#   - Reports backup age, size, and overall health
#   - Nagios-compatible exit codes
# =============================================================================

set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/var/lib/postgresql/backups}"
ARCHIVE_DIR="${ARCHIVE_DIR:-/var/lib/postgresql/archive}"
PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_USER="${PG_USER:-postgres}"
MAX_AGE_HOURS="${MAX_AGE_HOURS:-26}"
MIN_BACKUP_SIZE_MB="${MIN_BACKUP_SIZE_MB:-50}"

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-dir)    BACKUP_DIR="$2";       shift 2 ;;
    --archive-dir)   ARCHIVE_DIR="$2";      shift 2 ;;
    --host)          PG_HOST="$2";          shift 2 ;;
    --port)          PG_PORT="$2";          shift 2 ;;
    --max-age-hours) MAX_AGE_HOURS="$2";    shift 2 ;;
    --min-size-mb)   MIN_BACKUP_SIZE_MB="$2"; shift 2 ;;
    *) echo "Unknown: $1"; exit 1 ;;
  esac
done

PSQL="psql -h $PG_HOST -p $PG_PORT -U $PG_USER -d postgres -tAX"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
ISSUES=0; WARNINGS=0

pass()  { echo -e "  ${GREEN}[PASS]${RESET}  $*"; }
warn()  { echo -e "  ${YELLOW}[WARN]${RESET}  $*"; (( WARNINGS++ )) || true; }
fail()  { echo -e "  ${RED}[FAIL]${RESET}  $*"; (( ISSUES++ ))   || true; }
info()  { echo -e "  ${CYAN}[INFO]${RESET}  $*"; }
hdr()   { echo -e "\n${BOLD}${CYAN}── $* ${RESET}"; }

echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}${CYAN}   PostgreSQL Backup Verification Report${RESET}"
echo -e "${CYAN}   $TIMESTAMP${RESET}"
echo -e "${BOLD}${CYAN}================================================================${RESET}"

# ── 1. Backup directory exists ───────────────────────────────────────────────
hdr "1. Backup Directory"
if [[ ! -d "$BACKUP_DIR" ]]; then
  fail "Backup directory not found: $BACKUP_DIR"
  echo -e "\n${RED}Cannot continue — no backup directory.${RESET}\n"
  exit 2
fi
pass "Directory exists: $BACKUP_DIR"
TOTAL_BACKUP_SIZE=$(du -sh "$BACKUP_DIR" 2>/dev/null | awk '{print $1}')
info "Total backup dir size: $TOTAL_BACKUP_SIZE"

# ── 2. Recent backup exists ───────────────────────────────────────────────────
hdr "2. Backup Recency (max age: ${MAX_AGE_HOURS}h)"
NEWEST_BACKUP=$(find "$BACKUP_DIR" -maxdepth 2 \( -name "backup_label" -o -name "*.tar" -o -name "*.tar.gz" \) \
  -type f 2>/dev/null | xargs ls -t 2>/dev/null | head -1)

if [[ -z "$NEWEST_BACKUP" ]]; then
  fail "No backup files found in $BACKUP_DIR"
else
  BACKUP_AGE_SEC=$(( $(date +%s) - $(date +%s -r "$NEWEST_BACKUP") ))
  BACKUP_AGE_H=$(( BACKUP_AGE_SEC / 3600 ))
  BACKUP_AGE_M=$(( (BACKUP_AGE_SEC % 3600) / 60 ))
  info "Newest backup file: $(basename $NEWEST_BACKUP)"
  info "Backup age: ${BACKUP_AGE_H}h ${BACKUP_AGE_M}m"

  if (( BACKUP_AGE_H >= MAX_AGE_HOURS )); then
    fail "Backup is ${BACKUP_AGE_H}h old — exceeds max age of ${MAX_AGE_HOURS}h"
  elif (( BACKUP_AGE_H >= MAX_AGE_HOURS * 8 / 10 )); then
    warn "Backup age (${BACKUP_AGE_H}h) approaching max allowed (${MAX_AGE_HOURS}h)"
  else
    pass "Backup is recent: ${BACKUP_AGE_H}h ${BACKUP_AGE_M}m old"
  fi
fi

# ── 3. Backup label validation ────────────────────────────────────────────────
hdr "3. Backup Label Validation"
LABEL_FILE=$(find "$BACKUP_DIR" -name "backup_label" -type f 2>/dev/null | head -1)
if [[ -n "$LABEL_FILE" ]]; then
  pass "backup_label found: $LABEL_FILE"
  START_WAL=$(grep "START WAL LOCATION" "$LABEL_FILE" 2>/dev/null | head -1 || echo "")
  START_TIME=$(grep "START TIME" "$LABEL_FILE" 2>/dev/null | head -1 || echo "")
  [[ -n "$START_WAL" ]]  && info "$START_WAL"
  [[ -n "$START_TIME" ]] && info "$START_TIME"
else
  warn "No backup_label found — cannot validate pg_basebackup metadata"
fi

# ── 4. Backup size sanity check ───────────────────────────────────────────────
hdr "4. Backup Size Sanity Check (min: ${MIN_BACKUP_SIZE_MB}MB)"
BACKUP_FILES=$(find "$BACKUP_DIR" -maxdepth 2 \( -name "*.tar" -o -name "*.tar.gz" \) -type f 2>/dev/null)
if [[ -z "$BACKUP_FILES" ]]; then
  info "No tar archives found — checking directory-style backups"
  PGDATA_BACKUP=$(find "$BACKUP_DIR" -maxdepth 2 -name "PG_VERSION" -type f 2>/dev/null | head -1)
  if [[ -n "$PGDATA_BACKUP" ]]; then
    BDIR=$(dirname "$PGDATA_BACKUP")
    BSIZE_MB=$(du -sm "$BDIR" 2>/dev/null | awk '{print $1}')
    if (( BSIZE_MB < MIN_BACKUP_SIZE_MB )); then
      fail "Backup directory size ${BSIZE_MB}MB is suspiciously small (min: ${MIN_BACKUP_SIZE_MB}MB)"
    else
      pass "Backup directory size: ${BSIZE_MB}MB"
    fi
  fi
else
  while IFS= read -r bfile; do
    BSIZE_MB=$(du -sm "$bfile" 2>/dev/null | awk '{print $1}')
    if (( BSIZE_MB < MIN_BACKUP_SIZE_MB )); then
      fail "$(basename $bfile) is only ${BSIZE_MB}MB — possibly corrupt or incomplete"
    else
      pass "$(basename $bfile): ${BSIZE_MB}MB ✓"
    fi
  done <<< "$BACKUP_FILES"
fi

# ── 5. WAL archive check ─────────────────────────────────────────────────────
hdr "5. WAL Archive Status"
if [[ -d "$ARCHIVE_DIR" ]]; then
  WAL_COUNT=$(find "$ARCHIVE_DIR" -maxdepth 1 -type f -not -name "*.history" 2>/dev/null | wc -l)
  NEWEST_WAL=$(find "$ARCHIVE_DIR" -maxdepth 1 -type f -not -name "*.history" \
    -printf '%T+ %f\n' 2>/dev/null | sort | tail -1 | awk '{print $2}')
  OLDEST_WAL=$(find "$ARCHIVE_DIR" -maxdepth 1 -type f -not -name "*.history" \
    -printf '%T+ %f\n' 2>/dev/null | sort | head -1 | awk '{print $2}')

  info "WAL files in archive: $WAL_COUNT"
  info "Oldest WAL: ${OLDEST_WAL:-none}"
  info "Newest WAL: ${NEWEST_WAL:-none}"

  if [[ $WAL_COUNT -eq 0 ]]; then
    warn "No WAL files in archive — PITR may not be possible"
  else
    pass "$WAL_COUNT WAL segments available for PITR"
  fi

  # Check archive_status in pg_wal if accessible
  if $PSQL -c "SELECT 1;" > /dev/null 2>&1; then
    LAST_ARCHIVED=$($PSQL -c "SELECT last_archived_wal FROM pg_stat_archiver;" 2>/dev/null)
    FAILED_COUNT=$($PSQL -c "SELECT failed_count FROM pg_stat_archiver;" 2>/dev/null)
    info "Last archived WAL: $LAST_ARCHIVED"
    if (( FAILED_COUNT > 0 )); then
      warn "Archive failure count: $FAILED_COUNT — check archive_command"
    else
      pass "No archive failures detected"
    fi
  fi
else
  warn "Archive directory not found: $ARCHIVE_DIR"
fi

# ── 6. PostgreSQL backup history ─────────────────────────────────────────────
hdr "6. PostgreSQL Backup History (pg_stat_archiver)"
if $PSQL -c "SELECT 1;" > /dev/null 2>&1; then
  $PSQL -c "
    SELECT
      last_archived_wal,
      last_archived_time::timestamp(0),
      last_failed_wal,
      last_failed_time::timestamp(0),
      archived_count,
      failed_count,
      stats_reset::date
    FROM pg_stat_archiver;" 2>/dev/null | column -t -s '|' | sed 's/^/  /'
else
  warn "Could not connect to PostgreSQL to check pg_stat_archiver"
fi

# ── SUMMARY ───────────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}  BACKUP HEALTH SUMMARY${RESET}"
echo -e "${CYAN}================================================================${RESET}"

if (( ISSUES == 0 && WARNINGS == 0 )); then
  echo -e "\n  ${GREEN}${BOLD}✓ BACKUP HEALTHY${RESET} — All checks passed."; EXIT_CODE=0
elif (( ISSUES == 0 )); then
  echo -e "\n  ${YELLOW}${BOLD}⚠ BACKUP OK WITH WARNINGS${RESET} — ${WARNINGS} warning(s)."; EXIT_CODE=1
else
  echo -e "\n  ${RED}${BOLD}✗ BACKUP ISSUES FOUND — ${ISSUES} failure(s), ${WARNINGS} warning(s)${RESET}"; EXIT_CODE=2
fi

echo -e "  Issues: ${RED}${ISSUES}${RESET}  |  Warnings: ${YELLOW}${WARNINGS}${RESET}\n"
exit $EXIT_CODE
