# WAL Archive Disk Space Monitor

A production-ready shell script to monitor PostgreSQL WAL archive disk usage and alert before disk exhaustion causes replication failures or backup gaps.

## Why This Exists

WAL archive disk exhaustion is one of the most dangerous silent failures in PostgreSQL. When the archive disk fills up, `archive_command` starts failing — but PostgreSQL keeps running and accumulating WAL in `pg_wal`, which then fills the data disk. The result: a complete crash with potential data loss.

This script was born from a real production incident involving a 700+ instance PostgreSQL fleet.

## Features

- Checks archive mount disk usage (used %, free space)
- Counts unarchived WAL files in `pg_wal`
- Shows oldest and newest archived WAL segments
- Configurable warning and critical thresholds
- Nagios/Icinga-compatible exit codes (0/1/2)
- Appends to log file for audit trail
- Actionable remediation hints on alert

## Usage

```bash
chmod +x wal_monitor.sh

# Basic run (defaults: warn=70%, crit=85%)
./wal_monitor.sh

# Custom thresholds
./wal_monitor.sh --warn 60 --crit 80

# Custom paths
./wal_monitor.sh \
  --pgdata /var/lib/postgresql/14/main \
  --archive /mnt/pg-archive \
  --warn 65 --crit 85
```

## Environment Variables

| Variable | Default | Description |
|---|---|---|
| `PGDATA` | `/var/lib/postgresql/data` | PostgreSQL data directory |
| `ARCHIVE_DIR` | `/var/lib/postgresql/archive` | WAL archive directory |

## Cron Example

```cron
# Check every 15 minutes
*/15 * * * * /opt/dba-scripts/wal_monitor.sh --warn 70 --crit 85 >> /dev/null 2>&1
```

## Exit Codes

| Code | Meaning |
|---|---|
| 0 | OK — usage below warning threshold |
| 1 | WARNING — usage approaching critical |
| 2 | CRITICAL — immediate action required |

## Tested On

- PostgreSQL 12, 14, 15, 16, 17
- RHEL 8, RHEL 9
- EDB Postgres Advanced Server
