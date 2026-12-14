# Drills and evidence

Conventions: `P=ci-askhat-akylbek-2265`, `URL=$(terraform -chdir=infra/terraform output -raw app_url)`,
`S="gcloud compute ssh $P-k3s-server --zone us-central1-a --tunnel-through-iap --"`,
`K="$S sudo k3s kubectl -n campus"`. Keep `bash loadtest/watch.sh $URL/api/items` running in a
second tab during every drill: its totals prove "the site kept answering".
Write down the times with `date +%T` and take a screenshot of each result.

## 1. Basic evidence (report §4)
```bash
$S sudo k3s kubectl get nodes -L topology.kubernetes.io/zone,role -o wide
$K get pods -o wide; $K get hpa; $K rollout history deployment/campus-app
$S sudo systemctl status k3s --no-pager; $S sudo ss -tulpn
gcloud compute ssh $P-db-a --zone us-central1-a --tunnel-through-iap -- 'sudo systemctl status postgresql@18-main --no-pager; sudo ss -tulpn; systemctl list-timers pg-backup.timer'
```

## 2. DB unreachable from the internet and from the public tier (report §3)
The DB VMs have no external IP (the `natIP` column is empty). From the **public** subnet, a throwaway VM
reports what it can reach to its serial console:
```bash
gcloud compute instances create $P-probe --zone us-central1-a --machine-type e2-micro \
  --subnet $P-public --no-address --image-family debian-12 --image-project debian-cloud \
  --metadata startup-script='for p in 5432 22; do timeout 5 bash -c "</dev/tcp/10.92.20.10/$p" && echo "PROBE $p OPEN" || echo "PROBE $p BLOCKED"; done'
sleep 60; gcloud compute instances get-serial-port-output $P-probe --zone us-central1-a | grep PROBE
gcloud compute instances delete $P-probe --zone us-central1-a --quiet
```
Expected: `PROBE 5432 BLOCKED`. Also show the policy's deny log: Logs Explorer →
`jsonPayload.rule_details.reference:"network:ci-askhat-akylbek-2265-vpc/firewallPolicy:ci-askhat-akylbek-2265-db-policy"`.

## 3. Roles: one denied action per limited role (report §7)
```bash
gcloud compute ssh $P-db-a --zone us-central1-a --tunnel-through-iap
sudo -u postgres psql -d campus -c '\dp items'           # grants
PGPASSWORD=$(sudo cat /etc/pg-secrets/db-app-rw-password) psql -h 127.0.0.1 -U app_rw -d campus \
  -c 'DROP TABLE items;' -c 'CREATE TABLE t(x int);'     # ERROR: must be owner / permission denied for schema public
PGPASSWORD=$(sudo cat /etc/pg-secrets/db-app-ro-password) psql -h 127.0.0.1 -U app_ro -d campus \
  -c "INSERT INTO items(title,description,created_at) VALUES ('x','',now());"   # ERROR: permission denied for table items
```

## 4. Password policy in three places (report §7, §10)
```bash
sudo -u postgres psql -c "CREATE ROLE weak1 LOGIN PASSWORD 'Exam2026';"          # ERROR: password is too short
sudo -u postgres psql -c "CREATE ROLE weak2 LOGIN PASSWORD 'onlylettershere';"   # ERROR: must contain both letters and nonletters
curl -sk -X POST $URL/api/admin/check-password -H 'content-type: application/json' -d '{"password":"Exam2026"}' | jq
curl -sk -X POST $URL/api/admin/check-password -H 'content-type: application/json' -d '{"password":"ExamSeating2026"}' | jq
```
CI: `tests/test_password_policy.py` checks the Terraform generator settings against the variant.

## 5. Signed URL working and expiring (report §6)
```bash
ID=$(curl -sk -X POST $URL/api/items -H 'content-type: application/json' -d '{"title":"Hall A seating"}' | jq .id)
echo "seat,student" > plan.csv; curl -sk -F file=@plan.csv $URL/api/items/$ID/attachment | jq
SU=$(curl -sk $URL/api/items/$ID/attachment/url | jq -r .url); curl -s -o /dev/null -w '%{http_code}\n' "$SU"   # 200
sleep 310; curl -s "$SU" | head -c 300   # ExpiredToken (TTL 300 s)
gcloud storage ls -r gs://$P-data/attachments/ | head
```

## 6. Rolling update with zero failed requests + rollback (report §4, §9)
Start `bash loadtest/watch.sh $URL/api/items`, push a commit to `main` (CI deploys a new SHA), stop the
watcher after `rollout status` succeeds: only `200` lines. Then roll back once:
GitHub → Actions → **rollback** → Run workflow (`previous`), or `$K rollout undo deployment/campus-app`.
Evidence: `$K rollout history deployment/campus-app`, `curl -sk $URL/info | jq .git_sha` before/after.
A blocked deploy for the "failed run" screenshot: push a commit that breaks a test or adds a CRITICAL CVE.

## 7. Self-healing (report §5)
```bash
$K delete pod $($K get pod -l app=campus-app -o name | head -1 | cut -d/ -f2)   # Deployment replaces it
AG=$(gcloud compute instance-groups managed list-instances $P-agents --region us-central1 --format="value(instance.basename())" | head -1)
ZONE=$(gcloud compute instances list --filter="name=$AG" --format="value(zone.basename())")
gcloud compute instances delete $AG --zone $ZONE --quiet      # MIG recreates it, pods move, LB keeps serving
watch -n5 gcloud compute instance-groups managed list-instances $P-agents --region us-central1
```

## 8. Node / zone failure (report §4, §13)
Take zone **b** out of the cluster (the control plane is in zone a, see ADR-0003):
```bash
for n in $($S sudo k3s kubectl get nodes -l topology.kubernetes.io/zone=us-central1-b,role=agent -o name); do
  $S sudo k3s kubectl drain ${n#node/} --ignore-daemonsets --delete-emptydir-data --timeout=120s; done
$K get pods -o wide        # all app pods now in us-central1-a; watcher shows only 200
gcloud compute instances stop $P-db-b --zone us-central1-b     # replica zone gone too, primary unaffected
# restore
for n in $($S sudo k3s kubectl get nodes -l topology.kubernetes.io/zone=us-central1-b -o name); do $S sudo k3s kubectl uncordon ${n#node/}; done
gcloud compute instances start $P-db-b --zone us-central1-b
```

## 9. Load test: pods and nodes scale out and back in (report §5)
```bash
docker run --rm -i -e BASE_URL=$URL grafana/k6 run - < loadtest/k6.js
watch -n10 "$K get hpa; gcloud compute instance-groups managed list-instances $P-agents --region us-central1 --format='value(instance.basename())' | wc -l"
```
Screenshots: dashboard `<prefix> overview` (LB rate/latency, CPU, MIG size, HPA replicas), `kubectl get hpa -w`.
The CPU alert (60%) usually fires during this test, and resolves after it. Use it as the "alert firing and resolving" evidence.

## 10. DB failover with measured RTO / data loss (report §7)
```bash
# terminal 1: writer that prints the last id it got
while true; do curl -sk -X POST $URL/api/items -H 'content-type: application/json' -d '{"title":"tick"}' | jq -c '{id}' ; sleep 1; done
# terminal 2
date +%T; gcloud compute instances stop $P-db-a --zone us-central1-a          # T0: primary lost
gcloud compute ssh $P-db-b --zone us-central1-b --tunnel-through-iap -- sudo pg-promote   # prints f
$K patch endpointslice postgres-primary --type=json -p='[{"op":"replace","path":"/endpoints/0/addresses/0","value":"10.92.20.11"}]'
date +%T   # T1 when terminal 1 prints ids again. RTO = T1 - T0 (target 30 min). Data loss = gap in ids (RPO 4 h).
```
Rejoin the old primary as a replica (**never let it serve as a primary again**):
```bash
gcloud compute instances start $P-db-a --zone us-central1-a
gcloud compute ssh $P-db-a --zone us-central1-a --tunnel-through-iap -- sudo pg-rejoin 10.92.20.11
gcloud compute ssh $P-db-b --zone us-central1-b --tunnel-through-iap -- "sudo -u postgres psql -c 'select client_addr,state,replay_lag from pg_stat_replication'"
```

## 11. Restore test timed against RTO (report §7)
```bash
gcloud compute ssh $P-db-a --zone us-central1-a --tunnel-through-iap   # (the current primary)
B=$(curl -s -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/attributes/backup-bucket)
T=$(curl -s -H 'Metadata-Flavor: Google' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token | jq -r .access_token)
LAST=$(curl -s -H "Authorization: Bearer $T" "https://storage.googleapis.com/storage/v1/b/$B/o?prefix=backups/" | jq -r '.items | sort_by(.timeCreated) | last | .name')
time ( curl -s -H "Authorization: Bearer $T" "https://storage.googleapis.com/storage/v1/b/$B/o/${LAST//\//%2F}?alt=media" -o /tmp/last.dump \
  && sudo -u postgres createdb -O admin campus_restore && sudo -u postgres pg_restore -d campus_restore /tmp/last.dump )
sudo -u postgres psql -d campus_restore -c 'select count(*), max(created_at) from items;'
sudo -u postgres dropdb campus_restore
```
Snapshots: `gcloud compute snapshots list --filter="labels.project=$P" --format="table(name,diskSizeGb,creationTimestamp)"`.

## 12. One request through the LB and app logs (report §12)
```bash
curl -sk -D - -o /dev/null $URL/api/items | grep -i x-request-id     # = the LB trace id
```
Saved query (Logs Explorer → Save):
```
(resource.type="http_load_balancer" AND trace="projects/ci-askhat-akylbek-2265/traces/REQUEST_ID")
OR (log_id("campus_app") AND jsonPayload.request_id="REQUEST_ID")
```

## 13. No secret anywhere (report §8)
```bash
terraform -chdir=infra/terraform state pull | jq '[.resources[] | select(.type=="google_secret_manager_secret_version") | .instances[].attributes.secret_data_wo]'   # all null
gcloud compute instances describe $P-db-a --zone us-central1-a --format="yaml(metadata.items[].key)"   # keys only, no passwords
docker run --rm aquasec/trivy:0.58.1 image --scanners secret us-central1-docker.pkg.dev/$P/$P-repo/campus-app:<tag>
```
CI: gitleaks over the full history (green run).

## 14. Rotate app_rw without downtime (stretch, report §8)
```bash
# 1. new value in Secret Manager
terraform -chdir=infra/terraform apply -var='secret_versions={"db-app-rw-password"=2}'
# 2. DB: re-run the startup script on the primary (ALTER ROLE with the new value; open sessions stay connected)
gcloud compute ssh $P-db-a --zone us-central1-a --tunnel-through-iap -- sudo google_metadata_script_runner startup
# 3. cluster: refresh the Kubernetes Secret, rolling restart (maxUnavailable 0), watcher running
$S sudo campus-sync && $K rollout restart deployment/campus-app && $K rollout status deployment/campus-app
```
Fully zero-downtime alternative for production: two login roles (`app_rw_blue/green`) that are members of one
group role and are switched over in turn.

## 15. Reproducibility: destroy → apply (report §11)
```bash
cd infra/terraform   # imports.tf already deleted
time TF_VAR_bucket_force_destroy=true terraform destroy
time terraform apply
# then the CI re-run (or deploy.sh) and curl $URL/readyz
```
