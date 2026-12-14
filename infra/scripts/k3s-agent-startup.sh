#!/usr/bin/env bash
# k3s worker in the regional managed instance group (autoscaled, autohealed).
# Joins the server at 10.92.10.10 with the token from Secret Manager.
# Metadata: secret-prefix, k3s-server, k3s-channel, k3s-version (optional pin)
set -euo pipefail

MD=http://metadata.google.internal/computeMetadata/v1
md() { curl -fsS -H 'Metadata-Flavor: Google' "$MD/$1" 2>/dev/null || true; }
PREFIX=$(md instance/attributes/secret-prefix)
SERVER=$(md instance/attributes/k3s-server)
CHANNEL=$(md instance/attributes/k3s-channel); CHANNEL=${CHANNEL:-stable}
VERSION=$(md instance/attributes/k3s-version)
ZONE=$(md instance/zone); ZONE=${ZONE##*/}
NODE_IP=$(md instance/network-interfaces/0/ip)
: "${PREFIX:?}" "${SERVER:?}"

export DEBIAN_FRONTEND=noninteractive
command -v jq >/dev/null || { apt-get update -q; apt-get install -y -q jq curl unattended-upgrades; }
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades

TOKEN=$(md instance/service-accounts/default/token | jq -r .access_token)
PROJECT=$(md project/project-id)
install -d -m 0700 /etc/rancher/k3s
curl -fsS -H "Authorization: Bearer $TOKEN" \
  "https://secretmanager.googleapis.com/v1/projects/$PROJECT/secrets/$PREFIX-k3s-token/versions/latest:access" \
  | jq -r .payload.data | base64 -d > /etc/rancher/k3s/token.tmp
chmod 0600 /etc/rancher/k3s/token.tmp && mv -f /etc/rancher/k3s/token.tmp /etc/rancher/k3s/token

cat > /etc/rancher/k3s/config.yaml <<CFG
server: https://$SERVER:6443
token-file: /etc/rancher/k3s/token
node-ip: $NODE_IP
node-label: ["topology.kubernetes.io/zone=$ZONE", "role=agent"]
CFG

until curl -fsk "https://$SERVER:6443/ping" >/dev/null; do echo "waiting for k3s server $SERVER"; sleep 10; done
if ! command -v k3s >/dev/null; then
  curl -sfL https://get.k3s.io -o /tmp/k3s-install.sh
  if [ -n "$VERSION" ]; then export INSTALL_K3S_VERSION="$VERSION"; else export INSTALL_K3S_CHANNEL="$CHANNEL"; fi
  K3S_URL="https://$SERVER:6443" sh /tmp/k3s-install.sh agent
else
  systemctl restart k3s-agent
fi

# ---------- Ops Agent: host metrics + app container logs (JSON) ----------
if ! systemctl list-unit-files google-cloud-ops-agent.service >/dev/null 2>&1; then
  curl -fsSL -o /tmp/add-ops-agent.sh https://dl.google.com/cloudagents/add-google-cloud-ops-agent-repo.sh
  bash /tmp/add-ops-agent.sh --also-install || echo "WARN: ops agent install failed"
fi
if [ -d /etc/google-cloud-ops-agent ]; then
  cat > /etc/google-cloud-ops-agent/config.yaml <<'OPS'
logging:
  receivers:
    campus_app:
      type: files
      include_paths: [/var/log/containers/campus-app-*_campus_*.log]
      record_log_file_path: true
    journald:
      type: systemd_journald
  processors:
    cri:
      type: parse_regex
      regex: '^(?<time>[^ ]+) (?<stream>stdout|stderr) (?<logtag>[^ ]*) (?<log>.*)$'
    app_json:
      type: parse_json
      field: log
  service:
    pipelines:
      campus_app:
        receivers: [campus_app]
        processors: [cri, app_json]
      journald:
        receivers: [journald]
OPS
  systemctl restart google-cloud-ops-agent || true
fi
echo "k3s-agent-startup done (zone=$ZONE)"
