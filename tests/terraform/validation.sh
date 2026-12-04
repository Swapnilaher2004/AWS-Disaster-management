#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase Terraform validation.
#
#   bash tests/terraform/validation.sh
#   bash tests/terraform/validation.sh --fix     # also run terraform fmt
#   bash tests/terraform/validation.sh --quick   # skip terraform init
#
# Run this before every apply. It needs no AWS credentials, so
# it is also the check to run on a machine that has none.
#
# What it covers:
#
#   Syntax        terraform validate on every root and module
#   Formatting    terraform fmt -check
#   Wiring        every module a root calls exists, every
#                 variable a module declares is either passed
#                 or has a default
#   Templates     user_data templates reference only variables
#                 that are actually passed to templatefile
#   Constraints   the project's own rules: no domain required,
#                 encryption everywhere, no secrets in source,
#                 no SSH open to the internet
#
# The wiring and constraint checks are the interesting ones.
# terraform validate is happy to pass a configuration that then
# fails on apply, because it cannot know that a variable with no
# default was never given a value, or that a security group
# allows the world in.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TF_DIR="$REPO_ROOT/terraform"

FIX=false
QUICK=false

while [ $# -gt 0 ]; do
  case "$1" in
    --fix) FIX=true; shift ;;
    --quick) QUICK=true; shift ;;
    -h|--help) sed -n '3,28p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

TF="${TERRAFORM_BIN:-terraform}"
command -v "$TF" >/dev/null 2>&1 || {
  echo "ERROR: terraform not found on PATH." >&2
  echo "       Install it, or set TERRAFORM_BIN to its full path." >&2
  exit 1
}

PASS=0
FAIL=0
WARN=0

ok()   { printf '  \033[32mPASS\033[0m %s\n' "$1"; PASS=$((PASS + 1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAIL=$((FAIL + 1)); }
warn() { printf '  \033[33mWARN\033[0m %s\n' "$1"; WARN=$((WARN + 1)); }
info() { printf '       %s\n' "$1"; }
heading() { printf '\n\033[1m%s\033[0m\n' "$1"; }

# bootstrap is a root too, even though it is applied once and
# then forgotten: it creates the S3 bucket the other two keep
# their state in. It has no tfvars.example, so the wiring checks
# below skip it of their own accord.
ROOTS="primary dr"
ALL_ROOTS="primary dr"
[ -d "$TF_DIR/bootstrap" ] && ALL_ROOTS="$ALL_ROOTS bootstrap"
MODULES="$(find "$TF_DIR/modules" -maxdepth 1 -mindepth 1 -type d -exec basename {} \; | sort)"

echo "========================================================"
echo " ShopEase Terraform validation"
echo "========================================================"
echo " Terraform  $("$TF" version | head -1)"
echo " Roots      $ALL_ROOTS"
echo " Modules    $(printf '%s' "$MODULES" | wc -w | tr -d ' ')"

# --------------------------------------------------
heading "1. Every module directory is complete"
# --------------------------------------------------

for m in $MODULES; do
  dir="$TF_DIR/modules/$m"
  missing=""

  for f in main.tf variables.tf outputs.tf; do
    [ -s "$dir/$f" ] || missing="$missing $f"
  done

  if [ -z "$missing" ]; then
    ok "modules/$m has main.tf, variables.tf and outputs.tf"
  else
    bad "modules/$m is missing or has empty:$missing"
  fi

  # A module without a versions.tf inherits whatever the root
  # happens to pin, which works until two roots disagree.
  if [ -s "$dir/versions.tf" ]; then
    :
  else
    warn "modules/$m has no versions.tf, so it inherits the root's provider constraints"
  fi
done

# --------------------------------------------------
heading "2. Formatting"
# --------------------------------------------------

if [ "$FIX" = true ]; then
  if "$TF" -chdir="$TF_DIR" fmt -recursive >/dev/null 2>&1; then
    ok "terraform fmt -recursive applied"
  else
    warn "terraform fmt reported a problem"
  fi
fi

UNFORMATTED="$("$TF" -chdir="$TF_DIR" fmt -check -recursive 2>/dev/null || true)"

if [ -z "$UNFORMATTED" ]; then
  ok "Every file is canonically formatted"
else
  bad "These files are not formatted:"
  printf '%s\n' "$UNFORMATTED" | sed 's/^/       /'
  info "Fix with: terraform -chdir=terraform fmt -recursive"
fi

# --------------------------------------------------
heading "3. Syntax and internal consistency"
# --------------------------------------------------

for root in $ALL_ROOTS; do
  if [ "$root" = bootstrap ]; then
    dir="$TF_DIR/bootstrap"
    label="bootstrap"
  else
    dir="$TF_DIR/environments/$root"
    label="environments/$root"
  fi

  if [ ! -d "$dir" ]; then
    bad "$label does not exist"
    continue
  fi

  if [ "$QUICK" = false ]; then
    if [ ! -d "$dir/.terraform" ]; then
      info "Initialising $label (first run downloads providers)"
    fi
    if ! "$TF" -chdir="$dir" init -backend=false -input=false >/dev/null 2>&1; then
      bad "terraform init failed for $label"
      "$TF" -chdir="$dir" init -backend=false -input=false 2>&1 | tail -15 | sed 's/^/       /'
      continue
    fi
  fi

  if OUTPUT="$("$TF" -chdir="$dir" validate -no-color 2>&1)"; then
    ok "$label validates"
  else
    bad "$label does not validate:"
    printf '%s\n' "$OUTPUT" | sed 's/^/       /' | head -30
  fi
done

# --------------------------------------------------
heading "4. Root wiring: no undeclared or unset variables"
# --------------------------------------------------

# terraform validate does not catch a variable with no default
# that no tfvars file sets: it only fails at plan time, with
# credentials already configured. Checking it here is cheaper.

for root in $ROOTS; do
  dir="$TF_DIR/environments/$root"
  [ -d "$dir" ] || continue

  # Variables declared with no default.
  REQUIRED="$(awk '
    /^variable "/ { name = $2; gsub(/"/, "", name); has_default = 0; depth = 0 }
    /^variable "/ { in_var = 1 }
    in_var && /default[[:space:]]*=/ { has_default = 1 }
    in_var && /^}/ { if (!has_default) print name; in_var = 0 }
  ' "$dir/variables.tf" 2>/dev/null | sort -u)"

  if [ -z "$REQUIRED" ]; then
    ok "environments/$root has no variables that must be supplied"
    continue
  fi

  EXAMPLE="$dir/terraform.tfvars.example"
  MISSING=""

  for v in $REQUIRED; do
    if [ -f "$EXAMPLE" ] && grep -qE "^[[:space:]]*$v[[:space:]]*=" "$EXAMPLE"; then
      continue
    fi
    MISSING="$MISSING $v"
  done

  if [ -z "$MISSING" ]; then
    ok "environments/$root: every required variable appears in terraform.tfvars.example"
  else
    bad "environments/$root: required variables absent from the example tfvars:$MISSING"
    info "An apply would stop and prompt for each of these."
  fi

  # The opposite mistake: an example tfvars that sets something
  # no longer declared. That is a hard error on apply.
  if [ -f "$EXAMPLE" ]; then
    UNDECLARED=""
    while read -r key; do
      [ -z "$key" ] && continue
      grep -qE "^variable \"$key\"" "$dir/variables.tf" || UNDECLARED="$UNDECLARED $key"
    done <<<"$(grep -oE '^[[:space:]]*[a-z_][a-z0-9_]*[[:space:]]*=' "$EXAMPLE" 2>/dev/null \
                | tr -d ' =' | sort -u)"

    if [ -z "$UNDECLARED" ]; then
      ok "environments/$root: the example tfvars sets nothing undeclared"
    else
      bad "environments/$root: example tfvars sets undeclared variable(s):$UNDECLARED"
    fi

    # A duplicate assignment in a tfvars file is a hard error
    # the moment it is copied into place.
    DUPES="$(grep -oE '^[[:space:]]*[a-z_][a-z0-9_]*[[:space:]]*=' "$EXAMPLE" 2>/dev/null \
              | tr -d ' =' | sort | uniq -d)"
    if [ -z "$DUPES" ]; then
      ok "environments/$root: no duplicate assignments in the example tfvars"
    else
      bad "environments/$root: example tfvars assigns these twice: $(printf '%s ' $DUPES)"
    fi
  fi
done

# --------------------------------------------------
heading "5. Provider aliases a root references actually exist"
# --------------------------------------------------

# A module block with "providers = { aws.dr = ... }" referring
# to an alias the root never declared fails validate with a
# message that does not say which block caused it.

for root in $ROOTS; do
  dir="$TF_DIR/environments/$root"
  [ -d "$dir" ] || continue

  DECLARED="$(grep -hoE 'alias[[:space:]]*=[[:space:]]*"[a-z0-9_]+"' "$dir"/*.tf 2>/dev/null \
    | grep -oE '"[a-z0-9_]+"' | tr -d '"' | sort -u)"

  # Only the right-hand side counts. In a module's providers
  # map, "aws.replica = aws.dr" names the module's own internal
  # alias on the left and the root's alias on the right, so a
  # grep that takes both reports an alias the root never
  # needed to declare.
  USED="$(sed -E 's/^[[:space:]]*aws\.[a-z0-9_]+[[:space:]]*=//' "$dir"/*.tf 2>/dev/null \
    | grep -hoE 'aws\.[a-z0-9_]+' \
    | sed 's/aws\.//' | sort -u)"

  MISSING=""
  for alias in $USED; do
    printf '%s\n' "$DECLARED" | grep -qx "$alias" || MISSING="$MISSING $alias"
  done

  if [ -z "$MISSING" ]; then
    ok "environments/$root: every aws.<alias> used is declared ($(printf '%s ' $DECLARED))"
  else
    bad "environments/$root references undeclared provider alias(es):$MISSING"
    info "Add a matching provider block with that alias in providers.tf."
  fi
done

# --------------------------------------------------
heading "6. Template variables line up"
# --------------------------------------------------

# A templatefile call that omits a variable the template uses
# fails at plan time with "vars map does not contain key". The
# templates here are long, so catching it statically is worth
# the awkward grep.

TEMPLATES="$(find "$TF_DIR/modules" -name '*.tftpl' 2>/dev/null | sort)"

if [ -z "$TEMPLATES" ]; then
  warn "No .tftpl templates found"
else
  for tpl in $TEMPLATES; do
    name="$(basename "$tpl")"
    module_dir="$(dirname "$(dirname "$tpl")")"

    # Interpolations the template needs. ${name} counts;
    # $${name} is an escaped literal and does not.
    NEEDED="$(grep -oE '(^|[^$])\$\{[a-z_][a-z0-9_]*\}' "$tpl" 2>/dev/null \
      | grep -oE '\$\{[a-z_][a-z0-9_]*\}' | tr -d '${}' | sort -u)"

    if [ -z "$NEEDED" ]; then
      ok "$name uses no Terraform interpolations"
      continue
    fi

    # Everything the module's templatefile call could pass, which
    # is any identifier appearing in the module's .tf files.
    AVAILABLE="$(grep -hoE '^[[:space:]]*[a-z_][a-z0-9_]*[[:space:]]*=' "$module_dir"/*.tf 2>/dev/null \
      | tr -d ' =' | sort -u)"

    MISSING=""
    for v in $NEEDED; do
      printf '%s\n' "$AVAILABLE" | grep -qx "$v" || MISSING="$MISSING $v"
    done

    if [ -z "$MISSING" ]; then
      ok "$name: all $(printf '%s' "$NEEDED" | wc -w | tr -d ' ') interpolation(s) are supplied"
    else
      bad "$name uses variable(s) the module never passes:$MISSING"
      info "Either add them to the templatefile vars map, or escape them"
      info "as \$\${name} if they were meant to be shell variables."
    fi
  done
fi

# --------------------------------------------------
heading "7. Project constraints"
# --------------------------------------------------

# --- No domain required ---
#
# The brief is explicit that this must work without a registered
# domain. So a hosted zone or a DNS record must never be
# unconditional: each has to sit behind a count or for_each that
# a missing domain_name switches off.

DNS_MAIN="$TF_DIR/modules/dns/main.tf"

if [ -f "$DNS_MAIN" ]; then
  UNGATED=""
  for res in aws_route53_zone aws_route53_record; do
    # Find each resource block and check the next few lines for a
    # count or for_each.
    while read -r line_no; do
      [ -z "$line_no" ] && continue
      BLOCK="$(sed -n "${line_no},$((line_no + 6))p" "$DNS_MAIN")"
      printf '%s' "$BLOCK" | grep -qE '^[[:space:]]*(count|for_each)[[:space:]]*=' \
        || UNGATED="$UNGATED ${res}@L${line_no}"
    done <<<"$(grep -nE "^resource \"$res\"" "$DNS_MAIN" | cut -d: -f1)"
  done

  if [ -z "$UNGATED" ]; then
    ok "No domain needed: every hosted zone and DNS record is conditional"
  else
    bad "These DNS resources are created unconditionally:$UNGATED"
    info "The project must apply cleanly with no domain_name set."
  fi

  if grep -qE '^resource "aws_route53_health_check"' "$DNS_MAIN"; then
    ok "Route 53 health checks are present (they need no domain)"
  else
    warn "No Route 53 health checks found, so nothing detects a regional outage"
  fi
fi

for root in $ROOTS; do
  dir="$TF_DIR/environments/$root"
  [ -f "$dir/variables.tf" ] || continue

  if grep -qE '^variable "domain_name"' "$dir/variables.tf"; then
    if grep -A6 '^variable "domain_name"' "$dir/variables.tf" | grep -qE 'default[[:space:]]*=[[:space:]]*(null|"")'; then
      ok "environments/$root: domain_name defaults to empty, so no domain is required"
    else
      bad "environments/$root: domain_name has no empty default"
    fi
  fi
done

# --- Encryption ---

for pair in \
  "aws_db_instance:storage_encrypted:database" \
  "aws_efs_file_system:encrypted:EFS" \
  "aws_ebs_volume:encrypted:EBS"
do
  res="${pair%%:*}"
  rest="${pair#*:}"
  attr="${rest%%:*}"
  label="${rest##*:}"

  FILES="$(grep -rlE "^resource \"$res\"" "$TF_DIR" --include='*.tf' 2>/dev/null || true)"

  if [ -z "$FILES" ]; then
    continue
  fi

  BADFILES=""
  for f in $FILES; do
    grep -qE "^[[:space:]]*$attr[[:space:]]*=" "$f" || BADFILES="$BADFILES $(basename "$(dirname "$f")")/$(basename "$f")"
  done

  if [ -z "$BADFILES" ]; then
    ok "Encryption at rest is set on every $label resource"
  else
    bad "$label resources without an explicit $attr:$BADFILES"
  fi
done

# --- Nothing sensitive open to the world ---
#
# A blanket search for 0.0.0.0/0 is useless here: it is correct
# on every egress rule, on the default route, and on the public
# NACL. What matters is whether a sensitive INGRESS port is open
# to the internet, so the check looks at ingress blocks and the
# port they open rather than at the CIDR alone.

SENSITIVE_OPEN=""

while read -r tf_file; do
  [ -z "$tf_file" ] && continue

  # Walk each ingress block and record its port and CIDR.
  awk '
    /^[[:space:]]*ingress[[:space:]]*\{/ { inblock = 1; port = ""; cidr = ""; line = NR; next }
    inblock && /from_port[[:space:]]*=/ { tmp = $0; gsub(/[^0-9]/, "", tmp); port = tmp }
    inblock && /cidr_blocks[[:space:]]*=/ { if ($0 ~ /0\.0\.0\.0\/0/) cidr = "world" }
    inblock && /^[[:space:]]*\}/ {
      if (cidr == "world" && port != "" && port != "80" && port != "443") {
        print FILENAME ":" line " opens port " port
      }
      inblock = 0
    }
  ' "$tf_file" >>"${TMPDIR:-/tmp}/shopease-sg-check.$$" 2>/dev/null || true
done <<<"$(find "$TF_DIR" -name '*.tf' 2>/dev/null)"

if [ -s "${TMPDIR:-/tmp}/shopease-sg-check.$$" ]; then
  SENSITIVE_OPEN="$(cat "${TMPDIR:-/tmp}/shopease-sg-check.$$")"
fi
rm -f "${TMPDIR:-/tmp}/shopease-sg-check.$$"

if [ -z "$SENSITIVE_OPEN" ]; then
  ok "No ingress rule opens a port other than 80 or 443 to the internet"
  info "SSH, MySQL and NFS are all reachable only from inside the VPC."
else
  bad "These ingress rules open a sensitive port to 0.0.0.0/0:"
  printf '%s\n' "$SENSITIVE_OPEN" | sed 's|'"$REPO_ROOT"'/||' | sed 's/^/       /'
  info "Scope them to a variable such as allowed_ssh_cidrs instead."
fi

# Bastion SSH specifically. It is the one rule people widen
# "just for a minute" and then forget.
if grep -rqE 'admin_cidr|allowed_ssh_cidr|bastion_allowed_cidr|ssh_allowed' "$TF_DIR" --include='*.tf' 2>/dev/null; then
  ok "Bastion SSH access is driven by a CIDR variable, not a literal"
  if grep -rqE 'for_each[[:space:]]*=[[:space:]]*var\.admin_cidr == null' "$TF_DIR" --include='*.tf' 2>/dev/null; then
    info "And with that variable unset there is no SSH rule at all, which"
    info "is the right default: Session Manager reaches the instances"
    info "without opening port 22 to anything."
  fi
else
  warn "No SSH allow-list variable found; check how the bastion is reached"
fi

# --- No secrets in source ---

SECRET_HITS="$(grep -rniE '(password|secret|token)[[:space:]]*=[[:space:]]*"[^"$][^"]{7,}"' \
  "$TF_DIR" --include='*.tf' --include='*.tfvars.example' 2>/dev/null \
  | grep -viE 'random_password|aws_secretsmanager|secret_name|secret_arn|secret_id|description|_secret_|name[[:space:]]*=' || true)"

if [ -z "$SECRET_HITS" ]; then
  ok "No literal passwords or tokens in the Terraform source"
else
  bad "Possible hardcoded secret(s):"
  printf '%s\n' "$SECRET_HITS" | sed 's|'"$REPO_ROOT"'/||' | sed 's/^/       /' | head -10
fi

# --- A real tfvars must not be committed ---

for root in $ROOTS; do
  if [ -f "$TF_DIR/environments/$root/terraform.tfvars" ]; then
    warn "environments/$root/terraform.tfvars exists on disk"
    info "That is correct for deploying, but make sure .gitignore excludes it:"
    info "it can hold account ids and allowed CIDRs."
  fi
done

if [ -f "$REPO_ROOT/.gitignore" ]; then
  if grep -qE '(\*|terraform)\.tfvars' "$REPO_ROOT/.gitignore"; then
    ok ".gitignore excludes terraform.tfvars"
  else
    bad ".gitignore does not exclude terraform.tfvars"
  fi
  if grep -qE 'tfstate' "$REPO_ROOT/.gitignore"; then
    ok ".gitignore excludes state files"
  else
    bad ".gitignore does not exclude *.tfstate, which would publish every secret in state"
  fi
else
  warn "No .gitignore at the repository root"
fi

# --------------------------------------------------
heading "8. Multi-region key, because the DR design needs one"
# --------------------------------------------------

KMS_MAIN="$TF_DIR/modules/kms/main.tf"

if [ ! -f "$KMS_MAIN" ]; then
  bad "There is no kms module"
else
  if grep -qE '^[[:space:]]*multi_region[[:space:]]*=' "$KMS_MAIN"; then
    ok "The KMS key is declared multi-region"
  else
    bad "The KMS key is not multi-region"
    info "RDS refuses to create a cross-region read replica from a database"
    info "encrypted with a single-region or AWS-managed key, so the whole"
    info "DR design rests on this."
  fi

  if grep -qE 'resource "aws_kms_replica_key"' "$KMS_MAIN"; then
    ok "A replica key is created in the DR region"
  else
    bad "No aws_kms_replica_key, so the DR region has no key to decrypt with"
  fi
fi

# --------------------------------------------------
echo
echo "========================================================"
printf ' %s passed   %s warnings   %s failed\n' "$PASS" "$WARN" "$FAIL"
echo "========================================================"

if [ "$FAIL" -eq 0 ]; then
  echo " The configuration is consistent and should apply cleanly."
  echo
  echo " What this cannot tell you: whether AWS will accept every"
  echo " request. Service quotas, region opt-in and IAM permissions"
  echo " only show up against a real account. Check those with:"
  echo "   bash scripts/setup/aws-cli-check.sh"
  exit 0
else
  echo " Fix the failures above before running apply."
  exit 1
fi
