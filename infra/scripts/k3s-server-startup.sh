#!/usr/bin/env bash
# k3s control-plane node (Debian 12, static IP 10.92.10.10, no public IP).
# Idempotent: runs on every boot as the GCE startup script.
# Metadata: secret-prefix, k3s-channel, k3s-version (optional pin), registry-host
set -euo pipefail

MD=http://metadata.google.internal/computeMetadata/v1
md() { curl -fsS -H 'Metadata-Flavor: Google' "$MD/$1" 2>/dev/null || true; }
PREFIX=$(md instance/attributes/secret-prefix)
CHANNEL=$(md instance/attributes/k3s-channel); CHANNEL=${CHANNEL:-stable}
VERSION=$(md instance/attributes/k3s-version)
REGISTRY=$(md instance/attributes/registry-host)
PROJECT=$(md project/project-id)
ZONE=$(md instance/zone); ZONE=${ZONE##*/}
NODE_IP=$(md instance/network-interfaces/0/ip)
: "${PREFIX:?}" "${REGISTRY:?}"

export DEBIAN_FRONTEND=noninteractive
command -v jq >/dev/null || { apt-get update -q; apt-get install -y -q jq curl unattended-upgrades; }
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades

# shared helper used by the timers below
cat > /usr/local/bin/gcp-secret <<'GS'
#!/usr/bin/env bash
# gcp-secret NAME -> prints latest version of Secret Manager secret NAME
set -euo pipefail
MD=http://metadata.google.internal/computeMetadata/v1
P=$(curl -fsS -H 'Metadata-Flavor: Google' "$MD/project/project-id")
T=$(curl -fsS -H 'Metadata-Flavor: Google' "$MD/instance/service-accounts/default/token" | jq -r .access_token)
curl -fsS -H "Authorization: Bearer $T" \
  "https://secretmanager.googleapis.com/v1/projects/$P/secrets/${1:?}/versions/latest:access" | jq -r .payload.data | base64 -d
GS
chmod 0755 /usr/local/bin/gcp-secret

install -d -m 0700 /etc/rancher/k3s
gcp-secret "$PREFIX-k3s-token" > /etc/rancher/k3s/token.tmp && chmod 0600 /etc/rancher/k3s/token.tmp
mv -f /etc/rancher/k3s/token.tmp /etc/rancher/k3s/token

# k3s config file instead of a long flag list (re-read on every k3s start)
cat > /etc/rancher/k3s/config.yaml <<CFG
token-file: /etc/rancher/k3s/token
node-ip: $NODE_IP
tls-san: [$NODE_IP]
write-kubeconfig-mode: "0600"
secrets-encryption: true
# workloads run on the autoscaled agents only; k3s add-ons tolerate this taint
node-taint: ["CriticalAddonsOnly=true:NoExecute"]
node-label: ["topology.kubernetes.io/zone=$ZONE", "role=server"]
kube-apiserver-arg: ["audit-log-path=/var/log/k3s-audit.log", "audit-log-maxage=7", "audit-policy-file=/etc/rancher/k3s/audit.yaml"]
CFG
cat > /etc/rancher/k3s/audit.yaml <<'AUD'
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  - level: None
    resources: [{group: "", resources: ["events"]}]
  - level: Metadata
    resources: [{group: "", resources: ["secrets", "configmaps"]}]
  - level: Metadata
    verbs: ["create", "update", "patch", "delete"]
AUD

if ! command -v k3s >/dev/null; then
  curl -sfL https://get.k3s.io -o /tmp/k3s-install.sh
  if [ -n "$VERSION" ]; then export INSTALL_K3S_VERSION="$VERSION"; else export INSTALL_K3S_CHANNEL="$CHANNEL"; fi
  sh /tmp/k3s-install.sh server
else
  systemctl restart k3s
fi
until k3s kubectl get --raw /readyz >/dev/null 2>&1; do echo "waiting for apiserver"; sleep 5; done
echo "k3s $(k3s --version | head -1) ready"

# ---------- in-cluster glue (all idempotent) ----------
cat > /usr/local/bin/campus-sync <<SYNC
#!/usr/bin/env bash
# 1) imagePullSecret for Artifact Registry (OAuth token lives 1h -> refreshed every 30 min)
# 2) app secrets from Secret Manager -> Kubernetes Secret (encrypted at rest by k3s)
set -euo pipefail
K="k3s kubectl"
\$K create namespace campus --dry-run=client -o yaml | \$K apply -f - >/dev/null
T=\$(curl -fsS -H 'Metadata-Flavor: Google' "$MD/instance/service-accounts/default/token" | jq -r .access_token)
\$K -n campus create secret docker-registry ar-pull --docker-server=$REGISTRY \\
  --docker-username=oauth2accesstoken --docker-password="\$T" --dry-run=client -o yaml | \$K apply -f - >/dev/null
TMP=\$(mktemp -d); trap 'rm -rf -- "\${TMP:?}"' EXIT
gcp-secret $PREFIX-db-app-rw-password > "\$TMP/db-password"
gcp-secret $PREFIX-app-secret-key     > "\$TMP/secret-key"
\$K -n campus create secret generic campus-secrets --from-file="\$TMP/db-password" --from-file="\$TMP/secret-key" \\
  --dry-run=client -o yaml | \$K apply -f - >/dev/null
echo "campus-sync ok"
SYNC
chmod 0755 /usr/local/bin/campus-sync

# Agents removed by the autoscaler leave NotReady Node objects behind: delete
# agent nodes NotReady for >10 min (a rebooting agent simply re-registers).
cat > /usr/local/bin/node-reaper <<'REAP'
#!/usr/bin/env bash
set -euo pipefail
now=$(date +%s)
k3s kubectl get nodes -l role=agent -o json | jq -r '.items[]
  | select(any(.status.conditions[]; .type=="Ready" and .status!="True"))
  | [.metadata.name, (.status.conditions[] | select(.type=="Ready") | .lastTransitionTime)] | @tsv' |
while IFS=$'\t' read -r node since; do
  if [ $(( now - $(date -d "$since" +%s) )) -gt 600 ]; then
    echo "deleting stale node $node (NotReady since $since)"; k3s kubectl delete node "$node" --wait=false
  fi
done
REAP
chmod 0755 /usr/local/bin/node-reaper

# HPA replica count + pod restarts -> Cloud Monitoring custom metrics (dashboard)
cat > /usr/local/bin/cluster-metrics <<'CM'
#!/usr/bin/env bash
set -euo pipefail
MD=http://metadata.google.internal/computeMetadata/v1
P=$(curl -fsS -H 'Metadata-Flavor: Google' "$MD/project/project-id")
T=$(curl -fsS -H 'Metadata-Flavor: Google' "$MD/instance/service-accounts/default/token" | jq -r .access_token)
K="k3s kubectl -n campus"
REPLICAS=$($K get hpa campus-app -o jsonpath='{.status.currentReplicas}' 2>/dev/null || echo 0)
RESTARTS=$($K get pods -l app=campus-app -o json | jq '[.items[].status.containerStatuses[]?.restartCount] | add // 0')
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
point() { jq -n --arg t "custom.googleapis.com/campus/$1" --arg p "$P" --arg now "$NOW" --arg v "$2" \
  '{metric:{type:$t,labels:{deployment:"campus-app"}},resource:{type:"global",labels:{project_id:$p}},
    points:[{interval:{endTime:$now},value:{int64Value:$v}}]}'; }
jq -n --argjson a "$(point hpa_replicas "${REPLICAS:-0}")" --argjson b "$(point pod_restarts "${RESTARTS:-0}")" '{timeSeries:[$a,$b]}' |
  curl -fsS -X POST -H "Authorization: Bearer $T" -H 'Content-Type: application/json' \
    "https://monitoring.googleapis.com/v3/projects/$P/timeSeries" -d @- >/dev/null
CM
chmod 0755 /usr/local/bin/cluster-metrics

for unit in campus-sync:30min node-reaper:5min cluster-metrics:1min; do
  name=${unit%%:*}; every=${unit##*:}
  cat > "/etc/systemd/system/$name.service" <<U
[Unit]
Description=$name
After=k3s.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/$name
U
  cat > "/etc/systemd/system/$name.timer" <<U
[Unit]
Description=$name every $every
[Timer]
OnBootSec=1min
OnUnitActiveSec=$every
[Install]
WantedBy=timers.target
U
done
systemctl daemon-reload
systemctl enable --now campus-sync.timer node-reaper.timer cluster-metrics.timer
/usr/local/bin/campus-sync || echo "WARN: first campus-sync failed (will retry from timer)"

# ---------- Ops Agent: host metrics + audit log ----------
if ! systemctl list-unit-files google-cloud-ops-agent.service >/dev/null 2>&1; then
  curl -fsSL -o /tmp/add-ops-agent.sh https://dl.google.com/cloudagents/add-google-cloud-ops-agent-repo.sh
  bash /tmp/add-ops-agent.sh --also-install || echo "WARN: ops agent install failed"
fi
if [ -d /etc/google-cloud-ops-agent ]; then
  cat > /etc/google-cloud-ops-agent/config.yaml <<'OPS'
logging:
  receivers:
    k3s_audit:
      type: files
      include_paths: [/var/log/k3s-audit.log]
    journald:
      type: systemd_journald
  processors:
    audit_json:
      type: parse_json
  service:
    pipelines:
      k3s_audit:
        receivers: [k3s_audit]
        processors: [audit_json]
      journald:
        receivers: [journald]
OPS
  systemctl restart google-cloud-ops-agent || true
fi
echo "k3s-server-startup done (project=$PROJECT zone=$ZONE)"
