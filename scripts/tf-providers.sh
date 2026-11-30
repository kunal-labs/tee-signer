#!/usr/bin/env bash
# The Terraform providers in a folder for TF_PLUGIN_DIR of
# scripts/tf-validate.sh, scripts/aws-tf-test.sh and scripts/gcp-tf-test.sh,
# so CI can cache them by version and skip the download.
#
#   scripts/tf-providers.sh latest [NAME]   prints the newest version of
#                                           hashicorp/NAME (default aws) on
#                                           the registry, the one terraform
#                                           init picks (main.tf pins none)
#   scripts/tf-providers.sh DIR [SPEC...]   terraform init of a module that
#                                           needs those providers, in the
#                                           pinned Terraform image; DIR gets
#                                           its providers folder
#
# SPEC is NAME=VERSION, NAME (its latest version), or a bare VERSION, which
# means aws=VERSION. No SPEC: aws at its latest. NAME is aws, google or time:
#   scripts/tf-providers.sh build/tf-plugins 6.20.0                      # AWS
#   scripts/tf-providers.sh build/tf-plugins-gcp google=8.12.0 time=0.14.2
#
# No AWS or GCP account is used.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

latest() { # latest NAME
  curl -fsS "https://registry.terraform.io/v1/providers/hashicorp/$1" |
    python3 -I -c 'import json,sys; print(json.load(sys.stdin)["version"])'
}

known() { # known NAME: a provider of this repo's modules
  case "$1" in
    aws | google | time) return 0 ;;
    *) echo "not a provider of this repo's modules: $1 (aws, google or time)" >&2; exit 1 ;;
  esac
}

case "${1:-}" in
  "") echo "usage: $0 latest [NAME] | DIR [NAME=VERSION | NAME | VERSION]..." >&2; exit 2 ;;
  latest)
    known "${2:-aws}"
    latest "${2:-aws}"
    exit 0
    ;;
esac
out="$1"
shift
[ $# -gt 0 ] || set -- aws

req=""
names=""
for spec in "$@"; do
  case "$spec" in
    *=*) name="${spec%%=*}" ver="${spec#*=}" ;;
    [0-9]*) name=aws ver="$spec" ;;
    *) name="$spec" ver="" ;;
  esac
  known "$name"
  [ -n "$ver" ] || ver="$(latest "$name")"
  [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "not a provider version: $ver" >&2; exit 1; }
  req+="    $name = { source = \"hashicorp/$name\", version = \"= $ver\" }"$'\n'
  names+=" hashicorp/$name $ver,"
done

mkdir -p "$BUILD"
work="$(mktemp -d "$BUILD/tf-providers.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cat >"$work/main.tf" <<TF
terraform {
  required_providers {
$req  }
}
TF
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e TF_IN_AUTOMATION=1 \
  -v "$work:/w" -w /w "$TERRAFORM_IMAGE" init -backend=false -input=false -no-color >/dev/null
rm -rf "$out"
mkdir -p "$(dirname "$out")"
mv "$work/.terraform/providers" "$out"
log "tf-providers:${names%,} in $out"
