# CSS4005 Final Project Report

> Draft. Lines marked **TODO** need a screenshot, a command output or a number from the live
> platform (commands: [docs/runbooks/drills.md](docs/runbooks/drills.md)). Screenshots go to
> `docs/img/` and must show the prefix `ci-askhat-akylbek-2265`.

## 0. Cover

| | |
|---|---|
| Student | Askhat Akylbek, **TODO student ID** |
| Course / stream | CSS4005-ENG-**TODO** |
| Track | GCP (free trial, $300 credit) |
| Region / zones | `us-central1`, zones `us-central1-a`, `us-central1-b` |
| Repository | https://github.com/askhat06/ci-askhat-akylbek-2265-final |
| Demo video (if torn down) | **TODO** |
| Submission date | **TODO** |

## 1. Variant applied

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | Exam seating | `APP_NAME: "Exam seating"` in `deploy/k8s/configmap.yaml`; items = seating plans (rooms, attachments = plan CSV). **TODO** screenshot of `/` |
| resource_prefix | `ci-askhat-akylbek-2265` | all names (`var.prefix`), label `project=` on every resource (`default_labels`) |
| vpc_cidr | `10.92.0.0/16` | `terraform.tfvars` → `modules/network`; subnets 10.92.1.0/24, 10.92.10.0/24, 10.92.20.0/24 |
| traffic_pattern | scheduled-peaks | `peak_schedules` (MIG scaling schedules, 07:30–12:30 Mon–Sat, 18:00–21:00 Sun–Fri) + CPU target 0.6 + HPA; load test §5 |
| rpo | 4 h | `rpo_hours = 4`: snapshot schedule `hours_in_cycle = 4`, `pg-backup.timer` `00/4:00`, streaming replica; alert "no backup for 5 h" |
| rto | 30 min | failover drill §7 (**TODO** measured), restore drill §7 (**TODO** measured) |
| monthly_budget_usd | 40 | billing budget $40, alerts 50/90/100 % (`1_budget and alert.png`) |
| db_engine | PostgreSQL 18 | `infra/scripts/db-startup.sh`, VMs `db-a` (primary) / `db-b` (replica) |
| clickhouse_required | no | not deployed, `CLICKHOUSE_URL` unset |
| cluster | k3s-on-autoscaled-vms | `modules/cluster`: k3s server + regional MIG of agents (min 2, zones a+b) |
| hpa_cpu_target | 50 | `deploy/k8s/hpa.yaml` `averageUtilization: 50` |
| password_min_length | 12 | `passwordcheck.min_password_length = 12`; `PASSWORD_MIN_LENGTH=12`; `tests/test_password_policy.py` |
| password_require_symbol | no | `PASSWORD_REQUIRE_SYMBOL=false` (app change in `app/security.py`); generator `special = false`; same CI test |
| alert_cpu_pct | 60 | alert policy "VM CPU > 60%" |
| alert_5xx_per_min | 5 | alert policy "LB 5xx > 5/min" |
| backup_retention_days | 30 | snapshot `max_retention_days = 30`; bucket lifecycle `backups/` age 30 → delete |

## 2. Architecture

### 2.1 Diagram
The diagram is in the [README](README.md#architecture) (Mermaid). **TODO**: export it as PNG for the PDF.

Request path: user → global external Application LB (static IP, HTTPS, Cloud Armor) → MIG named port `http:80`
on the agents → k3s servicelb → Traefik → `Ingress` → Service `campus-app` → pods → PostgreSQL primary
(10.92.20.10) through the selector-less Service `postgres`, and GCS for attachments.

### 2.2 Shared responsibility
Google runs the physical layer, the hypervisor, the global LB and edge, Cloud NAT, the control planes of Secret Manager,
Artifact Registry, GCS and Cloud Monitoring, and the encryption at rest of disks and buckets.
I am responsible for everything inside the VMs: OS patching (unattended-upgrades), k3s, the container runtime,
the network and firewall design, IAM, and secrets handling. Self-hosting the database moves a large block of work from
Google to me. With Cloud SQL, Google would do installation, minor-version patching, backups, PITR, replica creation, failover
and monitoring. Here I wrote and test all of that myself: `db-startup.sh`, `pg-backup`, snapshots, `pg-promote`/`pg-rejoin`
and the drills in §7.

### 2.3 Architecture Decision Records
Eight ADRs in [docs/adr](docs/adr): single Cloud NAT (0001), console first then Terraform import (0002),
k3s + MIG + Traefik ingress (0003), TLS approach (0004), PostgreSQL streaming replication (0005),
secrets never in state (0006), DB firewall policy second layer (0007), CI via OIDC/WIF and IAP deploy (0008).

## 3. Networking

| Tier | Subnet | CIDR | Zones used | Route |
|---|---|---|---|---|
| public | `…-public` | 10.92.1.0/24 | — (the LB is a Google edge service; probe VM in drill) | default route, no NAT |
| app | `…-app` | 10.92.10.0/24 | a (server, agents), b (agents) | default route → Cloud NAT; Private Google Access on |
| db | `…-db` | 10.92.20.0/24 | a (primary), b (replica) | default route → Cloud NAT; Private Google Access on |

GCP subnets are regional, so the 3 regional subnets cover both zones (allowed by §5.1).
**TODO** `2_vpc subnets.png`, `3_nat and router.png`, `gcloud compute routes list`.

**Firewall rules (layer 1, VPC rules, tag based):**

| Rule | Source | Target | Ports | Why |
|---|---|---|---|---|
| `…-allow-lb` | 35.191.0.0/16, 130.211.0.0/22 | `k3s-node` | tcp:80 | Google LB proxies and health checks to the ingress |
| `…-allow-iap-ssh` | 35.235.240.0/20 | `k3s-node`, `db` | tcp:22 | SSH only through IAP |
| `…-allow-k3s` | tag `k3s-node` | `k3s-node` | tcp:6443,10250 udp:8472 | k3s API, kubelet, flannel VXLAN |
| `…-allow-app-db` | tag `k3s-node` | `db` | tcp:5432 | DB only from the app tier |
| `…-allow-db-repl` | tag `db` | `db` | tcp:5432 | replication primary ↔ replica |

No rule allows `0.0.0.0/0`. Users reach only the LB (80 → 301, 443). Implied rules: deny all ingress, allow egress.

**Second layer:** network firewall policy `…-db-policy`, enforcement order `BEFORE_CLASSIC_FIREWALL` (ADR-0007):
goto_next for app→5432, db→5432, IAP→22; `deny` everything else to 10.92.20.0/24 (logged).

**Evidence (TODO):** probe VM in the public subnet → `PROBE 5432 BLOCKED`; DB VMs without external IP
(`gcloud compute instances list`); deny log line from the policy.

## 4. Compute, Linux and the Kubernetes cluster

- **Templates and startup scripts:** agents use instance template `…-agent-*` (`modules/cluster`), and the server and DB VMs
  are defined in Terraform with the same pattern: Debian 12, Shielded VM, no external IP, OS Login,
  dedicated SA. Scripts: `infra/scripts/k3s-server-startup.sh`, `k3s-agent-startup.sh`, `db-startup.sh`.
  They are idempotent and run on every boot. **No secret is in metadata**: the scripts fetch secrets with the VM's SA token.
- **Hardening:** systemd services (k3s, PostgreSQL as `postgres`), containers as uid 10001, unattended security upgrades,
  only the needed ports listen (**TODO** `ss -tulpn` on a node and a DB VM), IAP-only SSH.
- **Cluster:** k3s server 10.92.10.10 (zone a, tainted `CriticalAddonsOnly`), agents in regional MIG zones a+b,
  joined with the token from Secret Manager. **TODO** `kubectl get nodes -L topology.kubernetes.io/zone`.
- **Workload:** Deployment 2+ replicas, requests 100m/160Mi, limits 500m/384Mi, startup/liveness `/healthz`, readiness `/readyz`,
  non-root, read-only root FS, drop ALL caps, seccomp RuntimeDefault, zone + host topology spread, Pod Security
  `restricted` on the namespace, NetworkPolicies (default deny). The ConfigMap `campus-config` holds the settings. The Secret `campus-secrets`
  is created at deploy time from Secret Manager by `campus-sync` on the server and is never in git.
- **HPA** 50 % CPU, 2..6 pods. **TODO** `kubectl get hpa`.
- **Rolling update + rollback:** `maxUnavailable: 0`, `maxSurge: 1`, preStop sleep. **TODO** watcher totals during a CI deploy,
  `kubectl rollout history`, rollback workflow run.
- **Node/zone drill:** **TODO** (drills §8).

## 5. Load balancing and auto scaling

- Global external ALB (`EXTERNAL_MANAGED`): forwarding rules 443 (HTTPS proxy, SSL policy MODERN/TLS1.2) and 80 (redirect).
  Backend service → regional MIG (zones a+b), health check HTTP `/readyz` on port 80 through Traefik, logging 100 %.
  Cloud Armor: OWASP SQLi/XSS rules + per-IP rate limit. **TODO** screenshot of backend health.
- **Scaling for scheduled-peaks:** pods use the HPA at 50 % CPU. Nodes use the MIG autoscaler with CPU target 0.6, min 2, max 3, and **scaling
  schedules** that hold 3 agents in the exam-morning and publication-evening windows. Scale-in is limited to 1 VM per 10 min.
- **Load test:** k6 (`loadtest/k6.js`, 40 VUs for 8 min). **TODO** graphs: requests, latency, HPA replicas, MIG size.
- **Self-healing:** **TODO** pod delete + agent VM delete, watcher totals, MIG recreating.
- **HTTPS:** Google-managed cert for `<ip>.sslip.io` + self-signed fallback (ADR-0004). **TODO** cert ACTIVE screenshot.

## 6. Storage

- Bucket `…-data`: uniform access, **public access prevention enforced**, versioning, Google-managed encryption,
  lifecycle (`attachments/` → Nearline 30 d, `backups/` delete 30 d, noncurrent delete 30 d). **TODO** `gcloud storage buckets describe --format=json` lifecycle JSON.
- **Signed URLs:** `GET /api/items/{id}/attachment/url` returns a V4 signed URL (TTL 300 s) signed via the IAM Credentials API
  (no key file: the k3s SA has Token Creator on itself). **TODO** 200 then `ExpiredToken`.
- **DB data disk** `…-db-{a,b}-data` (pd-balanced 10 GB) separate from the boot disk, encrypted by default,
  snapshot schedule every 4 h, retention 30 d. **TODO** `gcloud compute snapshots list`.

## 7. Self-hosted database

- PostgreSQL 18 (PGDG) on Debian 12: primary `db-a` (zone a), replica `db-b` (zone b), asynchronous streaming replication with slot
  `replica1`. **TODO** `pg_stat_replication` on primary, `pg_is_in_recovery()` on replica, lag.
- **Roles:** `admin` (owns DB, schema objects and `items`, not used by the app), `app_rw` (DML only, connection limit 80),
  `app_ro` (SELECT only, also allowed from the db subnet for reports on the replica), `replicator` (REPLICATION).
  **TODO** denied actions: `app_rw DROP TABLE items` → must be owner; `app_ro INSERT` → permission denied.
- **Password policy:** `passwordcheck` + `passwordcheck.min_password_length = 12`. **TODO** `CREATE ROLE … PASSWORD 'Exam2026'` rejected,
  `/api/admin/check-password` output, CI test green.
- **Backups vs RPO 4 h:** snapshot every 4 h + `pg_dump -Fc` every 4 h to `gs://…-data/backups/`; replica lag is seconds.
- **Restore test:** **TODO** time vs RTO 30 min.
- **Failover drill:** **TODO** T0/T1, downtime, id gap.

| | Self-hosted on VMs (this project) | Cloud SQL for PostgreSQL |
|---|---|---|
| Backups | my snapshot schedule + pg_dump timer, I must test restores | automated + PITR, one setting |
| Patching | unattended-upgrades for minor, manual major upgrades | maintenance windows, managed |
| Failover | manual: `pg-promote` + EndpointSlice patch (~minutes) | HA config, automatic (~60 s) |
| Monitoring | Ops Agent receiver + my alerts | built in |
| Cost (this size) | 2 × g1-small ≈ $38/mo + disks | HA db-g1-small ≈ $50–60/mo + storage |
| Effort | high (this whole section) | low |

Conclusion: Cloud SQL for a real service with a small team. Self-hosting makes sense when you need extensions or settings Cloud SQL does not allow,
special topology, or full control, and you have people who can operate it.

## 8. Identity and secrets

| Service account | Can do | Why |
|---|---|---|
| `…-k3s` | read 3 secrets (app key, app_rw pw, k3s token); objectUser on `attachments/` only (IAM condition); AR reader on the repo; sign blobs as itself; write logs/metrics | nodes + pods |
| `…-db` | read 4 DB secrets; objectCreator + objectViewer on `backups/` only (cannot delete backups); logs/metrics | PostgreSQL VMs |
| `…-build` | AR writer, read Cloud Build sources, logs | manual builds |
| `…-ci` (bootstrap) | AR writer; IAP tunnel; compute.viewer; OS Admin Login on the k3s server only; act as k3s SA | GitHub Actions through WIF, only for this repo |

The Compute Engine default SA is not used by anything.

- Secrets in Secret Manager: `db-admin-password`, `db-app-rw-password`, `db-app-ro-password`, `db-replication-password`, `app-secret-key` (64 chars), `k3s-token`.
- Delivery: DB VMs → `/etc/pg-secrets/*` mode **0400** owner `postgres`. The k3s server writes the token to `/etc/rancher/k3s/token` (0600) and creates the Secret `campus-secrets`, encrypted at rest by k3s.
  Pods use `DB_PASSWORD_FILE` / `SECRET_KEY_FILE` (mode 0440, group = the app's fsGroup, because the container user is not root).
- **No secret in git, images, metadata or state:** values come from ephemeral `random_password` written with `secret_data_wo` (ADR-0006).
  **TODO** state query showing `null`, gitleaks green, Trivy secret scan, instance metadata keys.
- **Rotation plan (app_rw):** bump `secret_versions`, re-run the DB startup script (ALTER ROLE; open sessions survive), `campus-sync`,
  `rollout restart` with `maxUnavailable 0`. **TODO** done once with the watcher running (drills §14).

## 9. Containers and CI/CD

- Image: multi-stage, slim, non-root uid 10001, healthcheck, `apt-get upgrade` in the runtime stage. Registry `…-repo` with
  vulnerability scanning, cleanup (keep 5, delete after 7 d). Tags = git SHA (12 chars), never `latest`.
- Pipeline (`.github/workflows/ci.yml`): test (ruff, pytest) · secrets-scan (gitleaks full history) · iac (terraform fmt/validate,
  Trivy config) → build → Trivy image (fail on fixable CRITICAL) → push (main) → deploy (IAP SSH, `rollout status`, auto `rollout undo`) → smoke test (`/info` shows the new SHA).
  **TODO** green run + one blocked run.
- Rollback: `rollback.yml` (`previous` or a SHA). **TODO** run screenshot.
- CI auth: GitHub OIDC → WIF provider restricted to this repository → short-lived token of `…-ci` (ADR-0008). GitHub stores no credentials.

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status |
|---|---|---|---|---|
| Secret scan | gitleaks (CI, full history) | **TODO** expected none | — | **TODO** |
| Image scan | Trivy + Artifact Registry scanning | **TODO** | **TODO** | fixed by `apt-get upgrade` / accepted unfixed HIGH |
| IaC scan | Trivy config | **TODO** e.g. no VPC flow logs | LOW/MED | accepted: cost; flow logs can be turned on per subnet |
| IaC scan | Trivy config | **TODO** e.g. no CMEK on disks/bucket | LOW | accepted: Google-managed encryption at rest is on |
| Password policy | passwordcheck + app + CI test | weak passwords rejected in all three | — | enforced |
| Network review | manual | console's default VPC rules (SSH/RDP from 0.0.0.0/0) offered on VPC create | HIGH | fixed: unticked; `default` network deleted |
| Network review | manual | firewall-policy wizard example rules allowed all 10.0.0.0/8 | MED | fixed: deleted, explicit rules only |
| Storage review | manual | console added "noncurrent with 1+ newer → delete" (defeats versioning) | MED | fixed: rule removed |
| Storage review | manual | default `legacyObjectReader` binding for project viewers | LOW | accepted (no viewers) / can be removed |
| IAM review | manual | Compute default SA would be used by Cloud Build | MED | fixed: dedicated `…-build` SA |
| IAM review | manual | teammate has org-level Network Admin + Security Auditor | INFO | accepted: thesis team member, outside this project |
| TLS | manual | HTTPS only, TLS ≥ 1.2 (MODERN), HTTP → 301 | — | **TODO** `curl -vk`, SSL Labs-style check |

## 11. Infrastructure as Code

```
infra/terraform/
├── versions.tf  variables.tf  terraform.tfvars  main.tf  outputs.tf  imports.tf
├── bootstrap/ (state-bucket.sh, install-terraform.sh, main.tf: CI SA + WIF)
└── modules/ network · security · storage · registry · database · cluster · lb · monitoring
```
- State: GCS bucket `…-tfstate` (private, uniform, PAP, versioning). The GCS backend locks with a lock object. State holds no secret values (write-only arguments).
- CI: `terraform fmt -check -recursive`, `validate` for both stacks.
- Console-built foundation adopted with `import` blocks (ADR-0002).
- **Reproducibility:** **TODO** `time terraform destroy` / `time terraform apply` and a working `/readyz` afterwards.

## 12. Monitoring and logging

- Dashboard `…-overview`: LB requests by class, LB p50/p95, VM CPU (60 % line), MIG size, disk %, backups/h, app RED
  from the app's JSON logs (log-based metrics: rate by status, p95 duration), HPA replicas + pod restarts (custom metrics pushed by the server), node memory,
  PostgreSQL connections and replication lag (Ops Agent). **TODO** screenshot.
- Alerts (6): VM CPU > 60 %, LB 5xx > 5/min, LB p95 > 1 s, uptime check failing, DB disk > 80 %, no backup for 5 h. Email channel.
  **TODO** one firing + resolved (CPU during the load test).
- Logs: Ops Agent ships pod JSON logs (`campus_app`), PostgreSQL logs, journald and the k3s audit log. The LB logs every request.
- **request_id tracing:** the app uses the LB's `X-Cloud-Trace-Context` trace id as `request_id` and writes it to `logging.googleapis.com/trace`.
  Saved query in drills §12. **TODO** screenshot of both lines.

## 13. High availability, Well-Architected and cost

- **Zone drill:** **TODO** (drills §8).
- **Well-Architected:**
  - *Operational excellence:* everything in Terraform + git, idempotent boot scripts, CI/CD with auto-rollback, runbooks, ADRs.
  - *Security:* private VMs, IAP, two firewall layers, per-workload SAs with conditions, no keys, secrets never in state, PSA restricted, scans in CI.
  - *Reliability:* 2 zones for agents and DB, MIG autohealing, HPA + PDB, streaming replica, 4-hourly snapshots + dumps, tested restore/failover.
    Known gap: single k3s server (ADR-0003).
  - *Performance efficiency:* global LB close to users, HPA on CPU, scheduled warm capacity for known peaks, Traefik in-cluster routing.
  - *Cost optimization:* one NAT, shared-core VMs, scale-in to 2 agents off-peak, Nearline for old attachments, AR cleanup, teardown after grading.
  - *Sustainability:* small VMs with high utilization, scale-in, lifecycle to cold storage, no idle environments (destroy).
- **Cost:** 24/7 estimate (on-demand, us-central1, approximate, **TODO** confirm in the Pricing Calculator):

| Item | Monthly |
|---|---|
| 5 × g1-small (2 DB, server, 2 agents) + a 3rd agent in peaks | ≈ $98 |
| Persistent disks 100 GB pd-balanced + snapshots | ≈ $11 |
| Global LB forwarding rules | ≈ $18 |
| Cloud NAT (5 VMs) | ≈ $5 |
| Cloud Armor (policy + 4 rules) | ≈ $9 |
| Secret Manager, AR, Logging, Monitoring | ≈ $1 (mostly free tier) |
| **Total** | **≈ $142** |

  Actual spend for the project period: **TODO** (billing report). The budget cap ($40) is met by running the full build only for
  the evaluation window and destroying it after. Optimizations: (1) single NAT, applied; (2) scheduled scale-in to 2 agents, applied;
  (3) Nearline + AR cleanup, applied; (4) Spot agents (`agent_spot = true`, about −70 % on agents); (5) e2-small instead of g1-small when the quota allows (about −$33);
  (6) drop Cloud Armor in non-prod (−$9). A 24/7 build under $40 would need a single DB VM and one agent, which gives up the HA the assignment asks for.
- **Teardown proof:** **TODO** after grading.

## 14. Reflection

- **Hardest problem:** **TODO** (candidates: `docker push` blocked from Cloud Shell → Cloud Build with a dedicated SA in an org project without default Editor;
  adopting console resources into Terraform; keeping secrets out of state; pods reaching an external DB through a stable name).
- **Next time:** Patroni for automatic DB failover, a 3-server k3s control plane, own domain + Cloud DNS, Managed Prometheus scraping `/metrics`.
- **Sources and tools:** course materials, Google Cloud and Terraform documentation, k3s docs. **TODO** describe how you used AI assistants (for example: explanations of GCP concepts while building in the console, drafting code that I reviewed, applied and debugged).
