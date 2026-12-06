#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# Security Harness Regression Suite (SEC-009, SEC-010, SEC-011, SEC-013,
# SEC-030, SEC-031, SEC-032, SEC-050, SEC-051, SEC-052)
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Security Suite - Harness, CI & Secret Guardrails"
SLA_MS=30000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

# ------------------------------------------------------------------------------
# 1. CLI Fail-Closed & Flag Semantics Regression (SEC-030)
# ------------------------------------------------------------------------------
info "1. Verifying Test Runner CLI Fail-Closed Behavior (SEC-030)"

unknown_rc=0
unknown_out=$(env -u CI -u STRICT_TESTS bash "${SCRIPT_DIR}/test_dotfiles.sh" --unknown-flag 2>&1) || unknown_rc=$?
assert_eq 1 "$unknown_rc" "test_dotfiles.sh --unknown-flag exits 1 (not 0)"
assert_contains "Unknown option" "$unknown_out" "test_dotfiles.sh --unknown-flag prints error message"

verbose_t1_rc=0
verbose_t1_out=$(env -u CI -u STRICT_TESTS bash "${SCRIPT_DIR}/test_dotfiles.sh" -v --tier-1 2>&1) || verbose_t1_rc=$?
if [[ "$verbose_t1_rc" -ne 0 ]]; then
  printf "     [Debug] -v --tier-1 output: %s\n" "${verbose_t1_out:0:400}" >&2
fi
assert_eq 0 "$verbose_t1_rc" "test_dotfiles.sh -v --tier-1 exits 0"
assert_contains "Tier 1: Static & Syntax" "$verbose_t1_out" "test_dotfiles.sh -v --tier-1 executes Tier 1 (not 0 tiers)"
assert_contains "PASSED" "$verbose_t1_out" "test_dotfiles.sh -v --tier-1 reports Tier 1 PASSED"

# Verify CI=true strictly fails on skipped tests without relying on host tool absence
ci_skip_rc=0
ci_skip_out=$(
  CI=true bash -c '
    source "$1"
    skip "simulated_optional_check" "simulated missing tool" >/dev/null
    enforce_no_skips_in_ci
    printf "FAILED=%d\n" "$TIER_FAILED"
    [[ "$TIER_FAILED" -gt 0 ]]
  ' _ "${SCRIPT_DIR}/test_helpers.sh" 2>&1
) || ci_skip_rc=$?
assert_eq 0 "$ci_skip_rc" "CI=true enforce_no_skips_in_ci marks skipped suites as failed"
assert_contains "FAILED=1" "$ci_skip_out" "CI=true enforce_no_skips_in_ci increments TIER_FAILED on skip"

# Verify fail-closed get_file_mode behavior
if get_file_mode "${PROJECT_ROOT}/ssh/config" >/dev/null; then
  pass "get_file_mode returns valid octal mode on existing file"
else
  fail "get_file_mode positive check" "failed to inspect existing ssh/config"
fi

if ! get_file_mode "${PROJECT_ROOT}/nonexistent_path_for_security_test" >/dev/null 2>&1; then
  pass "get_file_mode fails closed (non-zero) on nonexistent path"
else
  fail "get_file_mode negative check" "unexpectedly succeeded on nonexistent path"
fi

# ------------------------------------------------------------------------------
# 2. Exit-Code Masking & Tautology Regression Checks (SEC-009, SEC-032, SEC-051)
# ------------------------------------------------------------------------------
info "2. Verifying Zero Exit-Code Masking & Tautology Anti-Patterns (SEC-009/SEC-032/SEC-051)"

for target_script in "test/tier3_integration.sh" "test/tier4_perf.sh"; do
  full_target="${PROJECT_ROOT}/${target_script}"
  mask_hits=$(
    python3 - "$full_target" <<'PY'
import re, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    text = fh.read()
# Detect $( ... || true ) immediately followed by =$? or $?
pattern = re.compile(r'\$\([^)]*\|\|\s*true\s*\)\s*(?:\n\s*[^\n]*\$\?|\s*;\s*[^\n]*\$\?)', re.MULTILINE)
matches = list(pattern.finditer(text))
for m in matches:
    line_no = text.count("\n", 0, m.start()) + 1
    print(f"line {line_no}: {m.group(0).splitlines()[0]}")
PY
  )
  if [[ -z "$mask_hits" ]]; then
    pass "No exit-code masking (\$(... || true) + \$?) in ${target_script}"
  else
    fail "Exit-code masking detected in ${target_script}" "${mask_hits:0:200}"
  fi
done

# Ensure no fail-open stat fallbacks remain in Tier 1 or Tier 3
for stat_script in "test/tier1_static.sh" "test/tier3_integration.sh"; do
  if grep -nE 'stat .*(\|\| *echo *"(600|644|700)")' "${PROJECT_ROOT}/${stat_script}" >/dev/null 2>&1; then
    fail "Fail-open stat fallback detected in ${stat_script}" "remove || echo fallback"
  else
    pass "No fail-open stat fallbacks in ${stat_script}"
  fi
done

# Ensure no $BASHPID tautologies remain in Tier 4 or Tier 5
for pid_script in "test/tier4_perf.sh" "test/tier5_adversarial.sh"; do
  if grep -nE '\$BASHPID' "${PROJECT_ROOT}/${pid_script}" >/dev/null 2>&1; then
    fail "Tautological \$BASHPID check detected in ${pid_script}" "replace with real assertion"
  else
    pass "No \$BASHPID tautology in ${pid_script}"
  fi
done

# ------------------------------------------------------------------------------
# 3. Sandbox Isolation Regression Checks (SEC-010)
# ------------------------------------------------------------------------------
info "3. Verifying True Sandbox Isolation in Tiers 3, 4, and 5 (SEC-010)"

if grep -qE '^create_sandbox_repo\(\)' "${PROJECT_ROOT}/test/test_helpers.sh"; then
  pass "test_helpers.sh defines create_sandbox_repo()"
else
  fail "test_helpers.sh missing create_sandbox_repo()"
fi

for iso_script in "test/tier3_integration.sh" "test/tier4_perf.sh" "test/tier5_adversarial.sh"; do
  iso_path="${PROJECT_ROOT}/${iso_script}"
  if grep -q 'create_sandbox_repo' "$iso_path" && grep -q 'SANDBOX_REPO.*/bootstrap\.sh' "$iso_path"; then
    pass "${iso_script} uses isolated SANDBOX_REPO copy for bootstrap"
  else
    fail "${iso_script} sandbox isolation" "must call create_sandbox_repo and execute \${SANDBOX_REPO}/bootstrap.sh"
  fi

  if grep -qE 'PROJECT_ROOT.*/bootstrap\.sh' "$iso_path"; then
    fail "${iso_script} invokes live PROJECT_ROOT/bootstrap.sh" "must execute SANDBOX_REPO/bootstrap.sh instead"
  else
    pass "${iso_script} never executes live PROJECT_ROOT/bootstrap.sh"
  fi
done

if grep -qE 'tmux .*-S ' "${PROJECT_ROOT}/test/tier3_integration.sh" \
   && ! grep -qE 'tmux .*-L ' "${PROJECT_ROOT}/test/tier3_integration.sh"; then
  pass "tier3_integration.sh isolates tmux socket with -S inside sandbox (no -L)"
else
  fail "tier3_integration.sh tmux isolation" "must use -S inside SANDBOX_HOME and never -L"
fi

for env_script in "test/tier3_integration.sh" "test/tier4_perf.sh"; do
  if grep -qE 'env -u SSH_CONNECTION -u TMUX' "${PROJECT_ROOT}/${env_script}"; then
    pass "${env_script} unsets SSH_CONNECTION and TMUX before bash -i"
  else
    fail "${env_script} bash -i isolation" "must unset SSH_CONNECTION and TMUX"
  fi
done

# ------------------------------------------------------------------------------
# 4. GitHub Actions CI & Repository Governance Hardening (SEC-013/031/050/052)
# ------------------------------------------------------------------------------
info "4. Verifying CI Workflow Pinning, Permissions, and Governance Files"

CI_WORKFLOW="${PROJECT_ROOT}/.github/workflows/ci.yml"
assert_file_exists "$CI_WORKFLOW" ".github/workflows/ci.yml exists"

if grep -qE '^permissions:[[:space:]]*\{\}' "$CI_WORKFLOW"; then
  pass "ci.yml enforces top-level least-privilege 'permissions: {}'"
else
  fail "ci.yml top-level permissions" "missing top-level 'permissions: {}'"
fi

if grep -qE '^[[:space:]]+permissions:' "$CI_WORKFLOW"; then
  pass "ci.yml declares explicit job-level permissions"
else
  fail "ci.yml job-level permissions" "missing explicit job-level permissions block"
fi

checkout_count=$(grep -cE 'uses:[[:space:]]+actions/checkout@' "$CI_WORKFLOW" || true)
persist_count=$(grep -cE 'persist-credentials:[[:space:]]*false' "$CI_WORKFLOW" || true)
if [[ "$checkout_count" -gt 0 && "$checkout_count" -eq "$persist_count" ]]; then
  pass "ci.yml sets persist-credentials: false on all ${checkout_count} checkout step(s)"
else
  fail "ci.yml persist-credentials" "checkout steps (${checkout_count}) != persist-credentials: false (${persist_count})"
fi

if grep -qE '^[[:space:]]+timeout-minutes:[[:space:]]*[0-9]+' "$CI_WORKFLOW"; then
  pass "ci.yml specifies explicit timeout-minutes on jobs"
else
  fail "ci.yml timeout-minutes" "missing explicit timeout-minutes"
fi

unpinned_actions=$(
  grep -rnE '^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+' "${PROJECT_ROOT}/.github/workflows/" \
    | grep -Ev 'uses:[[:space:]]+[^[:space:]@]+@[0-9a-f]{40}([[:space:]]|$|#)' || true
)
if [[ -z "$unpinned_actions" ]]; then
  pass "All GitHub Actions uses: directives are pinned to 40-char commit SHAs"
else
  fail "Unpinned GitHub Actions detected" "${unpinned_actions:0:200}"
fi

DEPENDABOT_FILE="${PROJECT_ROOT}/.github/dependabot.yml"
assert_file_exists "$DEPENDABOT_FILE" ".github/dependabot.yml exists"
if grep -q 'target-branch:' "$DEPENDABOT_FILE" \
   && grep -q 'open-pull-requests-limit:' "$DEPENDABOT_FILE" \
   && grep -q 'cooldown:' "$DEPENDABOT_FILE"; then
  pass "dependabot.yml configures target-branch, open-pull-requests-limit, and cooldown"
else
  fail "dependabot.yml hardening" "missing target-branch, open-pull-requests-limit, or cooldown"
fi

assert_file_exists "${PROJECT_ROOT}/.github/CODEOWNERS" ".github/CODEOWNERS exists"
assert_file_exists "${PROJECT_ROOT}/SECURITY.md" "SECURITY.md exists"
assert_file_exists "${PROJECT_ROOT}/.pre-commit-config.yaml" ".pre-commit-config.yaml exists"

# ------------------------------------------------------------------------------
# 5. Secret & Corporate Internal Domain Regression Guardrail (SEC-011)
# ------------------------------------------------------------------------------
info "5. Scanning All Tracked Repository Files for Secrets & Internal Corporate Domains (SEC-011)"

# Build patterns via concatenation so this script never contains literal forbidden strings
CORP_PATTERN="corp\\.goog""le\\.com|\\.pr""odz|@goog""le\\.com"
PRIVKEY_PATTERN="BEGIN [A-Z0-9 ]*PRI""VATE KEY"

CORP_HITS=()
KEY_HITS=()
while IFS= read -r -d '' rel_file; do
  abs_file="${PROJECT_ROOT}/${rel_file}"
  [[ -f "$abs_file" ]] || continue
  if grep -nE "$CORP_PATTERN" "$abs_file" >/dev/null 2>&1; then
    CORP_HITS+=("$rel_file")
  fi
  if grep -nE "$PRIVKEY_PATTERN" "$abs_file" >/dev/null 2>&1; then
    KEY_HITS+=("$rel_file")
  fi
done < <(git -C "${PROJECT_ROOT}" ls-files -z)

if [[ "${#CORP_HITS[@]}" -eq 0 ]]; then
  pass "Zero corporate internal domain references across all tracked files"
else
  fail "Corporate internal domain references found" "matched in: ${CORP_HITS[*]}"
fi

if [[ "${#KEY_HITS[@]}" -eq 0 ]]; then
  pass "Zero private key headers across all tracked files"
else
  fail "Private key material detected" "matched in: ${KEY_HITS[*]}"
fi

# ------------------------------------------------------------------------------
# 6. Structural Test-Quality Guard: No Inline Production Helper Duplication
# ------------------------------------------------------------------------------
info "6. Verifying Structural Test-Quality Guard (No Inline Production Helper Copies)"

INLINE_HELPER_HITS=()
while IFS= read -r tf || [[ -n "$tf" ]]; do
  [[ -z "$tf" ]] && continue
  rel_tf="${tf#"${PROJECT_ROOT}/"}"
  if grep -nE '^[[:space:]]*(path_contains|path_prepend|path_append|dedup_path|is_prot_fn)[[:space:]]*\(\)[[:space:]]*\{' "$tf" >/dev/null 2>&1; then
    INLINE_HELPER_HITS+=("$rel_tf")
  fi
done < <(find "${PROJECT_ROOT}/test" -maxdepth 1 -name '*.sh' ! -name 'test_helpers.sh' -type f | LC_ALL=C sort)

if [[ "${#INLINE_HELPER_HITS[@]}" -eq 0 ]]; then
  pass "Zero inline reimplementations of profile.symlink or git-clean.sh helpers in test/*.sh"
else
  fail "Inline production helper reimplementation in test/*.sh" "found in: ${INLINE_HELPER_HITS[*]}"
fi

# ------------------------------------------------------------------------------
# Security Suite Summary
# ------------------------------------------------------------------------------
enforce_no_skips_in_ci

TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "$TIER_START" "$TIER_END")
tier_summary "${TIER_NAME}" "$SLA_MS" "$TIER_DURATION"

if [[ "$TIER_FAILED" -gt 0 ]]; then
  exit 1
fi
exit 0
