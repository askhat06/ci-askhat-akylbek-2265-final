#!/usr/bin/env bash
# Deploy campus-app to k3s. Used by CI (main branch) and by hand from Cloud Shell.
#   deploy/deploy.sh <image> [version]
# Renders deploy/k8s, streams it over an IAP SSH tunnel to the k3s server (no
# public IPs anywhere) and applies it there. If the rollout does not become
# healthy in time it is rolled back automatically and the script fails.
set -euo pipefail
IMAGE=${1:?usage: deploy.sh <image> [version]}
VERSION=${2:-${IMAGE##*:}}
GIT_SHA=${GIT_SHA:-$VERSION}
PROJECT=${GCP_PROJECT_ID:-ci-askhat-akylbek-2265}
PREFIX=${PREFIX:-$PROJECT}
SERVER=${K3S_SERVER:-$PREFIX-k3s-server}
ZONE=${K3S_ZONE:-us-central1-a}
DEFAULT_DB_IP=${DB_PRIMARY_IP:-10.92.20.10}
HERE=$(cd "$(dirname "$0")" && pwd)

WORK=$(mktemp -d); trap 'rm -rf -- "${WORK:?}"' EXIT
cp "$HERE"/k8s/*.yaml "$WORK/"
sed -i "s|__IMAGE__|$IMAGE|; s|__VERSION__|$VERSION|; s|__GIT_SHA__|$GIT_SHA|" "$WORK/deployment.yaml"

cat > "$WORK/remote.sh" <<REMOTE
set -euo pipefail
K="k3s kubectl"
cd "\$(dirname "\$0")"
# keep the current primary after a failover; first deploy uses the default
CUR=\$(\$K -n campus get endpointslice postgres-primary -o jsonpath='{.endpoints[0].addresses[0]}' 2>/dev/null || true)
sed -i "s|__DB_PRIMARY_IP__|\${CUR:-$DEFAULT_DB_IP}|" postgres.yaml
\$K apply -f namespace.yaml
/usr/local/bin/campus-sync            # pull secret + app secrets present and fresh
\$K apply -k .
if ! \$K -n campus rollout status deployment/campus-app --timeout=300s; then
  echo "rollout failed -> rolling back"
  \$K -n campus rollout undo deployment/campus-app
  \$K -n campus rollout status deployment/campus-app --timeout=300s || true
  exit 1
fi
\$K -n campus get deploy,pods,hpa -o wide
REMOTE

echo "deploying $IMAGE to $SERVER ($ZONE)"
tar -C "$WORK" -czf - . | gcloud compute ssh "$SERVER" --zone "$ZONE" --project "$PROJECT" \
  --tunnel-through-iap --quiet --strict-host-key-checking=no \
  --command 'D=$(mktemp -d) && tar -xzf - -C "$D" && sudo bash "$D/remote.sh"; rc=$?; rm -rf -- "${D:?}"; exit $rc'
