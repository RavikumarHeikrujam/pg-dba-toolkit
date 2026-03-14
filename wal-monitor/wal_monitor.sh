#!/bin/bash
# =============================================================================
# wal_monitor.sh — PostgreSQL WAL Archive Disk Space Monitor
# Author : Ravi | PostgreSQL DBA
# Version: 1.0
# Usage  : ./wal_monitor.sh [--warn 70] [--crit 85] [--pgdata /var/lib/pgsql/data]
#
# What it does:
#   - Checks WAL archive directory disk usage
#   - Alerts when usage crosses warning/critical thresholds
#   - Shows oldest and newest WAL segments
#   - Counts unarchived WAL files in pg_wal
#   - Outputs clean status report; exits with Nagios-compatible codes
# =============================================================================

set -euo pipefail

# ---------- defaults ----------
WARN_PCT=70
CRIT_PCT=85
PGDATA="${PGDATA:-/var/lib/postgresql/data}"
ARCHIVE_DIR="${ARCHIVE_DIR:-/var/lib/postgresql/archive}"
LOG_FILE="/var/log/postgresql/wal_monitor.log"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')

# ---------- colours ----------
RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

# ---------- parse args ----------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --warn)   WARN_PCT="$2";    shift 2 ;;
    --crit)   CRIT_PCT="$2";    shift 2 ;;
    --pgdata) PGDATA="$2";      shift 2 ;;
    --archive)ARCHIVE_DIR="$2"; shift 2 ;;
    --help)
      echo "Usage: $0 [--warn PCT] [--crit PCT] [--pgdata PATH] [--archive PATH]"
      exit 0 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

# ---------- helper functions ----------
log() { echo "[$TIMESTAMP] $*" >> "$LOG_FILE" 2>/dev/null || true; }

bytes_to_human() {
  local bytes=$1
  if   (( bytes >= 1073741824 )); then printf "%.2f GB" "$(echo "$bytes 1073741824" | awk '{printf "%.2f", $1/$2}')";
  elif (( bytes >= 1048576    )); then printf "%.2f MB" "$(echo "$bytes 1048576"    | awk '{printf "%.2f", $1/$2}')";
  elif (( bytes >= 1024       )); then printf "%.2f KB" "$(echo "$bytes 1024"       | awk '{printf "%.2f", $1/$2}')";
  else printf "%d B" "$bytes"; fi
}

print_header() {
  echo ""
  echo -e "${BOLD}${CYAN}================================================================${RESET}"
  echo -e "${BOLD}${CYAN}   PostgreSQL WAL Archive Monitor${RESET}"
  echo -e "${CYAN}   $TIMESTAMP${RESET}"
  echo -e "${BOLD}${CYAN}================================================================${RESET}"
}

check_dir_exists() {
  local dir=$1 label=$2
  if [[ ! -d "$dir" ]]; then
    echo -e "${RED}[ERROR] $label directory not found: $dir${RESET}"
    log "ERROR: $label directory not found: $dir"
    exit 2
  fi
}

# ---------- main ----------
print_header

# 1. Validate directories
check_dir_exists "$PGDATA"      "PGDATA"
check_dir_exists "$ARCHIVE_DIR" "Archive"

# 2. Disk usage of archive directory
DISK_INFO=$(df -B1 "$ARCHIVE_DIR" | tail -1)
TOTAL_BYTES=$(echo "$DISK_INFO" | awk '{print $2}')
USED_BYTES=$(echo  "$DISK_INFO" | awk '{print $3}')
FREE_BYTES=$(echo  "$DISK_INFO" | awk '{print $4}')
USED_PCT=$(echo   "$DISK_INFO" | awk '{print $5}' | tr -d '%')

TOTAL_H=$(bytes_to_human "$TOTAL_BYTES")
USED_H=$(bytes_to_human  "$USED_BYTES")
FREE_H=$(bytes_to_human  "$FREE_BYTES")

# 3. WAL file counts
PG_WAL_DIR="${PGDATA}/pg_wal"
WAL_FILE_COUNT=0
[[ -d "$PG_WAL_DIR" ]] && WAL_FILE_COUNT=$(find "$PG_WAL_DIR" -maxdepth 1 -type f -not -name "*.history" | wc -l)

ARCHIVE_COUNT=$(find "$ARCHIVE_DIR" -maxdepth 1 -type f | wc -l)

# 4. Oldest and newest WAL in archive
OLDEST_WAL="N/A"; NEWEST_WAL="N/A"
if (( ARCHIVE_COUNT > 0 )); then
  OLDEST_WAL=$(find "$ARCHIVE_DIR" -maxdepth 1 -type f -printf '%T+ %f\n' 2>/dev/null | sort | head -1 | awk '{print $2}')
  NEWEST_WAL=$(find "$ARCHIVE_DIR" -maxdepth 1 -type f -printf '%T+ %f\n' 2>/dev/null | sort | tail -1 | awk '{print $2}')
fi

# 5. Archive directory size
ARCHIVE_SIZE_BYTES=$(du -sb "$ARCHIVE_DIR" 2>/dev/null | awk '{print $1}')
ARCHIVE_SIZE_H=$(bytes_to_human "$ARCHIVE_SIZE_BYTES")

# 6. Determine status
if   (( USED_PCT >= CRIT_PCT )); then STATUS="CRITICAL"; COLOR=$RED
elif (( USED_PCT >= WARN_PCT )); then STATUS="WARNING";  COLOR=$YELLOW
else                                  STATUS="OK";        COLOR=$GREEN
fi

# 7. Print report
echo ""
echo -e "${BOLD}  DISK USAGE — Archive Mount${RESET}"
echo    "  ┌─────────────────────────────────┐"
printf  "  │  Total  : %-22s│\n" "$TOTAL_H"
printf  "  │  Used   : %-22s│\n" "$USED_H"
printf  "  │  Free   : %-22s│\n" "$FREE_H"
printf  "  │  Used%% : %-22s│\n" "${USED_PCT}%"
echo    "  └─────────────────────────────────┘"

echo ""
echo -e "${BOLD}  WAL FILES${RESET}"
printf  "  ├  pg_wal unarchived  : %d\n"       "$WAL_FILE_COUNT"
printf  "  ├  Archive total      : %d files\n" "$ARCHIVE_COUNT"
printf  "  ├  Archive size       : %s\n"       "$ARCHIVE_SIZE_H"
printf  "  ├  Oldest WAL         : %s\n"       "$OLDEST_WAL"
printf  "  └  Newest WAL         : %s\n"       "$NEWEST_WAL"

echo ""
echo -e "  STATUS: ${COLOR}${BOLD}[ ${STATUS} ]${RESET} — Disk at ${USED_PCT}%  (warn=${WARN_PCT}% crit=${CRIT_PCT}%)"
echo ""

# 8. Recommendations
if [[ "$STATUS" == "CRITICAL" ]]; then
  echo -e "${RED}  ACTIONS REQUIRED:${RESET}"
  echo    "  → Check if pg_archive_cleanup can remove old WAL segments"
  echo    "  → Verify base backups exist before deleting any WAL"
  echo    "  → Run: pg_archivecleanup <archive_dir> <oldest_needed_wal>"
  echo    "  → Consider expanding archive volume immediately"
elif [[ "$STATUS" == "WARNING" ]]; then
  echo -e "${YELLOW}  RECOMMENDATIONS:${RESET}"
  echo    "  → Plan for archive cleanup or volume expansion soon"
  echo    "  → Confirm latest successful base backup timestamp"
fi

log "STATUS=$STATUS USED_PCT=${USED_PCT}% ARCHIVE_FILES=$ARCHIVE_COUNT PG_WAL_FILES=$WAL_FILE_COUNT"

# 9. Exit codes (Nagios-compatible)
case "$STATUS" in
  OK)       exit 0 ;;
  WARNING)  exit 1 ;;
  CRITICAL) exit 2 ;;
esac
