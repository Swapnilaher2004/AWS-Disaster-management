#!/usr/bin/env bash
# --------------------------------------------------
# ShopEase application tests.
#
#   bash tests/application/orders-test.sh
#   BASE_URL=http://localhost:3000 bash tests/application/orders-test.sh
#   bash tests/application/orders-test.sh --dr
#
# Exercises every route the application exposes, against
# whichever instance of it you point at: a local container, the
# primary load balancer, or the DR one.
#
# With no BASE_URL it reads the load balancer name out of the
# Terraform state, so the common case needs no arguments.
#
# Note that a few tests are conditional on whether the region
# can accept writes. A DR region serving from an unpromoted
# replica is read-only, and the correct behaviour there is HTTP
# 503 on a write, not a success. The tests check for that
# rather than skipping it, because "refuses writes cleanly" is
# a requirement, not an absence of one.
# --------------------------------------------------

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

TARGET=primary
VERBOSE=false

while [ $# -gt 0 ]; do
  case "$1" in
    --dr) TARGET=dr; shift ;;
    --local) TARGET=local; shift ;;
    -v|--verbose) VERBOSE=true; shift ;;
    -h|--help) sed -n '3,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

command -v curl >/dev/null 2>&1 || { echo "curl not found." >&2; exit 1; }

tf_out() { terraform -chdir="$1" output -raw "$2" 2>/dev/null || echo ""; }

if [ -z "${BASE_URL:-}" ]; then
  case "$TARGET" in
    local) BASE_URL="http://localhost:3000" ;;
    dr)    BASE_URL="http://$(tf_out "$REPO_ROOT/terraform/environments/dr" dr_alb_dns_name)" ;;
    *)     BASE_URL="http://$(tf_out "$REPO_ROOT/terraform/environments/primary" alb_dns_name)" ;;
  esac
fi

BASE_URL="${BASE_URL%/}"

if [ "$BASE_URL" = "http://" ] || [ -z "$BASE_URL" ]; then
  echo "ERROR: could not work out what to test." >&2
  echo "       Set BASE_URL, for example:" >&2
  echo "         BASE_URL=http://localhost:3000 bash tests/application/orders-test.sh" >&2
  exit 1
fi

PASS=0
FAIL=0
SKIP=0

ok()   { printf '  \033[32mPASS\033[0m %s\n' "$1"; PASS=$((PASS + 1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAIL=$((FAIL + 1)); }
nope() { printf '  \033[33mSKIP\033[0m %s\n' "$1"; SKIP=$((SKIP + 1)); }
info() { printf '       %s\n' "$1"; }
heading() { printf '\n\033[1m%s\033[0m\n' "$1"; }

body_of() { curl -s --max-time 15 "$@" 2>/dev/null || echo ""; }
code_of() { curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$@" 2>/dev/null || echo "000"; }

expect_code() {
  local want="$1" label="$2"; shift 2
  local got
  got="$(code_of "$@")"
  if [ "$got" = "$want" ]; then
    ok "$label (HTTP $got)"
  else
    bad "$label: expected HTTP $want, got $got"
  fi
}

expect_json_has() {
  local key="$1" label="$2"; shift 2
  local body
  body="$(body_of "$@")"
  if printf '%s' "$body" | grep -q "\"$key\""; then
    ok "$label"
    [ "$VERBOSE" = true ] && info "$(printf '%s' "$body" | head -c 200)"
  else
    bad "$label: no \"$key\" in the response"
    info "$(printf '%s' "$body" | head -c 200)"
  fi
}

json_value() {
  printf '%s' "$1" | grep -o "\"$2\":[[:space:]]*\"\{0,1\}[^,}\"]*" | head -1 \
    | sed 's/.*:[[:space:]]*"\{0,1\}//'
}

echo "========================================================"
echo " ShopEase application tests"
echo "========================================================"
echo " Target  $BASE_URL"

# --------------------------------------------------
heading "1. Health endpoints"
# --------------------------------------------------

# Liveness must answer 200 whenever the process is running, even
# with the database down. That split is deliberate: if liveness
# depended on MySQL, one database hiccup would make every target
# unhealthy at once and the Auto Scaling group would replace a
# fleet that was working fine.
expect_code 200 "GET /health is always 200 while the process runs" "$BASE_URL/health"

LIVE_BODY="$(body_of "$BASE_URL/health")"
if printf '%s' "$LIVE_BODY" | grep -q '"status"'; then
  ok "Liveness reports a status field"
else
  bad "Liveness response has no status field"
fi

READY_CODE="$(code_of "$BASE_URL/health/ready")"
case "$READY_CODE" in
  200)
    ok "GET /health/ready is 200, so the database is reachable"
    DB_UP=true
    ;;
  503)
    nope "GET /health/ready is 503: the database is unreachable"
    info "Readiness is allowed to fail. It takes the instance out of the"
    info "load balancer without the Auto Scaling group terminating it."
    DB_UP=false
    ;;
  *)
    bad "GET /health/ready returned HTTP $READY_CODE, expected 200 or 503"
    DB_UP=false
    ;;
esac

# --------------------------------------------------
heading "2. Instance and region information"
# --------------------------------------------------

INFO_BODY="$(body_of "$BASE_URL/api/info")"

for field in region instanceId availabilityZone acceptsWrites; do
  if printf '%s' "$INFO_BODY" | grep -q "\"$field\""; then
    ok "/api/info reports $field"
  else
    bad "/api/info is missing $field"
  fi
done

REGION="$(json_value "$INFO_BODY" region)"
ACCEPTS_WRITES="$(json_value "$INFO_BODY" acceptsWrites)"
INSTANCE="$(json_value "$INFO_BODY" instanceId)"

info "region=${REGION:-unknown} instance=${INSTANCE:-unknown} acceptsWrites=${ACCEPTS_WRITES:-unknown}"

if [ "${INSTANCE:-}" = "local" ] || [ -z "${INSTANCE:-}" ]; then
  info "No instance id, so this is running outside EC2. That is expected locally."
fi

# --------------------------------------------------
heading "3. Static content"
# --------------------------------------------------

expect_code 200 "GET / serves the status page" "$BASE_URL/"

ROOT_BODY="$(body_of "$BASE_URL/")"
if printf '%s' "$ROOT_BODY" | grep -qi 'shopease'; then
  ok "The status page mentions ShopEase"
else
  bad "The status page does not look like the expected page"
fi

expect_code 404 "An unknown path returns 404, not a stack trace" "$BASE_URL/does-not-exist"

NOT_FOUND="$(body_of "$BASE_URL/does-not-exist")"
if printf '%s' "$NOT_FOUND" | grep -qiE 'at [A-Za-z]+ \(|node_modules|/app/'; then
  bad "The 404 response leaks a stack trace or internal paths"
  info "$(printf '%s' "$NOT_FOUND" | head -c 200)"
else
  ok "The 404 response leaks no internals"
fi

# --------------------------------------------------
heading "4. Reading orders"
# --------------------------------------------------

if [ "$DB_UP" != true ]; then
  nope "Order tests need a reachable database"
else
  expect_json_has orders "GET /api/orders returns a list" "$BASE_URL/api/orders"
  expect_json_has count "GET /api/orders reports a count" "$BASE_URL/api/orders"

  # The limit is clamped rather than trusted. An unclamped limit
  # is how one query takes the database down.
  LIMITED="$(body_of "$BASE_URL/api/orders?limit=2")"
  COUNT="$(json_value "$LIMITED" count)"
  if [ -n "$COUNT" ] && [ "${COUNT:-99}" -le 2 ] 2>/dev/null; then
    ok "?limit=2 returns at most 2 orders (got ${COUNT})"
  else
    bad "?limit=2 returned ${COUNT:-unknown} orders"
  fi

  HUGE="$(body_of "$BASE_URL/api/orders?limit=99999")"
  HUGE_LIMIT="$(json_value "$HUGE" limit)"
  if [ -n "$HUGE_LIMIT" ] && [ "${HUGE_LIMIT:-0}" -le 200 ] 2>/dev/null; then
    ok "An absurd limit is clamped to ${HUGE_LIMIT}"
  else
    bad "limit=99999 was not clamped (reported ${HUGE_LIMIT:-unknown})"
  fi

  JUNK="$(body_of "$BASE_URL/api/orders?limit=abc")"
  if printf '%s' "$JUNK" | grep -q '"orders"'; then
    ok "A non-numeric limit falls back to the default instead of erroring"
  else
    bad "A non-numeric limit broke the endpoint"
  fi

  expect_json_has totalOrders "GET /api/orders/stats returns totals" "$BASE_URL/api/orders/stats"
  expect_json_has highestOrderId "GET /api/orders/stats reports the highest id" "$BASE_URL/api/orders/stats"

  # /stats has to be matched before /:id, or "stats" is parsed as
  # an order id and the route 400s. Worth asserting, because the
  # bug only appears if the route order is changed.
  STATS_CODE="$(code_of "$BASE_URL/api/orders/stats")"
  if [ "$STATS_CODE" = "200" ]; then
    ok "/api/orders/stats is matched before /api/orders/:id"
  else
    bad "/api/orders/stats returned HTTP $STATS_CODE, so :id is matching first"
  fi

  expect_code 400 "A non-numeric order id is rejected" "$BASE_URL/api/orders/not-a-number"
  expect_code 404 "An order id that does not exist returns 404" "$BASE_URL/api/orders/999999999"
fi

# --------------------------------------------------
heading "5. Writing orders"
# --------------------------------------------------

CREATED_ID=""

if [ "$DB_UP" != true ]; then
  nope "Write tests need a reachable database"
elif [ "$ACCEPTS_WRITES" = "false" ]; then
  # This is the interesting case, not a gap in coverage.
  WRITE_CODE="$(code_of -X POST -H 'Content-Type: application/json' \
    --data '{"customerName":"readonly-probe","product":"probe","quantity":1}' \
    "$BASE_URL/api/orders")"

  if [ "$WRITE_CODE" = "503" ]; then
    ok "A read-only region refuses writes with HTTP 503"
    info "That is the correct answer from a standby replica. It becomes"
    info "writable when a failover promotes it."
  else
    bad "A read-only region returned HTTP $WRITE_CODE on a write, expected 503"
  fi
else
  MARKER="app-test-$(date -u +%H%M%S)-$$"

  CREATE_BODY="$(body_of -X POST -H 'Content-Type: application/json' \
    --data "{\"customerName\":\"$MARKER\",\"product\":\"integration-test-item\",\"quantity\":2}" \
    "$BASE_URL/api/orders")"

  CREATED_ID="$(json_value "$CREATE_BODY" id)"

  if [ -n "$CREATED_ID" ]; then
    ok "POST /api/orders created order $CREATED_ID"
  else
    bad "POST /api/orders did not return an id"
    info "$(printf '%s' "$CREATE_BODY" | head -c 300)"
  fi

  if [ -n "$CREATED_ID" ]; then
    FETCHED="$(body_of "$BASE_URL/api/orders/$CREATED_ID")"

    if printf '%s' "$FETCHED" | grep -q "$MARKER"; then
      ok "GET /api/orders/$CREATED_ID returns the row that was written"
    else
      bad "The order could not be read back"
    fi

    if [ "$(json_value "$FETCHED" quantity)" = "2" ]; then
      ok "The quantity round-tripped unchanged"
    else
      bad "The quantity changed in storage"
    fi
  fi

fi

# --------------------------------------------------
heading "6. Input validation"
# --------------------------------------------------

if [ "$DB_UP" != true ] || [ "$ACCEPTS_WRITES" = "false" ]; then
  nope "Validation tests need a region that accepts writes"
  info "Every one of these posts an order, so a read-only region"
  info "answers 503 before validation is ever reached."
else
  # Validation. Each of these must be refused, and refused with
  # 400 rather than a 500 from the database driver.

  expect_code 400 "An empty body is rejected" \
    -X POST -H 'Content-Type: application/json' --data '{}' "$BASE_URL/api/orders"

  expect_code 400 "A missing customerName is rejected" \
    -X POST -H 'Content-Type: application/json' \
    --data '{"product":"x","quantity":1}' "$BASE_URL/api/orders"

  expect_code 400 "A blank customerName is rejected" \
    -X POST -H 'Content-Type: application/json' \
    --data '{"customerName":"   ","product":"x","quantity":1}' "$BASE_URL/api/orders"

  expect_code 400 "A zero quantity is rejected" \
    -X POST -H 'Content-Type: application/json' \
    --data '{"customerName":"a","product":"x","quantity":0}' "$BASE_URL/api/orders"

  expect_code 400 "A negative quantity is rejected" \
    -X POST -H 'Content-Type: application/json' \
    --data '{"customerName":"a","product":"x","quantity":-3}' "$BASE_URL/api/orders"

  expect_code 400 "A fractional quantity is rejected" \
    -X POST -H 'Content-Type: application/json' \
    --data '{"customerName":"a","product":"x","quantity":1.5}' "$BASE_URL/api/orders"

  expect_code 400 "An over-long customerName is rejected" \
    -X POST -H 'Content-Type: application/json' \
    --data "{\"customerName\":\"$(head -c 200 /dev/zero | tr '\0' 'a')\",\"product\":\"x\",\"quantity\":1}" \
    "$BASE_URL/api/orders"

  # A quoting bug in the SQL layer would show up here. The
  # parameterised insert should store this string verbatim.
  QUOTE_BODY="$(body_of -X POST -H 'Content-Type: application/json' \
    --data '{"customerName":"O'"'"'Brien; DROP TABLE orders;--","product":"quote test","quantity":1}' \
    "$BASE_URL/api/orders")"

  QUOTE_ID="$(json_value "$QUOTE_BODY" id)"

  if [ -n "$QUOTE_ID" ]; then
    ok "A name containing a quote and a semicolon is stored safely"

    STILL_THERE="$(code_of "$BASE_URL/api/orders?limit=1")"
    if [ "$STILL_THERE" = "200" ]; then
      ok "The orders table still exists afterwards"
    else
      bad "The orders table is no longer queryable"
    fi

    curl -s -o /dev/null --max-time 10 -X DELETE "$BASE_URL/api/orders/$QUOTE_ID" >/dev/null 2>&1 || true
  else
    bad "A name containing a quote was rejected or failed"
    info "$(printf '%s' "$QUOTE_BODY" | head -c 200)"
  fi

  # Malformed JSON should be a 400 from the body parser, not a
  # 500 from an unhandled exception.
  MALFORMED="$(code_of -X POST -H 'Content-Type: application/json' \
    --data '{"customerName": broken' "$BASE_URL/api/orders")"

  if [ "$MALFORMED" = "400" ]; then
    ok "Malformed JSON returns 400"
  else
    bad "Malformed JSON returned HTTP $MALFORMED, expected 400"
  fi
fi

# --------------------------------------------------
heading "7. Shared uploads on EFS"
# --------------------------------------------------

UPLOADS_CODE="$(code_of "$BASE_URL/api/uploads")"

case "$UPLOADS_CODE" in
  200)
    ok "GET /api/uploads lists the shared directory"

    UPLOAD_NAME="app-test-$(date -u +%H%M%S)-$$.txt"
    UP_BODY="$(body_of -X POST -H 'Content-Type: application/json' \
      --data "{\"filename\":\"$UPLOAD_NAME\",\"content\":\"written by orders-test.sh\"}" \
      "$BASE_URL/api/uploads")"

    if printf '%s' "$UP_BODY" | grep -q "$UPLOAD_NAME"; then
      ok "POST /api/uploads wrote $UPLOAD_NAME"

      LISTED="$(body_of "$BASE_URL/api/uploads")"
      if printf '%s' "$LISTED" | grep -q "$UPLOAD_NAME"; then
        ok "The new file appears in the listing"
        info "Any instance in the fleet sees this file, because the directory"
        info "is on EFS rather than on an instance's own disk. That is what"
        info "makes the web tier interchangeable."
      else
        bad "The new file is not in the listing"
      fi

      DEL="$(code_of -X DELETE "$BASE_URL/api/uploads/$UPLOAD_NAME")"
      if [ "$DEL" = "200" ] || [ "$DEL" = "204" ]; then
        ok "The test file was removed"
      else
        bad "Could not remove the test file (HTTP $DEL)"
      fi
    else
      bad "POST /api/uploads did not write the file"
      info "$(printf '%s' "$UP_BODY" | head -c 200)"
    fi

    # Path traversal. The uploads directory is shared across the
    # whole fleet, so an escape from it is worth testing for.
    for attempt in '../escape.txt' '..%2Fescape.txt' '/etc/passwd' 'sub/dir.txt'; do
      CODE="$(code_of -X POST -H 'Content-Type: application/json' \
        --data "{\"filename\":\"$attempt\",\"content\":\"x\"}" \
        "$BASE_URL/api/uploads")"
      if [ "$CODE" = "400" ]; then
        ok "A filename of '$attempt' is rejected"
      else
        bad "A filename of '$attempt' returned HTTP $CODE, expected 400"
      fi
    done
    ;;
  503)
    nope "GET /api/uploads is 503: the shared directory is not mounted"
    info "Expected when running locally without EFS. On an instance it means"
    info "the mount failed; check /etc/fstab and the EFS security group."
    ;;
  *)
    bad "GET /api/uploads returned HTTP $UPLOADS_CODE"
    ;;
esac

# --------------------------------------------------
heading "8. Cleanup"
# --------------------------------------------------

if [ -n "$CREATED_ID" ]; then
  DEL_CODE="$(code_of -X DELETE "$BASE_URL/api/orders/$CREATED_ID")"
  if [ "$DEL_CODE" = "200" ] || [ "$DEL_CODE" = "204" ]; then
    ok "Test order $CREATED_ID deleted"
  else
    bad "Could not delete test order $CREATED_ID (HTTP $DEL_CODE)"
  fi

  expect_code 404 "The deleted order is really gone" "$BASE_URL/api/orders/$CREATED_ID"
else
  nope "No order to clean up"
fi

# Anything with an app-test marker that earlier failures left
# behind, so a failed run does not pollute the next one.
LEFTOVER="$(body_of "$BASE_URL/api/orders?limit=200" | tr '{' '\n' | grep 'app-test-' \
  | grep -o '"id":[0-9]*' | cut -d: -f2 || true)"

if [ -n "$LEFTOVER" ]; then
  N=0
  for id in $LEFTOVER; do
    code_of -X DELETE "$BASE_URL/api/orders/$id" >/dev/null 2>&1
    N=$((N + 1))
  done
  info "Removed $N leftover test order(s) from an earlier run"
fi

# --------------------------------------------------
echo
echo "========================================================"
printf ' %s passed   %s skipped   %s failed\n' "$PASS" "$SKIP" "$FAIL"
echo "========================================================"

if [ "$FAIL" -eq 0 ]; then
  echo " Every route behaves as specified."
  if [ "$SKIP" -gt 0 ]; then
    echo " $SKIP test(s) were skipped. Check the SKIP lines: a skip"
    echo " because the database is unreachable is a real problem"
    echo " wearing a quiet colour."
  fi
  exit 0
else
  echo " Fix the failures above."
  exit 1
fi
