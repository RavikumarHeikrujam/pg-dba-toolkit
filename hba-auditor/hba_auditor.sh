#!/bin/bash
# =============================================================================
# hba_auditor.sh — PostgreSQL pg_hba.conf Security Auditor
# Author : Ravikumar Heikrujam | PostgreSQL DBA
# Version: 1.0
# Usage  : ./hba_auditor.sh [--pgdata /var/lib/postgresql/data]
#
# What it does:
#   - Parses pg_hba.conf and flags security risks
#   - Detects: trust auth, wildcard IPs, unencrypted methods
#   - Identifies dangerous combinations (trust + all users + all DBs)
#   - Checks for scram-sha-256 vs md5 (md5 is weaker)
#   - Reports current active rules from pg_hba_file_rules view
#   - Outputs security score and recommendations
# =============================================================================

set -euo pipefail

PGDATA="${PGDATA:-/var/lib/postgresql/data}"
PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_USER="${PG_USER:-postgres}"

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --pgdata) PGDATA="$2"; shift 2 ;;
    --host)   PG_HOST="$2"; shift 2 ;;
    --port)   PG_PORT="$2"; shift 2 ;;
    --user)   PG_USER="$2"; shift 2 ;;
    *) echo "Unknown: $1"; exit 1 ;;
  esac
done

PSQL="psql -h $PG_HOST -p $PG_PORT -U $PG_USER -d postgres -tAX"
HBA_FILE="${PGDATA}/pg_hba.conf"
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
SCORE=100
ISSUES=0; WARNINGS=0

crit()  { echo -e "  ${RED}[CRITICAL]${RESET} $*"; (( SCORE -= 20 )) || true; (( ISSUES++ )) || true; }
warn()  { echo -e "  ${YELLOW}[WARNING] ${RESET} $*"; (( SCORE -= 5 ))  || true; (( WARNINGS++ )) || true; }
pass()  { echo -e "  ${GREEN}[OK]      ${RESET} $*"; }
info()  { echo -e "  ${CYAN}[INFO]    ${RESET} $*"; }
hdr()   { echo -e "\n${BOLD}${CYAN}── $* ${RESET}"; }

echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}${CYAN}   pg_hba.conf Security Audit${RESET}"
echo -e "${CYAN}   $TIMESTAMP${RESET}"
echo -e "${BOLD}${CYAN}================================================================${RESET}"

# ── 1. File check ────────────────────────────────────────────────────────────
hdr "1. File Access"
if [[ ! -f "$HBA_FILE" ]]; then
  echo -e "${YELLOW}  Cannot read ${HBA_FILE} directly — using pg_hba_file_rules view${RESET}"
  USE_VIEW=true
else
  info "Reading: $HBA_FILE"
  FILE_PERMS=$(stat -c "%a %U %G" "$HBA_FILE" 2>/dev/null || stat -f "%p %Su %Sg" "$HBA_FILE" 2>/dev/null)
  info "Permissions: $FILE_PERMS"

  PERM_OCTAL=$(echo "$FILE_PERMS" | awk '{print $1}' | tail -c 4)
  if [[ "$PERM_OCTAL" != "600" && "$PERM_OCTAL" != "640" ]]; then
    warn "pg_hba.conf permissions are $PERM_OCTAL — recommend 600 (owner-only)"
  else
    pass "File permissions are restrictive ($PERM_OCTAL)"
  fi
  USE_VIEW=false
fi

# ── 2. Parse rules ─────────────────────────────────────────────────────────
hdr "2. Authentication Rule Analysis"

LINE_NUM=0
TRUST_COUNT=0
MD5_COUNT=0
SCRAM_COUNT=0
PASSWORD_COUNT=0
WILDCARD_IP_COUNT=0

if [[ "$USE_VIEW" == "false" ]]; then
  while IFS= read -r line; do
    (( LINE_NUM++ )) || true
    # Skip comments and blank lines
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ -z "${line// /}" ]] && continue

    # Parse fields
    TYPE=$(echo "$line" | awk '{print $1}')
    DATABASE=$(echo "$line" | awk '{print $2}')
    USER=$(echo "$line" | awk '{print $3}')
    ADDRESS=$(echo "$line" | awk '{print $4}')
    METHOD=$(echo "$line" | awk '{print $5}' | cut -d' ' -f1)

    [[ -z "$TYPE" ]] && continue

    # trust method — most dangerous
    if [[ "${METHOD,,}" == "trust" ]]; then
      (( TRUST_COUNT++ )) || true
      if [[ "$DATABASE" == "all" && "$USER" == "all" ]]; then
        crit "Line ${LINE_NUM}: TRUST for ALL users on ALL databases from ${ADDRESS} — SEVERE RISK"
      elif [[ "$USER" == "all" ]]; then
        crit "Line ${LINE_NUM}: TRUST for ALL users on ${DATABASE} from ${ADDRESS}"
      else
        warn "Line ${LINE_NUM}: TRUST auth for user=${USER} db=${DATABASE} addr=${ADDRESS}"
      fi
    fi

    # password (sends in cleartext)
    if [[ "${METHOD,,}" == "password" ]]; then
      (( PASSWORD_COUNT++ )) || true
      warn "Line ${LINE_NUM}: METHOD=password sends credentials in CLEARTEXT — use scram-sha-256"
    fi

    # md5 (weaker than scram)
    if [[ "${METHOD,,}" == "md5" ]]; then
      (( MD5_COUNT++ )) || true
      warn "Line ${LINE_NUM}: METHOD=md5 — upgrade to scram-sha-256 (PostgreSQL 10+)"
    fi

    # scram-sha-256 (good)
    if [[ "${METHOD,,}" == "scram-sha-256" ]]; then
      (( SCRAM_COUNT++ )) || true
    fi

    # Wildcard addresses
    if [[ "$ADDRESS" == "0.0.0.0/0" || "$ADDRESS" == "::/0" ]]; then
      (( WILDCARD_IP_COUNT++ )) || true
      if [[ "${METHOD,,}" == "trust" ]]; then
        crit "Line ${LINE_NUM}: TRUST from ANY IP (${ADDRESS}) — immediate action required"
      else
        warn "Line ${LINE_NUM}: Open CIDR ${ADDRESS} — restrict to specific IPs if possible"
      fi
    fi

    # local trust for non-postgres users
    if [[ "$TYPE" == "local" && "${METHOD,,}" == "trust" && "$USER" != "postgres" ]]; then
      warn "Line ${LINE_NUM}: Local TRUST for user=${USER} — prefer peer or scram-sha-256"
    fi

  done < <(grep -v '^[[:space:]]*#' "$HBA_FILE" | grep -v '^[[:space:]]*$')
fi

# ── 3. Live rules from PostgreSQL ────────────────────────────────────────────
hdr "3. Active Rules (pg_hba_file_rules)"
if $PSQL -c "SELECT 1;" > /dev/null 2>&1; then
  # Check if pg_hba_file_rules exists (PG 10+)
  HAS_VIEW=$($PSQL -c "SELECT count(*) FROM pg_views WHERE viewname='pg_hba_file_rules';" 2>/dev/null || echo 0)
  if (( HAS_VIEW > 0 )); then
    $PSQL -c "
      SELECT
        line_num,
        type,
        array_to_string(database, ',') AS database,
        array_to_string(user_name, ',') AS user_name,
        address,
        auth_method
      FROM pg_hba_file_rules
      ORDER BY line_num;" 2>/dev/null \
      | column -t -s '|' | sed 's/^/  /'
  else
    info "pg_hba_file_rules view not available (requires PostgreSQL 10+)"
  fi
else
  info "PostgreSQL not reachable — showing file-based analysis only"
fi

# ── 4. Auth method summary ────────────────────────────────────────────────────
hdr "4. Authentication Method Summary"
printf "  %-25s %s\n" "scram-sha-256 rules:" "$SCRAM_COUNT (recommended)"
printf "  %-25s %s\n" "md5 rules:" "$MD5_COUNT (should upgrade)"
printf "  %-25s %s\n" "trust rules:" "$TRUST_COUNT (dangerous!)"
printf "  %-25s %s\n" "password (cleartext):" "$PASSWORD_COUNT (dangerous!)"
printf "  %-25s %s\n" "wildcard IPs (0.0.0.0/0):" "$WILDCARD_IP_COUNT (restrict if possible)"

(( SCRAM_COUNT > 0 && TRUST_COUNT == 0 && MD5_COUNT == 0 )) && \
  pass "All non-local rules use scram-sha-256 — excellent security posture"

# ── 5. Recommendations ────────────────────────────────────────────────────────
hdr "5. Recommendations"
echo    "  1. Use scram-sha-256 for all remote connections (PostgreSQL 10+)"
echo    "  2. Use peer authentication for local OS user connections"
echo    "  3. Never use trust for remote connections"
echo    "  4. Restrict CIDR blocks to specific application server IPs"
echo    "  5. Set pg_hba.conf permissions to 600"
echo    "  6. Remove or comment unused rules"
echo    "  7. After changes: SELECT pg_reload_conf(); (no restart needed)"

# ── Score ─────────────────────────────────────────────────────────────────────
[[ $SCORE -lt 0 ]] && SCORE=0
echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}  SECURITY SCORE: ${RESET}"
if (( SCORE >= 80 )); then
  echo -e "  ${GREEN}${BOLD}${SCORE}/100 — GOOD${RESET}"
elif (( SCORE >= 50 )); then
  echo -e "  ${YELLOW}${BOLD}${SCORE}/100 — NEEDS IMPROVEMENT${RESET}"
else
  echo -e "  ${RED}${BOLD}${SCORE}/100 — CRITICAL ISSUES — ACTION REQUIRED${RESET}"
fi
echo -e "  Issues: ${RED}${ISSUES}${RESET}  |  Warnings: ${YELLOW}${WARNINGS}${RESET}"
echo ""
