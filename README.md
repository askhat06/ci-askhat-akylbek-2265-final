# Exam seating on GCP: a production-shaped platform for campus-app

CSS4005 Cloud Infrastructure Construction, final project. Askhat Akylbek, GCP track,
`us-central1` (zones `a` and `b`). Every resource carries the prefix `ci-askhat-akylbek-2265`.

The app (FastAPI, from the course template) stores exam seating plans ("items") in PostgreSQL
and their attachments in Cloud Storage. Everything around it is the project: network,
Kubernetes on autoscaled VMs, a self-hosted PostgreSQL pair, HTTPS load balancing, secrets,
CI/CD, monitoring, and drills. All of it is Terraform plus versioned manifests.

**Report:** [REPORT.md](REPORT.md) · **Decisions:** [docs/adr](docs/adr) · **Runbooks:** [bring-up](docs/runbooks/bring-up.md), [drills](docs/runbooks/drills.md) · **App reference:** [docs/app.md](docs/app.md)

## Architecture

```mermaid
flowchart LR
  user((Users)) -->|HTTPS 443 / 80 redirects| alb[Global external ALB<br/>static IP · managed cert · Cloud Armor]
  gh[GitHub Actions] -->|OIDC → WIF| ci[CI service account]
  ci -->|push image :sha| ar[(Artifact Registry<br/>scan on push)]
  ci -->|IAP SSH · kubectl apply| srv

  subgraph vpc[VPC 10.92.0.0/16 · us-central1]
    subgraph pub[public 10.92.1.0/24]
      note[Google front end<br/>no VMs]
    end
    subgraph app[app 10.92.10.0/24 · private]
      srv[k3s server<br/>10.92.10.10 · zone a]
      subgraph mig[Regional MIG · agents 2..3 · zones a+b]
        a1[agent a<br/>servicelb → Traefik → pods]
        a2[agent b<br/>servicelb → Traefik → pods]
      end
    end
    subgraph db[db 10.92.20.0/24 · private · firewall policy]
      pga[(PostgreSQL 18 primary<br/>10.92.20.10 · zone a)]
      pgb[(replica<br/>10.92.20.11 · zone b)]
    end
    nat[Cloud NAT<br/>app + db only]
  end

  alb -->|/readyz health check · port 80| a1 & a2
  a1 & a2 -->|5432 TLS| pga
  pga -->|streaming replication| pgb
  pga -->|pg_dump every 4h| gcs[(GCS bucket<br/>attachments/ · backups/)]
  a1 & a2 -->|signed URLs| gcs
  srv & a1 & a2 & pga & pgb -->|boot-time secrets| sm[(Secret Manager)]
  srv & a1 & a2 & pga & pgb -->|Ops Agent| mon[Cloud Monitoring + Logging<br/>alerts · dashboard · uptime]
  app & db --> nat
```

## Variant

| Field | Value | Where it is applied |
|---|---|---|
| theme | Exam seating | `APP_NAME` in [configmap](deploy/k8s/configmap.yaml), items are seating plans |
| resource_prefix | `ci-askhat-akylbek-2265` | every resource name and label `project=` |
| vpc_cidr | `10.92.0.0/16` | [network module](infra/terraform/modules/network), subnets /24 per tier |
| traffic_pattern | scheduled-peaks | MIG scaling schedules + CPU target, HPA ([cluster](infra/terraform/modules/cluster)) |
| rpo | 4 h | snapshot every 4 h + `pg_dump` every 4 h + streaming replica |
| rto | 30 min | failover and restore drills |
| monthly_budget_usd | 40 | billing budget with 50/90/100 % alerts |
| db_engine | PostgreSQL (self-hosted) | [db-startup.sh](infra/scripts/db-startup.sh), primary + replica |
| clickhouse_required | no | not deployed |
| cluster | k3s-on-autoscaled-vms | k3s server + regional MIG of agents |
| hpa_cpu_target | 50 % | [hpa.yaml](deploy/k8s/hpa.yaml) |
| password_min_length | 12 | `passwordcheck`, app checker, CI test |
| password_require_symbol | no | same three places |
| alert_cpu_pct | 60 % | [monitoring module](infra/terraform/modules/monitoring) |
| alert_5xx_per_min | 5 | LB 5xx alert |
| backup_retention_days | 30 | snapshot policy + bucket lifecycle on `backups/` |

All tunable values live in one file: [infra/terraform/terraform.tfvars](infra/terraform/terraform.tfvars).

## Repository layout

```
app/                    FastAPI app (+ small changes for the variant, see docs/app.md)
tests/                  unit tests, incl. variant + password-policy checks used by CI
deploy/k8s/             Kubernetes manifests (kustomize) · deploy/deploy.sh (IAP deploy + auto-rollback)
infra/terraform/        platform stack: modules network, security, storage, registry,
                        database, cluster, lb, monitoring · imports.tf (console → code)
infra/terraform/bootstrap/  state bucket script + CI identity (WIF), survives destroy
infra/scripts/          VM startup scripts: db-startup.sh, k3s-server/agent-startup.sh
loadtest/               k6 scenario + a response-code watcher for drills
.github/workflows/      ci.yml (lint → test → scans → build → push → deploy), rollback.yml
docs/                   ADRs, runbooks, app reference
```

## Quick start

See [docs/runbooks/bring-up.md](docs/runbooks/bring-up.md). In short:
`state-bucket.sh` → `terraform apply` in `bootstrap/` → `terraform apply` in `infra/terraform` →
push to `main` (CI deploys) → open `terraform output app_url`.

Local development is unchanged from the template: `make venv && make test && make lint`, or `docker compose up --build`.

## Security highlights

- No public IPs on any VM; SSH only through IAP with OS Login; no `0.0.0.0/0` ingress except the Google LB.
- Two firewall layers for the DB subnet: tag-based VPC rules and a deny-by-default network firewall policy.
- One service account per workload, no keys. Per-secret and per-bucket-prefix IAM (with conditions).
- Secrets generated by Terraform but **never stored in state** (ephemeral values + write-only arguments).
- Pod Security `restricted`, non-root read-only containers, NetworkPolicies, k3s secrets encryption at rest.
- CI: gitleaks (full history), Trivy image (fail on fixable CRITICAL) and IaC scans, terraform validate; OIDC → WIF, no stored credentials.
