# pg-dba-toolkit

> Production-tested PostgreSQL DBA scripts built from 5+ years managing a 700+ instance fleet.

A collection of battle-hardened tools for PostgreSQL DBAs — covering WAL monitoring, autovacuum analysis, performance tuning, patch readiness checks, and fleet management.

---

## Tools

| Script | Type | What it does |
|---|---|---|
| [`wal-monitor/wal_monitor.sh`](wal-monitor/) | Shell | WAL archive disk space monitor with Nagios-compatible alerts |
| [`vacuum-analyzer/vacuum_analyzer.sql`](vacuum-analyzer/) | SQL | 7-section autovacuum health report with wraparound risk |
| [`slow-query-finder/slow_query_finder.sql`](slow-query-finder/) | SQL | Slow query analysis, lock waits, cache hit, unused indexes |
| [`health-dashboard/db_health_dashboard.sh`](health-dashboard/) | Shell+HTML | Generates a self-contained HTML health dashboard |
| [`patch-readiness/patch_readiness.sh`](patch-readiness/) | Shell | Pre-patch checklist — 10 checks, clear READY/NOT READY verdict |
| [`version-inventory/pg_version_inventory.sh`](version-inventory/) | Shell | Scans a fleet of hosts, outputs version/role/uptime CSV |
| [`pgbouncer-monitor/pgbouncer_monitor.sh`](pgbouncer-monitor/) | Shell | pgBouncer pool utilization, wait queues, per-database stats |
| [`replication-lag-alerter/replication_lag_alerter.sh`](replication-lag-alerter/) | Shell | Primary/standby lag monitoring with configurable thresholds |
| [`bloat-calculator/bloat_calculator.sql`](bloat-calculator/) | SQL | Table and index bloat estimates with VACUUM/REINDEX guidance |
| [`backup-verifier/backup_verifier.sh`](backup-verifier/) | Shell | Backup age, size sanity, WAL continuity, archiver health check |
| [`idle-connection-killer/kill_idle_connections.sh`](idle-connection-killer/) | Shell | Safe idle connection terminator with dry-run mode and whitelist |
| [`size-growth-tracker/size_growth_tracker.sql`](size-growth-tracker/) | SQL | Database, table, index, TOAST sizes and write activity signals |
| [`index-recommender/index_recommender.sql`](index-recommender/) | SQL | Unused, duplicate, low-efficiency indexes + DROP statements |
| [`hba-auditor/hba_auditor.sh`](hba-auditor/) | Shell | pg_hba.conf security audit with scoring and risk flags |

---

## Quick Start

```bash
git clone https://github.com/RavikumarHeikrujam/pg-dba-toolkit.git
cd pg-dba-toolkit

# WAL monitor
chmod +x wal-monitor/wal_monitor.sh
./wal-monitor/wal_monitor.sh --warn 70 --crit 85

# Pre-patch check
chmod +x patch-readiness/patch_readiness.sh
./patch-readiness/patch_readiness.sh --host pgprod1 --port 5432

# Vacuum analysis
psql -U postgres -d mydb -f vacuum-analyzer/vacuum_analyzer.sql

# Slow query report
psql -U postgres -d mydb -f slow-query-finder/slow_query_finder.sql

# HTML health dashboard
chmod +x health-dashboard/db_health_dashboard.sh
./health-dashboard/db_health_dashboard.sh --host pgprod1
# Opens pg_health_YYYYMMDD_HHMM.html

# Version inventory (edit hosts.txt first)
chmod +x version-inventory/pg_version_inventory.sh
./version-inventory/pg_version_inventory.sh hosts.txt
```

---

## Requirements

- PostgreSQL 12+ (most scripts work on 10+)
- psql client on PATH
- Bash 4+
- RHEL 7/8/9 or any Linux distro
- `pg_stat_statements` extension for slow query finder

---

## Background

These scripts grew out of daily DBA operations supporting a Michelin production PostgreSQL fleet of 700+ instances across versions 9.x–17.x on RHEL8/9. The WAL monitor was born directly from a production disk exhaustion incident.

Every script is designed to be:
- **Safe to run** — read-only queries, no destructive operations
- **Readable** — well-commented, easy to adapt
- **Actionable** — output tells you what to do, not just what's wrong

---

## Author

**Ravi** — Senior PostgreSQL DBA | Bengaluru, India  
5+ years · 700+ PostgreSQL instances · RHEL8/9 · EDB · Azure AZ-900

Open to: Full-time roles · Consulting · Freelance DBA work  
Platforms: PostgreSQL, MS SQL Server, Oracle, MySQL

---

## License

MIT — use freely, attribution appreciated.
