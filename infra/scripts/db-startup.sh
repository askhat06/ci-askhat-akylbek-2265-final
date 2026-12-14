#!/usr/bin/env bash
# PostgreSQL node bootstrap (Debian 12). Runs on EVERY boot as the GCE startup
# script and is idempotent: first boot installs and configures, later boots
# only re-check. Role comes from instance metadata:
#   db-role        primary | replica
#   primary-host   10.92.20.10        (replica streams from here)
#   backup-bucket  <prefix>-data      (pg_dump every 4h -> backups/)
#   secret-prefix  <prefix>           (Secret Manager names <prefix>-db-*-password)
#   app-subnet     10.92.10.0/24      (k3s nodes = app clients)
#   db-subnet      10.92.20.0/24      (replication peer)
#   pg-major       18
# No secret is ever written to metadata, the image or this script: they are
# read at boot from Secret Manager with the VM's own service account.
set -euo pipefail
# output goes to the serial console + Cloud Logging via google-startup-scripts

MD=http://metadata.google.internal/computeMetadata/v1
md() { curl -fsS -H 'Metadata-Flavor: Google' "$MD/$1" 2>/dev/null || true; }
attr() { md "instance/attributes/$1"; }

ROLE=$(attr db-role)
PRIMARY_HOST=$(attr primary-host)
BUCKET=$(attr backup-bucket)
PREFIX=$(attr secret-prefix)
APP_SUBNET=$(attr app-subnet)
DB_SUBNET=$(attr db-subnet)
PG_MAJOR=$(attr pg-major); PG_MAJOR=${PG_MAJOR:-18}
PROJECT=$(md project/project-id)
: "${ROLE:?db-role metadata missing}" "${PREFIX:?secret-prefix metadata missing}"

PGROOT=/var/lib/postgresql
DATADIR=$PGROOT/$PG_MAJOR/main
CONFDIR=/etc/postgresql/$PG_MAJOR/main
SECRETS=/etc/pg-secrets
echo "role=$ROLE primary=$PRIMARY_HOST pg=$PG_MAJOR project=$PROJECT"

# ---------- 1. data disk (separate PD, snapshotted every 4h) ----------
DISK=/dev/disk/by-id/google-pgdata
for _ in $(seq 1 30); do [ -e "$DISK" ] && break; sleep 2; done
if ! blkid "$DISK" >/dev/null 2>&1; then
  mkfs.ext4 -q -m 0 -E lazy_itable_init=0,lazy_journal_init=0,discard "$DISK"
fi
UUID=$(blkid -s UUID -o value "$DISK")
mkdir -p "$PGROOT"
grep -q "$UUID" /etc/fstab || echo "UUID=$UUID $PGROOT ext4 discard,defaults,nofail 0 2" >> /etc/fstab
mountpoint -q "$PGROOT" || mount "$PGROOT"

# ---------- 2. packages (PGDG repo, PostgreSQL $PG_MAJOR, auto security updates) ----------
if ! command -v "/usr/lib/postgresql/$PG_MAJOR/bin/postgres" >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q curl ca-certificates jq unattended-upgrades
  install -d /usr/share/postgresql-common/pgdg
  curl -fsSL -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc https://www.postgresql.org/media/keys/ACCC4CF8.asc
  echo "deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt bookworm-pgdg main" \
    > /etc/apt/sources.list.d/pgdg.list
  apt-get update -q
  APT_OPTS=(-y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
  apt-get install "${APT_OPTS[@]}" postgresql-common
  # we create the cluster ourselves (replica must start from pg_basebackup)
  sed -i 's/^#\?\s*create_main_cluster.*/create_main_cluster = false/' /etc/postgresql-common/createcluster.conf
  grep -q '^create_main_cluster = false' /etc/postgresql-common/createcluster.conf || \
    echo 'create_main_cluster = false' >> /etc/postgresql-common/createcluster.conf
  apt-get install "${APT_OPTS[@]}" "postgresql-$PG_MAJOR"
  printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
    > /etc/apt/apt.conf.d/20auto-upgrades
fi
chown postgres:postgres "$PGROOT"

# Ops Agent: host metrics + PostgreSQL logs/metrics to Cloud Monitoring/Logging
if ! systemctl list-unit-files google-cloud-ops-agent.service >/dev/null 2>&1; then
  curl -fsSL -o /tmp/add-google-cloud-ops-agent-repo.sh https://dl.google.com/cloudagents/add-google-cloud-ops-agent-repo.sh
  bash /tmp/add-google-cloud-ops-agent-repo.sh --also-install || echo "WARN: ops agent install failed"
fi

# ---------- 3. secrets from Secret Manager -> /etc/pg-secrets (0400 postgres) ----------
TOKEN=$(md instance/service-accounts/default/token | jq -r .access_token)
fetch_secret() {  # $1 = short name, writes $SECRETS/$1
  local name="$PREFIX-$1" tmp="${SECRETS:?}/${1:?}.tmp"
  curl -fsS -H "Authorization: Bearer $TOKEN" \
    "https://secretmanager.googleapis.com/v1/projects/$PROJECT/secrets/$name/versions/latest:access" \
    | jq -r .payload.data | base64 -d > "$tmp"
  [ -s "$tmp" ] || { echo "secret $name is empty"; exit 1; }
  chown postgres:postgres "$tmp"; chmod 0400 "$tmp"
  mv -f "$tmp" "$SECRETS/$1"
}
install -d -m 0700 -o postgres -g postgres "$SECRETS"
for s in db-admin-password db-app-rw-password db-app-ro-password db-replication-password; do
  fetch_secret "$s"
done

# ---------- 4. replica: clone the primary once ----------
if [ "$ROLE" = "replica" ] && [ ! -f "$DATADIR/PG_VERSION" ]; then
  : "${PRIMARY_HOST:?primary-host metadata missing}"
  install -m 0600 -o postgres -g postgres /dev/null "$PGROOT/.pgpass"
  echo "$PRIMARY_HOST:5432:replication:replicator:$(cat "$SECRETS/db-replication-password")" > "$PGROOT/.pgpass"
  until pg_isready -h "$PRIMARY_HOST" -p 5432 -q; do echo "waiting for primary $PRIMARY_HOST"; sleep 10; done
  install -d -m 0700 -o postgres -g postgres "$DATADIR"
  # the slot appears a few seconds after the primary starts; pg_basebackup cleans up after a failure
  for attempt in $(seq 1 30); do
    sudo -u postgres "/usr/lib/postgresql/$PG_MAJOR/bin/pg_basebackup" -h "$PRIMARY_HOST" -U replicator \
      -D "$DATADIR" -X stream -S replica1 -R -c fast && break
    echo "pg_basebackup attempt $attempt failed, retrying"; sleep 20
  done
  [ -f "$DATADIR/PG_VERSION" ] || { echo "replica clone failed"; exit 1; }
fi
# A promoted replica (no standby.signal) keeps its data: never wipe on boot.

# ---------- 5. cluster config (re-uses an existing data dir) ----------
if [ ! -f "$CONFDIR/postgresql.conf" ]; then
  rm -rf -- "${CONFDIR:?}"
  if [ -f "$DATADIR/PG_VERSION" ]; then
    # Debian keeps postgresql.conf in /etc: create a fresh cluster for its config, then put the data back.
    mv "$DATADIR" "$DATADIR.keep"
    pg_createcluster "$PG_MAJOR" main
    rm -rf -- "${DATADIR:?}"
    mv "$DATADIR.keep" "$DATADIR"
  else
    pg_createcluster "$PG_MAJOR" main
  fi
fi

cat > "$CONFDIR/conf.d/10-platform.conf" <<CONF
listen_addresses = '*'
password_encryption = 'scram-sha-256'
ssl = on
# variant: password minimum 12, symbol not required (passwordcheck also needs a non-letter)
shared_preload_libraries = 'passwordcheck'
passwordcheck.min_password_length = 12
# replication (primary + 1 streaming replica)
wal_level = replica
max_wal_senders = 5
max_replication_slots = 5
max_slot_wal_keep_size = 2GB
hot_standby = on
wal_compression = on
# small VM
shared_buffers = 256MB
max_connections = 120
# audit
log_connections = on
log_disconnections = on
log_min_duration_statement = 500
log_line_prefix = '%m [%p] %q%u@%d from %h '
CONF

cat > "$CONFDIR/pg_hba.conf" <<HBA
# deny-by-default; only the app subnet and the peer DB node may connect, TLS only
# TYPE    DATABASE     USER        ADDRESS          METHOD
local     all          postgres                     peer map=ops
local     all          all                          scram-sha-256
hostssl   campus       app_rw      $APP_SUBNET      scram-sha-256
hostssl   campus       app_ro      $APP_SUBNET      scram-sha-256
hostssl   campus       app_ro      $DB_SUBNET       scram-sha-256
hostssl   replication  replicator  $DB_SUBNET       scram-sha-256
host      all          all         127.0.0.1/32     scram-sha-256
host      all          all         0.0.0.0/0        reject
host      all          all         ::/0             reject
HBA
# root (Ops Agent, backup timer) may act as postgres over the local socket
cat > "$CONFDIR/pg_ident.conf" <<IDENT
ops   postgres   postgres
ops   root       postgres
IDENT
chown postgres:postgres "$CONFDIR"/*.conf "$CONFDIR/conf.d/10-platform.conf"

systemctl enable "postgresql@$PG_MAJOR-main"
systemctl restart "postgresql@$PG_MAJOR-main"
for _ in $(seq 1 30); do pg_isready -q && break; sleep 2; done

IN_RECOVERY=$(sudo -u postgres psql -tAc "select pg_is_in_recovery()")

# ---------- 6. primary: roles, database, grants (idempotent) ----------
if [ "$IN_RECOVERY" = "f" ]; then
  sudo -u postgres psql -v ON_ERROR_STOP=1 -q <<SQL
-- never log a failing statement here: it would contain a password
SET log_min_error_statement = panic;
SET log_statement = 'none';
\\set admin_pw \`cat $SECRETS/db-admin-password\`
\\set rw_pw \`cat $SECRETS/db-app-rw-password\`
\\set ro_pw \`cat $SECRETS/db-app-ro-password\`
\\set repl_pw \`cat $SECRETS/db-replication-password\`
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'admin')      THEN CREATE ROLE admin LOGIN CREATEROLE CREATEDB; END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app_rw')     THEN CREATE ROLE app_rw LOGIN CONNECTION LIMIT 80; END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app_ro')     THEN CREATE ROLE app_ro LOGIN CONNECTION LIMIT 10; END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'replicator') THEN CREATE ROLE replicator LOGIN REPLICATION; END IF;
END \$\$;
ALTER ROLE admin      PASSWORD :'admin_pw';
ALTER ROLE app_rw     PASSWORD :'rw_pw';
ALTER ROLE app_ro     PASSWORD :'ro_pw';
ALTER ROLE replicator PASSWORD :'repl_pw';
SELECT 'CREATE DATABASE campus OWNER admin' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'campus')\\gexec
SELECT pg_create_physical_replication_slot('replica1') WHERE NOT EXISTS (SELECT FROM pg_replication_slots WHERE slot_name = 'replica1');
\\c campus
-- admin owns the schema objects; the app roles only get what they need
REVOKE ALL ON DATABASE campus FROM PUBLIC;
GRANT CONNECT ON DATABASE campus TO admin, app_rw, app_ro;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA public TO admin;
GRANT USAGE ON SCHEMA public TO app_rw, app_ro;
REVOKE CREATE ON SCHEMA public FROM app_rw;
-- the table the app would create (app/db.py Item); created here as admin so
-- app_rw needs DML only. The app's create_all() then finds it and does nothing.
SET ROLE admin;
CREATE TABLE IF NOT EXISTS public.items (
  id              SERIAL PRIMARY KEY,
  title           VARCHAR(200) NOT NULL,
  description     TEXT NOT NULL,
  created_at      TIMESTAMP WITHOUT TIME ZONE NOT NULL,
  attachment_key  VARCHAR(300),
  attachment_name VARCHAR(200),
  attachment_type VARCHAR(100)
);
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO app_rw;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO app_ro;
RESET ROLE;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_rw;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_rw;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO app_ro;
SQL
  echo "primary configured"
else
  echo "standby: streaming from $(sudo -u postgres psql -tAc "select sender_host from pg_stat_wal_receiver")"
fi

# ---------- 7. logical backups every 4h (RPO 4h) -> gs://BUCKET/backups/ (30-day lifecycle) ----------
cat > /usr/local/bin/pg-backup <<'BK'
#!/usr/bin/env bash
# pg_dump of "campus" to gs://$BUCKET/backups/. Runs on whichever node is primary.
set -euo pipefail
MD=http://metadata.google.internal/computeMetadata/v1
BUCKET=$(curl -fsS -H 'Metadata-Flavor: Google' "$MD/instance/attributes/backup-bucket")
if [ "$(sudo -u postgres psql -tAc 'select pg_is_in_recovery()')" != "f" ]; then
  echo "standby: skip backup"; exit 0
fi
TS=$(date -u +%Y%m%dT%H%M%SZ)
FILE=/var/lib/postgresql/campus-$TS.dump
sudo -u postgres pg_dump -Fc -d campus -f "$FILE"
TOKEN=$(curl -fsS -H 'Metadata-Flavor: Google' "$MD/instance/service-accounts/default/token" | jq -r .access_token)
curl -fsS -X POST --data-binary @"$FILE" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/octet-stream' \
  "https://storage.googleapis.com/upload/storage/v1/b/$BUCKET/o?uploadType=media&name=backups/campus-$TS.dump" >/dev/null
echo "backup ok: gs://$BUCKET/backups/campus-$TS.dump ($(stat -c %s "$FILE") bytes)"
rm -f -- "${FILE:?}"
BK
chmod 0755 /usr/local/bin/pg-backup
cat > /etc/systemd/system/pg-backup.service <<'UNIT'
[Unit]
Description=pg_dump campus to Cloud Storage
After=postgresql.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/pg-backup
UNIT
cat > /etc/systemd/system/pg-backup.timer <<'UNIT'
[Unit]
Description=Backup every 4 hours (RPO 4h)
[Timer]
OnCalendar=*-*-* 00/4:00:00
Persistent=true
RandomizedDelaySec=120
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now pg-backup.timer

# ---------- 8. failover helpers ----------
cat > /usr/local/bin/pg-promote <<PROMOTE
#!/usr/bin/env bash
# Run on the replica when the primary is lost. Then point the app at this node
# (kubectl -n campus patch endpoints postgres, see docs/runbooks/drills.md).
set -euo pipefail
sudo -u postgres /usr/lib/postgresql/$PG_MAJOR/bin/pg_ctl promote -D $DATADIR -w
sudo -u postgres psql -tAc "select pg_is_in_recovery()"
sudo -u postgres psql -qc "select pg_create_physical_replication_slot('replica1') where not exists (select from pg_replication_slots where slot_name='replica1')"
PROMOTE
cat > /usr/local/bin/pg-rejoin <<REJOIN
#!/usr/bin/env bash
# Turn this (old primary) node into a replica of NEW_PRIMARY_IP. The old data
# directory is moved aside, not deleted.
set -euo pipefail
NEW_PRIMARY=\${1:?usage: pg-rejoin NEW_PRIMARY_IP}
systemctl stop postgresql@$PG_MAJOR-main
mv $DATADIR $DATADIR.old-\$(date +%s)
install -m 0600 -o postgres -g postgres /dev/null $PGROOT/.pgpass
echo "\$NEW_PRIMARY:5432:replication:replicator:\$(cat $SECRETS/db-replication-password)" > $PGROOT/.pgpass
install -d -m 0700 -o postgres -g postgres $DATADIR
sudo -u postgres /usr/lib/postgresql/$PG_MAJOR/bin/pg_basebackup -h "\$NEW_PRIMARY" -U replicator -D $DATADIR -X stream -S replica1 -R -P -c fast
systemctl start postgresql@$PG_MAJOR-main
REJOIN
chmod 0755 /usr/local/bin/pg-promote /usr/local/bin/pg-rejoin

# ---------- 9. Ops Agent config (PostgreSQL receiver) ----------
if [ -d /etc/google-cloud-ops-agent ]; then
  cat > /etc/google-cloud-ops-agent/config.yaml <<OPS
logging:
  receivers:
    postgresql_general:
      type: postgresql_general
    journald:            # pg-backup / startup script / postgres unit logs
      type: systemd_journald
  service:
    pipelines:
      postgresql:
        receivers: [postgresql_general]
      journald:
        receivers: [journald]
metrics:
  receivers:
    postgresql:
      type: postgresql
      endpoint: /var/run/postgresql/.s.PGSQL.5432
      username: postgres   # peer auth, root is mapped to postgres in pg_ident.conf
  service:
    pipelines:
      postgresql:
        receivers: [postgresql]
OPS
  systemctl restart google-cloud-ops-agent || true
fi
# first backup right away on the primary (then every 4h from the timer)
[ "$IN_RECOVERY" = "f" ] && systemctl start --no-block pg-backup.service
echo "db-startup done (role=$ROLE, in_recovery=$IN_RECOVERY)"
