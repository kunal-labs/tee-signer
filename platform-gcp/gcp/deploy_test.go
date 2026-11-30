package gcp

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// Who can plant a GCP data key: whoever may
// encrypt with the KMS key. platform-gcp/deploy/deploy.sh grants that role
// (cryptoKeyEncrypterDecrypter) on the key to the WIF principal set alone,
// the pool whose provider takes only attestation tokens of the pinned
// image. No step grants a KMS role, owner or editor to anything else; the
// service account the VM runs as gets none. This test reads the script and
// checks that. Bindings made outside the script (an admin who grants itself
// the role, roles inherited from the project or the organization) are not
// visible here or to the runner. A holder of the role can decrypt the
// sealing key and the state copy's keys (the AADs are public): GCP stays
// outside the admin-proof goal. The runner only stops a holder of encrypt
// alone from planting a sealing key (dataKey, planting_test.go).
func TestDeployGrantsKeyUseToThePrincipalSetOnly(t *testing.T) {
	dir := filepath.Join("..", "deploy")
	script, err := os.ReadFile(filepath.Join(dir, "deploy.sh"))
	if err != nil {
		t.Fatal(err)
	}
	// One command per line: join the lines a backslash continues.
	cmds := strings.Split(strings.ReplaceAll(string(script), "\\\n", " "), "\n")
	role := regexp.MustCompile(`--role=(\S+)`)
	member := regexp.MustCompile(`--member=("[^"]*"|\S+)`)
	kmsGrants := 0
	for _, c := range cmds {
		if !strings.Contains(c, "add-iam-policy-binding") {
			continue
		}
		r, m := role.FindStringSubmatch(c), member.FindStringSubmatch(c)
		if r == nil || m == nil {
			t.Fatalf("binding without --role or --member: %s", strings.TrimSpace(c))
		}
		switch granted := r[1]; {
		case strings.HasPrefix(granted, "roles/cloudkms."):
			if !strings.Contains(c, "gcloud kms keys add-iam-policy-binding \"$KMS_KEY\"") || m[1] != `"$WIF_PRINCIPAL_SET"` ||
				granted != "roles/cloudkms.cryptoKeyEncrypterDecrypter" {
				t.Errorf("a KMS role to something other than the WIF principal set on the key: %s", strings.TrimSpace(c))
			}
			kmsGrants++
		case granted == "roles/owner" || granted == "roles/editor" || strings.Contains(granted, "serviceAccountTokenCreator") ||
			strings.Contains(granted, "workloadIdentityUser"):
			t.Errorf("a role that reaches the key some other way: %s", strings.TrimSpace(c))
		}
	}
	if kmsGrants == 0 {
		t.Fatal("deploy.sh grants the key to no one: the script changed, check this test")
	}
	common, err := os.ReadFile(filepath.Join(dir, "common.sh"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(common), `WIF_PRINCIPAL_SET="principalSet://iam.googleapis.com/$WIF_POOL_RESOURCE/*"`) {
		t.Fatal("WIF_PRINCIPAL_SET is no longer the pool's principal set")
	}
}

// tfResource is one resource block of a Terraform file.
type tfResource struct{ typ, name, body string }

// tfResources returns the top-level resource blocks of src. The bodies are
// cut by brace depth; the file's strings hold only balanced braces
// ("${...}"), which the test checks by requiring depth 0 at the end.
func tfResources(t *testing.T, src string) []tfResource {
	t.Helper()
	head := regexp.MustCompile(`(?m)^resource "([a-z0-9_]+)" "([a-z0-9_]+)" \{`)
	var out []tfResource
	for _, m := range head.FindAllStringSubmatchIndex(src, -1) {
		depth, i := 0, m[1]-1
		for ; i < len(src); i++ {
			if src[i] == '{' {
				depth++
			} else if src[i] == '}' {
				depth--
				if depth == 0 {
					break
				}
			}
		}
		if depth != 0 {
			t.Fatalf("resource %s.%s: unbalanced braces", src[m[2]:m[3]], src[m[4]:m[5]])
		}
		out = append(out, tfResource{typ: src[m[2]:m[3]], name: src[m[4]:m[5]], body: src[m[1]:i]})
	}
	return out
}

// The Terraform form of the deploy (platform-gcp/deploy/main.tf) keeps the
// rule of TestDeployGrantsKeyUseToThePrincipalSetOnly: the KMS key and the
// mark bucket grant their roles to the WIF principal set alone, the
// workload service account gets only its three roles, nothing grants
// owner, editor, token creation or workload identity use, and no binding
// is authoritative (*_iam_policy, *_iam_binding), which would drop
// bindings made outside this file without a trace in the plan's resources.
func TestTerraformGrantsKeyUseToThePrincipalSetOnly(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "deploy", "main.tf"))
	if err != nil {
		t.Fatal(err)
	}
	src := string(raw)
	if !strings.Contains(src, `wif_principal_set = "principalSet://iam.googleapis.com/${local.wif_pool_resource}/*"`) ||
		!strings.Contains(src, `wif_pool_resource     = "projects/${var.project_number}/locations/global/workloadIdentityPools/${var.wif_pool}"`) {
		t.Fatal("local.wif_principal_set is no longer the pool's principal set")
	}
	roleLit := regexp.MustCompile(`(?m)^\s*role\s*=\s*"([^"]+)"`)
	roleEach := regexp.MustCompile(`(?m)^\s*role\s*=\s*each\.value\s*$`)
	member := regexp.MustCompile(`(?m)^\s*(member|members)\s*=\s*(.+)$`)
	quoted := regexp.MustCompile(`"(roles/[^"]+)"`)
	saRoles := map[string]bool{
		"roles/artifactregistry.reader":            true,
		"roles/confidentialcomputing.workloadUser": true,
		"roles/logging.logWriter":                  true,
	}
	iamType := regexp.MustCompile(`_iam_(member|binding|policy|audit_config)$`)
	kmsGrants, bucketGrants := 0, 0
	for _, r := range tfResources(t, src) {
		if !iamType.MatchString(r.typ) {
			continue
		}
		where := r.typ + "." + r.name
		if !strings.HasSuffix(r.typ, "_iam_member") {
			t.Errorf("%s: only additive *_iam_member bindings, never *_iam_policy or *_iam_binding", where)
			continue
		}
		var roles []string
		if m := roleLit.FindStringSubmatch(r.body); m != nil {
			roles = []string{m[1]}
		} else if roleEach.MatchString(r.body) {
			// for_each over a literal list of roles.
			fe := regexp.MustCompile(`(?m)^\s*for_each\s*=.*$`).FindString(r.body)
			for _, q := range quoted.FindAllStringSubmatch(fe, -1) {
				roles = append(roles, q[1])
			}
		}
		mm := member.FindStringSubmatch(r.body)
		if len(roles) == 0 || mm == nil {
			t.Fatalf("%s: binding without a literal role or member", where)
		}
		mem := strings.TrimSpace(mm[2])
		toPrincipalSet := mem == "local.wif_principal_set"
		toAccount := strings.Contains(mem, "serviceAccount:") || strings.Contains(mem, "sa_email") ||
			strings.Contains(mem, "google_service_account")
		for _, role := range roles {
			switch {
			case role == "roles/owner" || role == "roles/editor" || strings.Contains(role, "serviceAccountTokenCreator") ||
				strings.Contains(role, "workloadIdentityUser"):
				t.Errorf("%s: %s reaches the key some other way", where, role)
			case strings.HasPrefix(r.typ, "google_kms_") || strings.HasPrefix(role, "roles/cloudkms."):
				if r.typ != "google_kms_crypto_key_iam_member" || role != "roles/cloudkms.cryptoKeyEncrypterDecrypter" || !toPrincipalSet {
					t.Errorf("%s: %s for %s; the key's only role is cryptoKeyEncrypterDecrypter for the principal set", where, role, mem)
				}
				kmsGrants++
			case strings.HasPrefix(r.typ, "google_storage_bucket_") || strings.HasPrefix(role, "roles/storage."):
				if r.typ != "google_storage_bucket_iam_member" || !toPrincipalSet {
					t.Errorf("%s: %s for %s; the bucket grants to the principal set only", where, role, mem)
				}
				bucketGrants++
			case toAccount:
				if !saRoles[role] {
					t.Errorf("%s: %s for the workload service account, which takes only %v", where, role, saRoles)
				}
			default:
				t.Errorf("%s: %s for %s, a binding this test does not know", where, role, mem)
			}
		}
	}
	if kmsGrants == 0 || bucketGrants == 0 {
		t.Fatalf("main.tf grants the key %d and the bucket %d roles: the file changed, check this test", kmsGrants, bucketGrants)
	}
}
