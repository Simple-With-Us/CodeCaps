#!/usr/bin/env bash
# public-beta-outcome.sh - What each check-public-beta exit code actually means.
#
# check-public-beta (scripts/ios-fleet/asc-api.mjs) is the read-only verdict on
# the EXTERNAL path: Apple's externalBuildState for the exact build, and the
# build's assignment to an external group, read from the group's own builds
# list.  It exists because the internal-path verdict (ensure-tf-ready, see
# tf-ready-outcome.sh) cannot establish external approval or failure: its rc=5
# is "read and zero" on internal testers, and on 2026-12-14 the post-sync
# recheck reported rc=5 for two CodeCaps builds (202612132052, 202612140919)
# that were in fact IN_BETA_TESTING and assigned to Public Beta.
#
#   0  approved + public-assigned: externalBuildState is IN_BETA_TESTING and
#      the build is a member of at least one external group whose public
#      link is enabled.  External testers can install it through the link,
#      which is how this app's policy reaches them.
#   2  a usage error or an App Store Connect API error: the question itself
#      was refused, so there is no verdict.
#   3  external pending: the build exists but Beta App Review has not
#      approved it (processing, waiting for review, in review, ready for
#      submission).  Not a failure; it may still resolve.
#   4  the target build is absent from App Store Connect.  The verdict JSON
#      names the newest build that IS present and its external state; an
#      older approved build is not the target's verdict.
#   5  approved but unassigned: IN_BETA_TESTING, but the build is in no
#      external group, so no external tester can install it.  (Same numeral
#      as ensure-tf-ready's "read and zero", on the path this app's policy
#      actually uses.)
#   6  the verdict could not be read (beta detail, group list, or a group's
#      builds list failed after the build was found).  Unverified, not zero.
#   7  external testing blocked: a terminal external state (rejected,
#      expired, processing exception, missing export compliance).  Waiting
#      does not resolve these.
#   8  approved + assigned, but invite-only: IN_BETA_TESTING and a member of
#      an external group, but no assigned group has its public link enabled
#      (an invite-only group, or Public Beta with the link disabled).
#      Invited testers can install it; the public path reaches nobody.
#      Assignment and public-link readiness are separate verdicts because
#      neither "public-ready" nor "unassigned" is true of this state.
#
# APPLY WHEN: reading a post-sync recheck line.  The public verdict is the
# verdict of record for an app whose TestFlight policy is the external group;
# the internal rc that the same recheck logs is a separate fact about a path
# that app may not use at all.

# public_beta_summary_label <rc>
#
# One short line for GITHUB_OUTPUT / the job summary (not the full annotation).
public_beta_summary_label() {
  local rc="${1:-}"
  case "$rc" in
    0)
      printf '%s' "Public Beta: approved and assigned; external testers can install"
      ;;
    3)
      printf '%s' "Public Beta: external approval pending"
      ;;
    4)
      printf '%s' "Public Beta: target build not in App Store Connect"
      ;;
    5)
      printf '%s' "Public Beta: approved but assigned to no external group"
      ;;
    6)
      printf '%s' "Public Beta: verdict unreadable"
      ;;
    7)
      printf '%s' "Public Beta: external testing blocked (terminal state)"
      ;;
    8)
      printf '%s' "Public Beta: approved and assigned invite-only; no assigned group has its public link enabled"
      ;;
    2)
      printf '%s' "Public Beta: App Store Connect API or usage error"
      ;;
    *)
      printf '%s' "Public Beta: unknown verdict (rc=${rc})"
      ;;
  esac
}

# public_beta_outcome_annotation <rc> <bundle-id> <build-number>
#
# The one-line GitHub Actions warning for one exit code.  It has to stand on
# its own in the run summary, where nobody sees the surrounding log lines.
# rc 0 and 3 get no annotation: approval is the expected end state, and
# pending right after a sync is a normal transient, named in the summary.
public_beta_outcome_annotation() {
  local rc="${1:-}" bundle="${2:-}" build="${3:-}"
  case "$rc" in
    4)
      printf '%s' "check-public-beta rc=4 for ${bundle} build ${build}: the target build is not in App Store Connect.  The verdict JSON names the newest build that is present and its external state; an older approved build is not this build's verdict."
      ;;
    5)
      printf '%s' "check-public-beta rc=5 for ${bundle} build ${build}: Apple approved the build for external testing (IN_BETA_TESTING), but it is assigned to no external group, so no external tester can install it.  Assign it to the external group in App Store Connect > TestFlight > External Testing."
      ;;
    6)
      printf '%s' "check-public-beta rc=6 for ${bundle} build ${build}: the external verdict could not be read (beta detail, group list, or group builds failed after the build was found), so external installability is UNVERIFIED.  Re-run the post-sync recheck."
      ;;
    7)
      printf '%s' "check-public-beta rc=7 for ${bundle} build ${build}: external testing is blocked by a terminal externalBuildState (rejected, expired, processing exception, or missing export compliance -- the exact state is on the check-public-beta line in the log).  Waiting does not resolve it."
      ;;
    2)
      printf '%s' "check-public-beta rc=2 for ${bundle} build ${build}: App Store Connect refused the query (usage or API error), so there is no external verdict for this build."
      ;;
    8)
      printf '%s' "check-public-beta rc=8 for ${bundle} build ${build}: Apple approved the build for external testing (IN_BETA_TESTING) and it is assigned to an external group, but no assigned group has its public link enabled, so the public path reaches nobody (invited testers can still install it).  Enable the public link on the group in App Store Connect > TestFlight > External Testing, or accept invite-only distribution as the policy."
      ;;
    *)
      printf '%s' "check-public-beta rc=${rc} for ${bundle} build ${build}: unknown external verdict; see the check-public-beta lines in the log."
      ;;
  esac
}
