#!/usr/bin/env bash
# platform-gcp/deploy/main.tf under `terraform test` with mock google and
# time providers, in the pinned Terraform image. No GCP account is used.
#
#   defaults      a first signer on a prod chain: intel-tdx (c3-standard-4,
#                 TDX, TERMINATE, hwmodel
#                 GCP_INTEL_TDX), the production image family, 20 GiB
#                 pd-balanced, secure boot; the APIs, VPC, subnet, registry,
#                 key ring, HSM key and service account; ingress TCP 7100
#                 from operator_ip/32; egress TCP 80, 443, 4460 and UDP 123,
#                 4123, the rest denied at 65000; the account's three roles
#                 and no KMS or bucket role; the WIF provider's issuer,
#                 audience, mapping and condition; the key's role for the
#                 principal set only; the metadata (setup in signer-setup,
#                 log redirect off); the verifier outputs
#   amd_sev_prod  hardware = amd-sev refused on a prod chain
#   amd_sev       accepted with prod_chain = false: n2d-highcpu-2, SEV,
#                 MIGRATE, AMD Milan, GCP_AMD_SEV
#   private       network_entry = private: no address, no access config,
#                 TCP 7100 from entry_source_ranges and _tags, Cloud NAT on
#                 the signer's subnet, address output the subnet address
#   private_*     private without sources refused; public with sources, and
#                 a private (RFC 1918), loopback or 0.0.0.0 operator_ip refused
#   prev_digest   prev_image_digest: the condition takes both digests
#   long_self_link the VM's self-link over 127 bytes is refused
#   side_by_side  shared_network = true: no VPC, subnet, rules, registry, key
#                 ring, account or account roles; its own key, pool,
#                 provider, VM and address; the account from the data source
#   own_rules     shared_network with create_subnet and create_firewall_rules
#   locked_bucket create_mark_bucket with a locked retention policy:
#                 uniform access, no versioning, retention of
#                 mark_min_lock_days, the principal set's three roles only
#   bucket_*      mark_min_lock_days required, and mark_retention_days not
#                 below it
#
# The providers come from TF_PLUGIN_DIR (a folder with
# registry.terraform.io/hashicorp/{google,time}/...), or terraform init
# downloads them into build/tf-gcp-test/.terraform once, as in tf-validate.sh.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"
dir="$BUILD/tf-gcp-test"
mkdir -p "$dir/tests"
cp "$ROOT/platform-gcp/deploy/main.tf" "$dir/main.tf"
plug=()
if [ -n "${TF_PLUGIN_DIR:-}" ]; then
  [ -d "$TF_PLUGIN_DIR/registry.terraform.io" ] || { echo "TF_PLUGIN_DIR=$TF_PLUGIN_DIR has no registry.terraform.io folder" >&2; exit 1; }
  plug=(-v "$TF_PLUGIN_DIR:/plugins:ro")
fi
# With local providers nothing needs the network.
net=()
[ ${#plug[@]} -eq 0 ] || net=(--network none)
tf() {
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e TF_IN_AUTOMATION=1 ${plug[@]+"${plug[@]}"} ${net[@]+"${net[@]}"} \
    -v "$dir:/w" -w /w "$TERRAFORM_IMAGE" "$@"
}

d() { printf 'sha256:%064d' "$1"; } # an image digest
SA=signer-workload@signer-test.iam.gserviceaccount.com
PS="principalSet://iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools"
cat >"$dir/tests/main.tftest.hcl" <<EOF
mock_provider "google" {
  mock_resource "google_service_account" {
    defaults = { email = "$SA" }
  }
  mock_data "google_service_account" {
    defaults = { email = "$SA" }
  }
  mock_resource "google_compute_address" {
    defaults = { address = "203.0.113.10" }
  }
  mock_resource "google_kms_key_ring" {
    defaults = { id = "projects/signer-test/locations/europe-west4/keyRings/signer" }
  }
  mock_resource "google_kms_crypto_key" {
    defaults = { id = "projects/signer-test/locations/europe-west4/keyRings/signer/cryptoKeys/sealing" }
  }
}
mock_provider "time" {}

variables {
  project_id       = "signer-test"
  project_number   = "123456789012"
  image_digest     = "$(d 1)"
  operator_ip      = "198.51.100.7"
  signer_setup_b64 = "c2V0dXA="
}

run "defaults" {
  command = apply
  assert {
    condition     = google_compute_instance.signer.machine_type == "c3-standard-4"
    error_message = "intel-tdx is not c3-standard-4"
  }
  assert {
    condition = (google_compute_instance.signer.confidential_instance_config[0].confidential_instance_type == "TDX"
      && google_compute_instance.signer.confidential_instance_config[0].enable_confidential_compute
      && google_compute_instance.signer.scheduling[0].on_host_maintenance == "TERMINATE"
    && google_compute_instance.signer.scheduling[0].automatic_restart)
    error_message = "not a TDX VM that terminates on host maintenance and restarts"
  }
  assert {
    condition = (google_compute_instance.signer.shielded_instance_config[0].enable_secure_boot
      && google_compute_instance.signer.boot_disk[0].initialize_params[0].image == "projects/confidential-space-images/global/images/family/confidential-space"
      && google_compute_instance.signer.boot_disk[0].initialize_params[0].size == 20
    && google_compute_instance.signer.boot_disk[0].initialize_params[0].type == "pd-balanced")
    error_message = "boot disk is not 20 GiB pd-balanced from the production Confidential Space family with secure boot"
  }
  assert {
    condition = (google_compute_instance.signer.metadata["tee-image-reference"] == "europe-west4-docker.pkg.dev/signer-test/signer/runner@$(d 1)"
      && google_compute_instance.signer.metadata["tee-restart-policy"] == "OnFailure"
      && google_compute_instance.signer.metadata["tee-container-log-redirect"] == "false"
      && google_compute_instance.signer.metadata["signer-setup"] == "c2V0dXA="
    && length([for k in keys(google_compute_instance.signer.metadata) : k if startswith(k, "tee-env-")]) == 0)
    error_message = "metadata: image by digest, OnFailure, no log redirect, setup in signer-setup and no tee-env-*"
  }
  assert {
    condition     = google_compute_instance.signer.service_account[0].email == "$SA" && google_compute_instance.signer.tags == toset(["signer-node"])
    error_message = "the VM does not run as the workload account with the signer-node tag"
  }
  assert {
    condition     = google_compute_instance.signer.network_interface[0].access_config[0].nat_ip == "203.0.113.10" && output.address == "tcp:203.0.113.10:7100"
    error_message = "the VM does not use the reserved address"
  }
  assert {
    condition     = length(google_project_service.apis) == 8 && alltrue([for s in google_project_service.apis : !s.disable_on_destroy])
    error_message = "not the eight APIs, or one is disabled on destroy"
  }
  assert {
    condition = (google_compute_network.signer[0].auto_create_subnetworks == false
      && google_compute_subnetwork.signer[0].ip_cidr_range == "10.10.0.0/24"
      && google_compute_subnetwork.signer[0].region == "europe-west4"
    && google_compute_subnetwork.signer[0].private_ip_google_access)
    error_message = "not a custom VPC with 10.10.0.0/24 in europe-west4 and Private Google Access"
  }
  assert {
    condition = (google_compute_firewall.entry[0].source_ranges == toset(["198.51.100.7/32"])
      && one(google_compute_firewall.entry[0].allow).protocol == "tcp"
      && one(google_compute_firewall.entry[0].allow).ports == tolist(["7100"])
    && google_compute_firewall.entry[0].direction == "INGRESS")
    error_message = "ingress is not TCP 7100 from operator_ip/32"
  }
  assert {
    condition = (toset([for a in google_compute_firewall.egress_allow[0].allow : "\${a.protocol}:\${join(",", a.ports)}"]) == toset(["tcp:80,443,4460", "udp:123,4123"])
      && google_compute_firewall.egress_allow[0].priority == 1000
      && google_compute_firewall.egress_allow[0].direction == "EGRESS"
    && google_compute_firewall.egress_allow[0].target_tags == toset(["signer-node"]))
    error_message = "egress allow is not TCP 80, 443, 4460 and UDP 123, 4123 at 1000"
  }
  assert {
    condition = (one(google_compute_firewall.egress_deny[0].deny).protocol == "all"
      && google_compute_firewall.egress_deny[0].priority == 65000
    && google_compute_firewall.egress_deny[0].destination_ranges == toset(["0.0.0.0/0"]))
    error_message = "egress deny is not all at 65000"
  }
  assert {
    condition = (google_kms_crypto_key.sealing.purpose == "ENCRYPT_DECRYPT"
      && google_kms_crypto_key.sealing.version_template[0].protection_level == "HSM"
    && google_kms_crypto_key.sealing.version_template[0].algorithm == "GOOGLE_SYMMETRIC_ENCRYPTION")
    error_message = "the key is not an HSM encryption key"
  }
  assert {
    condition = (google_artifact_registry_repository_iam_member.workload_reader[0].role == "roles/artifactregistry.reader"
      && google_project_iam_member.workload_user[0].role == "roles/confidentialcomputing.workloadUser"
      && google_project_iam_member.workload_log_writer[0].role == "roles/logging.logWriter"
      && alltrue([for m in [google_artifact_registry_repository_iam_member.workload_reader[0].member, google_project_iam_member.workload_user[0].member, google_project_iam_member.workload_log_writer[0].member] : m == "serviceAccount:$SA"]))
    error_message = "the workload account's roles are not reader, workloadUser and logWriter"
  }
  assert {
    condition     = google_kms_crypto_key_iam_member.wif_encrypter_decrypter.member == "$PS/signer-pool/*" && google_kms_crypto_key_iam_member.wif_encrypter_decrypter.role == "roles/cloudkms.cryptoKeyEncrypterDecrypter"
    error_message = "the key's role is not for the pool's principal set"
  }
  assert {
    condition     = length(google_storage_bucket_iam_member.wif_marks) == 0
    error_message = "bucket bindings without mark_bucket"
  }
  assert {
    condition = (google_iam_workload_identity_pool_provider.attestation.oidc[0].issuer_uri == "https://confidentialcomputing.googleapis.com"
      && google_iam_workload_identity_pool_provider.attestation.oidc[0].allowed_audiences == tolist(["https://sts.googleapis.com"])
    && google_iam_workload_identity_pool_provider.attestation.attribute_mapping == tomap({ "google.subject" = "assertion.sub" }))
    error_message = "the provider's issuer, audience or mapping"
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.attestation.attribute_condition == "assertion.swname == 'CONFIDENTIAL_SPACE' && 'STABLE' in assertion.submods.confidential_space.support_attributes && assertion.dbgstat == 'disabled-since-boot' && assertion.hwmodel == 'GCP_INTEL_TDX' && assertion.submods.container.image_digest == '$(d 1)' && '$SA' in assertion.google_service_accounts"
    error_message = "the attribute condition is not deploy.sh's"
  }
  assert {
    condition     = time_sleep.iam_propagation[0].create_duration == "90s"
    error_message = "no 90s wait for IAM before the VM"
  }
  assert {
    condition = (output.verifier_config.attestation == {
      verifier            = "gcp-cs"
      gcp_image_digest    = "$(d 1)"
      gcp_audience        = "signer-runner-identity"
      gcp_hwmodels        = ["GCP_INTEL_TDX"]
      gcp_service_account = "$SA"
      gcp_project_id      = "signer-test"
    })
    error_message = "verifier_config is not deploy.sh verifier-config's"
  }
  assert {
    condition = (output.setup_values == {
      wif_provider    = "//iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools/signer-pool/providers/signer-attestation"
      kms_key         = "projects/signer-test/locations/europe-west4/keyRings/signer/cryptoKeys/sealing"
      attest_audience = "signer-runner-identity"
      project_number  = "123456789012"
    })
    error_message = "setup_values are not common.sh's names"
  }
}

run "amd_sev_prod" {
  command = plan
  variables {
    hardware = "amd-sev"
  }
  expect_failures = [var.hardware]
}

run "amd_sev" {
  command   = apply
  state_key = "amd_sev"
  variables {
    hardware   = "amd-sev"
    prod_chain = false
  }
  assert {
    condition = (google_compute_instance.signer.machine_type == "n2d-highcpu-2"
      && google_compute_instance.signer.min_cpu_platform == "AMD Milan"
      && google_compute_instance.signer.confidential_instance_config[0].confidential_instance_type == "SEV"
    && google_compute_instance.signer.scheduling[0].on_host_maintenance == "MIGRATE")
    error_message = "amd-sev is not n2d-highcpu-2, AMD Milan, SEV, MIGRATE"
  }
  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.attestation.attribute_condition, "assertion.hwmodel == 'GCP_AMD_SEV'") && output.gcp_hwmodels == ["GCP_AMD_SEV"]
    error_message = "amd-sev does not pin GCP_AMD_SEV"
  }
}

run "private" {
  command   = apply
  state_key = "private"
  variables {
    network_entry       = "private"
    operator_ip         = null
    entry_source_ranges = ["10.20.0.0/24"]
    entry_source_tags   = ["signer-gateway"]
    enable_cloud_nat    = true
    private_ip          = "10.10.0.5"
  }
  assert {
    condition     = length(google_compute_address.signer) == 0 && length(google_compute_instance.signer.network_interface[0].access_config) == 0
    error_message = "a private VM has an external address"
  }
  assert {
    condition     = google_compute_firewall.entry[0].source_ranges == toset(["10.20.0.0/24"]) && google_compute_firewall.entry[0].source_tags == toset(["signer-gateway"])
    error_message = "ingress is not from entry_source_ranges and entry_source_tags"
  }
  assert {
    condition     = length(google_compute_router_nat.nat) == 1 && google_compute_router_nat.nat[0].source_subnetwork_ip_ranges_to_nat == "LIST_OF_SUBNETWORKS"
    error_message = "no Cloud NAT for the signer's subnet"
  }
  assert {
    condition     = output.address == "tcp:10.10.0.5:7100" && length(google_compute_firewall.egress_deny) == 1
    error_message = "the private address is not the output, or egress is not limited"
  }
}

run "private_no_sources" {
  command = plan
  variables {
    network_entry = "private"
    operator_ip   = null
  }
  expect_failures = [var.entry_source_ranges]
}

run "public_with_sources" {
  command = plan
  variables {
    entry_source_tags = ["signer-gateway"]
  }
  expect_failures = [var.entry_source_ranges]
}

run "operator_ip_rfc1918" {
  command = plan
  variables {
    operator_ip = "192.168.1.10"
  }
  expect_failures = [var.operator_ip]
}

run "operator_ip_loopback" {
  command = plan
  variables {
    operator_ip = "127.0.0.1"
  }
  expect_failures = [var.operator_ip]
}

run "operator_ip_zero" {
  command = plan
  variables {
    operator_ip = "0.0.0.0"
  }
  expect_failures = [var.operator_ip]
}

run "operator_ip_172" {
  command = plan
  variables {
    operator_ip = "172.20.0.1"
  }
  expect_failures = [var.operator_ip]
}

run "operator_ip_missing" {
  command = plan
  variables {
    operator_ip = null
  }
  expect_failures = [var.operator_ip]
}

run "prev_digest" {
  command = plan
  variables {
    image_digest      = "$(d 2)"
    prev_image_digest = "$(d 1)"
  }
  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.attestation.attribute_condition, "assertion.submods.container.image_digest in ['$(d 1)', '$(d 2)']")
    error_message = "the condition does not take the previous and the new digest"
  }
  assert {
    condition     = google_compute_instance.signer.metadata["tee-image-reference"] == "europe-west4-docker.pkg.dev/signer-test/signer/runner@$(d 2)"
    error_message = "the VM does not run the new digest"
  }
}

run "prev_digest_same" {
  command = plan
  variables {
    prev_image_digest = "$(d 1)"
  }
  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.attestation.attribute_condition, "assertion.submods.container.image_digest == '$(d 1)'")
    error_message = "a previous digest equal to the new one is not one digest"
  }
}

run "long_self_link" {
  command = plan
  variables {
    project_id = "signer-test-project-abcdefghij"
    vm_name    = "signer-node-with-a-very-long-name-that-goes-over-the-wif-limit"
  }
  expect_failures = [var.vm_name]
}

run "side_by_side" {
  command   = apply
  state_key = "side_by_side"
  variables {
    shared_network = true
    enable_apis    = false
    vm_name        = "signer-node-2"
    address_name   = "signer-node-2-ip"
    kms_key        = "sealing-2"
    wif_pool       = "signer-pool-2"
    wif_provider   = "signer-attestation-2"
  }
  assert {
    condition = (length(google_compute_network.signer) == 0 && length(google_compute_subnetwork.signer) == 0
      && length(google_compute_firewall.entry) == 0 && length(google_compute_firewall.egress_allow) == 0
      && length(google_artifact_registry_repository.signer) == 0 && length(google_kms_key_ring.signer) == 0
      && length(google_service_account.workload) == 0 && length(google_project_iam_member.workload_user) == 0
      && length(google_artifact_registry_repository_iam_member.workload_reader) == 0
    && length(google_project_service.apis) == 0)
    error_message = "a second signer makes a shared resource"
  }
  assert {
    condition = (google_kms_crypto_key.sealing.name == "sealing-2"
      && google_kms_crypto_key.sealing.key_ring == "projects/signer-test/locations/europe-west4/keyRings/signer"
      && google_iam_workload_identity_pool.signer.workload_identity_pool_id == "signer-pool-2"
      && google_kms_crypto_key_iam_member.wif_encrypter_decrypter.member == "$PS/signer-pool-2/*"
      && google_compute_address.signer[0].name == "signer-node-2-ip"
    && google_compute_instance.signer.name == "signer-node-2")
    error_message = "a second signer does not make its own key, pool, address and VM"
  }
  assert {
    condition     = google_compute_instance.signer.network_interface[0].subnetwork == "projects/signer-test/regions/europe-west4/subnetworks/signer-subnet" && google_compute_instance.signer.service_account[0].email == "$SA"
    error_message = "a second signer does not use the shared subnet and account"
  }
  assert {
    condition     = output.wif_provider == "//iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools/signer-pool-2/providers/signer-attestation-2" && output.kms_key == "projects/signer-test/locations/europe-west4/keyRings/signer/cryptoKeys/sealing-2"
    error_message = "a second signer's setup values"
  }
}

run "own_rules" {
  command   = plan
  state_key = "own_rules"
  variables {
    shared_network        = true
    create_subnet         = true
    create_firewall_rules = true
    subnet_name           = "signer-subnet-2"
    subnet_range          = "10.10.1.0/24"
    net_tag               = "signer-node-2"
    fw_rule               = "signer-2-allow-7100"
    fw_egress_allow       = "signer-2-egress-allow"
    fw_egress_deny        = "signer-2-egress-deny"
    vm_name               = "signer-node-2"
    address_name          = "signer-node-2-ip"
    kms_key               = "sealing-2"
    wif_pool              = "signer-pool-2"
    wif_provider          = "signer-attestation-2"
  }
  assert {
    condition = (length(google_compute_network.signer) == 0 && google_compute_subnetwork.signer[0].network == "projects/signer-test/global/networks/signer-net"
      && google_compute_firewall.entry[0].target_tags == toset(["signer-node-2"])
    && google_compute_firewall.egress_deny[0].name == "signer-2-egress-deny")
    error_message = "a second signer's own subnet and rules are not in the shared VPC"
  }
}

run "locked_bucket" {
  command   = apply
  state_key = "locked_bucket"
  variables {
    mark_bucket           = "signer-marks"
    create_mark_bucket    = true
    mark_min_lock_days    = 30
    mark_retention_locked = true
  }
  assert {
    condition = (length(google_storage_bucket.marks) == 0 && length(google_storage_bucket.marks_locked) == 1
      && google_storage_bucket.marks_locked[0].uniform_bucket_level_access
      && google_storage_bucket.marks_locked[0].versioning[0].enabled == false
      && google_storage_bucket.marks_locked[0].retention_policy[0].is_locked
    && google_storage_bucket.marks_locked[0].retention_policy[0].retention_period == tostring(30 * 86400))
    error_message = "the locked bucket lacks uniform access, has versioning, or its retention is not 30 locked days"
  }
  assert {
    condition = (toset([for b in google_storage_bucket_iam_member.wif_marks : b.role]) == toset(["roles/storage.objectCreator", "roles/storage.objectViewer", "roles/storage.legacyBucketReader"])
      && alltrue([for b in google_storage_bucket_iam_member.wif_marks : b.member == "$PS/signer-pool/*" && b.bucket == "signer-marks"]))
    error_message = "the bucket's roles are not the principal set's three"
  }
  assert {
    condition     = alltrue([for m in [google_project_iam_member.workload_user[0], google_project_iam_member.workload_log_writer[0]] : !startswith(m.role, "roles/storage.") && !startswith(m.role, "roles/cloudkms.")])
    error_message = "the workload account has a bucket or key role"
  }
}

run "bind_only_bucket" {
  command = plan
  variables {
    mark_bucket = "signer-marks"
  }
  assert {
    condition     = length(google_storage_bucket.marks) == 0 && length(google_storage_bucket.marks_locked) == 0 && length(google_storage_bucket_iam_member.wif_marks) == 3
    error_message = "mark_bucket alone does not bind only"
  }
}

run "bucket_min_days_missing" {
  command = plan
  variables {
    mark_bucket        = "signer-marks"
    create_mark_bucket = true
  }
  expect_failures = [var.mark_min_lock_days]
}

run "bucket_retention_short" {
  command = plan
  variables {
    mark_bucket         = "signer-marks"
    create_mark_bucket  = true
    mark_min_lock_days  = 30
    mark_retention_days = 7
  }
  expect_failures = [var.mark_retention_days]
}
EOF

if [ ! -d "$dir/.terraform/providers" ]; then
  if [ ${#plug[@]} -gt 0 ]; then
    tf init -backend=false -input=false -no-color -plugin-dir=/plugins >/dev/null
  else
    tf init -backend=false -input=false -no-color >/dev/null
  fi
fi
tf test -no-color
echo "gcp-tf-test: all cases as expected"
