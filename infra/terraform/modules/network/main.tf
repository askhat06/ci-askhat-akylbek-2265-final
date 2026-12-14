# VPC (custom mode), 3 regional subnets, one Cloud NAT for the private tiers,
# tag-based VPC firewall rules and a second layer: a global network firewall
# policy around the DB subnet that is evaluated BEFORE the VPC rules.

locals {
  lb_ranges = ["35.191.0.0/16", "130.211.0.0/22"] # Google front ends + health checkers
  iap_range = "35.235.240.0/20"                   # IAP TCP forwarding (SSH)
  app_cidr  = var.subnets["app"]
  db_cidr   = var.subnets["db"]
  k3s_tag   = "k3s-node"
  db_tag    = "db"
}

resource "google_compute_network" "vpc" {
  name                                      = "${var.prefix}-vpc"
  auto_create_subnetworks                   = false
  routing_mode                              = "REGIONAL"
  network_firewall_policy_enforcement_order = "BEFORE_CLASSIC_FIREWALL"
}

resource "google_compute_subnetwork" "tier" {
  for_each                 = var.subnets
  name                     = "${var.prefix}-${each.key}"
  region                   = var.region
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = each.value
  description              = lookup({ app = "k3s", db = "postgres" }, each.key, null)
  private_ip_google_access = contains(var.private_google_access_tiers, each.key)
}

resource "google_compute_router" "router" {
  name    = "${var.prefix}-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

resource "google_compute_router_nat" "nat" {
  name                               = "${var.prefix}-nat"
  router                             = google_compute_router.router.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"
  auto_network_tier                  = "STANDARD"

  dynamic "subnetwork" {
    for_each = var.nat_tiers
    content {
      name                    = google_compute_subnetwork.tier[subnetwork.value].id
      source_ip_ranges_to_nat = ["PRIMARY_IP_RANGE"]
    }
  }

  log_config {
    enable = false
    filter = "ERRORS_ONLY"
  }
}

# ---------------- VPC firewall rules (layer 2, tag based) ----------------
# Default VPC behaviour: deny all ingress, allow all egress. Nothing below is
# open to 0.0.0.0/0: users only reach the Google load balancer.

resource "google_compute_firewall" "allow_lb" {
  name          = "${var.prefix}-allow-lb"
  network       = google_compute_network.vpc.id
  description   = "Google LB and health checks to the k3s ingress (port 80)"
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = local.lb_ranges
  target_tags   = [local.k3s_tag]
  allow {
    protocol = "tcp"
    ports    = ["80"]
  }
}

resource "google_compute_firewall" "allow_iap_ssh" {
  name          = "${var.prefix}-allow-iap-ssh"
  network       = google_compute_network.vpc.id
  description   = "SSH only through Identity-Aware Proxy (no public IPs, no bastion)"
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = [local.iap_range]
  target_tags   = [local.k3s_tag, local.db_tag]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "allow_k3s" {
  name        = "${var.prefix}-allow-k3s"
  network     = google_compute_network.vpc.id
  description = "k3s API, kubelet and flannel VXLAN between cluster nodes"
  direction   = "INGRESS"
  priority    = 1000
  source_tags = [local.k3s_tag]
  target_tags = [local.k3s_tag]
  allow {
    protocol = "tcp"
    ports    = ["6443", "10250"]
  }
  allow {
    protocol = "udp"
    ports    = ["8472"]
  }
}

resource "google_compute_firewall" "allow_app_db" {
  name        = "${var.prefix}-allow-app-db"
  network     = google_compute_network.vpc.id
  description = "PostgreSQL only from the app tier"
  direction   = "INGRESS"
  priority    = 1000
  source_tags = [local.k3s_tag]
  target_tags = [local.db_tag]
  allow {
    protocol = "tcp"
    ports    = ["5432"]
  }
}

resource "google_compute_firewall" "allow_db_repl" {
  name        = "${var.prefix}-allow-db-repl"
  network     = google_compute_network.vpc.id
  description = "Streaming replication between the two PostgreSQL nodes"
  direction   = "INGRESS"
  priority    = 1000
  source_tags = [local.db_tag]
  target_tags = [local.db_tag]
  allow {
    protocol = "tcp"
    ports    = ["5432"]
  }
}

# ---------------- Network firewall policy (layer 1, CIDR based, DB subnet) ----------------
# goto_next = "allowed by this layer, the VPC rules decide next". Anything else
# to the DB subnet is denied here even if someone adds a broad VPC rule later.

resource "google_compute_network_firewall_policy" "db" {
  name        = "${var.prefix}-db-policy"
  description = "Second layer around the database subnet"
}

locals {
  db_policy_rules = {
    app-to-db = { priority = 1000, src = [local.app_cidr], proto = "tcp", ports = ["5432"], action = "goto_next" }
    db-to-db  = { priority = 1010, src = [local.db_cidr], proto = "tcp", ports = ["5432"], action = "goto_next" }
    iap-ssh   = { priority = 1020, src = [local.iap_range], proto = "tcp", ports = ["22"], action = "goto_next" }
    deny-rest = { priority = 2000, src = ["0.0.0.0/0"], proto = "all", ports = [], action = "deny" }
  }
}

resource "google_compute_network_firewall_policy_rule" "db" {
  for_each        = local.db_policy_rules
  firewall_policy = google_compute_network_firewall_policy.db.name
  rule_name       = each.key
  priority        = each.value.priority
  direction       = "INGRESS"
  action          = each.value.action
  enable_logging  = each.value.action == "deny"
  match {
    src_ip_ranges  = each.value.src
    dest_ip_ranges = [local.db_cidr]
    layer4_configs {
      ip_protocol = each.value.proto
      ports       = each.value.ports
    }
  }
}

resource "google_compute_network_firewall_policy_association" "db" {
  name              = var.policy_association_name
  firewall_policy   = google_compute_network_firewall_policy.db.name
  attachment_target = google_compute_network.vpc.id
}
