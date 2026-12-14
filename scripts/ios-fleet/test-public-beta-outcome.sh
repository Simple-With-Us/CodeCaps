#!/usr/bin/env bash
# test-public-beta-outcome.sh - Offline tests for the check-public-beta
# exit-code wording (scripts/ios-fleet/public-beta-outcome.sh) and for the
# client facts the wording rests on (scripts/ios-fleet/asc-api.mjs).
#
# Why this test exists: the post-sync recheck used to report ensure-tf-ready's
# internal-path rc as the readiness verdict.  rc=5 there proves zero INTERNAL
# testers can install a build and establishes nothing about external approval
# or failure -- and on 2026-12-14 it was reported for two CodeCaps builds
# (202612132052, 202612140919) that were IN_BETA_TESTING and assigned to
# Public Beta.  check-public-beta is the external-path reader: its verdict
# rests on externalBuildState for the exact build and on group assignment
# read from the external group's own builds list.  The wording states only
# what each code proves, and the client pins below keep the verdict's
# evidence the external one: if the reader ever starts judging by the
# internal tester count, this test fails and the wording must be rewritten.
#
# Everything here is offline: no network, no credentials, no App Store
# Connect, no xcodebuild.  The verdict cases themselves (pending /
# approved + assigned / target absent / approved + unassigned) are pinned
# against a local fake in test-asc-public-beta.mjs.
#
# Usage: bash scripts/ios-fleet/test-public-beta-outcome.sh
#
# ASCII-only (Apple bash 3.2 safe).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTCOME="${SCRIPT_DIR}/public-beta-outcome.sh"
[[ -f "$OUTCOME" ]] || { echo "missing $OUTCOME"; exit 1; }

# shellcheck source=scripts/ios-fleet/public-beta-outcome.sh
source "$OUTCOME"

PASS=0
FAIL=0
check() {
  # check <label> <expected> <actual>
  if [[ "$2" == "$3" ]]; then
    echo "  ok  : $1 (=$3)"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $1 (expected '$2', got '$3')"
    FAIL=$((FAIL + 1))
  fi
}
contains() {
  # contains <label> <needle> <haystack>
  if [[ "$3" == *"$2"* ]]; then
    echo "  ok  : $1"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $1 (missing '$2')"
    FAIL=$((FAIL + 1))
  fi
}
lacks() {
  # lacks <label> <needle> <haystack>
  if [[ "$3" != *"$2"* ]]; then
    echo "  ok  : $1"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $1 (unexpectedly contains '$2')"
    FAIL=$((FAIL + 1))
  fi
}

echo "== the summary labels name the external verdict =="
check "rc=0 label" "Public Beta: approved and assigned; external testers can install" "$(public_beta_summary_label 0)"
check "rc=3 label" "Public Beta: external approval pending" "$(public_beta_summary_label 3)"
check "rc=4 label" "Public Beta: target build not in App Store Connect" "$(public_beta_summary_label 4)"
check "rc=5 label" "Public Beta: approved but assigned to no external group" "$(public_beta_summary_label 5)"
check "rc=6 label" "Public Beta: verdict unreadable" "$(public_beta_summary_label 6)"
check "rc=7 label" "Public Beta: external testing blocked (terminal state)" "$(public_beta_summary_label 7)"
check "rc=2 label" "Public Beta: App Store Connect API or usage error" "$(public_beta_summary_label 2)"
check "rc=8 label" "Public Beta: approved and assigned invite-only; no assigned group has its public link enabled" "$(public_beta_summary_label 8)"
contains "an unknown code is named unknown" "unknown verdict" "$(public_beta_summary_label 42)"

echo "== the annotations stand on their own and stay on the external path =="
A4="$(public_beta_outcome_annotation 4 com.example.ios 202612150900)"
contains "rc=4 annotation names the code" "rc=4" "$A4"
contains "rc=4 annotation names the build" "202612150900" "$A4"
contains "rc=4 annotation says an older build is not the verdict" "an older approved build is not this build's verdict" "$A4"
A5="$(public_beta_outcome_annotation 5 com.example.ios 202612140919)"
contains "rc=5 annotation names the code" "rc=5" "$A5"
contains "rc=5 annotation says approved" "IN_BETA_TESTING" "$A5"
contains "rc=5 annotation says assigned to no external group" "assigned to no external group" "$A5"
lacks "rc=5 annotation never talks about internal testers" "internal tester" "$A5"
A6="$(public_beta_outcome_annotation 6 com.example.ios 202612140919)"
contains "rc=6 annotation says unverified" "UNVERIFIED" "$A6"
A7="$(public_beta_outcome_annotation 7 com.example.ios 202612140919)"
contains "rc=7 annotation says waiting does not resolve it" "Waiting does not resolve it" "$A7"
A2="$(public_beta_outcome_annotation 2 com.example.ios 202612140919)"
contains "rc=2 annotation says there is no verdict" "no external verdict" "$A2"
A8="$(public_beta_outcome_annotation 8 com.example.ios 202612140919)"
contains "rc=8 annotation names the code" "rc=8" "$A8"
contains "rc=8 annotation says no assigned group has its link enabled" "no assigned group has its public link enabled" "$A8"
contains "rc=8 annotation keeps invited testers installable" "invited testers can still install it" "$A8"
lacks "rc=8 annotation never calls the build unassigned" "assigned to no external group" "$A8"

echo "== the client's verdict really rests on the external evidence =="
ASC_API="${SCRIPT_DIR}/asc-api.mjs"
if [[ -f "$ASC_API" ]]; then
  ASC_TEXT="$(cat "$ASC_API")"
  contains "the client has the check-public-beta subcommand" "check-public-beta" "$ASC_TEXT"
  contains "approval is externalBuildState IN_BETA_TESTING" "externalBuildState === \"IN_BETA_TESTING\"" "$ASC_TEXT"
  contains "membership is read from the group's builds list" "betaGroups/\${g.id}/builds" "$ASC_TEXT"
  contains "the external groups are the non-internal ones" "isInternalGroup === false" "$ASC_TEXT"
else
  echo "  FAIL: missing ${ASC_API}"
  FAIL=$((FAIL + 1))
fi

echo
echo "passed: ${PASS}  failed: ${FAIL}"
[[ $FAIL -eq 0 ]] || exit 1
exit 0
