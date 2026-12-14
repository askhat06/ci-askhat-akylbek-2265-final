# k3s on autoscaled VMs (variant): one control-plane VM with a fixed private IP
# and a regional managed instance group of agents across two zones. The MIG
# autoscales on CPU, keeps extra nodes warm in the scheduled exam peaks, and
# autoheals (recreates) agents whose ingress port stops answering.

locals {
  common_metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    secret-prefix          = var.prefix
    k3s-channel            = var.k3s_channel
    k3s-version            = var.k3s_version
  }
}

resource "google_compute_address" "server" {
  name         = "${var.prefix}-k3s-server-ip"
  region       = var.region
  subnetwork   = var.subnet_id
  address_type = "INTERNAL"
  address      = var.server_ip
}

resource "google_compute_instance" "server" {
  name                      = "${var.prefix}-k3s-server"
  zone                      = var.zones[0]
  machine_type              = var.server_machine_type
  tags                      = [var.k3s_tag]
  labels                    = merge(var.labels, { role = "k3s-server" })
  allow_stopping_for_update = true

  boot_disk {
    initialize_params {
      image = var.image
      size  = 20
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = var.subnet_id
    network_ip = google_compute_address.server.address
  }

  service_account {
    email  = var.sa_email
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = merge(local.common_metadata, {
    registry-host  = var.registry_host
    startup-script = file("${path.module}/../../../scripts/k3s-server-startup.sh")
  })
}

resource "google_compute_instance_template" "agent" {
  name_prefix  = "${var.prefix}-agent-"
  machine_type = var.agent_machine_type
  tags         = [var.k3s_tag]
  labels       = merge(var.labels, { role = "k3s-agent" })

  disk {
    source_image = var.image
    disk_size_gb = 20
    disk_type    = "pd-balanced"
    boot         = true
    auto_delete  = true
  }

  network_interface {
    subnetwork = var.subnet_id
  }

  service_account {
    email  = var.sa_email
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  scheduling {
    provisioning_model          = var.agent_spot ? "SPOT" : "STANDARD"
    preemptible                 = var.agent_spot
    automatic_restart           = !var.agent_spot
    on_host_maintenance         = var.agent_spot ? "TERMINATE" : "MIGRATE"
    instance_termination_action = var.agent_spot ? "DELETE" : null
  }

  metadata = merge(local.common_metadata, {
    k3s-server     = google_compute_address.server.address
    startup-script = file("${path.module}/../../../scripts/k3s-agent-startup.sh")
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_health_check" "autoheal" {
  name                = "${var.prefix}-agent-autoheal"
  check_interval_sec  = 10
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 3
  tcp_health_check {
    port = 80 # k3s servicelb -> Traefik; TCP, so a DB outage never recreates nodes
  }
}

resource "google_compute_region_instance_group_manager" "agents" {
  name                      = "${var.prefix}-agents"
  region                    = var.region
  base_instance_name        = "${var.prefix}-agent"
  distribution_policy_zones = var.zones

  version {
    instance_template = google_compute_instance_template.agent.id
  }

  named_port {
    name = "http"
    port = 80
  }

  auto_healing_policies {
    health_check      = google_compute_health_check.autoheal.id
    initial_delay_sec = 600 # first boot: wait for the server, install k3s, Traefik comes up
  }

  update_policy {
    type                         = "PROACTIVE"
    minimal_action               = "REPLACE"
    instance_redistribution_type = "PROACTIVE"
    max_surge_fixed              = length(var.zones)
    max_unavailable_fixed        = 0
  }
}

resource "google_compute_region_autoscaler" "agents" {
  name   = "${var.prefix}-agents"
  region = var.region
  target = google_compute_region_instance_group_manager.agents.id

  autoscaling_policy {
    min_replicas    = var.agents_min
    max_replicas    = var.agents_max
    cooldown_period = 180

    cpu_utilization {
      target = var.autoscale_cpu_target
    }

    dynamic "scaling_schedules" {
      for_each = var.peak_schedules
      content {
        name                  = scaling_schedules.key
        schedule              = scaling_schedules.value.schedule
        duration_sec          = scaling_schedules.value.duration_sec
        min_required_replicas = scaling_schedules.value.min_replicas
        time_zone             = var.time_zone
        description           = scaling_schedules.value.description
      }
    }

    scale_in_control {
      time_window_sec = 600
      max_scaled_in_replicas {
        fixed = 1
      }
    }
  }
}
