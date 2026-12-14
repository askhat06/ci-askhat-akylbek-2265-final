#!/usr/bin/env bash
# Cloud Shell ships an older Terraform; write-only attributes need >= 1.11.
set -euo pipefail
V=${1:-1.17.3}
mkdir -p "$HOME/bin" && cd "$(mktemp -d)"
curl -fsSLO "https://releases.hashicorp.com/terraform/${V}/terraform_${V}_linux_amd64.zip"
unzip -q "terraform_${V}_linux_amd64.zip" && mv terraform "$HOME/bin/terraform"
grep -q 'HOME/bin' "$HOME/.bashrc" || echo 'export PATH="$HOME/bin:$PATH"' >> "$HOME/.bashrc"
"$HOME/bin/terraform" version
