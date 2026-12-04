#!/usr/bin/env bash
# --------------------------------------------------
# Initialise Terraform, optionally with remote state.
#
#   bash scripts/setup/terraform-init.sh              # local state
#   bash scripts/setup/terraform-init.sh --remote     # S3 backend
#
# Local state is the default so a first deployment needs no
# prior setup. Pass --remote and this script creates the state
# bucket through the bootstrap stack, then rewrites the
# backend.tf files and migrates the existing state into S3.
#
# The bucket uses Terraform 1.10 native S3 locking
# (use_lockfile), so there is no DynamoDB table to create, pay
# for, or forget to clean up.
# --------------------------------------------------

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TERRAFORM_ROOT="$REPO_ROOT/terraform"

PRIMARY_REGION="${PRIMARY_REGION:-ap-south-1}"
PROJECT_NAME="${PROJECT_NAME:-shopease}"
USE_REMOTE=false

for arg in "$@"; do
  case "$arg" in
    --remote) USE_REMOTE=true ;;
    --local) USE_REMOTE=false ;;
    -h|--help)
      sed -n '3,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 1
      ;;
  esac
done

echo "========================================================"
echo " ShopEase Terraform initialisation"
echo "========================================================"

command -v terraform >/dev/null 2>&1 || { echo "terraform not found." >&2; exit 1; }

if [ "$USE_REMOTE" = false ]; then
  echo
  echo "Mode: local state"
  echo

  for dir in bootstrap environments/primary environments/dr; do
    echo "--- terraform init: $dir ---"
    terraform -chdir="$TERRAFORM_ROOT/$dir" init -input=false
  done

  echo
  echo "Done. Local state files live beside each configuration."
  echo "For remote state instead, rerun with: --remote"
  exit 0
fi

# --------------------------------------------------
# Remote state
# --------------------------------------------------

command -v aws >/dev/null 2>&1 || { echo "aws CLI not found, needed for --remote." >&2; exit 1; }

echo
echo "Mode: remote state in S3"
echo

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
STATE_BUCKET="${PROJECT_NAME}-tfstate-${ACCOUNT_ID}-${PRIMARY_REGION}"

echo "State bucket: $STATE_BUCKET"
echo

# --------------------------------------------------
echo "--- Step 1: create the state bucket ---"
# --------------------------------------------------

if aws s3api head-bucket --bucket "$STATE_BUCKET" 2>/dev/null; then
  echo "The bucket already exists, so the bootstrap stack is skipped."
else
  echo "Creating it through the bootstrap stack."
  terraform -chdir="$TERRAFORM_ROOT/bootstrap" init -input=false
  terraform -chdir="$TERRAFORM_ROOT/bootstrap" apply -input=false -auto-approve \
    -var "aws_region=$PRIMARY_REGION" \
    -var "project_name=$PROJECT_NAME"
fi

# --------------------------------------------------
echo
echo "--- Step 2: write the backend configuration ---"
# --------------------------------------------------

write_backend() {
  local dir="$1"
  local key="$2"
  local file="$TERRAFORM_ROOT/$dir/backend.tf"

  # Keep a copy of whatever was there, so --local can be
  # restored by hand if needed.
  [ -f "$file" ] && [ ! -f "$file.local-state.bak" ] && cp "$file" "$file.local-state.bak"

  cat > "$file" <<BACKEND
# --------------------------------------------------
# Terraform state, in S3.
#
# Written by scripts/setup/terraform-init.sh --remote.
# The previous local-state version is kept as
# backend.tf.local-state.bak.
#
# use_lockfile is Terraform 1.10 native S3 locking: state is
# locked with a conditional write in S3 itself, so no DynamoDB
# table is needed.
# --------------------------------------------------

terraform {
  backend "s3" {
    bucket       = "$STATE_BUCKET"
    key          = "$key"
    region       = "$PRIMARY_REGION"
    encrypt      = true
    use_lockfile = true
  }
}
BACKEND

  echo "  wrote $dir/backend.tf  (key: $key)"
}

write_backend "environments/primary" "primary/terraform.tfstate"
write_backend "environments/dr" "dr/terraform.tfstate"

# --------------------------------------------------
echo
echo "--- Step 3: migrate state into S3 ---"
# --------------------------------------------------

for dir in environments/primary environments/dr; do
  echo
  echo "  $dir"

  if [ -f "$TERRAFORM_ROOT/$dir/terraform.tfstate" ]; then
    echo "  Local state found, migrating it."
    terraform -chdir="$TERRAFORM_ROOT/$dir" init -input=false -migrate-state -force-copy
  else
    echo "  No local state, initialising fresh."
    terraform -chdir="$TERRAFORM_ROOT/$dir" init -input=false
  fi
done

echo
echo "========================================================"
echo " Remote state is configured"
echo "========================================================"
echo
echo "Bucket:     s3://$STATE_BUCKET"
echo "Primary:    primary/terraform.tfstate"
echo "DR:         dr/terraform.tfstate"
echo
echo "The bucket is versioned, encrypted, blocks public access"
echo "and denies plain HTTP, so an accidental state overwrite can"
echo "be rolled back to any previous version."
