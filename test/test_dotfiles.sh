#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# test_dotfiles.sh - Unified Master Test Runner for Dotfiles Test Suite
#
# Architecture:
#   Tier 1: Static & Syntax Validation      (SLA: <10.0s)
#   Tier 2: Unit & Component Isolation     (SLA: <1.0s)
#   Tier 3: Integration & Sandbox E2E      (SLA: <3.0s)
#   Tier 4: Performance & Benchmarking     (SLA: <8.0s)
#   Tier 5: Adversarial Stress & Edge Case (SLA: <15.0s)
#   Security Suites: test/security_*.sh    (SLA: <15.0s)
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
  Tier 1:   < 10000 ms
  Tier 2:   < 1000 ms
  Tier 3:   < 3000 ms
  Tier 4:   < 8000 ms
  Tier 5:   < 15000 ms
  Security: < 15000 ms
EOF
}

list_tiers() {
  cat <<EOF
Available Test Tiers:
  [1] Tier 1: Static & Syntax Validation (bash -n, shellcheck, Emacs sexp, SSH -G, Python/Git/Perl, perms) [SLA: <10.0s]
  [2] Tier 2: Unit & Component Isolation (profile paths, aliases cascades, git-clean, epylint, link_file) [SLA: <1.0s]
  [3] Tier 3: Integration & Sandbox E2E (isolated repo sandbox bootstrap, symlinks, idempotency, bash -i, tmux, SSH) [SLA: <3.0s]
  [4] Tier 4: Performance & Benchmarking (bash startup <150ms CI, interactive sourcing, emacs latency) [SLA: <8.0s]
  [5] Tier 5: Adversarial Stress & Edge Cases (500x prompt renders, lazy completion, git-clean fuzz, glob safety) [SLA: <15.0s]
  [s] Security Suites: Auto-discovered test/security_*.sh regression and governance suites [SLA: <15.0s]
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

printf "\n%b" "${BOLD}${MAGENTA}"
printf "%s\n" "======================================================"
printf "%s\n" "           DOTFILES AUTOMATED TEST SUITE              "
printf "%s\n" "======================================================"
printf "%b\n" "${NC}"

TOTAL_PASSED=0
TOTAL_FAILED=0
TOTAL_SKIPPED=0

TIER1_STATUS="SKIPPED"
TIER2_STATUS="SKIPPED"
TIER3_STATUS="SKIPPED"
TIER4_STATUS="SKIPPED"
TIER5_STATUS="SKIPPED"
SECURITY_STATUS="SKIPPED"

TIER1_MS=0
TIER2_MS=0
TIER3_MS=0
TIER4_MS=0
TIER5_MS=0
SECURITY_MS=0
SECURITY_COUNT=0

# Execute Tier 1
if [[ "$RUN_TIER1" == true ]]; then
  t1_start=$(get_time_ns)
  if bash "${SCRIPT_DIR}/tier1_static.sh"; then
    TIER1_STATUS="${GREEN}PASSED${NC}"
  else
    TIER1_STATUS="${RED}FAILED${NC}"
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
  fi
  t1_end=$(get_time_ns)
  TIER1_MS=$(calc_duration_ms "$t1_start" "$t1_end")
fi

# Execute Tier 2
if [[ "$RUN_TIER2" == true ]]; then
  t2_start=$(get_time_ns)
  if bash "${SCRIPT_DIR}/tier2_unit.sh"; then
    TIER2_STATUS="${GREEN}PASSED${NC}"
  else
    TIER2_STATUS="${RED}FAILED${NC}"
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
  fi
  t2_end=$(get_time_ns)
  TIER2_MS=$(calc_duration_ms "$t2_start" "$t2_end")
fi

# Execute Tier 3
if [[ "$RUN_TIER3" == true ]]; then
  t3_start=$(get_time_ns)
  if bash "${SCRIPT_DIR}/tier3_integration.sh"; then
    TIER3_STATUS="${GREEN}PASSED${NC}"
  else
    TIER3_STATUS="${RED}FAILED${NC}"
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
  fi
  t3_end=$(get_time_ns)
  TIER3_MS=$(calc_duration_ms "$t3_start" "$t3_end")
fi

# Execute Tier 4
if [[ "$RUN_TIER4" == true ]]; then
  t4_start=$(get_time_ns)
  if bash "${SCRIPT_DIR}/tier4_perf.sh"; then
    TIER4_STATUS="${GREEN}PASSED${NC}"
  else
    TIER4_STATUS="${RED}FAILED${NC}"
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
  fi
  t4_end=$(get_time_ns)
  TIER4_MS=$(calc_duration_ms "$t4_start" "$t4_end")
fi

# Execute Tier 5
if [[ "$RUN_TIER5" == true ]]; then
  t5_start=$(get_time_ns)
  if bash "${SCRIPT_DIR}/tier5_adversarial.sh"; then
    TIER5_STATUS="${GREEN}PASSED${NC}"
  else
    TIER5_STATUS="${RED}FAILED${NC}"
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
  fi
  t5_end=$(get_time_ns)
  TIER5_MS=$(calc_duration_ms "$t5_start" "$t5_end")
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
    TOTAL_FAILED=$((TOTAL_FAILED + 1))
  else
    sec_failed=0
    for sec_script in "${SECURITY_SCRIPTS[@]}"; do
      if ! bash "$sec_script"; then
        sec_failed=$((sec_failed + 1))
      fi
    done
    if [[ "$sec_failed" -eq 0 ]]; then
      SECURITY_STATUS="${GREEN}PASSED${NC}"
    else
      SECURITY_STATUS="${RED}FAILED${NC}"
      TOTAL_FAILED=$((TOTAL_FAILED + sec_failed))
    fi
  fi
  ts_end=$(get_time_ns)
  SECURITY_MS=$(calc_duration_ms "$ts_start" "$ts_end")
fi

SUITE_END=$(get_time_ns)
TOTAL_DURATION=$(calc_duration_ms "$SUITE_START" "$SUITE_END")

# Print Executive Summary Table
printf "\n%b" "${BOLD}${CYAN}"
printf "%s\n" "======================================================"
printf "%s\n" "                 TEST SUITE SUMMARY                   "
printf "%s\n" "======================================================"
printf "%b" "${NC}"

format_row() {
  local name="$1"
  local status="$2"
  local duration="$3"
  local sla="$4"
  printf "  %-32s %-16b %6sms (SLA: %s)\n" "$name" "$status" "$duration" "$sla"
}

[[ "$RUN_TIER1" == true ]] && format_row "Tier 1: Static & Syntax" "$TIER1_STATUS" "$TIER1_MS" "<10.0s"
[[ "$RUN_TIER2" == true ]] && format_row "Tier 2: Unit & Isolation" "$TIER2_STATUS" "$TIER2_MS" "<1.0s"
[[ "$RUN_TIER3" == true ]] && format_row "Tier 3: Integration & E2E" "$TIER3_STATUS" "$TIER3_MS" "<3.0s"
[[ "$RUN_TIER4" == true ]] && format_row "Tier 4: Perf & Benchmarks" "$TIER4_STATUS" "$TIER4_MS" "<8.0s"
[[ "$RUN_TIER5" == true ]] && format_row "Tier 5: Adversarial Stress" "$TIER5_STATUS" "$TIER5_MS" "<15.0s"
[[ "$RUN_SECURITY" == true ]] && format_row "Security Suites (${SECURITY_COUNT} script(s))" "$SECURITY_STATUS" "$SECURITY_MS" "<15.0s"

printf "%b%s\n" "${BOLD}${CYAN}" "------------------------------------------------------"
printf "  Total Suite Duration: %d ms\n" "$TOTAL_DURATION"
printf "%s%b\n" "======================================================" "${NC}"

if [[ "$TOTAL_FAILED" -gt 0 ]]; then
  printf "\n%b  [ OVERALL RESULT ]: FAILED (%d suite(s) failed)%b\n\n" "${RED}${BOLD}" "$TOTAL_FAILED" "${NC}"
  exit 1
else
  printf "\n%b  [ OVERALL RESULT ]: ALL TIERS PASSED (100%%)%b\n\n" "${GREEN}${BOLD}" "${NC}"
  exit 0
fi
