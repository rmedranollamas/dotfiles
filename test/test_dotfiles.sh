#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# test_dotfiles.sh - Unified Master Test Runner for Dotfiles Test Suite
#
# Architecture:
#   Tier 1: Static & Syntax Validation      (SLA: <25.0s)
#   Tier 2: Unit & Component Isolation     (SLA: <8.0s)
#   Tier 3: Integration & Sandbox E2E      (SLA: <15.0s)
#   Tier 4: Performance & Benchmarking     (SLA: <8.0s)
#   Tier 5: Adversarial Stress & Edge Case (SLA: <15.0s)
#   Security Suites: test/security_*.sh    (SLA: <65.0s total)
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
export PROJECT_ROOT

# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

RUN_TIER1=true
RUN_TIER2=true
RUN_TIER3=true
RUN_TIER4=true
RUN_TIER5=true
RUN_SECURITY=true
EXPLICIT_TIERS=false
VERBOSE=false

select_explicit_tiers() {
  if [[ "$EXPLICIT_TIERS" == false ]]; then
    EXPLICIT_TIERS=true
    RUN_TIER1=false
    RUN_TIER2=false
    RUN_TIER3=false
    RUN_TIER4=false
    RUN_TIER5=false
    RUN_SECURITY=false
  fi
}

show_help() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Unified test runner for the dotfiles validation and security harness.

Options:
  -1, --tier-1       Run Tier 1 (Static & Syntax Validation)
  -2, --tier-2       Run Tier 2 (Unit & Component Isolation)
  -3, --tier-3       Run Tier 3 (Integration & Sandbox E2E)
  -4, --tier-4       Run Tier 4 (Performance & Benchmarking)
  -5, --tier-5       Run Tier 5 (Adversarial Stress & Edge Cases)
  -s, --security     Run auto-discovered security suites (test/security_*.sh)
  -a, --all          Run all 5 tiers and security suites (default)
  -l, --list         List available test tiers and their SLAs
  -v, --verbose      Enable verbose output
  -h, --help         Display this help message and exit

SLA Targets:
  Tier 1:   < 25000 ms
  Tier 2:   < 8000 ms
  Tier 3:   < 15000 ms
  Tier 4:   < 8000 ms
  Tier 5:   < 15000 ms
  Security: < 65000 ms (per-script: 10000-30000 ms)
EOF
}

list_tiers() {
  cat <<EOF
Available Test Tiers:
  [1] Tier 1: Static & Syntax Validation (bash -n, shellcheck, Emacs sexp, SSH -G, Python/Git/Perl/YAML, perms) [SLA: <25.0s]
  [2] Tier 2: Unit & Component Isolation (profile paths, aliases/less/bash/colors/history/python, git-clean, epylint, link_file) [SLA: <8.0s]
  [3] Tier 3: Integration & Sandbox E2E (bootstrap lifecycle, OS installers, bash -l, PTY tmux, platform modules, SSH) [SLA: <15.0s]
  [4] Tier 4: Performance & Benchmarking (bash -i/-l startup, warm vs cold cache, emacs latency) [SLA: <8.0s]
  [5] Tier 5: Adversarial Stress & Edge Cases (500x prompt renders, lazy completion, git-clean fuzz, glob safety) [SLA: <15.0s]
  [s] Security Suites: Auto-discovered test/security_*.sh regression and governance suites [SLA: <65.0s]
EOF
  exit 0
}

# Parse command line options
while [[ $# -gt 0 ]]; do
  case "$1" in
    -1|--tier-1)
      select_explicit_tiers
      RUN_TIER1=true
      shift
      ;;
    -2|--tier-2)
      select_explicit_tiers
      RUN_TIER2=true
      shift
      ;;
    -3|--tier-3)
      select_explicit_tiers
      RUN_TIER3=true
      shift
      ;;
    -4|--tier-4)
      select_explicit_tiers
      RUN_TIER4=true
      shift
      ;;
    -5|--tier-5)
      select_explicit_tiers
      RUN_TIER5=true
      shift
      ;;
    -s|--security)
      select_explicit_tiers
      RUN_SECURITY=true
      shift
      ;;
    -a|--all)
      EXPLICIT_TIERS=true
      RUN_TIER1=true
      RUN_TIER2=true
      RUN_TIER3=true
      RUN_TIER4=true
      RUN_TIER5=true
      RUN_SECURITY=true
      shift
      ;;
    -l|--list)
      list_tiers
      ;;
    -v|--verbose)
      VERBOSE=true
      shift
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      show_help >&2
      exit 1
      ;;
  esac
done

export VERBOSE

SUITE_START=$(get_time_ns)

RUNNER_TMP="$(mktemp -d -t dotfiles_runner_XXXXXX 2>/dev/null || mktemp -d "/tmp/dotfiles_runner_XXXXXX")"
cleanup_runner() {
  if [[ -n "${RUNNER_TMP:-}" && -d "${RUNNER_TMP}" && "${RUNNER_TMP}" == *"/dotfiles_runner_"* ]]; then
    rm -rf "${RUNNER_TMP}"
  fi
}
trap cleanup_runner EXIT

printf "\n%b" "${BOLD}${MAGENTA}"
printf "%s\n" "======================================================"
printf "%s\n" "           DOTFILES AUTOMATED TEST SUITE              "
printf "%s\n" "======================================================"
printf "%b\n" "${NC}"

TOTAL_PASSED=0
TOTAL_FAILED=0
TOTAL_SKIPPED=0
FAILED_SUITES=0
SUITE_IDX=0

TIER1_STATUS="SKIPPED"
TIER2_STATUS="SKIPPED"
TIER3_STATUS="SKIPPED"
TIER4_STATUS="SKIPPED"
TIER5_STATUS="SKIPPED"
SECURITY_STATUS="SKIPPED"

TIER1_COUNTS="-"
TIER2_COUNTS="-"
TIER3_COUNTS="-"
TIER4_COUNTS="-"
TIER5_COUNTS="-"
SECURITY_COUNTS="-"

TIER1_MS=0
TIER2_MS=0
TIER3_MS=0
TIER4_MS=0
TIER5_MS=0
SECURITY_MS=0
SECURITY_COUNT=0

SEC_NAMES=()
SEC_STATUSES=()
SEC_COUNTS=()
SEC_DURATIONS=()

# Run a single suite script, capturing structured pass/fail/skip counts without muting stdout
run_suite_script() {
  local script_path="$1"
  local stat_file="${RUNNER_TMP}/suite_${SUITE_IDX}.stat"
  SUITE_IDX=$((SUITE_IDX + 1))

  local t_start t_end rc=0
  t_start=$(get_time_ns)
  DOTFILES_TEST_STATS_FILE="$stat_file" bash "$script_path" || rc=$?
  t_end=$(get_time_ns)

  LAST_SUITE_MS=$(calc_duration_ms "$t_start" "$t_end")
  LAST_SUITE_PASSED=0
  LAST_SUITE_FAILED=0
  LAST_SUITE_SKIPPED=0

  if [[ -s "$stat_file" ]]; then
    local _name _dur _sla
    IFS=$'\t' read -r _name LAST_SUITE_PASSED LAST_SUITE_FAILED LAST_SUITE_SKIPPED _dur _sla < "$stat_file" || true
  fi

  [[ "$LAST_SUITE_PASSED" =~ ^[0-9]+$ ]] || LAST_SUITE_PASSED=0
  [[ "$LAST_SUITE_FAILED" =~ ^[0-9]+$ ]] || LAST_SUITE_FAILED=0
  [[ "$LAST_SUITE_SKIPPED" =~ ^[0-9]+$ ]] || LAST_SUITE_SKIPPED=0

  if [[ "$rc" -ne 0 && "$LAST_SUITE_FAILED" -eq 0 ]]; then
    LAST_SUITE_FAILED=1
  fi

  local ci_skip_fail=false
  if [[ "${CI:-}" == "true" || "${STRICT_TESTS:-0}" == "1" ]] && [[ "$LAST_SUITE_SKIPPED" -gt 0 ]]; then
    ci_skip_fail=true
  fi

  TOTAL_PASSED=$((TOTAL_PASSED + LAST_SUITE_PASSED))
  TOTAL_FAILED=$((TOTAL_FAILED + LAST_SUITE_FAILED))
  TOTAL_SKIPPED=$((TOTAL_SKIPPED + LAST_SUITE_SKIPPED))

  if [[ "$rc" -eq 0 && "$LAST_SUITE_FAILED" -eq 0 && "$ci_skip_fail" == false ]]; then
    LAST_SUITE_STATUS="${GREEN}PASSED${NC}"
  else
    LAST_SUITE_STATUS="${RED}FAILED${NC}"
    FAILED_SUITES=$((FAILED_SUITES + 1))
  fi
  LAST_SUITE_COUNTS="${LAST_SUITE_PASSED}p/${LAST_SUITE_FAILED}f/${LAST_SUITE_SKIPPED}s"
}

# Execute Tier 1
if [[ "$RUN_TIER1" == true ]]; then
  run_suite_script "${SCRIPT_DIR}/tier1_static.sh"
  TIER1_STATUS="$LAST_SUITE_STATUS"
  TIER1_COUNTS="$LAST_SUITE_COUNTS"
  TIER1_MS="$LAST_SUITE_MS"
fi

# Execute Tier 2
if [[ "$RUN_TIER2" == true ]]; then
  run_suite_script "${SCRIPT_DIR}/tier2_unit.sh"
  TIER2_STATUS="$LAST_SUITE_STATUS"
  TIER2_COUNTS="$LAST_SUITE_COUNTS"
  TIER2_MS="$LAST_SUITE_MS"
fi

# Execute Tier 3
if [[ "$RUN_TIER3" == true ]]; then
  run_suite_script "${SCRIPT_DIR}/tier3_integration.sh"
  TIER3_STATUS="$LAST_SUITE_STATUS"
  TIER3_COUNTS="$LAST_SUITE_COUNTS"
  TIER3_MS="$LAST_SUITE_MS"
fi

# Execute Tier 4
if [[ "$RUN_TIER4" == true ]]; then
  run_suite_script "${SCRIPT_DIR}/tier4_perf.sh"
  TIER4_STATUS="$LAST_SUITE_STATUS"
  TIER4_COUNTS="$LAST_SUITE_COUNTS"
  TIER4_MS="$LAST_SUITE_MS"
fi

# Execute Tier 5
if [[ "$RUN_TIER5" == true ]]; then
  run_suite_script "${SCRIPT_DIR}/tier5_adversarial.sh"
  TIER5_STATUS="$LAST_SUITE_STATUS"
  TIER5_COUNTS="$LAST_SUITE_COUNTS"
  TIER5_MS="$LAST_SUITE_MS"
fi

# Execute auto-discovered Security Suites (test/security_*.sh)
if [[ "$RUN_SECURITY" == true ]]; then
  ts_start=$(get_time_ns)
  SECURITY_SCRIPTS=()
  while IFS= read -r sec_line || [[ -n "$sec_line" ]]; do
    [[ -n "$sec_line" ]] && SECURITY_SCRIPTS+=("$sec_line")
  done < <(find "${SCRIPT_DIR}" -maxdepth 1 -name 'security_*.sh' -type f | LC_ALL=C sort)

  SECURITY_COUNT="${#SECURITY_SCRIPTS[@]}"
  if [[ "$SECURITY_COUNT" -eq 0 ]]; then
    printf "  [ %bFAIL%b ] Security Suites: no test/security_*.sh scripts discovered\n" "${RED}" "${NC}"
    SECURITY_STATUS="${RED}FAILED${NC}"
    SECURITY_COUNTS="0p/1f/0s"
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
    FAILED_SUITES=$((FAILED_SUITES + 1))
  else
    sec_failed=0
    sec_total_p=0
    sec_total_f=0
    sec_total_s=0
    for sec_script in "${SECURITY_SCRIPTS[@]}"; do
      run_suite_script "$sec_script"
      SEC_NAMES+=("$(basename "$sec_script")")
      SEC_STATUSES+=("$LAST_SUITE_STATUS")
      SEC_COUNTS+=("$LAST_SUITE_COUNTS")
      SEC_DURATIONS+=("$LAST_SUITE_MS")
      sec_total_p=$((sec_total_p + LAST_SUITE_PASSED))
      sec_total_f=$((sec_total_f + LAST_SUITE_FAILED))
      sec_total_s=$((sec_total_s + LAST_SUITE_SKIPPED))
      if [[ "$LAST_SUITE_STATUS" == *"FAILED"* ]]; then
        sec_failed=$((sec_failed + 1))
      fi
    done
    SECURITY_COUNTS="${sec_total_p}p/${sec_total_f}f/${sec_total_s}s"
    if [[ "$sec_failed" -eq 0 ]]; then
      SECURITY_STATUS="${GREEN}PASSED${NC}"
    else
      SECURITY_STATUS="${RED}FAILED${NC}"
    fi
  fi
  ts_end=$(get_time_ns)
  SECURITY_MS=$(calc_duration_ms "$ts_start" "$ts_end")
fi

SUITE_END=$(get_time_ns)
TOTAL_DURATION=$(calc_duration_ms "$SUITE_START" "$SUITE_END")

# Print Executive Summary Table
printf "\n%b" "${BOLD}${CYAN}"
printf "%s\n" "======================================================================"
printf "%s\n" "                          TEST SUITE SUMMARY                          "
printf "%s\n" "======================================================================"
printf "%b" "${NC}"

format_row() {
  local name="$1"
  local status="$2"
  local counts="$3"
  local duration="$4"
  local sla="$5"
  printf "  %-32s %-16b %-14s %6sms (SLA: %s)\n" "$name" "$status" "$counts" "$duration" "$sla"
}

[[ "$RUN_TIER1" == true ]] && format_row "Tier 1: Static & Syntax" "$TIER1_STATUS" "$TIER1_COUNTS" "$TIER1_MS" "<25.0s"
[[ "$RUN_TIER2" == true ]] && format_row "Tier 2: Unit & Isolation" "$TIER2_STATUS" "$TIER2_COUNTS" "$TIER2_MS" "<8.0s"
[[ "$RUN_TIER3" == true ]] && format_row "Tier 3: Integration & E2E" "$TIER3_STATUS" "$TIER3_COUNTS" "$TIER3_MS" "<15.0s"
[[ "$RUN_TIER4" == true ]] && format_row "Tier 4: Perf & Benchmarks" "$TIER4_STATUS" "$TIER4_COUNTS" "$TIER4_MS" "<8.0s"
[[ "$RUN_TIER5" == true ]] && format_row "Tier 5: Adversarial Stress" "$TIER5_STATUS" "$TIER5_COUNTS" "$TIER5_MS" "<15.0s"
if [[ "$RUN_SECURITY" == true ]]; then
  format_row "Security Suites (${SECURITY_COUNT} script(s))" "$SECURITY_STATUS" "$SECURITY_COUNTS" "$SECURITY_MS" "<65.0s"
  for i in "${!SEC_NAMES[@]}"; do
    format_row "  - ${SEC_NAMES[$i]}" "${SEC_STATUSES[$i]}" "${SEC_COUNTS[$i]}" "${SEC_DURATIONS[$i]}" "per-script"
  done
fi

printf "%b%s\n" "${BOLD}${CYAN}" "----------------------------------------------------------------------"
printf "  Total Assertions: %d passed, %d failed, %d skipped\n" "$TOTAL_PASSED" "$TOTAL_FAILED" "$TOTAL_SKIPPED"
printf "  Total Suite Duration: %d ms\n" "$TOTAL_DURATION"
printf "%s%b\n" "======================================================================" "${NC}"

if [[ "$FAILED_SUITES" -gt 0 || "$TOTAL_FAILED" -gt 0 ]]; then
  printf "\n%b  [ OVERALL RESULT ]: FAILED (%d suite(s) failed, %d assertion(s) failed, %d skipped)%b\n\n" \
    "${RED}${BOLD}" "$FAILED_SUITES" "$TOTAL_FAILED" "$TOTAL_SKIPPED" "${NC}"
  exit 1
elif [[ "${CI:-}" == "true" || "${STRICT_TESTS:-0}" == "1" ]] && [[ "$TOTAL_SKIPPED" -gt 0 ]]; then
  printf "\n%b  [ OVERALL RESULT ]: FAILED (%d skipped test(s) forbidden in CI/strict mode)%b\n\n" \
    "${RED}${BOLD}" "$TOTAL_SKIPPED" "${NC}"
  exit 1
else
  printf "\n%b  [ OVERALL RESULT ]: ALL TIERS PASSED (100%%)%b\n\n" "${GREEN}${BOLD}" "${NC}"
  exit 0
fi
