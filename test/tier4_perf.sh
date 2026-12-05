#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# Tier 4: Performance & Benchmarking (SLA: <8.0s)
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Tier 4 - Performance & Benchmarking"
SLA_MS=8000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

# Setup isolated sandbox HOME and repo copy
create_test_sandbox
create_sandbox_repo
trap cleanup_test_sandbox EXIT

# Install baseline dotfiles into sandbox from isolated repo copy
BOOTSTRAP_EXIT=0
BOOTSTRAP_OUT=$(
  HOME="${SANDBOX_HOME}" \
  DOTFILES_SKIP_OS_SETUP=1 \
  DOTFILES_LOG_DIR="${SANDBOX_HOME}/logs" \
  PATH="${SANDBOX_HOME}/mock_bin:${PATH}" \
  "${SANDBOX_REPO}/bootstrap.sh" 2>&1
) || BOOTSTRAP_EXIT=$?
if [[ "$BOOTSTRAP_EXIT" -ne 0 ]]; then
  printf "     [Debug] sandbox bootstrap output: %s\n" "${BOOTSTRAP_OUT:0:400}" >&2
fi
assert_eq 0 "$BOOTSTRAP_EXIT" "Sandbox bootstrap succeeded prior to benchmarking"

# ------------------------------------------------------------------------------
# 1. Interactive Bash Startup Latency Benchmark (< 150ms CI budget / < 40ms target)
# ------------------------------------------------------------------------------
info "1. Benchmarking Interactive Bash Startup Latency (Target: < 40ms local, < 150ms CI)"

NUM_ITERATIONS=10
TOTAL_MS=0
MIN_MS=999999
MAX_MS=0
ITER_FAILURES=0

for _ in $(seq 1 "$NUM_ITERATIONS"); do
  t_start=$(get_time_ns)
  iter_rc=0
  env -u SSH_CONNECTION -u TMUX HOME="${SANDBOX_HOME}" bash -i -c "exit 0" >/dev/null 2>&1 || iter_rc=$?
  t_end=$(get_time_ns)

  if [[ "$iter_rc" -ne 0 ]]; then
    ITER_FAILURES=$((ITER_FAILURES + 1))
  fi

  iter_ms=$(calc_duration_ms "$t_start" "$t_end")
  TOTAL_MS=$((TOTAL_MS + iter_ms))

  if [[ "$iter_ms" -lt "$MIN_MS" ]]; then MIN_MS="$iter_ms"; fi
  if [[ "$iter_ms" -gt "$MAX_MS" ]]; then MAX_MS="$iter_ms"; fi
done

AVG_MS=$(( TOTAL_MS / NUM_ITERATIONS ))

printf "     %b[Benchmark] Iterations: %d | Min: %dms | Max: %dms | Avg: %dms%b\n" \
  "${DIM}" "$NUM_ITERATIONS" "$MIN_MS" "$MAX_MS" "$AVG_MS" "${NC}"

assert_eq 0 "$ITER_FAILURES" "All ${NUM_ITERATIONS} interactive Bash benchmark runs exited 0"

BASH_LATENCY_BUDGET=150
if [[ "$AVG_MS" -le "$BASH_LATENCY_BUDGET" ]]; then
  pass "Interactive Bash startup latency within performance budget (Avg: ${AVG_MS}ms <= ${BASH_LATENCY_BUDGET}ms)"
else
  fail "Interactive Bash startup latency exceeded budget" "Avg: ${AVG_MS}ms > ${BASH_LATENCY_BUDGET}ms"
fi

# ------------------------------------------------------------------------------
# 2. Interactive .bashrc Sourcing & Prompt Definition Audit
# ------------------------------------------------------------------------------
info "2. Verifying Interactive .bashrc Sourcing and Prompt Structure"

INTERACTIVE_EXIT=0
INTERACTIVE_OUT=$(
  env -u SSH_CONNECTION -u TMUX HOME="${SANDBOX_HOME}" bash -i -c \
    '[[ -n "${PS1:-}" ]] && declare -F _run_precmd_functions >/dev/null && echo INTERACTIVE_OK' 2>&1
) || INTERACTIVE_EXIT=$?
if [[ "$INTERACTIVE_EXIT" -ne 0 ]]; then
  printf "     [Debug] interactive sourcing output: %s\n" "${INTERACTIVE_OUT:0:400}" >&2
fi
assert_eq 0 "$INTERACTIVE_EXIT" "Interactive Bash sourced .bashrc cleanly"
assert_contains "INTERACTIVE_OK" "$INTERACTIVE_OUT" "Interactive Bash initialized PS1 and registered _run_precmd_functions"

# Verify prompt.sh defines precmd functions without top-level command substitution
PROMPT_FILE="${SANDBOX_REPO}/bash/bashrc.d.symlink/prompt.sh"
if grep -qE '^[[:space:]]*_run_precmd_functions[[:space:]]*\(\)' "$PROMPT_FILE" \
   && grep -qE '^[[:space:]]*_update_git_prompt[[:space:]]*\(\)' "$PROMPT_FILE"; then
  pass "prompt.sh defines _run_precmd_functions and _update_git_prompt"
else
  fail "prompt.sh function definitions" "missing _run_precmd_functions or _update_git_prompt"
fi

TOP_LEVEL_CMD_SUB=$(
  awk '
    /^[[:space:]]*#/ { next }
    {
      line = $0
      # Strip single-quoted literals before checking top-level command substitution
      gsub(/\x27[^\x27]*\x27/, "", line)
      if (depth == 0 && (line ~ /\$\(/ || line ~ /`/)) {
        print NR ":" $0
      }
      # Track brace depth for top-level vs function-body detection
      opens = gsub(/\{/, "{", line)
      closes = gsub(/\}/, "}", line)
      depth += opens - closes
      if (depth < 0) depth = 0
    }
  ' "$PROMPT_FILE"
)
if [[ -z "$TOP_LEVEL_CMD_SUB" ]]; then
  pass "prompt.sh defines functions with zero top-level command substitutions"
else
  fail "prompt.sh top-level command substitution detected" "${TOP_LEVEL_CMD_SUB:0:200}"
fi

# ------------------------------------------------------------------------------
# 3. Batch Emacs Startup Latency Benchmark
# ------------------------------------------------------------------------------
info "3. Benchmarking Batch Emacs Startup Latency"

if command -v emacs >/dev/null 2>&1; then
  EMACS_EXIT=0
  EMACS_START=$(get_time_ns)
  EMACS_OUT=$(
    HOME="${SANDBOX_HOME}" emacs -Q --batch \
      -l "${SANDBOX_HOME}/.emacs.d/early-init.el" \
      -l "${SANDBOX_HOME}/.emacs" \
      --eval "(kill-emacs 0)" 2>&1
  ) || EMACS_EXIT=$?
  EMACS_END=$(get_time_ns)
  EMACS_DURATION_MS=$(calc_duration_ms "$EMACS_START" "$EMACS_END")

  printf "     %b[Benchmark] Emacs batch initialization: %dms (exit: %d)%b\n" \
    "${DIM}" "$EMACS_DURATION_MS" "$EMACS_EXIT" "${NC}"

  if [[ "$EMACS_EXIT" -ne 0 ]]; then
    printf "     [Debug] emacs output: %s\n" "${EMACS_OUT:0:400}" >&2
  fi
  assert_eq 0 "$EMACS_EXIT" "Batch Emacs benchmark run exited cleanly (code 0)"

  if [[ "$(uname -s)" == "Darwin" ]]; then
    EMACS_BUDGET=1500
  else
    EMACS_BUDGET=800
  fi

  if [[ "$EMACS_DURATION_MS" -le "$EMACS_BUDGET" ]]; then
    pass "Emacs batch startup latency within CI budget (${EMACS_DURATION_MS}ms <= ${EMACS_BUDGET}ms)"
  else
    fail "Emacs batch startup latency exceeded budget" "${EMACS_DURATION_MS}ms > ${EMACS_BUDGET}ms"
  fi
else
  skip "Batch Emacs startup latency" "emacs binary not found in PATH"
fi

# ------------------------------------------------------------------------------
# 4. Overall Test Harness Runtime Budget
# ------------------------------------------------------------------------------
info "4. Validating Test Framework Efficiency and Harness Overhead"

HARNESS_OVERHEAD_MS=$(calc_duration_ms "$TIER_START" "$(get_time_ns)")
printf "     %b[Benchmark] Tier 4 execution time: %dms%b\n" "${DIM}" "$HARNESS_OVERHEAD_MS" "${NC}"

if [[ "$HARNESS_OVERHEAD_MS" -le "$SLA_MS" ]]; then
  pass "Harness execution overhead within budget (${HARNESS_OVERHEAD_MS}ms <= ${SLA_MS}ms)"
else
  fail "Harness execution overhead exceeded budget" "${HARNESS_OVERHEAD_MS}ms > ${SLA_MS}ms"
fi

# Cleanup sandbox
cleanup_test_sandbox
trap - EXIT

# ------------------------------------------------------------------------------
# Tier 4 Summary
# ------------------------------------------------------------------------------
enforce_no_skips_in_ci

TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "$TIER_START" "$TIER_END")
tier_summary "${TIER_NAME}" "$SLA_MS" "$TIER_DURATION"

if [[ "$TIER_FAILED" -gt 0 ]]; then
  exit 1
fi
exit 0
