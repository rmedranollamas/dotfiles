#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# Tier 3: Integration & Sandbox E2E (SLA: <3.0s)
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Tier 3 - Integration & Sandbox E2E"
SLA_MS=3000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

# Snapshot repo state before sandbox run to prove zero mutation of $PROJECT_ROOT
PRE_LOGS_EXIST=0
[[ -e "${PROJECT_ROOT}/logs" ]] && PRE_LOGS_EXIST=1
PRE_GIT_STATUS=$(git -C "${PROJECT_ROOT}" status --porcelain 2>/dev/null || true)

# Setup isolated sandbox HOME and isolated repo copy
create_test_sandbox
create_sandbox_repo
trap cleanup_test_sandbox EXIT

# ------------------------------------------------------------------------------
# 1. Fresh Bootstrap Installation in Isolated Sandbox
# ------------------------------------------------------------------------------
info "1. Executing Fresh Bootstrap in Isolated Sandbox (\$HOME=${SANDBOX_HOME})"

BOOTSTRAP_EXIT=0
BOOTSTRAP_OUTPUT=$(
  HOME="${SANDBOX_HOME}" \
  DOTFILES_SKIP_OS_SETUP=1 \
  DOTFILES_LOG_DIR="${SANDBOX_HOME}/logs" \
  PATH="${SANDBOX_HOME}/mock_bin:${PATH}" \
  "${SANDBOX_REPO}/bootstrap.sh" 2>&1
) || BOOTSTRAP_EXIT=$?

if [[ "$BOOTSTRAP_EXIT" -ne 0 ]]; then
  printf "     [Debug] bootstrap.sh run 1 output: %s\n" "${BOOTSTRAP_OUTPUT:0:400}" >&2
fi
assert_eq 0 "$BOOTSTRAP_EXIT" "bootstrap.sh completed successfully on pristine sandbox HOME"

# ------------------------------------------------------------------------------
# 2. Symlink Target Mapping Verification
# ------------------------------------------------------------------------------
info "2. Verifying All Symlink Destinations and Canonical Targets"

EXPECTED_LINKS=(
  ".bash_profile:bash/bash_profile.symlink"
  ".bashrc.d:bash/bashrc.d.symlink"
  ".bashrc:bash/bashrc.symlink"
  ".bin:bin"
  ".dir_colors:bash/dir_colors.symlink"
  ".emacs:emacs/emacs.symlink"
  ".emacs.d:emacs/emacs.d.symlink"
  ".gitconfig:git/gitconfig.symlink"
  ".gitignore_global:git/gitignore_global.symlink"
  ".hushlogin:misc/hushlogin.symlink"
  ".inputrc:bash/inputrc.symlink"
  ".latexmkrc:misc/latexmkrc.symlink"
  ".pdbrc:python/pdbrc.symlink"
  ".profile:bash/profile.symlink"
  ".pythonrc:python/pythonrc.symlink"
  ".tmux.conf:tmux/tmux.conf.symlink"
  ".vimrc:vi/vimrc.symlink"
)

for entry in "${EXPECTED_LINKS[@]}"; do
  dest_name="${entry%%:*}"
  src_rel="${entry##*:}"

  dest_path="${SANDBOX_HOME}/${dest_name}"
  src_path="${SANDBOX_REPO}/${src_rel}"

  assert_symlink "$dest_path" "$src_path" "Sandbox symlink verified: ~/${dest_name} -> SANDBOX_REPO/${src_rel}"
done

# ------------------------------------------------------------------------------
# 3. Bootstrap Idempotency Verification
# ------------------------------------------------------------------------------
info "3. Verifying Bootstrap Idempotency on Consecutive Invocation"

INITIAL_BAK_FILES=()
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -n "$line" ]] && INITIAL_BAK_FILES+=("$line")
done < <(find "${SANDBOX_HOME}" -maxdepth 3 -name "*.bak" 2>/dev/null || true)

BOOTSTRAP_RUN2_EXIT=0
BOOTSTRAP_RUN2_OUTPUT=$(
  HOME="${SANDBOX_HOME}" \
  DOTFILES_SKIP_OS_SETUP=1 \
  DOTFILES_LOG_DIR="${SANDBOX_HOME}/logs" \
  PATH="${SANDBOX_HOME}/mock_bin:${PATH}" \
  "${SANDBOX_REPO}/bootstrap.sh" 2>&1
) || BOOTSTRAP_RUN2_EXIT=$?

if [[ "$BOOTSTRAP_RUN2_EXIT" -ne 0 ]]; then
  printf "     [Debug] bootstrap.sh run 2 output: %s\n" "${BOOTSTRAP_RUN2_OUTPUT:0:400}" >&2
fi
assert_eq 0 "$BOOTSTRAP_RUN2_EXIT" "bootstrap.sh 2nd run exited cleanly (code 0)"

POST_BAK_FILES=()
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -n "$line" ]] && POST_BAK_FILES+=("$line")
done < <(find "${SANDBOX_HOME}" -maxdepth 3 -name "*.bak" 2>/dev/null || true)
assert_eq "${#INITIAL_BAK_FILES[@]}" "${#POST_BAK_FILES[@]}" "Zero new backup (.bak) files generated during 2nd run (idempotent)"

for entry in "${EXPECTED_LINKS[@]}"; do
  dest_name="${entry%%:*}"
  src_rel="${entry##*:}"
  dest_path="${SANDBOX_HOME}/${dest_name}"
  src_path="${SANDBOX_REPO}/${src_rel}"
  assert_symlink "$dest_path" "$src_path" "Idempotency preserved symlink: ~/${dest_name}"
done

# ------------------------------------------------------------------------------
# 4. Interactive Bash Shell Session Initialization
# ------------------------------------------------------------------------------
info "4. Testing Interactive Bash Session Initialization in Sandbox"

BASH_INIT_EXIT=0
BASH_INIT_OUTPUT=$(
  env -u SSH_CONNECTION -u TMUX HOME="${SANDBOX_HOME}" bash -i -c "exit 0" 2>&1
) || BASH_INIT_EXIT=$?
if [[ "$BASH_INIT_EXIT" -ne 0 ]]; then
  printf "     [Debug] bash -i output: %s\n" "${BASH_INIT_OUTPUT:0:400}" >&2
fi
assert_eq 0 "$BASH_INIT_EXIT" "Interactive Bash initializes and exits cleanly (code 0)"

BASH_ENV_EXIT=0
BASH_ENV_CHECK=$(
  env -u SSH_CONNECTION -u TMUX HOME="${SANDBOX_HOME}" bash -i -c '
    shopt -s expand_aliases
    if alias g py mkdir &>/dev/null && [[ -n "${PS1:-}" ]]; then
      echo "ENV_OK"
    else
      echo "ENV_MISSING"
    fi
  ' 2>&1
) || BASH_ENV_EXIT=$?
if [[ "$BASH_ENV_EXIT" -ne 0 ]]; then
  printf "     [Debug] bash env output: %s\n" "${BASH_ENV_CHECK:0:400}" >&2
fi
assert_eq 0 "$BASH_ENV_EXIT" "Interactive Bash environment verification exited 0"
assert_contains "ENV_OK" "$BASH_ENV_CHECK" "Interactive Bash loaded aliases and PS1 prompt"

# ------------------------------------------------------------------------------
# 5. Batch Emacs Session Initialization
# ------------------------------------------------------------------------------
info "5. Testing Batch Emacs Initialization in Sandbox"

if command -v emacs >/dev/null 2>&1; then
  EMACS_E2E_EXIT=0
  EMACS_E2E_OUT=$(
    HOME="${SANDBOX_HOME}" emacs -Q --batch \
      -l "${SANDBOX_HOME}/.emacs.d/early-init.el" \
      -l "${SANDBOX_HOME}/.emacs" \
      --eval "(kill-emacs 0)" 2>&1
  ) || EMACS_E2E_EXIT=$?
  if [[ "$EMACS_E2E_EXIT" -ne 0 ]]; then
    printf "     [Debug] emacs output: %s\n" "${EMACS_E2E_OUT:0:400}" >&2
  fi
  assert_eq 0 "$EMACS_E2E_EXIT" "Batch Emacs bootstraps early-init.el and init.el with exit code 0"
else
  skip "Batch Emacs initialization" "emacs binary not found in PATH"
fi

# ------------------------------------------------------------------------------
# 6. Tmux Configuration Parsing & Loading
# ------------------------------------------------------------------------------
info "6. Validating Tmux Configuration Syntax and Keybindings"

if command -v tmux >/dev/null 2>&1; then
  TMUX_EXIT=0
  TMUX_OUT=$(
    tmux -f "${SANDBOX_HOME}/.tmux.conf" -S "${SANDBOX_HOME}/tmux.sock" start-server \; kill-server 2>&1
  ) || TMUX_EXIT=$?
  if [[ "$TMUX_EXIT" -ne 0 ]]; then
    printf "     [Debug] tmux output: %s\n" "${TMUX_OUT:0:400}" >&2
  fi
  assert_eq 0 "$TMUX_EXIT" "Tmux parsed .tmux.conf cleanly without syntax errors"
else
  skip "Tmux config parsing" "tmux binary not found in PATH"
fi

# ------------------------------------------------------------------------------
# 7. SSH Directory & Key Permissions Enforcement
# ------------------------------------------------------------------------------
info "7. Validating SSH Security Permissions (0700/0600)"

SSH_DIR="${SANDBOX_HOME}/.ssh"
assert_dir_exists "$SSH_DIR" "Sandbox ~/.ssh directory exists"

if ssh_dir_mode=$(get_file_mode "$SSH_DIR"); then
  assert_eq "700" "$ssh_dir_mode" "SSH directory has strict permissions (0700)"
else
  fail "SSH directory permissions" "unable to inspect permissions via stat"
fi

SSH_CONF="${SSH_DIR}/config"
assert_file_exists "$SSH_CONF" "Sandbox ~/.ssh/config exists"
if ssh_conf_mode=$(get_file_mode -L "$SSH_CONF"); then
  if [[ "$ssh_conf_mode" =~ ^(600)$ ]]; then
    pass "SSH config target permissions mode (${ssh_conf_mode}) is strictly 0600"
  else
    fail "SSH config permissions" "expected strict 600, got ${ssh_conf_mode}"
  fi
else
  fail "SSH config permissions" "unable to inspect permissions via stat"
fi

for key_name in "github" "google_compute_engine"; do
  priv_key="${SSH_DIR}/${key_name}"
  pub_key="${SSH_DIR}/${key_name}.pub"
  if [[ -f "$priv_key" ]]; then
    if priv_mode=$(get_file_mode "$priv_key"); then
      assert_eq "600" "$priv_mode" "SSH private key ~/.ssh/${key_name} has 0600 permissions"
    else
      fail "SSH private key ~/.ssh/${key_name} permissions" "unable to inspect via stat"
    fi
  fi
  if [[ -f "$pub_key" ]]; then
    if pub_mode=$(get_file_mode "$pub_key"); then
      assert_eq "644" "$pub_mode" "SSH public key ~/.ssh/${key_name}.pub has 0644 permissions"
    else
      fail "SSH public key ~/.ssh/${key_name}.pub permissions" "unable to inspect via stat"
    fi
  fi
done

# ------------------------------------------------------------------------------
# 8. Zero Repository Mutation Verification
# ------------------------------------------------------------------------------
info "8. Verifying Zero Mutation of Live Repository (\$PROJECT_ROOT)"

if [[ "$PRE_LOGS_EXIST" -eq 0 ]]; then
  if [[ ! -e "${PROJECT_ROOT}/logs" ]]; then
    pass "Sandbox bootstrap did not create logs/ in live repository"
  else
    fail "Repository isolation violated" "unexpected logs/ created in ${PROJECT_ROOT}"
  fi
else
  pass "Live repository logs/ state unchanged"
fi

POST_GIT_STATUS=$(git -C "${PROJECT_ROOT}" status --porcelain 2>/dev/null || true)
assert_eq "$PRE_GIT_STATUS" "$POST_GIT_STATUS" "Live repository tracked/untracked files unmodified by Tier 3"

# Cleanup sandbox
cleanup_test_sandbox
trap - EXIT

# ------------------------------------------------------------------------------
# Tier 3 Summary
# ------------------------------------------------------------------------------
enforce_no_skips_in_ci

TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "$TIER_START" "$TIER_END")
tier_summary "${TIER_NAME}" "$SLA_MS" "$TIER_DURATION"

if [[ "$TIER_FAILED" -gt 0 ]]; then
  exit 1
fi
exit 0
