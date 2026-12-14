# Everything below was first built by hand in the console (lessons 1-6, see
# GCP_BUILD_LOG / ADR-0002). Import blocks adopt it into state; after the first
# apply this file can stay (imports are no-ops once the resource is in state).
locals {
  p = "projects/ci-askhat-akylbek-2265"
}

import {
  to = module.network.google_compute_network.vpc
  id = "${local.p}/global/networks/ci-askhat-akylbek-2265-vpc"
}
import {
  for_each = toset(["public", "app", "db"])
  to       = module.network.google_compute_subnetwork.tier[each.key]
  id       = "${local.p}/regions/us-central1/subnetworks/ci-askhat-akylbek-2265-${each.key}"
}
import {
  to = module.network.google_compute_router.router
  id = "${local.p}/regions/us-central1/routers/ci-askhat-akylbek-2265-router"
}
import {
  to = module.network.google_compute_router_nat.nat
  id = "${local.p}/regions/us-central1/routers/ci-askhat-akylbek-2265-router/ci-askhat-akylbek-2265-nat"
}
import {
  to = module.network.google_compute_firewall.allow_lb
  id = "${local.p}/global/firewalls/ci-askhat-akylbek-2265-allow-lb"
}
import {
  to = module.network.google_compute_firewall.allow_iap_ssh
  id = "${local.p}/global/firewalls/ci-askhat-akylbek-2265-allow-iap-ssh"
}
import {
  to = module.network.google_compute_firewall.allow_k3s
  id = "${local.p}/global/firewalls/ci-askhat-akylbek-2265-allow-k3s"
}
import {
  to = module.network.google_compute_firewall.allow_app_db
  id = "${local.p}/global/firewalls/ci-askhat-akylbek-2265-allow-app-db"
}
import {
  to = module.network.google_compute_firewall.allow_db_repl
  id = "${local.p}/global/firewalls/ci-askhat-akylbek-2265-allow-db-repl"
}
import {
  to = module.network.google_compute_network_firewall_policy.db
  id = "${local.p}/global/firewallPolicies/ci-askhat-akylbek-2265-db-policy"
}
import {
  for_each = { app-to-db = 1000, db-to-db = 1010, iap-ssh = 1020, deny-rest = 2000 }
  to       = module.network.google_compute_network_firewall_policy_rule.db[each.key]
  id       = "${local.p}/global/firewallPolicies/ci-askhat-akylbek-2265-db-policy/rules/${each.value}"
}
import {
  to = module.network.google_compute_network_firewall_policy_association.db
  id = "${local.p}/global/firewallPolicies/ci-askhat-akylbek-2265-db-policy/associations/${var.fw_policy_association_name}"
}
import {
  to = module.storage.google_storage_bucket.data
  id = "ci-askhat-akylbek-2265-data"
}
import {
  for_each = toset(["db-admin-password", "db-app-rw-password", "db-app-ro-password", "db-replication-password", "app-secret-key", "k3s-token"])
  to       = module.security.google_secret_manager_secret.s[each.key]
  id       = "${local.p}/secrets/ci-askhat-akylbek-2265-${each.key}"
}
import {
  for_each = toset(["k3s", "db", "build"])
  to       = module.security.google_service_account.sa[each.key]
  id       = "${local.p}/serviceAccounts/ci-askhat-akylbek-2265-${each.key}@ci-askhat-akylbek-2265.iam.gserviceaccount.com"
}
import {
  to = module.registry.google_artifact_registry_repository.repo
  id = "${local.p}/locations/us-central1/repositories/ci-askhat-akylbek-2265-repo"
}
