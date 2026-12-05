#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# Security Regression Suite: SSH, Git, Vim, Tmux, LaTeXmk, and Gitignore (PR #4)
# Covers: SEC-006, SEC-023, SEC-024, SEC-025, SEC-026, SEC-027, SEC-029,
#         SEC-033, SEC-034 (ssh/*), SEC-035, SEC-036, SEC-037, SEC-047,
#         SEC-048, SEC-049
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Security Regression - SSH, Git & Tool Hardening"
SLA_MS=3000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

TMP_DIR="$(mktemp -d -t dotfiles_sec_tools_XXXXXX 2>/dev/null || mktemp -d "/tmp/dotfiles_sec_tools_XXXXXX")"
TMUX_SOCK="${TMP_DIR}/tmux.sock"

cleanup() {
  if [[ -S "${TMUX_SOCK}" ]] && command -v tmux >/dev/null 2>&1; then
    tmux -S "${TMUX_SOCK}" kill-server >/dev/null 2>&1 || true
  fi
  if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR}" && "${TMP_DIR}" == *"/dotfiles_sec_tools_"* ]]; then
    rm -rf "${TMP_DIR}"
  fi
}
trap cleanup EXIT

get_mode() {
  local path="$1"
  local mode=""
  if mode="$(stat -c "%a" "${path}" 2>/dev/null)" && [[ -n "${mode}" ]]; then
    printf '%s\n' "${mode}"
    return 0
  fi
  if mode="$(stat -f "%Lp" "${path}" 2>/dev/null)" && [[ -n "${mode}" ]]; then
    printf '%s\n' "${mode}"
    return 0
  fi
  return 1
}

# ==============================================================================
# 1. SEC-006 & SEC-036 & SEC-034: ssh/install.sh
# ==============================================================================
info "1. Testing ssh/install.sh (SEC-006, SEC-034, SEC-036)"

SSH_INSTALL="${PROJECT_ROOT}/ssh/install.sh"
assert_file_exists "${SSH_INSTALL}" "ssh/install.sh exists"

if [[ -x "${SSH_INSTALL}" ]]; then
  pass "ssh/install.sh is executable (+x)"
else
  fail "ssh/install.sh executable check" "ssh/install.sh is not executable"
fi

if bash -n "${SSH_INSTALL}" 2>/dev/null; then
  pass "ssh/install.sh passes bash -n syntax check"
else
  fail "ssh/install.sh syntax" "bash -n failed"
fi

if grep -qE -- "-N[[:space:]]*(''|\"\")" "${SSH_INSTALL}"; then
  fail "SEC-006: ssh/install.sh must not contain empty passphrase (-N '' / -N \"\")" "found empty -N passphrase flag"
else
  pass "SEC-006: ssh/install.sh contains no empty passphrase flag (-N '' / -N \"\")"
fi

if grep -qE '^set -euo pipefail$' "${SSH_INSTALL}" && grep -qE '^umask 077$' "${SSH_INSTALL}"; then
  pass "SEC-036: ssh/install.sh enforces set -euo pipefail and umask 077"
else
  fail "SEC-036: ssh/install.sh strict mode / umask" "missing set -euo pipefail or umask 077"
fi

if grep -qi 'm3drano' "${SSH_INSTALL}"; then
  fail "SEC-034: ssh/install.sh must not hardcode personal username m3drano" "found m3drano"
else
  pass "SEC-034: ssh/install.sh contains no hardcoded personal username"
fi

# Test 1a: Refuses symlinked ~/.ssh without modifying target permissions
SYMLINK_HOME="${TMP_DIR}/symlink_home"
SYMLINK_TARGET="${TMP_DIR}/symlink_target"
SYMLINK_LOGS="${TMP_DIR}/symlink_logs"
mkdir -p "${SYMLINK_HOME}" "${SYMLINK_TARGET}"
chmod 755 "${SYMLINK_TARGET}"
ln -s "${SYMLINK_TARGET}" "${SYMLINK_HOME}/.ssh"

rc=0
HOME="${SYMLINK_HOME}" DOTFILES_LOG_DIR="${SYMLINK_LOGS}" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]]; then
  pass "SEC-036: ssh/install.sh refuses symlinked ~/.ssh (exit ${rc})"
else
  fail "SEC-036: ssh/install.sh symlink check" "expected non-zero exit when ~/.ssh is a symlink"
fi
target_mode="$(get_mode "${SYMLINK_TARGET}")"
assert_eq "755" "${target_mode}" "SEC-036: symlinked ~/.ssh target directory permissions untouched"

# Test 1b: Refuses symlinked target key path ~/.ssh/github
KEY_SYMLINK_HOME="${TMP_DIR}/key_symlink_home"
KEY_SYMLINK_LOGS="${TMP_DIR}/key_symlink_logs"
mkdir -p "${KEY_SYMLINK_HOME}"
mkdir -m 700 "${KEY_SYMLINK_HOME}/.ssh"
touch "${TMP_DIR}/decoy_key"
ln -s "${TMP_DIR}/decoy_key" "${KEY_SYMLINK_HOME}/.ssh/github"

rc=0
HOME="${KEY_SYMLINK_HOME}" DOTFILES_LOG_DIR="${KEY_SYMLINK_LOGS}" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]]; then
  pass "SEC-036: ssh/install.sh refuses symlinked key path ~/.ssh/github (exit ${rc})"
else
  fail "SEC-036: ssh/install.sh key symlink check" "expected non-zero exit when ~/.ssh/github is a symlink"
fi

# Test 1c: Non-interactive run skips keygen cleanly, creates 0700 dirs and 0600 log
NONINT_HOME="${TMP_DIR}/nonint_home"
NONINT_LOGS="${TMP_DIR}/nonint_logs"
mkdir -p "${NONINT_HOME}"

rc=0
HOME="${NONINT_HOME}" DOTFILES_LOG_DIR="${NONINT_LOGS}" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_eq 0 "${rc}" "SEC-006: ssh/install.sh exits 0 cleanly in non-interactive mode"

if [[ ! -e "${NONINT_HOME}/.ssh/github" ]]; then
  pass "SEC-006: ssh/install.sh does not generate unattended passphrase-less key"
else
  fail "SEC-006: unattended keygen" "${NONINT_HOME}/.ssh/github was unexpectedly created non-interactively"
fi

ssh_dir_mode="$(get_mode "${NONINT_HOME}/.ssh")"
assert_eq "700" "${ssh_dir_mode}" "SEC-036: ~/.ssh created with mode 0700"

log_dir_mode="$(get_mode "${NONINT_LOGS}")"
assert_eq "700" "${log_dir_mode}" "SEC-036: DOTFILES_LOG_DIR created with mode 0700"

assert_file_exists "${NONINT_LOGS}/ssh.install.log" "SEC-036: ssh.install.log created inside DOTFILES_LOG_DIR"
log_mode="$(get_mode "${NONINT_LOGS}/ssh.install.log")"
assert_eq "600" "${log_mode}" "SEC-036: ssh.install.log created with mode 0600"

# Test 1d: Preserves/enforces permissions on existing private/public keys and config
EXIST_HOME="${TMP_DIR}/exist_home"
EXIST_LOGS="${TMP_DIR}/exist_logs"
mkdir -p "${EXIST_HOME}"
mkdir -m 700 "${EXIST_HOME}/.ssh"
printf 'dummy-private\n' > "${EXIST_HOME}/.ssh/github"
printf 'dummy-public\n' > "${EXIST_HOME}/.ssh/github.pub"
printf 'Host *\n' > "${EXIST_HOME}/.ssh/config"
chmod 644 "${EXIST_HOME}/.ssh/github" "${EXIST_HOME}/.ssh/config"
chmod 600 "${EXIST_HOME}/.ssh/github.pub"

rc=0
HOME="${EXIST_HOME}" DOTFILES_LOG_DIR="${EXIST_LOGS}" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_eq 0 "${rc}" "SEC-036: ssh/install.sh exits 0 when tightening existing key/config permissions"
assert_eq "600" "$(get_mode "${EXIST_HOME}/.ssh/github")" "SEC-036: existing private key tightened to 0600"
assert_eq "644" "$(get_mode "${EXIST_HOME}/.ssh/github.pub")" "SEC-036: existing public key set to 0644"
assert_eq "600" "$(get_mode "${EXIST_HOME}/.ssh/config")" "SEC-036: existing ~/.ssh/config tightened to 0600"

# ==============================================================================
# 2. SEC-023, SEC-024, SEC-034, SEC-035: ssh/config
# ==============================================================================
info "2. Testing ssh/config (SEC-023, SEC-024, SEC-034, SEC-035)"

SSH_CONFIG="${PROJECT_ROOT}/ssh/config"
SSH_TEST_HOME="${TMP_DIR}/ssh_eval_home"
mkdir -p "${SSH_TEST_HOME}"
mkdir -m 700 "${SSH_TEST_HOME}/.ssh"

# Verify Include ~/.ssh/config.local precedes any Host block
first_directive="$(grep -nE '^[[:space:]]*(Include|Host)[[:space:]]+' "${SSH_CONFIG}" | head -n 1 || true)"
assert_contains "Include ~/.ssh/config.local" "${first_directive}" "SEC-034: Include ~/.ssh/config.local is the first directive in ssh/config"

if grep -qiE 'm3drano|google_compute_known_hosts' "${SSH_CONFIG}"; then
  fail "SEC-034: personal domain/GCE metadata removed from ssh/config" "found personal metadata in ssh/config"
else
  pass "SEC-034: no personal domain/GCE metadata (m3drano.ch / google_compute_known_hosts) in ssh/config"
fi

ssh_eval() {
  HOME="${SSH_TEST_HOME}" ssh -F "${SSH_CONFIG}" -G "$@" 2>/dev/null
}

get_ssh_opt() {
  local cfg="$1"
  local key="$2"
  printf '%s\n' "${cfg}" | awk -v k="${key}" '$1 == k { print $2; exit }'
}

for host in localhost github.com gist.github.com example.com server.m3drano.ch; do
  if HOME="${SSH_TEST_HOME}" ssh -F "${SSH_CONFIG}" -G "${host}" >/dev/null 2>&1; then
    pass "ssh/config parses cleanly for host: ${host}"
  else
    fail "ssh/config parse: ${host}" "ssh -F ssh/config -G ${host} failed"
  fi
done

CFG_EXAMPLE="$(ssh_eval example.com)"
CFG_GITHUB="$(ssh_eval github.com)"
CFG_GIST="$(ssh_eval gist.github.com)"
CFG_M3DRANO="$(ssh_eval server.m3drano.ch)"

# SEC-023: VerifyHostKeyDNS no & UpdateHostKeys yes
assert_eq "false" "$(get_ssh_opt "${CFG_EXAMPLE}" verifyhostkeydns)" "SEC-023: verifyhostkeydns is false on example.com"
assert_eq "true" "$(get_ssh_opt "${CFG_EXAMPLE}" updatehostkeys)" "SEC-023: updatehostkeys is true on example.com"
assert_eq "false" "$(get_ssh_opt "${CFG_M3DRANO}" verifyhostkeydns)" "SEC-023: verifyhostkeydns is false on server.m3drano.ch"
assert_eq "true" "$(get_ssh_opt "${CFG_GITHUB}" updatehostkeys)" "SEC-023: updatehostkeys is true on github.com"

# SEC-035: Compression no & no weak SHA-1 / 64-bit UMAC MACs
assert_eq "no" "$(get_ssh_opt "${CFG_EXAMPLE}" compression)" "SEC-035: compression is no on example.com"
EXAMPLE_MACS="$(get_ssh_opt "${CFG_EXAMPLE}" macs)"
if [[ "${EXAMPLE_MACS}" == *"hmac-sha1"* || "${EXAMPLE_MACS}" == *"umac-64"* ]]; then
  fail "SEC-035: weak MACs stripped" "found hmac-sha1 or umac-64 in macs: ${EXAMPLE_MACS}"
else
  pass "SEC-035: macs contains no hmac-sha1 or umac-64 (${EXAMPLE_MACS})"
fi

# SEC-024: ControlMaster/ControlPersist scoped ONLY to GitHub, cm-%C hashing & ProxyJump isolation
EXAMPLE_CM="$(get_ssh_opt "${CFG_EXAMPLE}" controlmaster)"
if [[ "${EXAMPLE_CM}" == "no" || "${EXAMPLE_CM}" == "false" ]]; then
  pass "SEC-024: controlmaster disabled on example.com (${EXAMPLE_CM})"
else
  fail "SEC-024: controlmaster on example.com" "expected no/false, got '${EXAMPLE_CM}'"
fi
assert_eq "no" "$(get_ssh_opt "${CFG_EXAMPLE}" controlpersist)" "SEC-024: controlpersist is no on example.com"

assert_eq "auto" "$(get_ssh_opt "${CFG_GITHUB}" controlmaster)" "SEC-024: controlmaster is auto on github.com"
assert_eq "300" "$(get_ssh_opt "${CFG_GITHUB}" controlpersist)" "SEC-024: controlpersist is 300s (5m) on github.com"
assert_eq "auto" "$(get_ssh_opt "${CFG_GIST}" controlmaster)" "SEC-024: controlmaster is auto on gist.github.com"
assert_eq "300" "$(get_ssh_opt "${CFG_GIST}" controlpersist)" "SEC-024: controlpersist is 300s (5m) on gist.github.com"

CFG_JUMP_A="$(ssh_eval -J bastion-a 10.0.0.1)"
CFG_JUMP_B="$(ssh_eval -J bastion-b 10.0.0.1)"
CP_A="$(get_ssh_opt "${CFG_JUMP_A}" controlpath)"
CP_B="$(get_ssh_opt "${CFG_JUMP_B}" controlpath)"

assert_match '/\.ssh/cm-[0-9a-f]{40}$' "${CP_A}" "SEC-024: ControlPath uses hashed cm-%C format (bastion-a)"
assert_match '/\.ssh/cm-[0-9a-f]{40}$' "${CP_B}" "SEC-024: ControlPath uses hashed cm-%C format (bastion-b)"
assert_ne "${CP_A}" "${CP_B}" "SEC-024: distinct ControlPath hashes for -J bastion-a vs -J bastion-b to 10.0.0.1"

if [[ "${#CP_A}" -le 104 && "${#CP_B}" -le 104 ]]; then
  pass "SEC-024: hashed ControlPath length <= 104 bytes (${#CP_A}, ${#CP_B})"
else
  fail "SEC-024: ControlPath sun_path length" "lengths ${#CP_A}, ${#CP_B} exceed 104 bytes"
fi

if [[ "${CP_A}" != *"10.0.0.1"* && "${CP_A}" != *"bastion"* ]]; then
  pass "SEC-024: ControlPath leaks no cleartext hostname or jump host"
else
  fail "SEC-024: ControlPath cleartext leak" "unexpected cleartext in ${CP_A}"
fi

# Preserved strong defaults
assert_eq "no" "$(get_ssh_opt "${CFG_EXAMPLE}" forwardagent)" "ssh/config preserves ForwardAgent no"
assert_eq "no" "$(get_ssh_opt "${CFG_EXAMPLE}" forwardx11)" "ssh/config preserves ForwardX11 no"
assert_eq "no" "$(get_ssh_opt "${CFG_EXAMPLE}" forwardx11trusted)" "ssh/config preserves ForwardX11Trusted no"
assert_eq "yes" "$(get_ssh_opt "${CFG_EXAMPLE}" hashknownhosts)" "ssh/config preserves HashKnownHosts yes"
assert_eq "yes" "$(get_ssh_opt "${CFG_EXAMPLE}" identitiesonly)" "ssh/config preserves IdentitiesOnly yes"
assert_eq "no" "$(get_ssh_opt "${CFG_EXAMPLE}" passwordauthentication)" "ssh/config preserves PasswordAuthentication no"
assert_eq "no" "$(get_ssh_opt "${CFG_EXAMPLE}" kbdinteractiveauthentication)" "ssh/config preserves KbdInteractiveAuthentication no"
assert_eq "no" "$(get_ssh_opt "${CFG_EXAMPLE}" gssapiauthentication)" "ssh/config preserves GSSAPIAuthentication no"
assert_eq "ask" "$(get_ssh_opt "${CFG_EXAMPLE}" stricthostkeychecking)" "ssh/config preserves StrictHostKeyChecking ask"

# ==============================================================================
# 3. SEC-025, SEC-026, SEC-037: git/gitconfig.symlink
# ==============================================================================
info "3. Testing git/gitconfig.symlink (SEC-025, SEC-026, SEC-037)"

GITCONFIG="${PROJECT_ROOT}/git/gitconfig.symlink"

git_cfg_get() {
  git config --file "${GITCONFIG}" --no-includes --get "$1" 2>/dev/null || true
}

GIT_CFG_LIST="$(git config --file "${GITCONFIG}" --no-includes --list)"

assert_eq "true" "$(git_cfg_get commit.gpgsign)" "SEC-025: commit.gpgsign is true"
assert_eq "true" "$(git_cfg_get tag.gpgsign)" "SEC-025: tag.gpgsign is true"
assert_eq "if-asked" "$(git_cfg_get push.gpgsign)" "SEC-025: push.gpgSign is if-asked"
EXPECTED_INCLUDE_PATH='~'
EXPECTED_INCLUDE_PATH+='/.gitconfig.local'
assert_eq "${EXPECTED_INCLUDE_PATH}" "$(git_cfg_get include.path)" "SEC-025: [include] path points to ~/.gitconfig.local"
assert_eq "" "$(git_cfg_get user.signingkey)" "SEC-025: weak 32-bit user.signingkey removed from tracked gitconfig"

if grep -qi '6569E6E0' "${GITCONFIG}"; then
  fail "SEC-025: short GPG key ID 6569E6E0 removed" "found 6569E6E0 in git/gitconfig.symlink"
else
  pass "SEC-025: 32-bit key ID 6569E6E0 absent from git/gitconfig.symlink"
fi

assert_eq "true" "$(git_cfg_get transfer.fsckobjects)" "SEC-026: transfer.fsckObjects is true"
assert_eq "true" "$(git_cfg_get fetch.fsckobjects)" "SEC-026: fetch.fsckObjects is true"
assert_eq "true" "$(git_cfg_get receive.fsckobjects)" "SEC-026: receive.fsckObjects is true"
assert_eq "explicit" "$(git_cfg_get safe.barerepository)" "SEC-026: safe.bareRepository is explicit"

assert_eq "never" "$(git_cfg_get protocol.git.allow)" "SEC-037: protocol.git.allow is never"
assert_eq "user" "$(git_cfg_get protocol.http.allow)" "SEC-037: protocol.http.allow is user"
assert_eq "never" "$(git_cfg_get protocol.ext.allow)" "SEC-037: protocol.ext.allow is never"
assert_eq "true" "$(git_cfg_get fetch.prune)" "SEC-037: fetch.prune remains true"
assert_eq "false" "$(git_cfg_get fetch.prunetags)" "SEC-037: fetch.pruneTags is false"
assert_eq "" "$(git_cfg_get credential.helper)" "SEC-037: unconditional credential.helper removed"

if printf '%s\n' "${GIT_CFG_LIST}" | grep -qi 'osxkeychain'; then
  fail "SEC-037: no unconditional osxkeychain in git config --list" "found osxkeychain in parsed gitconfig"
else
  pass "SEC-037: no osxkeychain directive in parsed git/gitconfig.symlink"
fi

# ==============================================================================
# 4. SEC-027 & SEC-033: gitignore_global.symlink, .gitignore, ssh/.gitignore
# ==============================================================================
info "4. Testing gitignore rules (SEC-027, SEC-033)"

GLOBAL_IGNORE="${PROJECT_ROOT}/git/gitignore_global.symlink"
SCRATCH_REPO="${TMP_DIR}/scratch_git_repo"
mkdir -p "${SCRATCH_REPO}"
git -C "${SCRATCH_REPO}" init -q -b main

# SEC-027: Dependency lockfiles must NOT be ignored globally or locally
LOCKFILES=("Cargo.lock" "yarn.lock" "poetry.lock" "uv.lock" "Gemfile.lock" "flake.lock")
for lf in "${LOCKFILES[@]}"; do
  if git -C "${SCRATCH_REPO}" -c core.excludesfile="${GLOBAL_IGNORE}" check-ignore --no-index -q "${lf}"; then
    fail "SEC-027: global gitignore must not ignore ${lf}" "${lf} was ignored by gitignore_global.symlink"
  else
    pass "SEC-027: global gitignore does not ignore ${lf}"
  fi
  if git -C "${PROJECT_ROOT}" -c core.excludesfile=/dev/null check-ignore --no-index -q "${lf}"; then
    fail "SEC-027: root .gitignore must not ignore ${lf}" "${lf} was ignored by root .gitignore"
  else
    pass "SEC-027: root .gitignore does not ignore ${lf}"
  fi
done

# SEC-033: Sensitive artifacts, swaps, and .elc MUST be ignored in BOTH global and root
SECRET_SAMPLES=(
  ".authinfo.gpg"
  ".netrc"
  "secret.age"
  "google_compute_known_hosts"
  "google_compute_engine"
  "vault.kdbx"
  ".envrc"
  "application_default_credentials.json"
  ".python_history"
  "file.swo"
  "file.un~"
  "test.elc"
  "cert.p12"
  "id_ed25519.pub"
  "terraform.tfstate"
  ".npmrc"
  ".pypirc"
  "kubeconfig"
  ".git-credentials"
)

for sample in "${SECRET_SAMPLES[@]}"; do
  if git -C "${SCRATCH_REPO}" -c core.excludesfile="${GLOBAL_IGNORE}" check-ignore --no-index -q "${sample}"; then
    pass "SEC-033: gitignore_global ignores ${sample}"
  else
    fail "SEC-033: gitignore_global missed ${sample}" "${sample} not ignored"
  fi
  if git -C "${PROJECT_ROOT}" -c core.excludesfile=/dev/null check-ignore --no-index -q "${sample}"; then
    pass "SEC-033: root .gitignore ignores ${sample}"
  else
    fail "SEC-033: root .gitignore missed ${sample}" "${sample} not ignored"
  fi
done

# SEC-033: Emacs runtime state ignored by root .gitignore
EMACS_RUNTIME_SAMPLES=(
  "emacs/emacs.d.symlink/ido.last"
  "emacs/emacs.d.symlink/projectile.cache"
  "emacs/emacs.d.symlink/projectile-bookmarks.eld"
  "emacs/emacs.d.symlink/server/server"
  "emacs/emacs.d.symlink/url/cookies"
  "emacs/emacs.d.symlink/tramp"
  "emacs/emacs.d.symlink/network-security.data"
  "emacs/emacs.d.symlink/recentf"
  "emacs/emacs.d.symlink/bookmarks"
  "emacs/emacs.d.symlink/places"
  "emacs/emacs.d.symlink/eshell/history"
  "emacs/emacs.d.symlink/.emacs.desktop.lock"
)
for esample in "${EMACS_RUNTIME_SAMPLES[@]}"; do
  if git -C "${PROJECT_ROOT}" -c core.excludesfile=/dev/null check-ignore --no-index -q "${esample}"; then
    pass "SEC-033: root .gitignore ignores Emacs runtime ${esample}"
  else
    fail "SEC-033: root .gitignore missed Emacs runtime ${esample}" "${esample} not ignored"
  fi
done

# SEC-033: ssh/.gitignore narrows !README* -> !README.md
if git -C "${PROJECT_ROOT}" -c core.excludesfile=/dev/null check-ignore --no-index -q "ssh/README.secret"; then
  pass "SEC-033: ssh/.gitignore ignores ssh/README.secret"
else
  fail "SEC-033: ssh/.gitignore" "ssh/README.secret was not ignored"
fi

for ssh_allowed in "ssh/README.md" "ssh/config" "ssh/install.sh" "ssh/.gitignore"; do
  if git -C "${PROJECT_ROOT}" -c core.excludesfile=/dev/null check-ignore --no-index -q "${ssh_allowed}"; then
    fail "SEC-033: ssh/.gitignore allowlist" "${ssh_allowed} was unexpectedly ignored"
  else
    pass "SEC-033: ssh/.gitignore allows ${ssh_allowed}"
  fi
done

# ==============================================================================
# 5. SEC-029 & SEC-048: vi/vimrc.symlink
# ==============================================================================
info "5. Testing vi/vimrc.symlink (SEC-029, SEC-048)"

VIMRC="${PROJECT_ROOT}/vi/vimrc.symlink"
if command -v vim >/dev/null 2>&1; then
  VIM_OPTS="$(vim -u "${VIMRC}" -i NONE -n -es \
    -c 'set modeline? | set modelines? | set exrc? | set secure? | set swapfile? | set backup? | set writebackup? | set viminfo?' \
    -c 'qa!' 2>/dev/null || true)"
  assert_contains "nomodeline" "${VIM_OPTS}" "SEC-029: vim enforces nomodeline"
  assert_contains "modelines=0" "${VIM_OPTS}" "SEC-029: vim enforces modelines=0"
  assert_contains "noexrc" "${VIM_OPTS}" "SEC-029: vim enforces noexrc"
  assert_contains "secure" "${VIM_OPTS}" "SEC-029: vim enforces secure"
  assert_contains "noswapfile" "${VIM_OPTS}" "SEC-048: vim enforces noswapfile"
  assert_contains "nobackup" "${VIM_OPTS}" "SEC-048: vim enforces nobackup"
  assert_contains "nowritebackup" "${VIM_OPTS}" "SEC-048: vim enforces nowritebackup"
  assert_contains "viminfo='20,<0,s1,h" "${VIM_OPTS}" "SEC-048: vim restricts viminfo register persistence"
else
  fail "SEC-029/SEC-048: vim binary required for verification" "vim not found in PATH"
fi

# ==============================================================================
# 6. SEC-047: tmux/tmux.conf.symlink
# ==============================================================================
info "6. Testing tmux/tmux.conf.symlink (SEC-047)"

TMUX_CONF="${PROJECT_ROOT}/tmux/tmux.conf.symlink"

if grep -q 'MouseDragEnd1Pane' "${TMUX_CONF}"; then
  fail "SEC-047: MouseDragEnd1Pane auto-clipboard export removed" "found MouseDragEnd1Pane in tmux.conf.symlink"
else
  pass "SEC-047: MouseDragEnd1Pane auto-clipboard export absent from tmux.conf.symlink"
fi

if grep -q 'copy-mode M-w' "${TMUX_CONF}" && grep -q 'copy-mode C-w' "${TMUX_CONF}"; then
  pass "SEC-047: explicit M-w and C-w copy-mode bindings preserved"
else
  fail "SEC-047: explicit copy bindings" "missing M-w or C-w binding in tmux.conf.symlink"
fi

if command -v tmux >/dev/null 2>&1; then
  # Provide a mock xclip on PATH so clipboard if-shell branch executes during test
  MOCK_CLIP_BIN="${TMP_DIR}/mock_clip_bin"
  mkdir -p "${MOCK_CLIP_BIN}"
  printf '#!/bin/sh\nexit 0\n' > "${MOCK_CLIP_BIN}/xclip"
  chmod +x "${MOCK_CLIP_BIN}/xclip"

  rc=0
  TMUX_CLIP_OPT=""
  TMUX_PASS_OPT=""
  TMUX_RENAME_OPT=""
  TMUX_KEYS=""
  PATH="${MOCK_CLIP_BIN}:${PATH}" tmux -f "${TMUX_CONF}" -S "${TMUX_SOCK}" new-session -d -s sec_test 'sleep 10' >/dev/null 2>&1 || rc=$?
  assert_eq 0 "${rc}" "SEC-047: tmux starts cleanly with tmux.conf.symlink"

  # Allow brief background if-shell -b completion
  sleep 0.2
  TMUX_CLIP_OPT="$(tmux -S "${TMUX_SOCK}" show-options -s set-clipboard 2>/dev/null || true)"
  TMUX_PASS_OPT="$(tmux -S "${TMUX_SOCK}" show-options -g allow-passthrough 2>/dev/null || true)"
  TMUX_RENAME_OPT="$(tmux -S "${TMUX_SOCK}" show-window-options -g allow-rename 2>/dev/null || true)"
  TMUX_KEYS="$(tmux -S "${TMUX_SOCK}" list-keys -T copy-mode 2>/dev/null || true)"
  TMUX_KEYS+=$'\n'"$(tmux -S "${TMUX_SOCK}" list-keys -T copy-mode-emacs 2>/dev/null || true)"
  tmux -S "${TMUX_SOCK}" kill-server >/dev/null 2>&1 || true

  assert_eq "set-clipboard off" "${TMUX_CLIP_OPT}" "SEC-047: tmux set-clipboard is off"
  assert_eq "allow-passthrough off" "${TMUX_PASS_OPT}" "SEC-047: tmux allow-passthrough is off"
  assert_eq "allow-rename off" "${TMUX_RENAME_OPT}" "SEC-047: tmux allow-rename is off"

  if printf '%s\n' "${TMUX_KEYS}" | grep -E 'MouseDragEnd1Pane.*(wl-copy|xclip|pbcopy)' >/dev/null 2>&1; then
    fail "SEC-047: MouseDragEnd1Pane must not pipe to OS clipboard" "found OS clipboard pipe on MouseDragEnd1Pane"
  else
    pass "SEC-047: MouseDragEnd1Pane does not pipe to OS clipboard (wl-copy/xclip/pbcopy)"
  fi
  if printf '%s\n' "${TMUX_KEYS}" | grep -E 'copy-mode(-emacs)?[[:space:]]+M-w.*copy-pipe-and-cancel' >/dev/null 2>&1; then
    pass "SEC-047: explicit M-w copy-pipe-and-cancel binding active in tmux"
  else
    fail "SEC-047: explicit M-w binding active" "expected M-w copy-pipe-and-cancel binding in live tmux"
  fi
else
  fail "SEC-047: tmux binary required for verification" "tmux not found in PATH"
fi

# ==============================================================================
# 7. SEC-049: misc/latexmkrc.symlink
# ==============================================================================
info "7. Testing misc/latexmkrc.symlink (SEC-049)"

LATEXMKRC="${PROJECT_ROOT}/misc/latexmkrc.symlink"
if command -v perl >/dev/null 2>&1; then
  if perl -c "${LATEXMKRC}" >/dev/null 2>&1; then
    pass "SEC-049: perl -c misc/latexmkrc.symlink syntax OK"
  else
    fail "SEC-049: latexmkrc Perl syntax" "perl -c misc/latexmkrc.symlink failed"
  fi
else
  fail "SEC-049: perl binary required for verification" "perl not found in PATH"
fi

if grep -qE "%O[[:space:]]+-no-shell-escape[[:space:]]+%S" "${LATEXMKRC}"; then
  pass "SEC-049: -no-shell-escape appears after %O in \$pdflatex"
else
  fail "SEC-049: -no-shell-escape ordering" "-no-shell-escape not found after %O in misc/latexmkrc.symlink"
fi

if grep -qF "start xdg-open %S" "${LATEXMKRC}" && ! grep -qF '2>/dev/null &' "${LATEXMKRC}"; then
  pass "SEC-049: \$pdf_previewer uses latexmk native 'start xdg-open %S' without shell backgrounding"
else
  fail "SEC-049: \$pdf_previewer hardening" "expected 'start xdg-open %S' without '2>/dev/null &'"
fi

# ==============================================================================
# Summary
# ==============================================================================
TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "${TIER_START}" "${TIER_END}")
tier_summary "${TIER_NAME}" "${SLA_MS}" "${TIER_DURATION}"

if [[ "${TIER_FAILED}" -gt 0 ]]; then
  exit 1
fi
exit 0
