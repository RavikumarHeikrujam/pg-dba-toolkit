#!/bin/bash
# =============================================================================
# pg_version_inventory.sh — PostgreSQL Fleet Version Inventory
# Author : Ravi | PostgreSQL DBA
# Version: 1.0
# Usage  : ./pg_version_inventory.sh [--hosts-file hosts.txt] [--output csv|table]
#
# What it does:
#   Connects to a list of PostgreSQL hosts and collects:
#   - Full version string
#   - Major version
#   - Server start time / uptime
#   - Data directory
#   - Max connections
#   - Replication role (primary/standby)
#   Outputs: formatted table or CSV for Excel/reporting
#
# hosts.txt format (one per line):
#   hostname:port:dbname:username
#   e.g.  pghost1:5432:postgres:postgres
# =============================================================================

set -uo pipefail

# ---------- defaults ----------
HOSTS_FILE="${1:-hosts.txt}"
OUTPUT_FORMAT="${2:-table}"    # table | csv
TIMEOUT=5
TIMESTAMP=$(date '+%Y%m%d_%H%M%S')
REPORT_FILE="pg_inventory_${TIMESTAMP}.csv"

# ---------- colours ----------
BOLD='\033[1m'; CYAN='\033[0;36m'; GREEN='\033[0;32m'
RED='\033[0;31m'; YELLOW='\033[1;33m'; RESET='\033[0m'

# ---------- helpers ----------
psql_query() {
  local host=$1 port=$2 db=$3 user=$4 query=$5
  PGCONNECT_TIMEOUT=$TIMEOUT psql -h "$host" -p "$port" -d "$db" -U "$user" \
    -tAX -c "$query" 2>/dev/null
}

# ---------- print header ----------
echo ""
echo -e "${BOLD}${CYAN}================================================================${RESET}"
echo -e "${BOLD}${CYAN}   PostgreSQL Fleet Version Inventory${RESET}"
echo -e "${CYAN}   Generated: $(date '+%Y-%m-%d %H:%M:%S')${RESET}"
echo -e "${BOLD}${CYAN}================================================================${RESET}"

# ---------- check hosts file ----------
if [[ ! -f "$HOSTS_FILE" ]]; then
  echo ""
  echo -e "${YELLOW}No hosts file found at: $HOSTS_FILE${RESET}"
  echo ""
  echo "Creating sample hosts.txt ..."
  cat > hosts.txt <<'EOF'
# PostgreSQL Fleet Hosts
# Format: hostname:port:dbname:username
# Lines starting with # are ignored
#
# Examples:
localhost:5432:postgres:postgres
# pgprod1.internal:5432:postgres:monitoring_user
# pgprod2.internal:5433:postgres:monitoring_user
# pgstandby1.internal:5432:postgres:monitoring_user
EOF
  echo "Created hosts.txt with sample content. Edit it and re-run."
  echo ""
fi

# ---------- CSV header ----------
echo "host,port,status,pg_version,major_version,role,uptime_days,max_connections,data_directory,server_start" \
  > "$REPORT_FILE"

# ---------- table header ----------
if [[ "$OUTPUT_FORMAT" == "table" ]]; then
  printf "\n%-25s %-6s %-8s %-12s %-8s %-10s %s\n" \
    "HOST" "PORT" "STATUS" "VERSION" "ROLE" "UPTIME" "CONNECTIONS"
  printf '%0.s─' {1..90}; echo ""
fi

TOTAL=0; SUCCESS=0; FAILED=0

# ---------- process each host ----------
while IFS= read -r line; do
  # Skip comments and blank lines
  [[ "$line" =~ ^#.*$ || -z "${line// /}" ]] && continue

  IFS=':' read -r HOST PORT DB USER <<< "$line"
  PORT="${PORT:-5432}"
  DB="${DB:-postgres}"
  USER="${USER:-postgres}"
  (( TOTAL++ )) || true

  # Try to connect
  PG_VER=$(psql_query "$HOST" "$PORT" "$DB" "$USER" "SELECT version();")

  if [[ -z "$PG_VER" ]]; then
    (( FAILED++ )) || true
    STATUS="OFFLINE"
    if [[ "$OUTPUT_FORMAT" == "table" ]]; then
      printf "%-25s %-6s ${RED}%-8s${RESET}\n" "$HOST" "$PORT" "OFFLINE"
    fi
    echo "${HOST},${PORT},OFFLINE,N/A,N/A,N/A,N/A,N/A,N/A,N/A" >> "$REPORT_FILE"
    continue
  fi

  (( SUCCESS++ )) || true

  # Collect details
  MAJOR=$(psql_query "$HOST" "$PORT" "$DB" "$USER" "SHOW server_version;" | cut -d. -f1)
  ROLE=$(psql_query "$HOST" "$PORT" "$DB" "$USER" \
    "SELECT CASE WHEN pg_is_in_recovery() THEN 'standby' ELSE 'primary' END;")
  MAX_CONN=$(psql_query "$HOST" "$PORT" "$DB" "$USER" "SHOW max_connections;")
  DATA_DIR=$(psql_query "$HOST" "$PORT" "$DB" "$USER" "SHOW data_directory;" 2>/dev/null || echo "N/A")
  START_TIME=$(psql_query "$HOST" "$PORT" "$DB" "$USER" \
    "SELECT pg_postmaster_start_time()::date;")
  UPTIME_DAYS=$(psql_query "$HOST" "$PORT" "$DB" "$USER" \
    "SELECT EXTRACT(DAY FROM now() - pg_postmaster_start_time())::int;")

  # Short version string
  SHORT_VER=$(echo "$PG_VER" | grep -oE 'PostgreSQL [0-9]+\.[0-9]+' | head -1)

  if [[ "$OUTPUT_FORMAT" == "table" ]]; then
    ROLE_COLOR=$GREEN
    [[ "$ROLE" == "standby" ]] && ROLE_COLOR=$YELLOW
    printf "%-25s %-6s ${GREEN}%-8s${RESET} %-12s ${ROLE_COLOR}%-8s${RESET} %-10s %s/%s\n" \
      "$HOST" "$PORT" "ONLINE" "$SHORT_VER" "$ROLE" \
      "${UPTIME_DAYS}d" "" "$MAX_CONN"
  fi

  echo "${HOST},${PORT},ONLINE,${SHORT_VER},${MAJOR},${ROLE},${UPTIME_DAYS},${MAX_CONN},${DATA_DIR},${START_TIME}" \
    >> "$REPORT_FILE"

done < "$HOSTS_FILE"

# ---------- summary ----------
if [[ "$OUTPUT_FORMAT" == "table" ]]; then
  printf '%0.s─' {1..90}; echo ""
fi

echo ""
echo -e "${BOLD}  Summary:${RESET}"
echo -e "  Total hosts  : ${TOTAL}"
echo -e "  Online       : ${GREEN}${SUCCESS}${RESET}"
echo -e "  Offline      : ${RED}${FAILED}${RESET}"
echo ""
echo -e "  CSV report saved: ${CYAN}${REPORT_FILE}${RESET}"
echo ""
echo -e "${BOLD}  Version Distribution (online hosts):${RESET}"

# Version distribution from CSV
if command -v awk &>/dev/null && [[ -f "$REPORT_FILE" ]]; then
  awk -F',' 'NR>1 && $3=="ONLINE" {print $5}' "$REPORT_FILE" \
    | sort | uniq -c | sort -rn \
    | awk '{printf "  PostgreSQL %-4s  :  %d instance(s)\n", $2, $1}'
fi

echo ""
