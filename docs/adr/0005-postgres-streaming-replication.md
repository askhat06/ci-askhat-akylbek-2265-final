# ADR-0005: Self-hosted PostgreSQL 18, asynchronous streaming replication, manual promotion

- Status: accepted
- Date: 2026-12-06

## Context
Variant: PostgreSQL on VMs (primary + replica), RPO 4 h, RTO 30 min. Managed DBs are not allowed.

## Decision
- PostgreSQL 18 (PGDG) on two VMs: `db-a` (primary, zone a, 10.92.20.10) and `db-b` (replica, zone b, 10.92.20.11). Data lives on a separate pd-balanced disk mounted at `/var/lib/postgresql`.
- **Asynchronous physical streaming replication** with a replication slot (`replica1`, `max_slot_wal_keep_size = 2GB`). The replica is cloned with `pg_basebackup -R` by its startup script.
- **Failover is manual and scripted:** `pg-promote` on the replica, then point the app's `postgres` EndpointSlice at 10.92.20.11. The old primary rejoins with `pg-rejoin`.
- **Backups:** a disk snapshot every 4 h (resource policy, 30-day retention) and a `pg_dump -Fc` every 4 h to `gs://<prefix>-data/backups/` (30-day lifecycle).
- **Password policy in the database:** `passwordcheck` with `passwordcheck.min_password_length = 12` (a PostgreSQL 18 setting). The variant says no symbol is required. passwordcheck still requires a non-letter, which digits satisfy.

## Alternatives considered
- **Synchronous replication:** zero data loss, but every write waits for the other zone, and the primary stalls when the replica is down.
- **Patroni + etcd (automatic failover):** the right production answer. It needs 3 more members for quorum, which does not fit 8 vCPUs.
- **Logical replication:** more flexible, but it does not copy DDL or sequences. Physical replication is the standard for HA.

## Consequences
- RPO in practice is seconds (async lag) for a primary failure, and 4 h in the worst case (both nodes lost → restore from the last dump or snapshot).
- RTO is the time to notice (alert), promote (seconds), and patch the endpoint (seconds). The drill measures it against 30 min.
- The old primary must not be restarted as a primary after a failover (split brain). The runbook says so, and the app only follows the EndpointSlice.
