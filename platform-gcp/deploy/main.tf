# One Confidential Space signer node, declaratively: the same resources,
# names and constraints as deploy.sh and common.sh (README, "Terraform").
#
# Two shapes:
#   shared_network = false   the first signer of a project: APIs, VPC,
#                            subnet, firewall rules, Artifact Registry,
#                            KMS key ring and the workload service account,
#                            and the node's own parts below
#   shared_network = true    a second signer next to a running one: the
#                            VPC, registry, key ring and service account
#                            exist and are only referenced. The node makes
#                            its own VM, address (public entry), KMS key,
#                            WIF pool and provider and bucket bindings, and
#                            with create_subnet / create_firewall_rules its
#                            own subnet and rules (set subnet_name, net_tag
#                            and the rule names to names of its own)
#
# The key release rule is the WIF pool's principal set: the KMS key and the
# mark bucket grant their roles to it and to nothing else. The provider's
# attribute condition pins the image digest, the hardware model, the
# production Confidential Space image and the workload service account. The
# service account the VM runs as gets no KMS and no bucket role: any VM can
# be made to run as it, an unmeasured one included.
#
# The image is generic (build-image.sh, build/gcp/runner.digest). A new chain
# or signer is a new setup (signer_setup_b64), not a new image.

terraform {
  # 1.9: a validation that names another variable.
  required_version = ">= 1.9"
  required_providers {
    google = { source = "hashicorp/google" }
    time   = { source = "hashicorp/time" }
  }
}

# ---- project and location ---------------------------------------------------
variable "project_id" {
  description = "The operator's project ID (6 to 30 of a-z, 0-9 and -), or a domain-scoped one (example.com:signer), as common.sh takes PROJECT_ID."
  type        = string
  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+:)?[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id is not a project ID (6 to 30 of a-z, 0-9 and -, optionally after a domain and \":\")."
  }
}
variable "project_number" {
  description = "The project's number (gcloud projects describe PROJECT_ID --format='value(projectNumber)'). The WIF pool's principal set and the setup's wif_provider name the project by number."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{1,20}$", var.project_number))
    error_message = "project_number must be the project's decimal number."
  }
}
variable "region" {
  description = "Region of the subnet, address, registry, key ring and NAT (common.sh REGION)."
  type        = string
  default     = "europe-west4"
}
variable "zone" {
  description = "Zone of the VM (common.sh ZONE)."
  type        = string
  default     = "europe-west4-a"
}
variable "enable_apis" {
  description = "Enable the APIs the setup needs (deploy.sh services-enable). Never disabled on destroy."
  type        = bool
  default     = true
}

# ---- shape ------------------------------------------------------------------
variable "shared_network" {
  description = "false: the first signer of the project; this module makes the VPC, subnet, firewall rules, registry, key ring and service account. true: a second signer next to a running one; those exist (made by the first signer's apply or by deploy.sh) and are referenced by name only."
  type        = bool
  default     = false
}
variable "create_subnet" {
  description = "Make the subnet subnet_name in the VPC. null: only when shared_network = false. A second signer in a subnet of its own sets true and its own subnet_name and subnet_range (deploy.sh subnet-create)."
  type        = bool
  default     = null
}
variable "create_firewall_rules" {
  description = "Make the ingress and egress rules for net_tag. null: only when shared_network = false. A second signer with rules of its own sets true and its own net_tag, fw_rule, fw_egress_allow and fw_egress_deny."
  type        = bool
  default     = null
}

# ---- names (common.sh) -------------------------------------------------------
variable "vpc_name" {
  type    = string
  default = "signer-net"
}
variable "subnet_name" {
  type    = string
  default = "signer-subnet"
  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", var.subnet_name))
    error_message = "subnet_name is not a Compute Engine name."
  }
}
variable "subnet_range" {
  type    = string
  default = "10.10.0.0/24"
  validation {
    condition     = can(cidrhost(var.subnet_range, 0)) && can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}/[0-9]{1,2}$", var.subnet_range))
    error_message = "subnet_range is not an IPv4 CIDR block."
  }
}
variable "net_tag" {
  description = "Network tag of the VM; the firewall rules target it."
  type        = string
  default     = "signer-node"
  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", var.net_tag))
    error_message = "net_tag is not a network tag."
  }
}
variable "fw_rule" {
  type    = string
  default = "signer-allow-7100"
}
variable "fw_egress_allow" {
  type    = string
  default = "signer-egress-allow"
}
variable "fw_egress_deny" {
  type    = string
  default = "signer-egress-deny"
}
variable "ar_repo" {
  type    = string
  default = "signer"
}
variable "kms_ring" {
  type    = string
  default = "signer"
}
variable "kms_key" {
  description = "The node's own HSM key in kms_ring. A second signer takes a key of its own."
  type        = string
  default     = "sealing"
  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]{1,63}$", var.kms_key))
    error_message = "kms_key: letters, digits, dashes and underscores, at most 63."
  }
}
variable "sa_name" {
  type    = string
  default = "signer-workload"
}
variable "wif_pool" {
  description = "The node's own workload identity pool. One pool per signer: the key grants its role to the pool's principal set, so every identity that passes any provider of the pool would get it."
  type        = string
  default     = "signer-pool"
  validation {
    condition     = can(regex("^[a-z0-9-]{4,32}$", var.wif_pool))
    error_message = "wif_pool: 4 to 32 lowercase letters, digits and dashes."
  }
}
variable "wif_provider" {
  type    = string
  default = "signer-attestation"
  validation {
    condition     = can(regex("^[a-z0-9-]{4,32}$", var.wif_provider))
    error_message = "wif_provider: 4 to 32 lowercase letters, digits and dashes."
  }
}
variable "vm_name" {
  type    = string
  default = "signer-node-1"
  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", var.vm_name))
    error_message = "vm_name is not a Compute Engine name."
  }
  # Confidential Space puts the VM's self-link in the token's sub, and the
  # provider maps sub to google.subject, which takes at most 127 bytes. A
  # longer self-link fails every token exchange of the VM.
  validation {
    condition     = length("https://www.googleapis.com/compute/v1/projects/${var.project_id}/zones/${var.zone}/instances/${var.vm_name}") <= 127
    error_message = "The VM's self-link is over the WIF google.subject limit of 127 bytes: choose a shorter vm_name (or project_id/zone)."
  }
}
variable "address_name" {
  type    = string
  default = "signer-node-1-ip"
}
variable "nat_router_name" {
  type    = string
  default = "signer-nat-router"
}
variable "nat_name" {
  type    = string
  default = "signer-nat"
}

# ---- image ------------------------------------------------------------------
variable "image_repo" {
  description = "The image repository without tag or digest. null: REGION-docker.pkg.dev/PROJECT/ar_repo/runner (common.sh IMAGE_REPO; with a non-prod chain build, runner-<chain>... is the operator's)."
  type        = string
  default     = null
}
variable "image_digest" {
  description = "The digest build-image.sh recorded (build/gcp/runner.digest). The WIF condition pins it, and the VM runs IMAGE_REPO@image_digest."
  type        = string
  validation {
    condition     = can(regex("^sha256:[0-9a-f]{64}$", var.image_digest))
    error_message = "image_digest must be sha256:<64 hex>."
  }
}
variable "prev_image_digest" {
  description = "A second digest the WIF condition takes next to image_digest: the image being replaced, so a rollback needs no provider change (deploy.sh PREV_IMAGE_DIGEST). null: image_digest alone."
  type        = string
  default     = null
  validation {
    condition     = var.prev_image_digest == null || can(regex("^sha256:[0-9a-f]{64}$", var.prev_image_digest))
    error_message = "prev_image_digest must be null or sha256:<64 hex>."
  }
}

# ---- hardware ---------------------------------------------------------------
variable "prod_chain" {
  description = "The setup's chain is a prod chain (mainnet). It refuses hardware = amd-sev: the three-cloud layout needs Intel TDX on GCP so no chip family holds two shares."
  type        = bool
  default     = true
}
variable "hardware" {
  description = "intel-tdx (production; c3-standard-4, TDX, hwmodel GCP_INTEL_TDX) or amd-sev (non-prod chains only; n2d-highcpu-2, SEV on AMD Milan, hwmodel GCP_AMD_SEV)."
  type        = string
  default     = "intel-tdx"
  validation {
    condition     = contains(["intel-tdx", "amd-sev"], var.hardware)
    error_message = "hardware must be intel-tdx or amd-sev."
  }
  validation {
    condition     = !(var.hardware == "amd-sev" && var.prod_chain)
    error_message = "hardware = amd-sev is for a non-prod chain (prod_chain = false) only; a prod chain needs intel-tdx."
  }
}
variable "machine_type" {
  description = "null: c3-standard-4 (intel-tdx) or n2d-highcpu-2 (amd-sev)."
  type        = string
  default     = null
}

# ---- network entry ----------------------------------------------------------
variable "network_entry" {
  description = "public: a reserved external IPv4 address and TCP 7100 from operator_ip/32. private: no external address; TCP 7100 from entry_source_ranges and entry_source_tags."
  type        = string
  default     = "public"
  validation {
    condition     = contains(["public", "private"], var.network_entry)
    error_message = "network_entry must be public or private."
  }
}
variable "operator_ip" {
  description = "public: the public IPv4 address of the signing client (one address, /32)."
  type        = string
  default     = null
  validation {
    condition     = var.network_entry != "public" || var.operator_ip != null
    error_message = "network_entry = public needs operator_ip, the public IPv4 address that runs the signing client."
  }
  validation {
    condition = var.operator_ip == null || (
      can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", var.operator_ip)) &&
      alltrue([for o in split(".", coalesce(var.operator_ip, "0.0.0.0")) : tonumber(o) <= 255]) &&
      !can(regex("^(0\\.0\\.0\\.0|127\\.|10\\.|192\\.168\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.)", var.operator_ip))
    )
    error_message = "operator_ip must be one public IPv4 address (not 0.0.0.0, loopback or RFC 1918)."
  }
  validation {
    condition     = var.network_entry == "public" || var.operator_ip == null
    error_message = "operator_ip is for network_entry = public; private takes entry_source_ranges and entry_source_tags."
  }
}
variable "entry_source_ranges" {
  description = "private: IPv4 CIDR blocks that may reach TCP 7100 (private ones too)."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for r in var.entry_source_ranges : can(cidrhost(r, 0)) && can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}/[0-9]{1,2}$", r))])
    error_message = "entry_source_ranges must be IPv4 CIDR blocks."
  }
  validation {
    condition     = var.network_entry != "private" || length(var.entry_source_ranges) + length(var.entry_source_tags) > 0
    error_message = "network_entry = private: set entry_source_ranges or entry_source_tags (who may reach TCP 7100)."
  }
  validation {
    condition     = var.network_entry == "private" || length(var.entry_source_ranges) + length(var.entry_source_tags) == 0
    error_message = "entry_source_ranges and entry_source_tags are for network_entry = private; public takes operator_ip."
  }
}
variable "entry_source_tags" {
  description = "private: network tags of the entry's instances that may reach TCP 7100."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for t in var.entry_source_tags : can(regex("^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", t))])
    error_message = "entry_source_tags must be network tags."
  }
}
variable "enable_cloud_nat" {
  description = "private: a Cloud Router and NAT for the signer's subnet, so a VM without an external address reaches the NTS servers and the coarse time sources (Google APIs go through Private Google Access). Without NAT or another gateway the runner has no trusted time and does not start."
  type        = bool
  default     = false
  validation {
    condition     = !var.enable_cloud_nat || var.network_entry == "private"
    error_message = "enable_cloud_nat is for network_entry = private; a public VM egresses through its own address."
  }
}
variable "private_ip" {
  description = "The VM's address in the subnet. null: GCP picks one."
  type        = string
  default     = null
  validation {
    condition     = var.private_ip == null || can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", var.private_ip))
    error_message = "private_ip is not one IPv4 address."
  }
}

# ---- workload ---------------------------------------------------------------
variable "signer_setup_b64" {
  description = "The signer's binary setup, base64 (base64 -w0 setup.bin). It goes into the metadata attribute signer-setup, never tee-env-*: environment values are in every attestation token. Check it first: the setup must name this project's wif_provider, kms_key and attest_audience (outputs setup_values)."
  type        = string
  sensitive   = true
  validation {
    condition     = length(var.signer_setup_b64) > 0 && length(var.signer_setup_b64) % 4 == 0 && can(regex("^[A-Za-z0-9+/]+={0,2}$", var.signer_setup_b64))
    error_message = "signer_setup_b64 must be the setup, standard base64 on one line."
  }
}
variable "log_redirect" {
  description = "tee-container-log-redirect: the runner's log in Cloud Logging. Off for production shares; the image's launch policy must allow it (LOG_REDIRECT=always)."
  type        = bool
  default     = false
}
variable "identity_audience" {
  description = "Audience of the identity tokens the runner hands to clients (setup attest_audience). It must differ from the provider's audience https://sts.googleapis.com."
  type        = string
  default     = "signer-runner-identity"
  validation {
    condition     = var.identity_audience != "https://sts.googleapis.com"
    error_message = "identity_audience must differ from https://sts.googleapis.com: a token with it would be a credential for the KMS key."
  }
}

# ---- mark log bucket --------------------------------------------------------
variable "mark_bucket" {
  description = "The mark log's bucket (setup slashing_log_store, and encrypted_state_store when it names the same bucket). The WIF principal set gets object create and read and the lock check's bucket read on it. null: no bucket bindings."
  type        = string
  default     = null
  validation {
    condition     = var.mark_bucket == null || can(regex("^[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]$", var.mark_bucket))
    error_message = "mark_bucket is not a bucket name."
  }
}
variable "create_mark_bucket" {
  description = "Make mark_bucket here: uniform bucket-level access (federated principals need it), versioning off (Bucket Lock refuses it), public access prevented, a retention policy of mark_retention_days. false: bind only, the bucket exists."
  type        = bool
  default     = false
  validation {
    condition     = !var.create_mark_bucket || var.mark_bucket != null
    error_message = "create_mark_bucket needs mark_bucket."
  }
}
variable "mark_bucket_location" {
  description = "Location of a bucket made here. null: region."
  type        = string
  default     = null
}
variable "mark_min_lock_days" {
  description = "With create_mark_bucket: the largest slashing_log_min_lock_days of the setups that write to the bucket. The retention policy must hold records at least that long or the runner's lock check refuses the bucket."
  type        = number
  default     = null
  validation {
    condition     = !var.create_mark_bucket || var.mark_min_lock_days != null
    error_message = "mark_min_lock_days is required with create_mark_bucket."
  }
  validation {
    condition     = var.mark_min_lock_days == null || try(var.mark_min_lock_days >= 1 && floor(var.mark_min_lock_days) == var.mark_min_lock_days, false)
    error_message = "mark_min_lock_days must be a whole number of days, at least 1."
  }
}
variable "mark_retention_days" {
  description = "Retention of a bucket made here, in days. null: mark_min_lock_days. Never less than mark_min_lock_days."
  type        = number
  default     = null
  validation {
    condition     = var.mark_retention_days == null || try(var.mark_retention_days >= coalesce(var.mark_min_lock_days, 1) && floor(var.mark_retention_days) == var.mark_retention_days, false)
    error_message = "mark_retention_days must be a whole number of days, at least mark_min_lock_days."
  }
}
variable "mark_retention_locked" {
  description = "Lock the retention policy (Bucket Lock). Irreversible: a locked policy can never be shortened or removed, and the bucket cannot be deleted while it holds objects. The runner's lock check on a prod chain needs it. Each value has its own resource (marks, marks_locked), and the locked one has prevent_destroy."
  type        = bool
  default     = false
}

# ---- derived ----------------------------------------------------------------
locals {
  create_network        = !var.shared_network
  create_subnet         = coalesce(var.create_subnet, !var.shared_network)
  create_firewall_rules = coalesce(var.create_firewall_rules, !var.shared_network)
  public                = var.network_entry == "public"

  profiles = {
    intel-tdx = {
      machine     = "c3-standard-4"
      cc_type     = "TDX"
      min_cpu     = null
      maintenance = "TERMINATE"
      hwmodel     = "GCP_INTEL_TDX"
    }
    amd-sev = {
      machine     = "n2d-highcpu-2"
      cc_type     = "SEV"
      min_cpu     = "AMD Milan"
      maintenance = "MIGRATE" # live migration works for N2D with SEV only
      hwmodel     = "GCP_AMD_SEV"
    }
  }
  hw      = local.profiles[var.hardware]
  machine = coalesce(var.machine_type, local.hw.machine)

  # A domain-scoped project's registry path is DOMAIN/ID.
  project_ar_path = replace(var.project_id, ":", "/")
  registry        = "${var.region}-docker.pkg.dev"
  image_repo      = coalesce(var.image_repo, "${local.registry}/${local.project_ar_path}/${var.ar_repo}/runner")
  image_reference = "${local.image_repo}@${var.image_digest}"

  network_id = "projects/${var.project_id}/global/networks/${var.vpc_name}"
  subnet_id  = "projects/${var.project_id}/regions/${var.region}/subnetworks/${var.subnet_name}"
  ring_id    = "projects/${var.project_id}/locations/${var.region}/keyRings/${var.kms_ring}"

  # By project ID: Cloud KMS refuses a key name with the project number.
  kms_key_resource      = "${local.ring_id}/cryptoKeys/${var.kms_key}"
  wif_pool_resource     = "projects/${var.project_number}/locations/global/workloadIdentityPools/${var.wif_pool}"
  wif_provider_resource = "//iam.googleapis.com/${local.wif_pool_resource}/providers/${var.wif_provider}"
  # Every identity of the pool. The pool has one provider, whose attribute
  # condition pins the image, hardware model and launcher settings; the KMS
  # key and the bucket grant their roles to this set, never to the service
  # account.
  wif_principal_set = "principalSet://iam.googleapis.com/${local.wif_pool_resource}/*"

  sa_email = var.shared_network ? data.google_service_account.workload[0].email : google_service_account.workload[0].email

  # All of it must hold, or the STS exchange fails (deploy.sh
  # attribute_condition).
  digest_condition = (var.prev_image_digest != null && var.prev_image_digest != var.image_digest
    ? "assertion.submods.container.image_digest in ['${var.prev_image_digest}', '${var.image_digest}']"
  : "assertion.submods.container.image_digest == '${var.image_digest}'")
  attribute_condition = join(" && ", [
    "assertion.swname == 'CONFIDENTIAL_SPACE'",
    "'STABLE' in assertion.submods.confidential_space.support_attributes",
    "assertion.dbgstat == 'disabled-since-boot'",
    "assertion.hwmodel == '${local.hw.hwmodel}'",
    local.digest_condition,
    "'${local.sa_email}' in assertion.google_service_accounts",
  ])

  mark_retention_days = coalesce(var.mark_retention_days, var.mark_min_lock_days, 1)
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# ---- APIs (services-enable) -------------------------------------------------
resource "google_project_service" "apis" {
  for_each = var.enable_apis ? toset([
    "compute.googleapis.com",
    "cloudkms.googleapis.com",
    "artifactregistry.googleapis.com",
    "confidentialcomputing.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
    "logging.googleapis.com",
  ]) : toset([])
  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

# ---- network (network-create, subnet-create) --------------------------------
# A custom VPC has no allow rule, so the default network's ssh, rdp and icmp
# rules do not apply.
resource "google_compute_network" "signer" {
  count                   = local.create_network ? 1 : 0
  name                    = var.vpc_name
  project                 = var.project_id
  auto_create_subnetworks = false
  depends_on              = [google_project_service.apis]
}

resource "google_compute_subnetwork" "signer" {
  count   = local.create_subnet ? 1 : 0
  name    = var.subnet_name
  project = var.project_id
  region  = var.region
  network = local.create_network ? google_compute_network.signer[0].id : local.network_id
  # KMS, STS, Cloud Storage and Artifact Registry without a public address.
  ip_cidr_range            = var.subnet_range
  private_ip_google_access = true
}

locals {
  network    = local.create_network ? google_compute_network.signer[0].id : local.network_id
  subnetwork = local.create_subnet ? google_compute_subnetwork.signer[0].id : local.subnet_id
  # The NAT names the subnet by self-link.
  subnetwork_self_link = local.create_subnet ? google_compute_subnetwork.signer[0].self_link : "https://www.googleapis.com/compute/v1/${local.subnet_id}"
}

# ---- address (address-reserve) ----------------------------------------------
# The signing client's address survives a VM restart (billed while reserved).
resource "google_compute_address" "signer" {
  count        = local.public ? 1 : 0
  name         = var.address_name
  project      = var.project_id
  region       = var.region
  address_type = "EXTERNAL"
  depends_on   = [google_project_service.apis]
}

# ---- firewall (firewall-create, egress-create) ------------------------------
# The network entry. Nothing else comes in. The firewall limits exposure and
# denial of service; mutual TLS is what protects the runner.
resource "google_compute_firewall" "entry" {
  count       = local.create_firewall_rules ? 1 : 0
  name        = var.fw_rule
  project     = var.project_id
  network     = local.network
  direction   = "INGRESS"
  priority    = 1000
  description = local.public ? "Signer: TCP 7100 from the operator only" : "Signer: TCP 7100 from the network entry only"
  allow {
    protocol = "tcp"
    ports    = ["7100"]
  }
  source_ranges = local.public ? ["${var.operator_ip}/32"] : (length(var.entry_source_ranges) > 0 ? var.entry_source_ranges : null)
  source_tags   = local.public ? null : (length(var.entry_source_tags) > 0 ? var.entry_source_tags : null)
  target_tags   = [var.net_tag]
}

# Outbound: TCP 443 (Google APIs, the registry, the coarse time sources, the
# peer attestation hosts), the NTS clock's TCP 4460 and UDP 123 and 4123, and
# TCP 80, on which the Confidential Space launcher fetches the CA
# certificates its attestation key certificate names
# (privateca-content-*.storage.googleapis.com). Everything else is denied.
# The metadata server (DNS, tokens) is not subject to firewall rules.
resource "google_compute_firewall" "egress_allow" {
  count              = local.create_firewall_rules ? 1 : 0
  name               = var.fw_egress_allow
  project            = var.project_id
  network            = local.network
  direction          = "EGRESS"
  priority           = 1000
  description        = "Signer: outbound for KMS, STS, the registry, the clock and the launcher"
  destination_ranges = ["0.0.0.0/0"]
  target_tags        = [var.net_tag]
  allow {
    protocol = "tcp"
    ports    = ["80", "443", "4460"]
  }
  allow {
    protocol = "udp"
    ports    = ["123", "4123"]
  }
}

resource "google_compute_firewall" "egress_deny" {
  count              = local.create_firewall_rules ? 1 : 0
  name               = var.fw_egress_deny
  project            = var.project_id
  network            = local.network
  direction          = "EGRESS"
  priority           = 65000
  description        = "Signer: no other outbound"
  destination_ranges = ["0.0.0.0/0"]
  target_tags        = [var.net_tag]
  deny {
    protocol = "all"
  }
}

# ---- Cloud NAT (private entry) ----------------------------------------------
# For the signer's subnet only, so a second NAT elsewhere in the VPC does not
# conflict.
resource "google_compute_router" "nat" {
  count   = var.enable_cloud_nat ? 1 : 0
  name    = var.nat_router_name
  project = var.project_id
  region  = var.region
  network = local.network
}

resource "google_compute_router_nat" "nat" {
  count                              = var.enable_cloud_nat ? 1 : 0
  name                               = var.nat_name
  project                            = var.project_id
  region                             = var.region
  router                             = google_compute_router.nat[0].name
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"
  subnetwork {
    name                    = local.subnetwork_self_link
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
}

# ---- Artifact Registry (registry-create) ------------------------------------
resource "google_artifact_registry_repository" "signer" {
  count         = var.shared_network ? 0 : 1
  repository_id = var.ar_repo
  project       = var.project_id
  location      = var.region
  format        = "DOCKER"
  description   = "Signer runner image"
  depends_on    = [google_project_service.apis]
}

# ---- Cloud KMS (kms-create, kms-key-create) ---------------------------------
# GCP cannot delete a key ring or a key; only key versions can be destroyed.
resource "google_kms_key_ring" "signer" {
  count      = var.shared_network ? 0 : 1
  name       = var.kms_ring
  project    = var.project_id
  location   = var.region
  depends_on = [google_project_service.apis]
  lifecycle {
    prevent_destroy = true
  }
}

resource "google_kms_crypto_key" "sealing" {
  name     = var.kms_key
  key_ring = var.shared_network ? local.ring_id : google_kms_key_ring.signer[0].id
  purpose  = "ENCRYPT_DECRYPT"
  version_template {
    protection_level = "HSM"
    algorithm        = "GOOGLE_SYMMETRIC_ENCRYPTION"
  }
  lifecycle {
    prevent_destroy = true
  }
}

# ---- workload service account (sa-create, sa-bindings) ----------------------
# The VM runs as it: attestation tokens, logs, image pull. It gets no KMS
# role and no bucket role: any VM can be made to run as it, a VM without
# Confidential Space included, and that VM's metadata server hands out the
# account's token. Key release goes to the WIF principal set only.
resource "google_service_account" "workload" {
  count        = var.shared_network ? 0 : 1
  account_id   = var.sa_name
  project      = var.project_id
  display_name = "Signer workload"
  depends_on   = [google_project_service.apis]
}

data "google_service_account" "workload" {
  count      = var.shared_network ? 1 : 0
  account_id = var.sa_name
  project    = var.project_id
}

resource "google_artifact_registry_repository_iam_member" "workload_reader" {
  count      = var.shared_network ? 0 : 1
  project    = var.project_id
  location   = var.region
  repository = google_artifact_registry_repository.signer[0].name
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${local.sa_email}"
}

resource "google_project_iam_member" "workload_user" {
  count   = var.shared_network ? 0 : 1
  project = var.project_id
  role    = "roles/confidentialcomputing.workloadUser"
  member  = "serviceAccount:${local.sa_email}"
}

resource "google_project_iam_member" "workload_log_writer" {
  count   = var.shared_network ? 0 : 1
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${local.sa_email}"
}

# Role bindings take a while to apply. A VM created right after them can
# fail its first boot with PermissionDenied for logging.logEntries.create
# and confidentialcomputing.locations.list.
resource "time_sleep" "iam_propagation" {
  count           = var.shared_network ? 0 : 1
  create_duration = "90s"
  triggers = {
    reader     = google_artifact_registry_repository_iam_member.workload_reader[0].id
    workload   = google_project_iam_member.workload_user[0].id
    log_writer = google_project_iam_member.workload_log_writer[0].id
  }
}

# ---- workload identity (wif-create, provider-update) ------------------------
# Keep the pool to this one provider: any provider added to it gets the key.
resource "google_iam_workload_identity_pool" "signer" {
  workload_identity_pool_id = var.wif_pool
  project                   = var.project_id
  display_name              = "Signer"
  depends_on                = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool_provider" "attestation" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.signer.workload_identity_pool_id
  workload_identity_pool_provider_id = var.wif_provider
  project                            = var.project_id
  display_name                       = "Confidential Space attestation"
  attribute_mapping                  = { "google.subject" = "assertion.sub" }
  attribute_condition                = local.attribute_condition
  oidc {
    # Google's issuer; the discovery document and the iss claim have no
    # trailing slash.
    issuer_uri        = "https://confidentialcomputing.googleapis.com"
    allowed_audiences = ["https://sts.googleapis.com"]
  }
}

# The federated token from STS calls KMS itself (Cloud KMS takes federated
# principals).
resource "google_kms_crypto_key_iam_member" "wif_encrypter_decrypter" {
  crypto_key_id = google_kms_crypto_key.sealing.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = local.wif_principal_set
  depends_on    = [google_iam_workload_identity_pool_provider.attestation]
}

# ---- mark log bucket (bucket-bind) ------------------------------------------
# One resource per value of mark_retention_locked: prevent_destroy cannot
# depend on a variable, and a locked policy cannot be unlocked anyway.
resource "google_storage_bucket" "marks" {
  count                       = var.create_mark_bucket && !var.mark_retention_locked ? 1 : 0
  name                        = var.mark_bucket
  project                     = var.project_id
  location                    = upper(coalesce(var.mark_bucket_location, var.region))
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  versioning {
    enabled = false
  }
  retention_policy {
    retention_period = local.mark_retention_days * 86400
    is_locked        = false
  }
}

resource "google_storage_bucket" "marks_locked" {
  count                       = var.create_mark_bucket && var.mark_retention_locked ? 1 : 0
  name                        = var.mark_bucket
  project                     = var.project_id
  location                    = upper(coalesce(var.mark_bucket_location, var.region))
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  versioning {
    enabled = false
  }
  retention_policy {
    retention_period = local.mark_retention_days * 86400
    is_locked        = true
  }
  lifecycle {
    prevent_destroy = true
  }
}

locals {
  mark_bucket = var.mark_bucket == null ? null : (var.create_mark_bucket
    ? one(concat(google_storage_bucket.marks[*].name, google_storage_bucket.marks_locked[*].name))
  : var.mark_bucket)
}

# Create and read, no delete or overwrite role. The lock check at every start
# reads the bucket's retention policy, which needs storage.buckets.get:
# roles/storage.legacyBucketReader has it, and storage.objects.list, and no
# write.
resource "google_storage_bucket_iam_member" "wif_marks" {
  for_each   = var.mark_bucket == null ? toset([]) : toset(["roles/storage.objectCreator", "roles/storage.objectViewer", "roles/storage.legacyBucketReader"])
  bucket     = local.mark_bucket
  role       = each.value
  member     = local.wif_principal_set
  depends_on = [google_iam_workload_identity_pool_provider.attestation]
}

# ---- the Confidential Space VM (vm-create) ----------------------------------
# A new image reference replaces the VM, as deploy.sh vm-delete and
# vm-create do: Confidential Space reads the metadata at boot only.
resource "terraform_data" "image" {
  input = local.image_reference
}

resource "google_compute_instance" "signer" {
  name             = var.vm_name
  project          = var.project_id
  zone             = var.zone
  machine_type     = local.machine
  min_cpu_platform = local.hw.min_cpu

  confidential_instance_config {
    enable_confidential_compute = true
    confidential_instance_type  = local.hw.cc_type
  }
  scheduling {
    on_host_maintenance = local.hw.maintenance
    automatic_restart   = true
  }
  shielded_instance_config {
    enable_secure_boot = true
  }

  # The production Confidential Space image family, never the debug family.
  boot_disk {
    initialize_params {
      image = "projects/confidential-space-images/global/images/family/confidential-space"
      size  = 20
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = local.subnetwork
    network_ip = var.private_ip
    dynamic "access_config" {
      for_each = local.public ? [google_compute_address.signer[0].address] : []
      content {
        nat_ip = access_config.value
      }
    }
  }

  tags   = [var.net_tag]
  labels = { purpose = "signer" }

  service_account {
    email  = local.sa_email
    scopes = ["cloud-platform"]
  }

  # The setup goes into signer-setup, never a tee-env-* value: those are in
  # every attestation token.
  metadata = {
    tee-image-reference        = local.image_reference
    tee-restart-policy         = "OnFailure"
    tee-container-log-redirect = var.log_redirect ? "true" : "false"
    signer-setup               = var.signer_setup_b64
  }

  depends_on = [
    time_sleep.iam_propagation,
    google_kms_crypto_key_iam_member.wif_encrypter_decrypter,
    google_storage_bucket_iam_member.wif_marks,
    google_compute_firewall.egress_allow,
    google_compute_firewall.egress_deny,
    google_compute_router_nat.nat,
  ]

  lifecycle {
    # The monthly Confidential Space image does not recreate the VM; the
    # family is resolved at creation.
    ignore_changes       = [boot_disk[0].initialize_params[0].image]
    replace_triggered_by = [terraform_data.image]
  }
}

# ---- outputs ----------------------------------------------------------------
locals {
  signer_ip = local.public ? google_compute_address.signer[0].address : google_compute_instance.signer.network_interface[0].network_ip
}

output "gcp_image_digest" { value = var.image_digest }
output "gcp_hwmodels" { value = [local.hw.hwmodel] }
output "gcp_service_account" { value = local.sa_email }
output "gcp_project_id" { value = var.project_id }
output "gcp_audience" { value = var.identity_audience }
output "wif_provider" { value = local.wif_provider_resource }
output "wif_principal_set" { value = local.wif_principal_set }
output "kms_key" { value = local.kms_key_resource }
output "image_reference" { value = local.image_reference }
output "attribute_condition" { value = local.attribute_condition }
output "mark_bucket" { value = local.mark_bucket }
output "vm_name" { value = google_compute_instance.signer.name }
output "address" { value = "tcp:${local.signer_ip}:7100" }

# The setup's sealing_key_release must name these (common.sh need_setup).
output "setup_values" {
  value = {
    wif_provider    = local.wif_provider_resource
    kms_key         = local.kms_key_resource
    attest_audience = var.identity_audience
    project_number  = var.project_number
  }
}

# The Connection of attestation-verify/runnerclient for this signer, as
# deploy.sh verifier-config writes it, without client_cert and client_key
# (paths on the client's machine) and allow_chain_build (a non-prod chain's
# name): add those. A private VM's address is its subnet address; the client
# usually reaches it through the operator's entry instead.
output "verifier_config" {
  value = {
    address = "tcp:${local.signer_ip}:7100"
    attestation = {
      verifier            = "gcp-cs"
      gcp_image_digest    = var.image_digest
      gcp_audience        = var.identity_audience
      gcp_hwmodels        = [local.hw.hwmodel]
      gcp_service_account = local.sa_email
      gcp_project_id      = var.project_id
    }
  }
}
