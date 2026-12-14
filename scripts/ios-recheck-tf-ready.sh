#!/usr/bin/env bash
# Post-sync TestFlight recheck for hosted ios-ship.yml (OPS-1052).
#
# Two reads run after standing-tester sync, and they answer different
# questions:
#
#   1. ensure-tf-ready (asc-api.mjs) re-runs the same subcommand the ship
#      script already ran (export-compliance PATCH when still unanswered,
#      optional What to Test notes, then readiness poll).  Those writes are
#      idempotent on a build that already shipped; the pass also re-reads the
#      internal tester count.  Its rc is a fact about the INTERNAL path.
#
#   2. check-public-beta (asc-api.mjs) is the read-only verdict on the
#      EXTERNAL path: externalBuildState for this exact build, and the
#      build's assignment to an external group, read from the group's own
#      builds list.  That is the question this recheck exists to answer for
#      an app whose TestFlight policy is the external group (CodeCaps iOS:
#      owner, 2026-11-24), and it is the verdict of record below: the
#      summary line, the annotation, and the tf_ready_* outputs all carry
#      the public verdict.  The internal rc stays in the log as its own
#      fact (tf_ready_internal_rc), never as the headline: on 2026-12-14
#      the internal rc was 5 -- "read and zero" on internal testers -- for
#      two builds that were IN_BETA_TESTING and assigned to Public Beta,
#      which the internal count cannot establish or refute.
set -euo pipefail

APP_KEY="${1:-codecaps}"
BUILD_NUM="${2:-}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FLEET_DIR="${ROOT}/scripts/ios-fleet"
APPS_JSON="${FLEET_DIR}/apps.json"

if [[ -z "$BUILD_NUM" ]]; then
  echo "usage: $0 <app-key> <12-digit-build>" >&2
  exit 2
fi

[[ "$BUILD_NUM" =~ ^[1-9][0-9]{11}$ ]] || {
  echo "::error::recheck-tf-ready for ${APP_KEY}: build '${BUILD_NUM}' is not a 12-digit merge-stamp build" >&2
  exit 1
}

[[ -f "$APPS_JSON" ]] || { echo "missing ${APPS_JSON}" >&2; exit 2; }

BUNDLE_ID=""
MARKETING=""
APPLE_ID=""
_APP_META_LINE=0
while IFS= read -r line; do
  case "$_APP_META_LINE" in
    0) BUNDLE_ID="$line" ;;
    1) MARKETING="$line" ;;
    2) APPLE_ID="$line" ;;
  esac
  _APP_META_LINE=$((_APP_META_LINE + 1))
done < <(python3 - "$APP_KEY" "$APPS_JSON" <<'PY'
import json, sys
app_key, path = sys.argv[1], sys.argv[2]
root = json.load(open(path, encoding="utf-8"))
app = (root.get("apps") or {}).get(app_key) or {}
marketing = app.get("fixedMarketingVersion") or app.get("marketingVersionDefault") or ""
print(app.get("bundleId") or "")
print(marketing)
print(app.get("appleId", ""))
PY
)
[[ -n "$BUNDLE_ID" && -n "$MARKETING" ]] || { echo "apps.json entry for ${APP_KEY} is incomplete" >&2; exit 2; }

# shellcheck source=scripts/ios-fleet/tf-ready-outcome.sh
source "${FLEET_DIR}/tf-ready-outcome.sh"
# shellcheck source=scripts/ios-fleet/public-beta-outcome.sh
source "${FLEET_DIR}/public-beta-outcome.sh"

LOG_DIR="${TMPDIR:-/tmp}/ios-tf-recheck-${APP_KEY}-$$"
mkdir -p "$LOG_DIR"

set +e
if [[ -n "$APPLE_ID" ]]; then
  node "${FLEET_DIR}/asc-api.mjs" ensure-tf-ready "$BUNDLE_ID" "$BUILD_NUM" "$MARKETING" "$APPLE_ID" \
    >"${LOG_DIR}/ensure-tf-ready.json" 2>"${LOG_DIR}/ensure-tf-ready.err"
else
  node "${FLEET_DIR}/asc-api.mjs" ensure-tf-ready "$BUNDLE_ID" "$BUILD_NUM" "$MARKETING" \
    >"${LOG_DIR}/ensure-tf-ready.json" 2>"${LOG_DIR}/ensure-tf-ready.err"
fi
rc=$?
set -e

if [[ -s "${LOG_DIR}/ensure-tf-ready.err" ]]; then
  while IFS= read -r line; do
    [[ -n "$line" ]] && echo "tf-ready (post-sync): ${line}"
  done <"${LOG_DIR}/ensure-tf-ready.err"
fi

# The external verdict, read after the sync it has to judge.  One pass, no
# writes: a build still in Beta App Review reads as pending (rc=3), which is
# a state, not a failure of this recheck.
set +e
if [[ -n "$APPLE_ID" ]]; then
  node "${FLEET_DIR}/asc-api.mjs" check-public-beta "$BUNDLE_ID" "$BUILD_NUM" "$MARKETING" "$APPLE_ID" \
    >"${LOG_DIR}/check-public-beta.json" 2>"${LOG_DIR}/check-public-beta.err"
else
  node "${FLEET_DIR}/asc-api.mjs" check-public-beta "$BUNDLE_ID" "$BUILD_NUM" "$MARKETING" \
    >"${LOG_DIR}/check-public-beta.json" 2>"${LOG_DIR}/check-public-beta.err"
fi
public_rc=$?
set -e

if [[ -s "${LOG_DIR}/check-public-beta.err" ]]; then
  while IFS= read -r line; do
    [[ -n "$line" ]] && echo "public-beta (post-sync): ${line}"
  done <"${LOG_DIR}/check-public-beta.err"
fi

# The verdict JSON's two headline fields, for the outputs.  An unparseable or
# missing file (the client died before printing) leaves both empty, and the
# rc above still carries the outcome class.
PUBLIC_OUTCOME=""
PUBLIC_STATE=""
if [[ -s "${LOG_DIR}/check-public-beta.json" ]]; then
  _PB_LINE=0
  while IFS= read -r line; do
    case "$_PB_LINE" in
      0) PUBLIC_OUTCOME="$line" ;;
      1) PUBLIC_STATE="$line" ;;
    esac
    _PB_LINE=$((_PB_LINE + 1))
  done < <(python3 - "${LOG_DIR}/check-public-beta.json" <<'PY'
import json, sys
try:
    verdict = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    verdict = {}
print(verdict.get("outcome") or "")
print(verdict.get("externalBuildState") or "")
PY
)
fi

summary="$(public_beta_summary_label "$public_rc")"
echo "post-sync readiness for ${APP_KEY} (${BUNDLE_ID} build ${BUILD_NUM}): rc=${public_rc} — ${summary}"
echo "post-sync internal path for ${APP_KEY}: ensure-tf-ready rc=${rc} — $(tf_ready_rc_summary_label "$rc")"

if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
  case "$public_rc" in
    0|3)
      ;;
    *)
      echo "::warning::Post-sync $(public_beta_outcome_annotation "$public_rc" "$BUNDLE_ID" "$BUILD_NUM")"
      ;;
  esac
fi

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "tf_ready_rc=${public_rc}"
    echo "tf_ready_summary=${summary}"
    echo "tf_ready_bundle=${BUNDLE_ID}"
    echo "tf_ready_build=${BUILD_NUM}"
    echo "tf_ready_internal_rc=${rc}"
    echo "public_beta_rc=${public_rc}"
    echo "public_beta_outcome=${PUBLIC_OUTCOME}"
    echo "public_beta_state=${PUBLIC_STATE}"
  } >>"$GITHUB_OUTPUT"
fi

exit 0
