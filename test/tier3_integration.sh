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
SLA_MS=15000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

# Snapshot repo state before sandbox run to prove zero mutation of $PROJECT_ROOT
PRE_LOGS_EXIST=0
[[ -e "${PROJECT_ROOT}/logs" ]] && PRE_LOGS_EXIST=1
PRE_GIT_STATUS=$(git -C "${PROJECT_ROOT}" status --porcelain 2>/dev/null || true)

# Setup isolated sandbox HOME and isolated repo copy
create_test_sandbox
create_sandbox_repo
ROOT_SANDBOX_HOME="${SANDBOX_HOME}"
trap cleanup_test_sandbox EXIT

make_sub_sandbox() {
  local sub_dir="${ROOT_SANDBOX_HOME}/$1"
  make_sandbox_home "$sub_dir"
  SANDBOX_HOME="${ROOT_SANDBOX_HOME}"
  export SANDBOX_HOME
}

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

# Verify setup_directories created expected private directories with 0700
for priv_dir in \
  "${SANDBOX_HOME}/.saves" \
  "${SANDBOX_HOME}/.local/state/emacs" \
  "${SANDBOX_HOME}/.local/state/emacs/auto-saves" \
  "${SANDBOX_HOME}/.config/shell"; do
  assert_dir_exists "$priv_dir" "Bootstrap created private directory: ${priv_dir#"$SANDBOX_HOME"/}"
  assert_file_mode "$priv_dir" "700" "Private directory has mode 0700: ${priv_dir#"$SANDBOX_HOME"/}"
done

# ------------------------------------------------------------------------------
# 3. Bootstrap Idempotency Verification
# ------------------------------------------------------------------------------
info "3. Verifying Bootstrap Idempotency on Consecutive Invocation"

INITIAL_BAK_FILES=()
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -n "$line" ]] && INITIAL_BAK_FILES+=("$line")
done < <(find "${SANDBOX_HOME}" -maxdepth 3 -name "*.bak*" 2>/dev/null || true)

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
done < <(find "${SANDBOX_HOME}" -maxdepth 3 -name "*.bak*" 2>/dev/null || true)
assert_eq "${#INITIAL_BAK_FILES[@]}" "${#POST_BAK_FILES[@]}" "Zero new backup (.bak*) files generated during 2nd run (idempotent)"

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
# 8. Bootstrap Advanced Lifecycle (Re-point, .bak Collision, Dir Skip, OS Setup)
# ------------------------------------------------------------------------------
info "8. Testing bootstrap.sh Advanced Lifecycle Behaviors"

# 8a. Re-pointing an existing symlink & dangling symlink to different targets
REPOINT_HOME="${ROOT_SANDBOX_HOME}/repoint_home"
make_sub_sandbox "repoint_home"
printf '# foreign bashrc\n' > "${REPOINT_HOME}/foreign_bashrc"
ln -s "${REPOINT_HOME}/foreign_bashrc" "${REPOINT_HOME}/.bashrc"
ln -s "${REPOINT_HOME}/nonexistent_vimrc_target" "${REPOINT_HOME}/.vimrc"

REPOINT_RC=0
HOME="${REPOINT_HOME}" \
  DOTFILES_SKIP_OS_SETUP=1 \
  DOTFILES_LOG_DIR="${REPOINT_HOME}/logs" \
  PATH="${SANDBOX_HOME}/mock_bin:${PATH}" \
  "${SANDBOX_REPO}/bootstrap.sh" >/dev/null 2>&1 || REPOINT_RC=$?
assert_eq 0 "$REPOINT_RC" "bootstrap.sh succeeds when re-pointing existing and dangling symlinks"
assert_symlink "${REPOINT_HOME}/.bashrc" "${SANDBOX_REPO}/bash/bashrc.symlink" \
  "bootstrap.sh re-pointed existing foreign ~/.bashrc symlink to repo target"
assert_symlink "${REPOINT_HOME}/.bashrc.bak" "${REPOINT_HOME}/foreign_bashrc" \
  "bootstrap.sh backed up old ~/.bashrc symlink to ~/.bashrc.bak"
assert_contains "foreign bashrc" "$(cat "${REPOINT_HOME}/foreign_bashrc")" \
  "Foreign target content preserved after symlink re-point"
assert_symlink "${REPOINT_HOME}/.vimrc" "${SANDBOX_REPO}/vi/vimrc.symlink" \
  "bootstrap.sh replaced dangling ~/.vimrc symlink with repo target"
assert_eq "${REPOINT_HOME}/nonexistent_vimrc_target" "$(readlink "${REPOINT_HOME}/.vimrc.bak" 2>/dev/null || true)" \
  "bootstrap.sh preserved dangling symlink in ~/.vimrc.bak"

# 8b. Multiple .bak.<timestamp>.$$ collision loop
COLLIDE_HOME="${ROOT_SANDBOX_HOME}/collide_home"
make_sub_sandbox "collide_home"
printf 'ORIGINAL_INPUTRC_DATA\n' > "${COLLIDE_HOME}/.inputrc"
printf 'EXISTING_BAK_DATA\n' > "${COLLIDE_HOME}/.inputrc.bak"

COLLIDE_RC=0
env \
  HOME="${COLLIDE_HOME}" \
  DOTFILES_SKIP_OS_SETUP=1 \
  DOTFILES_LOG_DIR="${COLLIDE_HOME}/logs" \
  PATH="${SANDBOX_HOME}/mock_bin:${PATH}" \
  SANDBOX_REPO="${SANDBOX_REPO}" \
  COLLIDE_HOME="${COLLIDE_HOME}" \
  bash -c '
    pid="$$"
    printf "%s\n" "$pid" > "${COLLIDE_HOME}/.runner_pid"
    while IFS= read -r stamp; do
      printf "COLLIDE_0\n" > "${COLLIDE_HOME}/.inputrc.bak.${stamp}.${pid}"
      printf "COLLIDE_1\n" > "${COLLIDE_HOME}/.inputrc.bak.${stamp}.${pid}.1"
    done < <(python3 -c "import time; now=time.time(); print(time.strftime(\"%Y%m%d%H%M%S\", time.localtime(now))); print(time.strftime(\"%Y%m%d%H%M%S\", time.localtime(now+1)))")
    exec "${SANDBOX_REPO}/bootstrap.sh" >/dev/null 2>&1
  ' || COLLIDE_RC=$?
assert_eq 0 "$COLLIDE_RC" "bootstrap.sh succeeds when .bak and .bak.<ts>.<pid>(.1) collide"
assert_symlink "${COLLIDE_HOME}/.inputrc" "${SANDBOX_REPO}/bash/inputrc.symlink" \
  "bootstrap.sh created ~/.inputrc symlink after collision backup"
RUNNER_PID="$(cat "${COLLIDE_HOME}/.runner_pid" 2>/dev/null || true)"
COLLIDE_BAK2=$(find "${COLLIDE_HOME}" -maxdepth 1 -name ".inputrc.bak.*.${RUNNER_PID}.2" 2>/dev/null | head -n 1 || true)
assert_file_exists "$COLLIDE_BAK2" "bootstrap.sh incremented collision suffix to .bak.<ts>.<pid>.2"
if [[ -f "$COLLIDE_BAK2" ]]; then
  assert_eq "ORIGINAL_INPUTRC_DATA" "$(cat "$COLLIDE_BAK2")" \
    "Collision backup .bak.<ts>.<pid>.2 preserved original ~/.inputrc content"
fi
assert_eq "EXISTING_BAK_DATA" "$(cat "${COLLIDE_HOME}/.inputrc.bak")" \
  "Pre-existing ~/.inputrc.bak was not overwritten during collision"

# 8c. setup_directories skipping symlinked directories without chmod-ing targets
SYMDIR_HOME="${ROOT_SANDBOX_HOME}/symdir_home"
make_sub_sandbox "symdir_home"
mkdir -p "${SYMDIR_HOME}/victim_saves" "${SYMDIR_HOME}/victim_emacs"
chmod 755 "${SYMDIR_HOME}/victim_saves" "${SYMDIR_HOME}/victim_emacs"
printf 'keep_saves\n' > "${SYMDIR_HOME}/victim_saves/marker.txt"
printf 'keep_emacs\n' > "${SYMDIR_HOME}/victim_emacs/state.txt"
ln -s "${SYMDIR_HOME}/victim_saves" "${SYMDIR_HOME}/.saves"
ln -s "${SYMDIR_HOME}/victim_emacs" "${SYMDIR_HOME}/.local/state/emacs"

SYMDIR_RC=0
HOME="${SYMDIR_HOME}" \
  XDG_STATE_HOME="${SYMDIR_HOME}/.local/state" \
  DOTFILES_SKIP_OS_SETUP=1 \
  DOTFILES_LOG_DIR="${SYMDIR_HOME}/logs" \
  PATH="${SANDBOX_HOME}/mock_bin:${PATH}" \
  "${SANDBOX_REPO}/bootstrap.sh" >/dev/null 2>&1 || SYMDIR_RC=$?
assert_eq 0 "$SYMDIR_RC" "bootstrap.sh succeeds when ~/.saves and XDG_STATE_HOME/emacs are symlinks"
assert_symlink "${SYMDIR_HOME}/.saves" "${SYMDIR_HOME}/victim_saves" \
  "setup_directories left symlinked ~/.saves intact"
assert_file_mode "${SYMDIR_HOME}/victim_saves" "755" \
  "setup_directories did not chmod symlink target of ~/.saves"
assert_symlink "${SYMDIR_HOME}/.local/state/emacs" "${SYMDIR_HOME}/victim_emacs" \
  "setup_directories left symlinked XDG_STATE_HOME/emacs intact"
assert_file_mode "${SYMDIR_HOME}/victim_emacs" "755" \
  "setup_directories did not chmod symlink target of XDG_STATE_HOME/emacs"
assert_file_mode "${SYMDIR_HOME}/.config/shell" "700" \
  "setup_directories still enforced 0700 on real ~/.config/shell"

# 8d. DOTFILES_SKIP_OS_SETUP=0 dispatches to os/$(uname -s)/install.sh and runs sudo -k
OSDISP_HOME="${ROOT_SANDBOX_HOME}/os_dispatch_home"
make_sub_sandbox "os_dispatch_home"
OSDISP_BIN="${OSDISP_HOME}/mock_bin"
OSDISP_TRACES="${OSDISP_HOME}/traces"
mkdir -p "$OSDISP_BIN" "$OSDISP_TRACES"

cat > "${OSDISP_BIN}/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/sudo.log"
if [[ "${1:-}" == "-n" && "${2:-}" == "-v" ]]; then
  exit 0
fi
if [[ "${1:-}" == "-k" ]]; then
  exit 0
fi
if [[ "${1:-}" == "-n" ]]; then
  shift
  exec "$@"
fi
exit 0
EOF
cat > "${OSDISP_BIN}/dpkg" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/dpkg.log"
if [[ "${1:-}" == "-s" && "${2:-}" == "tmux" ]]; then
  exit 0
fi
exit 1
EOF
cat > "${OSDISP_BIN}/apt-get" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/apt.log"
printf 'mock apt-get %s\n' "$*"
exit 0
EOF
cat > "${OSDISP_BIN}/defaults" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/defaults.log"
exit 0
EOF
cat > "${OSDISP_BIN}/nvram" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/nvram.log"
exit 0
EOF
cat > "${OSDISP_BIN}/killall" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/killall.log"
exit 0
EOF
chmod +x "${OSDISP_BIN}"/{sudo,dpkg,apt-get,defaults,nvram,killall}

OSDISP_RC=0
HOME="${OSDISP_HOME}" \
  DOTFILES_SKIP_OS_SETUP=0 \
  DOTFILES_LOG_DIR="${OSDISP_HOME}/logs" \
  TEST_TRACE_DIR="${OSDISP_TRACES}" \
  PATH="${OSDISP_BIN}:${PATH}" \
  "${SANDBOX_REPO}/bootstrap.sh" >/dev/null 2>&1 || OSDISP_RC=$?
assert_eq 0 "$OSDISP_RC" "bootstrap.sh with DOTFILES_SKIP_OS_SETUP=0 exited cleanly"
assert_file_exists "${OSDISP_HOME}/logs/os.install.log" "DOTFILES_SKIP_OS_SETUP=0 created os.install.log"
assert_file_mode "${OSDISP_HOME}/logs/os.install.log" "600" "os.install.log created with strict mode 0600"
SUDO_TRACE="$(cat "${OSDISP_TRACES}/sudo.log" 2>/dev/null || true)"
assert_contains "-n -v" "$SUDO_TRACE" "bootstrap.sh checked sudo credentials via sudo -n -v"
assert_contains "-k" "$SUDO_TRACE" "bootstrap.sh invalidated sudo credentials via sudo -k"
if [[ "$(uname -s)" == "Linux" ]]; then
  APT_TRACE="$(cat "${OSDISP_TRACES}/apt.log" 2>/dev/null || true)"
  assert_contains "update -q -y" "$APT_TRACE" "DOTFILES_SKIP_OS_SETUP=0 dispatched to os/Linux/install.sh (apt-get update)"
  assert_contains "install -q -y" "$APT_TRACE" "DOTFILES_SKIP_OS_SETUP=0 dispatched to os/Linux/install.sh (apt-get install)"
elif [[ "$(uname -s)" == "Darwin" ]]; then
  DEF_TRACE="$(cat "${OSDISP_TRACES}/defaults.log" 2>/dev/null || true)"
  assert_contains "NSWindowResizeTime" "$DEF_TRACE" "DOTFILES_SKIP_OS_SETUP=0 dispatched to os/Darwin/install.sh"
fi

# ------------------------------------------------------------------------------
# 9. OS Installer Behavioral Execution (os/Linux/install.sh & os/Darwin/install.sh)
# ------------------------------------------------------------------------------
info "9. Executing os/Linux/install.sh and os/Darwin/install.sh in Sandboxes"

# 9a. os/Linux/install.sh: missing packages vs all installed vs symlinked log refusal
LIN_OS_HOME="${ROOT_SANDBOX_HOME}/linux_os_home"
make_sub_sandbox "linux_os_home"
LIN_OS_BIN="${LIN_OS_HOME}/mock_bin"
LIN_OS_TRACES="${LIN_OS_HOME}/traces"
mkdir -p "$LIN_OS_BIN" "$LIN_OS_TRACES" "${LIN_OS_HOME}/logs"
chmod 700 "${LIN_OS_HOME}/logs"

cat > "${LIN_OS_BIN}/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/sudo.log"
if [[ "${1:-}" == "-n" ]]; then
  shift
fi
exec "$@"
EOF
cat > "${LIN_OS_BIN}/dpkg" <<'EOF'
#!/usr/bin/env bash
if [[ "${DPKG_ALL_INSTALLED:-0}" == "1" ]]; then
  exit 0
fi
if [[ "${1:-}" == "-s" && "${2:-}" == "tmux" ]]; then
  exit 0
fi
exit 1
EOF
cat > "${LIN_OS_BIN}/apt-get" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/apt.log"
printf 'apt-get ran: %s\n' "$*"
exit 0
EOF
chmod +x "${LIN_OS_BIN}"/{sudo,dpkg,apt-get}

LIN_RC=0
HOME="${LIN_OS_HOME}" \
  DOTFILES_ROOT="${SANDBOX_REPO}" \
  DOTFILES_LOG_DIR="${LIN_OS_HOME}/logs" \
  TEST_TRACE_DIR="${LIN_OS_TRACES}" \
  DPKG_ALL_INSTALLED=0 \
  PATH="${LIN_OS_BIN}:${PATH}" \
  bash "${SANDBOX_REPO}/os/Linux/install.sh" >/dev/null 2>&1 || LIN_RC=$?
assert_eq 0 "$LIN_RC" "os/Linux/install.sh exited 0 with shimmed apt-get/dpkg/sudo"
assert_file_mode "${LIN_OS_HOME}/logs/os.install.log" "600" "os/Linux/install.sh enforced mode 0600 on os.install.log"
LIN_APT_LOG="$(cat "${LIN_OS_TRACES}/apt.log" 2>/dev/null || true)"
assert_contains "update -q -y" "$LIN_APT_LOG" "os/Linux/install.sh ran apt-get update"
assert_contains "emacs-nox" "$LIN_APT_LOG" "os/Linux/install.sh requested missing package emacs-nox"
assert_contains "jq" "$LIN_APT_LOG" "os/Linux/install.sh requested missing package jq"
assert_not_contains "tmux" "$LIN_APT_LOG" "os/Linux/install.sh skipped already-installed package tmux"
assert_contains "apt-get ran: install -q -y" "$(cat "${LIN_OS_HOME}/logs/os.install.log")" \
  "os/Linux/install.sh logged apt-get install output to os.install.log"

rm -f "${LIN_OS_TRACES}/apt.log"
LIN_ALL_RC=0
HOME="${LIN_OS_HOME}" \
  DOTFILES_ROOT="${SANDBOX_REPO}" \
  DOTFILES_LOG_DIR="${LIN_OS_HOME}/logs" \
  TEST_TRACE_DIR="${LIN_OS_TRACES}" \
  DPKG_ALL_INSTALLED=1 \
  PATH="${LIN_OS_BIN}:${PATH}" \
  bash "${SANDBOX_REPO}/os/Linux/install.sh" >/dev/null 2>&1 || LIN_ALL_RC=$?
assert_eq 0 "$LIN_ALL_RC" "os/Linux/install.sh exited 0 when all packages are installed"
assert_not_exists "${LIN_OS_TRACES}/apt.log" "os/Linux/install.sh skipped apt-get when all packages present"

rm -f "${LIN_OS_HOME}/logs/os.install.log"
ln -s "${LIN_OS_HOME}/evil_linux_log_target" "${LIN_OS_HOME}/logs/os.install.log"
LIN_SYM_RC=0
LIN_SYM_OUT=$(
  HOME="${LIN_OS_HOME}" \
    DOTFILES_ROOT="${SANDBOX_REPO}" \
    DOTFILES_LOG_DIR="${LIN_OS_HOME}/logs" \
    TEST_TRACE_DIR="${LIN_OS_TRACES}" \
    PATH="${LIN_OS_BIN}:${PATH}" \
    bash "${SANDBOX_REPO}/os/Linux/install.sh" 2>&1
) || LIN_SYM_RC=$?
assert_nonzero "$LIN_SYM_RC" "os/Linux/install.sh refused symlinked os.install.log"
assert_contains "Refusing to write to symlinked log file" "$LIN_SYM_OUT" \
  "os/Linux/install.sh emitted symlink log refusal error"
assert_not_exists "${LIN_OS_HOME}/evil_linux_log_target" \
  "os/Linux/install.sh did not create symlink target file"

# 9b. os/Darwin/install.sh: non-TTY vs TTY killall/sudo guard + defaults + symlink log refusal
DAR_OS_HOME="${ROOT_SANDBOX_HOME}/darwin_os_home"
make_sub_sandbox "darwin_os_home"
DAR_OS_BIN="${DAR_OS_HOME}/mock_bin"
DAR_OS_TRACES="${DAR_OS_HOME}/traces"
mkdir -p "$DAR_OS_BIN" "$DAR_OS_TRACES" "${DAR_OS_HOME}/logs"
chmod 700 "${DAR_OS_HOME}/logs"

cat > "${DAR_OS_BIN}/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/sudo.log"
if [[ "${1:-}" == "-n" && "${2:-}" == "-v" ]]; then
  exit "${SUDO_NV_RC:-1}"
fi
if [[ "${1:-}" == "-v" || "${1:-}" == "-k" ]]; then
  exit 0
fi
if [[ "${1:-}" == "-n" ]]; then
  shift
  exec "$@"
fi
exit 0
EOF
cat > "${DAR_OS_BIN}/defaults" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/defaults.log"
exit 0
EOF
cat > "${DAR_OS_BIN}/nvram" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/nvram.log"
exit 0
EOF
cat > "${DAR_OS_BIN}/killall" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${TEST_TRACE_DIR}/killall.log"
exit 0
EOF
chmod +x "${DAR_OS_BIN}"/{sudo,defaults,nvram,killall}

DAR_NONTTY_RC=0
HOME="${DAR_OS_HOME}" \
  DOTFILES_ROOT="${SANDBOX_REPO}" \
  DOTFILES_LOG_DIR="${DAR_OS_HOME}/logs" \
  TEST_TRACE_DIR="${DAR_OS_TRACES}" \
  PATH="${DAR_OS_BIN}:${PATH}" \
  bash "${SANDBOX_REPO}/os/Darwin/install.sh" </dev/null >/dev/null 2>&1 || DAR_NONTTY_RC=$?
assert_eq 0 "$DAR_NONTTY_RC" "os/Darwin/install.sh exited 0 in non-TTY mode"
assert_file_mode "${DAR_OS_HOME}/logs/os.install.log" "600" "os/Darwin/install.sh created os.install.log with mode 0600"
DAR_DEF_LOG="$(cat "${DAR_OS_TRACES}/defaults.log" 2>/dev/null || true)"
assert_contains "write NSGlobalDomain NSWindowResizeTime -float 0.001" "$DAR_DEF_LOG" \
  "os/Darwin/install.sh applied NSWindowResizeTime defaults"
assert_contains "write com.apple.screencapture location -string ${DAR_OS_HOME}/Desktop" "$DAR_DEF_LOG" \
  "os/Darwin/install.sh configured screencapture path under HOME"
assert_contains "write com.apple.dock tilesize -int 36" "$DAR_DEF_LOG" \
  "os/Darwin/install.sh configured Dock tilesize"
DAR_SUDO_LOG="$(cat "${DAR_OS_TRACES}/sudo.log" 2>/dev/null || true)"
assert_contains "-n nvram SystemAudioVolume=" "$DAR_SUDO_LOG" \
  "os/Darwin/install.sh invoked sudo -n nvram"
assert_contains "-k" "$DAR_SUDO_LOG" "os/Darwin/install.sh invoked sudo -k"
assert_not_contains "-v" "$DAR_SUDO_LOG" "os/Darwin/install.sh skipped interactive sudo -v on non-TTY"
assert_not_exists "${DAR_OS_TRACES}/killall.log" "os/Darwin/install.sh skipped killall on non-TTY"

# TTY execution of os/Darwin/install.sh via pty.openpty()
rm -f "${DAR_OS_TRACES}/sudo.log" "${DAR_OS_TRACES}/defaults.log" "${DAR_OS_TRACES}/killall.log"
DAR_TTY_RC=0
python3 - "${SANDBOX_REPO}/os/Darwin/install.sh" "${DAR_OS_HOME}" "${DAR_OS_BIN}" "${DAR_OS_TRACES}" <<'PY' || DAR_TTY_RC=$?
import os, pty, select, subprocess, sys, time

script, home, mock_bin, trace_dir = sys.argv[1:5]
master, slave = pty.openpty()
env = os.environ.copy()
env["HOME"] = home
env["DOTFILES_ROOT"] = os.path.dirname(os.path.dirname(os.path.dirname(script)))
env["DOTFILES_LOG_DIR"] = os.path.join(home, "logs")
env["TEST_TRACE_DIR"] = trace_dir
env["SUDO_NV_RC"] = "1"
env["PATH"] = mock_bin + ":" + env.get("PATH", "")

proc = subprocess.Popen(
    ["bash", script],
    stdin=slave,
    stdout=slave,
    stderr=slave,
    env=env,
    close_fds=True,
)
os.close(slave)
deadline = time.time() + 5.0
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.5)
    if master in r:
        try:
            data = os.read(master, 4096)
            if not data:
                break
        except OSError:
            break
    elif proc.poll() is not None:
        break
if proc.poll() is None:
    proc.kill()
os.close(master)
sys.exit(proc.wait())
PY
assert_eq 0 "$DAR_TTY_RC" "os/Darwin/install.sh exited 0 in real PTY mode"
DAR_TTY_SUDO="$(cat "${DAR_OS_TRACES}/sudo.log" 2>/dev/null || true)"
assert_contains "-v" "$DAR_TTY_SUDO" "os/Darwin/install.sh ran sudo -v on TTY when sudo -n -v failed"
DAR_KILLALL="$(cat "${DAR_OS_TRACES}/killall.log" 2>/dev/null || true)"
assert_contains "Finder" "$DAR_KILLALL" "os/Darwin/install.sh invoked killall Finder on TTY"
assert_contains "Dock" "$DAR_KILLALL" "os/Darwin/install.sh invoked killall Dock on TTY"
assert_contains "SystemUIServer" "$DAR_KILLALL" "os/Darwin/install.sh invoked killall SystemUIServer on TTY"

rm -f "${DAR_OS_HOME}/logs/os.install.log" "${DAR_OS_TRACES}/defaults.log"
ln -s "${DAR_OS_HOME}/evil_darwin_log_target" "${DAR_OS_HOME}/logs/os.install.log"
DAR_SYM_RC=0
DAR_SYM_OUT=$(
  HOME="${DAR_OS_HOME}" \
    DOTFILES_ROOT="${SANDBOX_REPO}" \
    DOTFILES_LOG_DIR="${DAR_OS_HOME}/logs" \
    TEST_TRACE_DIR="${DAR_OS_TRACES}" \
    PATH="${DAR_OS_BIN}:${PATH}" \
    bash "${SANDBOX_REPO}/os/Darwin/install.sh" </dev/null 2>&1
) || DAR_SYM_RC=$?
assert_nonzero "$DAR_SYM_RC" "os/Darwin/install.sh refused symlinked os.install.log"
assert_contains "Refusing to write to symlinked log file" "$DAR_SYM_OUT" \
  "os/Darwin/install.sh emitted symlink log refusal error"
assert_not_exists "${DAR_OS_TRACES}/defaults.log" "os/Darwin/install.sh aborted before running defaults on symlinked log"
assert_not_exists "${DAR_OS_HOME}/evil_darwin_log_target" "os/Darwin/install.sh did not create symlink target file"

# ------------------------------------------------------------------------------
# 10. Full Login / Interactive Shell Chain, SSH+TTY Auto-Tmux, PATH & NVM
# ------------------------------------------------------------------------------
info "10. Testing Login Shell Chain, SSH+TTY Auto-Tmux, PATH & Lazy NVM"

# 10a. Full login shell chain: bash -l -> .bash_profile -> .profile
LOGIN_RC=0
LOGIN_OUT=$(
  env -i HOME="${SANDBOX_HOME}" PATH="/usr/local/bin:/usr/bin:/bin" LANG="" LC_ALL="" \
    bash -l -c '
      echo "PROF=${DOTFILES_PROFILE_LOADED:-}"
      echo "ED=${EDITOR:-}"
      echo "LANG=${LANG:-}"
      echo "PATH=${PATH}"
      if declare -F path_prepend >/dev/null 2>&1; then
        echo "HELPER_LEAK=1"
      else
        echo "HELPER_CLEAN=1"
      fi
    ' 2>&1
) || LOGIN_RC=$?
assert_eq 0 "$LOGIN_RC" "Login shell (bash -l) executed .bash_profile -> .profile cleanly"
assert_contains "PROF=1" "$LOGIN_OUT" "bash -l loaded .profile via .bash_profile"
assert_contains "ED=emacsclient -nw" "$LOGIN_OUT" "bash -l exported EDITOR from .profile"
assert_contains "LANG=en_US.UTF-8" "$LOGIN_OUT" "bash -l applied LANG fallback en_US.UTF-8"
assert_contains "${SANDBOX_HOME}/.bin" "$LOGIN_OUT" "bash -l added ~/.bin to PATH"
assert_contains "HELPER_CLEAN=1" "$LOGIN_OUT" "bash -l unset path_prepend helper after .profile"

# 10b. Login interactive shell chain: bash -l -i -> .bash_profile -> .profile -> .bashrc -> .bashrc.d/*.sh
LOGIN_INT_RC=0
LOGIN_INT_OUT=$(
  env -i HOME="${SANDBOX_HOME}" PATH="/usr/local/bin:/usr/bin:/bin" TERM="xterm-256color" \
    bash -l -i -c '
      shopt -s expand_aliases
      echo "PROF=${DOTFILES_PROFILE_LOADED:-}"
      echo "CLI=${CLICOLOR:-}"
      echo "LESS=${LESS:-}"
      alias g >/dev/null 2>&1 && echo "ALIAS_G=1"
      declare -F _run_precmd_functions >/dev/null 2>&1 && echo "PRECMD=1"
      [[ -n "${PS1:-}" ]] && echo "PS1_SET=1"
    ' 2>&1
) || LOGIN_INT_RC=$?
assert_eq 0 "$LOGIN_INT_RC" "Login interactive shell (bash -l -i) initialized full chain cleanly"
assert_contains "PROF=1" "$LOGIN_INT_OUT" "bash -l -i loaded .profile"
assert_contains "CLI=yes" "$LOGIN_INT_OUT" "bash -l -i loaded colors.sh"
assert_contains "LESS=-R" "$LOGIN_INT_OUT" "bash -l -i loaded less.sh"
assert_contains "ALIAS_G=1" "$LOGIN_INT_OUT" "bash -l -i loaded aliases.sh"
assert_contains "PRECMD=1" "$LOGIN_INT_OUT" "bash -l -i loaded prompt.sh"
assert_contains "PS1_SET=1" "$LOGIN_INT_OUT" "bash -l -i initialized PS1"

# 10c. SSH + TTY auto-tmux path in bashrc.symlink (real PTY + shimmed tmux)
TMUX_SHIM_DIR="${SANDBOX_HOME}/tmux_shim_bin"
mkdir -p "$TMUX_SHIM_DIR"
TMUX_EXEC_LOG="${SANDBOX_HOME}/tmux_exec.log"
cat > "${TMUX_SHIM_DIR}/tmux" <<'EOF'
#!/usr/bin/env bash
printf 'TERM=%s ARGS=%s\n' "${TERM:-}" "$*" >> "${TEST_TMUX_LOG}"
exit 0
EOF
chmod +x "${TMUX_SHIM_DIR}/tmux"

SSH_TMUX_RC=0
python3 - "${SANDBOX_HOME}" "${TMUX_SHIM_DIR}" "${TMUX_EXEC_LOG}" <<'PY' || SSH_TMUX_RC=$?
import fcntl, os, pty, select, subprocess, sys, termios, time

home, shim_dir, log_path = sys.argv[1:4]
master, slave = pty.openpty()

def preexec():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

env = {
    "HOME": home,
    "PATH": shim_dir + ":/usr/local/bin:/usr/bin:/bin",
    "TERM": "vt100",
    "SSH_CONNECTION": "10.0.0.1 54321 10.0.0.2 22",
    "DOTFILES_TMUX_SESSION": "work",
    "TEST_TMUX_LOG": log_path,
}
proc = subprocess.Popen(
    ["bash", "-i"],
    stdin=slave,
    stdout=slave,
    stderr=slave,
    env=env,
    preexec_fn=preexec,
    close_fds=True,
)
os.close(slave)
deadline = time.time() + 5.0
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.5)
    if master in r:
        try:
            if not os.read(master, 4096):
                break
        except OSError:
            break
    elif proc.poll() is not None:
        break
if proc.poll() is None:
    proc.kill()
os.close(master)
sys.exit(proc.wait())
PY
assert_eq 0 "$SSH_TMUX_RC" "SSH+TTY auto-tmux exec path exited cleanly via shimmed tmux"
TMUX_EXEC_OUT="$(cat "$TMUX_EXEC_LOG" 2>/dev/null || true)"
assert_contains "TERM=xterm-256color" "$TMUX_EXEC_OUT" "SSH+TTY auto-tmux upgraded TERM to xterm-256color"
assert_contains "ARGS=-u -2 new-session -A -s work" "$TMUX_EXEC_OUT" \
  "SSH+TTY auto-tmux exec'd tmux with expected flags and DOTFILES_TMUX_SESSION"

# Verify NO auto-attach when already inside TMUX (on SSH + real PTY)
rm -f "$TMUX_EXEC_LOG"
IN_TMUX_OUT=$(
  python3 - "${SANDBOX_HOME}" "${TMUX_SHIM_DIR}" "${TMUX_EXEC_LOG}" <<'PY'
import fcntl, os, pty, select, subprocess, sys, termios, time

home, shim_dir, log_path = sys.argv[1:4]
master, slave = pty.openpty()

def preexec():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

env = {
    "HOME": home,
    "PATH": shim_dir + ":/usr/local/bin:/usr/bin:/bin",
    "TERM": "screen-256color",
    "SSH_CONNECTION": "10.0.0.1 54321 10.0.0.2 22",
    "TMUX": "/tmp/tmux-1000/default,123,0",
    "TEST_TMUX_LOG": log_path,
}
proc = subprocess.Popen(
    ["bash", "-i", "-c", "echo NO_REATTACH_OK"],
    stdin=slave,
    stdout=slave,
    stderr=slave,
    env=env,
    preexec_fn=preexec,
    close_fds=True,
)
os.close(slave)
chunks = []
deadline = time.time() + 5.0
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.5)
    if master in r:
        try:
            data = os.read(master, 4096)
            if not data:
                break
            chunks.append(data.decode("utf-8", errors="replace"))
        except OSError:
            break
    elif proc.poll() is not None:
        break
if proc.poll() is None:
    proc.kill()
os.close(master)
rc = proc.wait()
print("".join(chunks))
sys.exit(rc)
PY
)
assert_contains "NO_REATTACH_OK" "$IN_TMUX_OUT" "SSH+TTY inside TMUX proceeded to bash -i without exec tmux"
assert_not_exists "$TMUX_EXEC_LOG" "SSH+TTY inside TMUX did not invoke tmux"

# Verify NO auto-attach when SSH_CONNECTION is set without TTY
rm -f "$TMUX_EXEC_LOG"
NONTTY_TMUX_OUT=$(
  env -i HOME="${SANDBOX_HOME}" PATH="${TMUX_SHIM_DIR}:/usr/local/bin:/usr/bin:/bin" \
    TERM="xterm" SSH_CONNECTION="10.0.0.1 1 10.0.0.2 22" TEST_TMUX_LOG="${TMUX_EXEC_LOG}" \
    bash -i -c 'echo NONTTY_NO_TMUX' </dev/null 2>&1
)
assert_contains "NONTTY_NO_TMUX" "$NONTTY_TMUX_OUT" "SSH without TTY proceeded to bash -i"
assert_not_exists "$TMUX_EXEC_LOG" "SSH without TTY did not invoke tmux"

# 10d. Positive PATH & tool init (~/.local/bin, ~/.cargo/env, $PNPM_HOME/bin, lazy _load_nvm)
TOOLS_HOME="${ROOT_SANDBOX_HOME}/tools_home"
make_sub_sandbox "tools_home"
HOME="${TOOLS_HOME}" DOTFILES_SKIP_OS_SETUP=1 DOTFILES_LOG_DIR="${TOOLS_HOME}/logs" \
  PATH="${SANDBOX_HOME}/mock_bin:${PATH}" "${SANDBOX_REPO}/bootstrap.sh" >/dev/null 2>&1
mkdir -p "${TOOLS_HOME}/.local/bin" "${TOOLS_HOME}/.cargo/bin" "${TOOLS_HOME}/.local/share/pnpm/bin" "${TOOLS_HOME}/.nvm"
cat > "${TOOLS_HOME}/.cargo/env" <<'EOF'
export CARGO_TEST_SOURCED=1
export PATH="${HOME}/.cargo/bin${PATH:+:$PATH}"
EOF
cat > "${TOOLS_HOME}/.nvm/nvm.sh" <<'EOF'
export NVM_SH_SOURCED=1
nvm() { echo "REAL_NVM:$*"; }
node() { echo "REAL_NODE:$*"; }
EOF
cat > "${TOOLS_HOME}/.nvm/bash_completion" <<'EOF'
export NVM_COMP_SOURCED=1
EOF

TOOLS_RC=0
TOOLS_OUT=$(
  env -u SSH_CONNECTION -u TMUX HOME="${TOOLS_HOME}" bash -i -c '
    echo "PATH=${PATH}"
    echo "CARGO=${CARGO_TEST_SOURCED:-0}"
    echo "PNPM=${PNPM_HOME:-}"
    if declare -F _load_nvm >/dev/null 2>&1; then
      echo "LAZY_NVM_BEFORE=1"
    fi
    node --version
    echo "NVM_SH=${NVM_SH_SOURCED:-0}"
    echo "NVM_COMP=${NVM_COMP_SOURCED:-0}"
    if declare -F _load_nvm >/dev/null 2>&1; then
      echo "LAZY_NVM_AFTER=1"
    else
      echo "LAZY_NVM_AFTER=0"
    fi
  ' 2>&1
) || TOOLS_RC=$?
assert_eq 0 "$TOOLS_RC" "Positive PATH/Cargo/PNPM/NVM subshell exited cleanly"
assert_contains "${TOOLS_HOME}/.local/bin" "$TOOLS_OUT" "bashrc/profile added ~/.local/bin to PATH"
assert_contains "${TOOLS_HOME}/.cargo/bin" "$TOOLS_OUT" "bashrc/profile sourced ~/.cargo/env into PATH"
assert_contains "CARGO=1" "$TOOLS_OUT" "bashrc/profile executed ~/.cargo/env"
assert_contains "${TOOLS_HOME}/.local/share/pnpm/bin" "$TOOLS_OUT" "bashrc added \$PNPM_HOME/bin to PATH"
assert_contains "LAZY_NVM_BEFORE=1" "$TOOLS_OUT" "bashrc registered lazy _load_nvm before first node call"
assert_contains "REAL_NODE:--version" "$TOOLS_OUT" "Lazy node stub loaded nvm.sh and forwarded args"
assert_contains "NVM_SH=1" "$TOOLS_OUT" "_load_nvm sourced nvm.sh"
assert_contains "NVM_COMP=1" "$TOOLS_OUT" "_load_nvm sourced nvm bash_completion"
assert_contains "LAZY_NVM_AFTER=0" "$TOOLS_OUT" "_load_nvm self-unset after loading NVM"

# ------------------------------------------------------------------------------
# 11. Platform Modules Behavioral Tests (platform/Linux.sh & platform/Darwin.sh)
# ------------------------------------------------------------------------------
info "11. Testing platform/Linux.sh and platform/Darwin.sh Behavior"

# 11a. platform/Linux.sh: Flatpak/Snap PATHs, brew cache hit/invalidation/symlink refusal, command_not_found_handle
LPLAT_HOME="${ROOT_SANDBOX_HOME}/linux_plat_home"
make_sub_sandbox "linux_plat_home"
mkdir -p "${LPLAT_HOME}/.local/share/flatpak/exports/bin" "${LPLAT_HOME}/.linuxbrew/bin"
chmod 700 "${LPLAT_HOME}/.linuxbrew" "${LPLAT_HOME}/.linuxbrew/bin"
BREW_COUNTER="${LPLAT_HOME}/brew_calls"
cat > "${LPLAT_HOME}/.linuxbrew/bin/brew" <<'EOF'
#!/usr/bin/env bash
c=0
[[ -f "${TEST_BREW_COUNTER}" ]] && c="$(cat "${TEST_BREW_COUNTER}")"
printf '%d\n' "$((c + 1))" > "${TEST_BREW_COUNTER}"
printf 'export LINUXBREW_VAR="v1";\n'
EOF
chmod 700 "${LPLAT_HOME}/.linuxbrew/bin/brew"

# Cold cache run
LPLAT_1=$(
  HOME="${LPLAT_HOME}" XDG_CACHE_HOME="${LPLAT_HOME}/.cache" TEST_BREW_COUNTER="${BREW_COUNTER}" \
    PATH="/usr/bin:/bin" \
    bash -c '
      OSTYPE=linux-gnu
      source "$1"
      echo "PATH=${PATH}"
      echo "BREW=${LINUXBREW_VAR:-}"
    ' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Linux.sh" 2>&1
)
assert_contains "${LPLAT_HOME}/.local/share/flatpak/exports/bin" "$LPLAT_1" \
  "platform/Linux.sh added user flatpak exports/bin to PATH"
if [[ -d "/snap/bin" ]]; then
  assert_contains "/snap/bin" "$LPLAT_1" "platform/Linux.sh added /snap/bin when present"
else
  assert_not_contains "/snap/bin" "$LPLAT_1" "platform/Linux.sh omitted /snap/bin when absent"
fi
assert_contains "BREW=v1" "$LPLAT_1" "platform/Linux.sh evaluated Linuxbrew shellenv on cold cache"
assert_eq "1" "$(cat "$BREW_COUNTER" 2>/dev/null || echo 0)" \
  "platform/Linux.sh invoked brew once on cold cache"
L_BREW_CACHE=$(find "${LPLAT_HOME}/.cache/dotfiles" -maxdepth 1 -name "brew_shellenv_*.cache" 2>/dev/null | head -n 1 || true)
assert_file_exists "$L_BREW_CACHE" "platform/Linux.sh created brew_shellenv cache file"
if [[ -n "$L_BREW_CACHE" ]]; then
  assert_file_mode "$L_BREW_CACHE" "600" "Linux brew cache created with mode 0600"
fi

# Warm cache hit (must NOT re-run brew)
LPLAT_2=$(
  HOME="${LPLAT_HOME}" XDG_CACHE_HOME="${LPLAT_HOME}/.cache" TEST_BREW_COUNTER="${BREW_COUNTER}" \
    bash -c '
      OSTYPE=linux-gnu
      source "$1"
      echo "BREW=${LINUXBREW_VAR:-}"
    ' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Linux.sh" 2>&1
)
assert_contains "BREW=v1" "$LPLAT_2" "platform/Linux.sh sourced cached Linuxbrew env on warm hit"
assert_eq "1" "$(cat "$BREW_COUNTER" 2>/dev/null || echo 0)" \
  "platform/Linux.sh did NOT re-invoke brew on warm cache hit"

# mtime invalidation when brew binary is newer than cache
cat > "${LPLAT_HOME}/.linuxbrew/bin/brew" <<'EOF'
#!/usr/bin/env bash
c=0
[[ -f "${TEST_BREW_COUNTER}" ]] && c="$(cat "${TEST_BREW_COUNTER}")"
printf '%d\n' "$((c + 1))" > "${TEST_BREW_COUNTER}"
printf 'export LINUXBREW_VAR="v2";\n'
EOF
chmod 700 "${LPLAT_HOME}/.linuxbrew/bin/brew"
python3 -c 'import os, sys, time; t=time.time()+10; os.utime(sys.argv[1], (t, t))' "${LPLAT_HOME}/.linuxbrew/bin/brew"

LPLAT_3=$(
  HOME="${LPLAT_HOME}" XDG_CACHE_HOME="${LPLAT_HOME}/.cache" TEST_BREW_COUNTER="${BREW_COUNTER}" \
    bash -c '
      OSTYPE=linux-gnu
      source "$1"
      echo "BREW=${LINUXBREW_VAR:-}"
    ' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Linux.sh" 2>&1
)
assert_contains "BREW=v2" "$LPLAT_3" "platform/Linux.sh invalidated brew cache when brew binary was newer"
assert_eq "2" "$(cat "$BREW_COUNTER" 2>/dev/null || echo 0)" \
  "platform/Linux.sh re-invoked brew once upon mtime invalidation"

# Symlinked brew_cache refusal
if [[ -n "$L_BREW_CACHE" ]]; then
  rm -f "$L_BREW_CACHE"
  printf 'export PWNED_BREW_CACHE=1;\n' > "${LPLAT_HOME}/evil_brew_cache"
  ln -s "${LPLAT_HOME}/evil_brew_cache" "$L_BREW_CACHE"
  cat > "${LPLAT_HOME}/.linuxbrew/bin/brew" <<'EOF'
#!/usr/bin/env bash
c=0
[[ -f "${TEST_BREW_COUNTER}" ]] && c="$(cat "${TEST_BREW_COUNTER}")"
printf '%d\n' "$((c + 1))" > "${TEST_BREW_COUNTER}"
printf 'export LINUXBREW_VAR="v3_eval";\n'
EOF
  chmod 700 "${LPLAT_HOME}/.linuxbrew/bin/brew"

  LPLAT_4=$(
    HOME="${LPLAT_HOME}" XDG_CACHE_HOME="${LPLAT_HOME}/.cache" TEST_BREW_COUNTER="${BREW_COUNTER}" \
      bash -c '
        OSTYPE=linux-gnu
        source "$1"
        echo "BREW=${LINUXBREW_VAR:-}"
        echo "PWNED=${PWNED_BREW_CACHE:-0}"
      ' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Linux.sh" 2>&1
  )
  assert_contains "BREW=v3_eval" "$LPLAT_4" "platform/Linux.sh fell back to eval when brew_cache was a symlink"
  assert_contains "PWNED=0" "$LPLAT_4" "platform/Linux.sh refused to source symlinked brew_cache"
  assert_contains "PWNED_BREW_CACHE=1" "$(cat "${LPLAT_HOME}/evil_brew_cache")" \
    "platform/Linux.sh did not overwrite symlinked brew_cache target"
fi

# command_not_found_handle preservation & fallback
CNF_OUT=$(
  HOME="${LPLAT_HOME}" XDG_CACHE_HOME="${LPLAT_HOME}/.cache" \
    bash -c '
      OSTYPE=linux-gnu
      command_not_found_handle() { echo "CUSTOM_CNF:$1"; return 42; }
      source "$1"
      command_not_found_handle testcmd
    ' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Linux.sh" 2>&1
) || CNF_RC=$?
assert_eq 42 "${CNF_RC:-0}" "platform/Linux.sh preserved pre-existing command_not_found_handle return code"
assert_contains "CUSTOM_CNF:testcmd" "$CNF_OUT" "platform/Linux.sh did not overwrite pre-existing command_not_found_handle"

# 11b. platform/Darwin.sh: Homebrew cache/env/OPENBLAS, Emacs.app PATH, Emacs.clr typedstream cleanup
DPLAT_HOME="${ROOT_SANDBOX_HOME}/darwin_plat_home"
make_sub_sandbox "darwin_plat_home"
mkdir -p "${DPLAT_HOME}/homebrew/bin" "${DPLAT_HOME}/homebrew/opt/openblas" \
  "${DPLAT_HOME}/Library/Colors" "${DPLAT_HOME}/Library/Android/sdk"
chmod 700 "${DPLAT_HOME}/homebrew" "${DPLAT_HOME}/homebrew/bin" "${DPLAT_HOME}/homebrew/opt/openblas"
DBREW_COUNTER="${DPLAT_HOME}/darwin_brew_calls"
cat > "${DPLAT_HOME}/homebrew/bin/brew" <<EOF
#!/usr/bin/env bash
c=0
[[ -f "${DBREW_COUNTER}" ]] && c="\$(cat "${DBREW_COUNTER}")"
printf '%d\n' "\$((c + 1))" > "${DBREW_COUNTER}"
printf 'export HOMEBREW_PREFIX="${DPLAT_HOME}/homebrew"; export DARWINBREW_VAR="d1";\n'
EOF
chmod 700 "${DPLAT_HOME}/homebrew/bin/brew"

# Create typedstream Emacs.clr (verified via real `file`)
printf '\x04\x0bstreamtyped\x81\xe8\x03\x84\x01@\x84\x84\x84\x0bNSColorList' > "${DPLAT_HOME}/Library/Colors/Emacs.clr"

DPLAT_1=$(
  HOME="${DPLAT_HOME}" XDG_CACHE_HOME="${DPLAT_HOME}/.cache" \
    PATH="${DPLAT_HOME}/homebrew/bin:${PATH}" \
    bash -c '
      OSTYPE=darwin22
      source "$1"
      echo "PATH=${PATH}"
      echo "NO_ANALYTICS=${HOMEBREW_NO_ANALYTICS:-}"
      echo "NO_AUTO_UPDATE=${HOMEBREW_NO_AUTO_UPDATE:-}"
      echo "OPENBLAS=${OPENBLAS:-}"
      echo "ANDROID_HOME=${ANDROID_HOME:-}"
      echo "DVAR=${DARWINBREW_VAR:-}"
    ' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Darwin.sh" 2>&1
)
assert_contains "NO_ANALYTICS=1" "$DPLAT_1" "platform/Darwin.sh exported HOMEBREW_NO_ANALYTICS=1"
assert_contains "NO_AUTO_UPDATE=1" "$DPLAT_1" "platform/Darwin.sh exported HOMEBREW_NO_AUTO_UPDATE=1"
assert_contains "/usr/local/sbin" "$DPLAT_1" "platform/Darwin.sh prepended /usr/local/sbin to PATH"
assert_contains "ANDROID_HOME=${DPLAT_HOME}/Library/Android/sdk" "$DPLAT_1" \
  "platform/Darwin.sh set ANDROID_HOME when SDK directory exists"
assert_contains "${DPLAT_HOME}/Library/Android/sdk/platform-tools" "$DPLAT_1" \
  "platform/Darwin.sh appended Android platform-tools to PATH"
assert_not_exists "${DPLAT_HOME}/Library/Colors/Emacs.clr" \
  "platform/Darwin.sh purged legacy typedstream Emacs.clr"

if [[ -d "/Applications/Emacs.app/Contents/MacOS" ]]; then
  assert_contains "/Applications/Emacs.app/Contents/MacOS" "$DPLAT_1" \
    "platform/Darwin.sh added Emacs.app/Contents/MacOS when installed"
else
  assert_not_contains "/Applications/Emacs.app/Contents/MacOS" "$DPLAT_1" \
    "platform/Darwin.sh omitted Emacs.app/Contents/MacOS when absent"
fi

D_BREW_CACHE=$(find "${DPLAT_HOME}/.cache/dotfiles" -maxdepth 1 -name "brew_shellenv_*.cache" 2>/dev/null | head -n 1 || true)
assert_file_exists "$D_BREW_CACHE" "platform/Darwin.sh created brew_shellenv cache file"
if [[ -n "$D_BREW_CACHE" ]]; then
  assert_file_mode "$D_BREW_CACHE" "600" "Darwin brew cache created with mode 0600"
fi

# Non-typedstream Emacs.clr must be preserved
printf 'plain text color list\n' > "${DPLAT_HOME}/Library/Colors/Emacs.clr"
CACHE_MTIME_BEFORE=$(python3 -c 'import os, sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$D_BREW_CACHE")

DPLAT_2=$(
  HOME="${DPLAT_HOME}" XDG_CACHE_HOME="${DPLAT_HOME}/.cache" \
    PATH="${DPLAT_HOME}/homebrew/bin:${PATH}" \
    bash -c '
      OSTYPE=darwin22
      source "$1"
      echo "DVAR=${DARWINBREW_VAR:-}"
    ' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Darwin.sh" 2>&1
)
CACHE_MTIME_AFTER=$(python3 -c 'import os, sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$D_BREW_CACHE")
assert_eq "$CACHE_MTIME_BEFORE" "$CACHE_MTIME_AFTER" \
  "platform/Darwin.sh hit warm brew cache without regenerating file"
assert_file_exists "${DPLAT_HOME}/Library/Colors/Emacs.clr" \
  "platform/Darwin.sh preserved non-typedstream Emacs.clr"

if [[ -f "$DBREW_COUNTER" ]]; then
  assert_contains "OPENBLAS=${DPLAT_HOME}/homebrew/opt/openblas" "$DPLAT_1" \
    "platform/Darwin.sh set OPENBLAS when openblas keg exists"
  assert_contains "DVAR=d1" "$DPLAT_2" "platform/Darwin.sh sourced cached Darwin brew env on warm hit"
  assert_eq "1" "$(cat "$DBREW_COUNTER" 2>/dev/null || echo 0)" \
    "platform/Darwin.sh did NOT re-invoke brew on warm cache hit"

  # mtime invalidation on Darwin brew shim
  cat > "${DPLAT_HOME}/homebrew/bin/brew" <<EOF
#!/usr/bin/env bash
c=0
[[ -f "${DBREW_COUNTER}" ]] && c="\$(cat "${DBREW_COUNTER}")"
printf '%d\n' "\$((c + 1))" > "${DBREW_COUNTER}"
printf 'export HOMEBREW_PREFIX="${DPLAT_HOME}/homebrew"; export DARWINBREW_VAR="d2";\n'
EOF
  chmod 700 "${DPLAT_HOME}/homebrew/bin/brew"
  python3 -c 'import os, sys, time; t=time.time()+10; os.utime(sys.argv[1], (t, t))' "${DPLAT_HOME}/homebrew/bin/brew"

  DPLAT_3=$(
    HOME="${DPLAT_HOME}" XDG_CACHE_HOME="${DPLAT_HOME}/.cache" \
      PATH="${DPLAT_HOME}/homebrew/bin:${PATH}" \
      bash -c '
        OSTYPE=darwin22
        source "$1"
        echo "DVAR=${DARWINBREW_VAR:-}"
      ' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Darwin.sh" 2>&1
  )
  assert_contains "DVAR=d2" "$DPLAT_3" "platform/Darwin.sh invalidated brew cache when brew binary was newer"
  assert_eq "2" "$(cat "$DBREW_COUNTER" 2>/dev/null || echo 0)" \
    "platform/Darwin.sh re-invoked brew once upon mtime invalidation"
else
  # On real macOS hosts where host brew passed trust checks, backdating cache below brew_bin mtime triggers regeneration
  python3 -c 'import os, sys; os.utime(sys.argv[1], (1000000000, 1000000000))' "$D_BREW_CACHE"
  HOME="${DPLAT_HOME}" XDG_CACHE_HOME="${DPLAT_HOME}/.cache" \
    PATH="${DPLAT_HOME}/homebrew/bin:${PATH}" \
    bash -c 'OSTYPE=darwin22; source "$1"' _ "${SANDBOX_REPO}/bash/bashrc.d.symlink/platform/Darwin.sh" >/dev/null 2>&1
  CACHE_MTIME_REGEN=$(python3 -c 'import os, sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$D_BREW_CACHE")
  assert_ne "1000000000000000000" "$CACHE_MTIME_REGEN" \
    "platform/Darwin.sh regenerated stale brew cache when older than host brew"
fi

# ------------------------------------------------------------------------------
# 12. Zero Repository Mutation Verification
# ------------------------------------------------------------------------------
info "12. Verifying Zero Mutation of Live Repository (\$PROJECT_ROOT)"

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
