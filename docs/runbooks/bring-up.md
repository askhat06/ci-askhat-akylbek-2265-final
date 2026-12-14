# Bring-up: from an empty project to a serving platform

All commands run in **Cloud Shell** in project `ci-askhat-akylbek-2265`.
Total time: about 25–35 min (most of it is VMs booting and the certificate).

```bash
P=ci-askhat-akylbek-2265; gcloud config set project $P
git clone https://github.com/askhat06/ci-askhat-akylbek-2265-final.git && cd ci-askhat-akylbek-2265-final
```

## 0. Quota (free trial = 8 vCPUs running at once)
```bash
gcloud compute regions describe us-central1 --format=json \
  | jq -r '.quotas[] | select(.metric=="CPUS" or .metric=="INSTANCES" or .metric=="IN_USE_ADDRESSES") | "\(.metric) \(.usage)/\(.limit)"'
```
Default sizing: 2 DB + 1 server + 2–3 agents, all `g1-small` (1 vCPU each) = 6 vCPU, plus 2 during a MIG surge = 8.

## 1. Terraform ≥ 1.11 and the state bucket (once)
```bash
bash infra/terraform/bootstrap/install-terraform.sh && export PATH="$HOME/bin:$PATH"
bash infra/terraform/bootstrap/state-bucket.sh
```

## 2. Bootstrap stack: CI identity (once, survives platform destroys)
```bash
cd infra/terraform/bootstrap
terraform init && terraform apply
terraform output     # -> GitHub: Settings > Secrets and variables > Actions > Variables
```
GitHub repository **variables** (not secrets, none of these is a credential):

| Variable | Value |
|---|---|
| `GCP_PROJECT_ID` | `ci-askhat-akylbek-2265` |
| `GCP_WIF_PROVIDER` | `terraform output -raw wif_provider` |
| `GCP_CI_SA` | `terraform output -raw ci_service_account` |
| `APP_URL` | after step 3: `terraform output -raw app_url` (platform stack) |

## 3. Platform stack
```bash
cd ..   # infra/terraform
# the console chose the policy->VPC association name; Terraform needs it once for the import
gcloud compute network-firewall-policies describe $P-db-policy --global --format="value(associations[].name)"
#   -> put it into terraform.tfvars:  fw_policy_association_name = "<that name>"
export TF_VAR_alert_email="<your e-mail>"   # never committed
terraform init
terraform plan -out tfplan    # check: "N to import", nothing important "must be replaced"
terraform apply tfplan
```
**After the first successful apply, delete `imports.tf` and commit.** The import
blocks have done their job, and the destroy → apply test needs a code-only stack.

Watch the VMs configure themselves (no manual steps):
```bash
gcloud compute instances list --filter="labels.project=$P" --format="table(name,zone.basename(),status,networkInterfaces[0].networkIP,networkInterfaces[0].accessConfigs[0].natIP)"
gcloud compute instances get-serial-port-output $P-db-a --zone us-central1-a | grep -E "startup-script|db-startup" | tail
gcloud compute ssh $P-k3s-server --zone us-central1-a --tunnel-through-iap -- \
  sudo k3s kubectl get nodes -L topology.kubernetes.io/zone,role
```

## 4. First deploy
Either push to `main` (CI builds, scans, pushes and deploys), or by hand:
```bash
TAG=$(git rev-parse --short=12 HEAD)
gcloud builds submit --region=us-central1 --config=cloudbuild.yaml \
  --service-account=projects/$P/serviceAccounts/$P-build@$P.iam.gserviceaccount.com --substitutions=_TAG=$TAG .
GIT_SHA=$(git rev-parse HEAD) bash deploy/deploy.sh us-central1-docker.pkg.dev/$P/$P-repo/campus-app:$TAG $TAG
```
If the pods stay `0/1 Ready` right after the first deploy, rule out the NetworkPolicies first:
`sudo k3s kubectl -n campus delete networkpolicy --all` (re-applied by the next deploy).

Check through the LB (the managed certificate needs 15–60 min, use `-k` until then):
```bash
URL=$(terraform -chdir=infra/terraform output -raw app_url); echo $URL
curl -sk $URL/readyz; curl -sk $URL/info | jq
gcloud compute ssl-certificates list --format="table(name,type,managed.status,managed.domainStatus)"
```

## 5. Teardown (after grading)
```bash
cd infra/terraform
TF_VAR_bucket_force_destroy=true terraform apply -target=module.storage   # allow deleting objects
TF_VAR_bucket_force_destroy=true terraform destroy
gcloud compute snapshots list --filter="labels.project=$P" --format="value(name)" | xargs -r gcloud compute snapshots delete --quiet
# optional, at the very end: terraform -chdir=bootstrap destroy ; gcloud storage rm -r gs://$P-tfstate
gcloud asset search-all-resources --scope=projects/$P --format="table(assetType,name)"   # teardown proof
```
