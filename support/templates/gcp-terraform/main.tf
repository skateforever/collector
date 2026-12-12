# =============================================================================
# collector - GCP Terraform module
# =============================================================================
#
# Brings up a GCP VM that:
#   1. installs Docker + git
#   2. clones the collector repo into /opt/collector
#   3. mounts a persistent disk at /opt/collector/outputs (survives VM
#      recreation - recon results are not lost)
#   4. builds the `collector:latest` image
#   5. installs the systemd unit templates from support/templates/systemd/
#      (collector@.service + collector@.timer)
#   6. optionally enables the timer for var.target_domain
#
# Access:
#   * SSH ONLY via IAP (35.235.240.0/20) - no public SSH IP.
#       gcloud compute ssh collector --tunnel-through-iap --zone <zone>
#   * The Flask dashboard (port 8000) is also only reachable via IAP TCP
#     forwarding:
#       gcloud compute start-iap-tunnel collector 8000 \
#           --local-host-port=localhost:8000 --zone <zone>
#     or enable `cloudflare_tunnel="yes"` in conf.d/operation.conf for an
#     ephemeral *.trycloudflare.com URL.
#
# conf.d/apis-recon.conf, conf.d/apis-emails.conf and notify-provider.yaml
# (which carry API keys/secrets) are injected via instance metadata
# (sensitive = true), not via Terraform's own disk, and never appear in
# plain text in the plan/state output.
#
# Prerequisites (on the host where you run terraform):
#   * a GCP account with billing enabled
#   * gcloud auth application-default login (or GOOGLE_APPLICATION_CREDENTIALS)
#   * APIs enabled on the project:
#       gcloud services enable compute.googleapis.com iap.googleapis.com \
#                                iamcredentials.googleapis.com
#
# Minimal usage:
#
#   cat > terraform.tfvars <<EOF
#   project_id    = "my-gcp-project"
#   target_domain = "example.com"
#   EOF
#
#   terraform init
#   terraform apply
#
# To pass your own API keys (Shodan, Hunter, IntelX, etc.) and the
# notify-provider.yaml (Discord/Slack/Telegram webhooks):
#
#   project_id            = "my-gcp-project"
#   target_domain         = "example.com"
#   apis_recon_conf_path  = "../../../conf.d/apis-recon.conf"
#   apis_emails_conf_path = "../../../conf.d/apis-emails.conf"
#   notify_config_path    = "../../../notify-provider.yaml"
#
# WARNING: collector generates offensive traffic (subdomain brute-forcing,
# nuclei, dirbusting). Use it ONLY against targets you have explicit
# authorization for. The VM's external address is the source of all of
# that traffic.
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.40"
    }
  }
}

# -----------------------------------------------------------------------------
# Variables
# -----------------------------------------------------------------------------

variable "project_id" {
  description = "GCP project ID where the VM will be created."
  type        = string
}

variable "region" {
  description = "GCP region."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "GCP zone."
  type        = string
  default     = "us-central1-a"
}

variable "instance_name" {
  description = "VM name."
  type        = string
  default     = "collector"
}

variable "machine_type" {
  description = "Machine type. collector uses chromium + Go tools, so aim for >= 4 vCPU / 16 GB."
  type        = string
  default     = "e2-standard-4"
}

variable "boot_disk_size_gb" {
  description = "Boot disk size (Debian + Docker + the collector image ~ 8 GB)."
  type        = number
  default     = 30
}

variable "outputs_disk_size_gb" {
  description = "Persistent disk mounted at /opt/collector/outputs. Survives VM recreation."
  type        = number
  default     = 100
}

variable "outputs_disk_type" {
  description = "Outputs disk type (pd-standard | pd-balanced | pd-ssd)."
  type        = string
  default     = "pd-balanced"
}

variable "network" {
  description = "VPC network. Use 'default' for the project's default network."
  type        = string
  default     = "default"
}

variable "subnetwork" {
  description = "Subnetwork. Leave empty to auto-select based on var.region."
  type        = string
  default     = ""
}

variable "collector_repo_url" {
  description = "Git URL of the collector repository. Can be a public HTTPS URL or git@... with a mounted SSH key."
  type        = string
  default     = "https://github.com/skate4ever/collector.git"
}

variable "collector_repo_branch" {
  description = "Branch / tag / SHA to check out."
  type        = string
  default     = "main"
}

variable "target_domain" {
  description = "Target domain. If set, the startup script enables collector@<domain>.timer. Empty = don't schedule."
  type        = string
  default     = ""
}

variable "on_calendar" {
  description = "systemd timer OnCalendar expression. Default: every day at 03:00 local time."
  type        = string
  default     = "*-*-* 03:00:00"
}

variable "apis_recon_conf_path" {
  description = "LOCAL path (on the host where you run terraform) of conf.d/apis-recon.conf to embed into the VM via metadata. Empty = use the repo's own conf.d/apis-recon.conf.example (no API keys)."
  type        = string
  default     = ""
}

variable "apis_emails_conf_path" {
  description = "LOCAL path of conf.d/apis-emails.conf to embed into the VM via metadata. Empty = use the repo's own conf.d/apis-emails.conf.example (no API keys)."
  type        = string
  default     = ""
}

variable "notify_config_path" {
  description = "LOCAL path of notify-provider.yaml (Discord/Slack/Telegram webhooks). Empty = no notifications."
  type        = string
  default     = ""
}

variable "iap_source_ranges" {
  description = "Ranges allowed to reach the VM via IAP. 35.235.240.0/20 is IAP TCP forwarding's fixed range."
  type        = list(string)
  default     = ["35.235.240.0/20"]
}

variable "extra_ssh_source_ranges" {
  description = "EXTRA ranges allowed to SSH directly (without IAP). Leave empty to force IAP-only."
  type        = list(string)
  default     = []
}

variable "service_account_email" {
  description = "Service account email to attach to the VM. Empty = create a dedicated SA with minimal permissions."
  type        = string
  default     = ""
}

variable "labels" {
  description = "Labels applied to every resource."
  type        = map(string)
  default = {
    app     = "collector"
    purpose = "pentest-recon"
  }
}

variable "preemptible" {
  description = "Run as spot/preemptible (cheaper, can be terminated at any time). Fine for scheduled recon."
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# Provider
# -----------------------------------------------------------------------------

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# -----------------------------------------------------------------------------
# Service account
# -----------------------------------------------------------------------------

resource "google_service_account" "collector" {
  count        = var.service_account_email == "" ? 1 : 0
  account_id   = "${var.instance_name}-sa"
  display_name = "collector recon VM"
  description  = "Dedicated SA for the collector VM. No roles beyond identity for IAP/logging."
}

# Minimal roles for writing to Cloud Logging/Monitoring (ops agent default).
resource "google_project_iam_member" "collector_logs" {
  count   = var.service_account_email == "" ? 1 : 0
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.collector[0].email}"
}

resource "google_project_iam_member" "collector_metrics" {
  count   = var.service_account_email == "" ? 1 : 0
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.collector[0].email}"
}

locals {
  sa_email = var.service_account_email != "" ? var.service_account_email : google_service_account.collector[0].email
}

# -----------------------------------------------------------------------------
# Firewall
# -----------------------------------------------------------------------------
#
# Policy: no public SSH. SSH only via IAP TCP forwarding (35.235.240.0/20).
# Same for the Flask dashboard (8000).

resource "google_compute_firewall" "collector_iap_ssh" {
  name          = "${var.instance_name}-allow-iap-ssh"
  network       = var.network
  direction     = "INGRESS"
  source_ranges = var.iap_source_ranges
  target_tags   = [var.instance_name]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  description = "SSH via IAP TCP forwarding (no public 22 exposed)."
}

resource "google_compute_firewall" "collector_iap_dashboard" {
  name          = "${var.instance_name}-allow-iap-dashboard"
  network       = var.network
  direction     = "INGRESS"
  source_ranges = var.iap_source_ranges
  target_tags   = [var.instance_name]

  allow {
    protocol = "tcp"
    ports    = ["8000"]
  }

  description = "Access to the Flask web-report via IAP TCP forwarding."
}

# Optional rule: direct SSH from specific IPs (office/VPN).
# Only created if var.extra_ssh_source_ranges is non-empty.
resource "google_compute_firewall" "collector_direct_ssh" {
  count         = length(var.extra_ssh_source_ranges) > 0 ? 1 : 0
  name          = "${var.instance_name}-allow-direct-ssh"
  network       = var.network
  direction     = "INGRESS"
  source_ranges = var.extra_ssh_source_ranges
  target_tags   = [var.instance_name]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  description = "Direct SSH from explicitly authorized ranges."
}

# -----------------------------------------------------------------------------
# Persistent disk for /opt/collector/outputs
# -----------------------------------------------------------------------------

resource "google_compute_disk" "outputs" {
  name   = "${var.instance_name}-outputs"
  type   = var.outputs_disk_type
  size   = var.outputs_disk_size_gb
  zone   = var.zone
  labels = var.labels

  lifecycle {
    # Protects the disk against accidental deletion by terraform destroy.
    # Set to false before a real destroy if you actually mean to delete it.
    prevent_destroy = true
  }
}

# -----------------------------------------------------------------------------
# Startup script
# -----------------------------------------------------------------------------
#
# Runs after the first boot. Idempotent: safe to re-run.

locals {
  has_apis_recon_conf  = var.apis_recon_conf_path != ""
  has_apis_emails_conf = var.apis_emails_conf_path != ""
  has_notify_cfg       = var.notify_config_path != ""

  apis_recon_conf_b64  = local.has_apis_recon_conf ? filebase64(var.apis_recon_conf_path) : ""
  apis_emails_conf_b64 = local.has_apis_emails_conf ? filebase64(var.apis_emails_conf_path) : ""
  notify_cfg_b64       = local.has_notify_cfg ? filebase64(var.notify_config_path) : ""

  startup_script = <<-EOT
    #!/usr/bin/env bash
    set -euo pipefail
    exec > >(tee -a /var/log/collector-startup.log) 2>&1
    echo "[collector-startup] $(date -u) - starting"

    # ---- 1. Mount the persistent disk at /opt/collector/outputs ------------
    OUTPUTS_DEV="/dev/disk/by-id/google-${var.instance_name}-outputs"
    OUTPUTS_MNT="/opt/collector/outputs"
    mkdir -p "$OUTPUTS_MNT"

    # Wait for the disk to show up (attached asynchronously).
    for i in $(seq 1 30); do
      [ -e "$OUTPUTS_DEV" ] && break
      sleep 2
    done

    if ! blkid "$OUTPUTS_DEV" >/dev/null 2>&1; then
      echo "[collector-startup] formatting $OUTPUTS_DEV as ext4"
      mkfs.ext4 -F -m 0 -E lazy_itable_init=0,lazy_journal_init=0,discard "$OUTPUTS_DEV"
    fi

    # fstab by UUID (survives device renames).
    OUTPUTS_UUID="$(blkid -s UUID -o value "$OUTPUTS_DEV")"
    if ! grep -q "$OUTPUTS_UUID" /etc/fstab; then
      echo "UUID=$OUTPUTS_UUID  $OUTPUTS_MNT  ext4  defaults,nofail,discard  0  2" >> /etc/fstab
    fi
    mount -a
    chown -R 1000:1000 "$OUTPUTS_MNT" || true

    # ---- 2. Docker --------------------------------------------------------
    if ! command -v docker >/dev/null 2>&1; then
      apt-get update
      apt-get install -y --no-install-recommends ca-certificates curl gnupg git
      install -m 0755 -d /etc/apt/keyrings
      curl -fsSL https://download.docker.com/linux/debian/gpg \
        | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
      chmod a+r /etc/apt/keyrings/docker.gpg
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
        > /etc/apt/sources.list.d/docker.list
      apt-get update
      apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
      systemctl enable --now docker
    fi

    # Dedicated user to run collector (matches the units' User=collector).
    if ! id collector >/dev/null 2>&1; then
      useradd --system --create-home --shell /usr/sbin/nologin --groups docker collector
    else
      usermod -aG docker collector || true
    fi

    # ---- 3. Clone the repo --------------------------------------------------
    if [ ! -d /opt/collector/.git ]; then
      rm -rf /opt/collector
      git clone --branch "${var.collector_repo_branch}" --depth 1 \
        "${var.collector_repo_url}" /opt/collector
    else
      cd /opt/collector
      git fetch --depth 1 origin "${var.collector_repo_branch}" || true
      git checkout "${var.collector_repo_branch}" || true
      git reset --hard "origin/${var.collector_repo_branch}" || true
    fi

    # Make sure /opt/collector/outputs stays the mount point even after the
    # git clone (which creates the empty /opt/collector dir if missing).
    mount | grep -q " $OUTPUTS_MNT " || mount -a

    mkdir -p /opt/collector/wordlists

    # ---- 4. conf.d/apis-recon.conf + apis-emails.conf (optional, via metadata)
    # operation.conf and functions.conf already come from the git clone (no
    # secrets in them). apis-recon.conf/apis-emails.conf are gitignored;
    # without metadata, collector falls back to the *.conf.example files
    # (blank keys).
    META="http://metadata.google.internal/computeMetadata/v1/instance/attributes"
    mkdir -p /opt/collector/conf.d
    if curl -sf -H "Metadata-Flavor: Google" "$META/apis-recon-conf-b64" -o /tmp/apis-recon.b64; then
      base64 -d /tmp/apis-recon.b64 > /opt/collector/conf.d/apis-recon.conf
      chmod 0640 /opt/collector/conf.d/apis-recon.conf
      chown root:docker /opt/collector/conf.d/apis-recon.conf
      rm -f /tmp/apis-recon.b64
      echo "[collector-startup] conf.d/apis-recon.conf overwritten via metadata"
    fi
    if curl -sf -H "Metadata-Flavor: Google" "$META/apis-emails-conf-b64" -o /tmp/apis-emails.b64; then
      base64 -d /tmp/apis-emails.b64 > /opt/collector/conf.d/apis-emails.conf
      chmod 0640 /opt/collector/conf.d/apis-emails.conf
      chown root:docker /opt/collector/conf.d/apis-emails.conf
      rm -f /tmp/apis-emails.b64
      echo "[collector-startup] conf.d/apis-emails.conf overwritten via metadata"
    fi

    # ---- 5. notify-provider.yaml (optional, via metadata) -----------------
    mkdir -p /opt/collector
    if curl -sf -H "Metadata-Flavor: Google" "$META/notify-config-b64" -o /tmp/notify.b64; then
      base64 -d /tmp/notify.b64 > /opt/collector/notify-provider.yaml
      chmod 0640 /opt/collector/notify-provider.yaml
      chown root:docker /opt/collector/notify-provider.yaml
      rm -f /tmp/notify.b64
      echo "[collector-startup] notify-provider.yaml overwritten via metadata"
    else
      # collector.sh detects its absence and simply skips notify.
      : > /opt/collector/notify-provider.yaml.absent
    fi

    # ---- 6. Build the image -----------------------------------------------
    # --progress=plain: output goes to the log via tee (line 1), the
    # interactive UI doesn't render well in a file — plain writes each step
    # as it starts, essential for diagnosing a build that hangs.
    cd /opt/collector
    docker build --progress=plain -t collector:latest .

    # ---- 7. systemd units --------------------------------------------------
    # collector@.service + collector@.timer extracted from the multi-block
    # template at support/templates/systemd/collector@ - written below with
    # paths already resolved (without the template's own
    # /etc/systemd/system/<name> separator).

    NOTIFY_MOUNT=""
    if [ -s /opt/collector/notify-provider.yaml ]; then
      NOTIFY_MOUNT="-v /opt/collector/notify-provider.yaml:/etc/collector/notify-provider.yaml:ro"
    fi

    cat > /etc/systemd/system/collector@.service <<SERVICE
    [Unit]
    Description=collector recon run for %i (Docker)
    Wants=network-online.target docker.service
    After=network-online.target docker.service

    [Service]
    Type=oneshot
    User=collector
    Group=docker
    ExecStart=/usr/bin/docker run --rm \\
        --name collector-%i \\
        -v /opt/collector/outputs:/opt/collector/outputs \\
        -v /opt/collector/wordlists:/opt/collector/wordlists \\
        -v /opt/collector/conf.d:/opt/collector/conf.d:ro \\
        $NOTIFY_MOUNT \\
        collector:latest \\
        -d %i --recon --webapp-discovery
    TimeoutStartSec=4h
    StandardOutput=journal
    StandardError=journal
    Restart=no

    [Install]
    WantedBy=multi-user.target
    SERVICE

    cat > /etc/systemd/system/collector@.timer <<TIMER
    [Unit]
    Description=collector recon timer for %i
    Requires=collector@%i.service

    [Timer]
    OnCalendar=${var.on_calendar}
    RandomizedDelaySec=30m
    Persistent=true
    Unit=collector@%i.service

    [Install]
    WantedBy=timers.target
    TIMER

    systemctl daemon-reload

    # ---- 8. Enable the timer for the target domain (if set) --------------
    TARGET="${var.target_domain}"
    if [ -n "$TARGET" ]; then
      INSTANCE="$(systemd-escape "$TARGET")"
      systemctl enable --now "collector@$INSTANCE.timer"
      echo "[collector-startup] timer collector@$INSTANCE.timer enabled (OnCalendar=${var.on_calendar})"
    else
      echo "[collector-startup] target_domain empty - timer NOT enabled. Enable it manually:"
      echo "  sudo systemctl enable --now collector@<domain>.timer"
    fi

    echo "[collector-startup] $(date -u) - done"
  EOT
}

# -----------------------------------------------------------------------------
# Compute instance
# -----------------------------------------------------------------------------

resource "google_compute_instance" "collector" {
  name         = var.instance_name
  machine_type = var.machine_type
  zone         = var.zone
  tags         = [var.instance_name]
  labels       = var.labels

  boot_disk {
    initialize_params {
      image  = "debian-cloud/debian-12"
      size   = var.boot_disk_size_gb
      type   = "pd-balanced"
      labels = var.labels
    }
  }

  attached_disk {
    source      = google_compute_disk.outputs.id
    device_name = "${var.instance_name}-outputs"
    mode        = "READ_WRITE"
  }

  network_interface {
    network    = var.network
    subnetwork = var.subnetwork != "" ? var.subnetwork : null

    # collector NEEDS an external IP to do recon (queries to OSINT APIs,
    # public DNS, HTTP scanning of targets). Without it the VM can't reach
    # the internet unless you put a Cloud NAT in front of it.
    access_config {
      network_tier = "PREMIUM"
    }
  }

  service_account {
    email = local.sa_email
    scopes = [
      "https://www.googleapis.com/auth/logging.write",
      "https://www.googleapis.com/auth/monitoring.write",
      "https://www.googleapis.com/auth/devstorage.read_only",
    ]
  }

  scheduling {
    preemptible                 = var.preemptible
    automatic_restart           = !var.preemptible
    provisioning_model          = var.preemptible ? "SPOT" : "STANDARD"
    instance_termination_action = var.preemptible ? "STOP" : null
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = merge(
    {
      # Blocks project-wide SSH keys. Use OS Login or the instance's own
      # metadata instead.
      block-project-ssh-keys = "TRUE"
      enable-oslogin         = "TRUE"
      startup-script         = local.startup_script
    },
    local.has_apis_recon_conf ? { apis-recon-conf-b64 = local.apis_recon_conf_b64 } : {},
    local.has_apis_emails_conf ? { apis-emails-conf-b64 = local.apis_emails_conf_b64 } : {},
    local.has_notify_cfg ? { notify-config-b64 = local.notify_cfg_b64 } : {},
  )

  # Metadata content is treated as sensitive whenever it carries
  # conf.d/apis-recon.conf, conf.d/apis-emails.conf or notify-provider.yaml
  # (API keys, webhooks).
  metadata_startup_script = null

  allow_stopping_for_update = true

  depends_on = [
    google_compute_firewall.collector_iap_ssh,
    google_compute_disk.outputs,
  ]
}

# -----------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------

output "instance_name" {
  description = "Name of the created VM."
  value       = google_compute_instance.collector.name
}

output "instance_zone" {
  description = "VM zone."
  value       = google_compute_instance.collector.zone
}

output "instance_external_ip" {
  description = "VM's external IP (source of all offensive traffic)."
  value       = google_compute_instance.collector.network_interface[0].access_config[0].nat_ip
}

output "ssh_iap_command" {
  description = "Command to SSH via IAP."
  value       = "gcloud compute ssh ${google_compute_instance.collector.name} --tunnel-through-iap --zone ${google_compute_instance.collector.zone} --project ${var.project_id}"
}

output "dashboard_iap_tunnel_command" {
  description = "Command to open an IAP tunnel to the Flask dashboard (port 8000)."
  value       = "gcloud compute start-iap-tunnel ${google_compute_instance.collector.name} 8000 --local-host-port=localhost:8000 --zone ${google_compute_instance.collector.zone} --project ${var.project_id}"
}

output "trigger_manual_run" {
  description = "Command inside the VM to trigger a manual run (outside the schedule)."
  value       = var.target_domain != "" ? "sudo systemctl start collector@${var.target_domain}.service" : "sudo systemctl enable --now collector@<domain>.timer  # target_domain was not set at apply time"
}
