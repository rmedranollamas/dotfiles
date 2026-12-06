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
SLA_MS=15000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

TMP_DIR="$(mktemp -d -t dotfiles_sec_tools_XXXXXX 2>/dev/null || mktemp -d "/tmp/dotfiles_sec_tools_XXXXXX")"
# Use a short /tmp path so tmux Unix socket paths stay well under macOS's 104-byte sun_path limit
TMUX_SOCK_DIR="$(mktemp -d "/tmp/dftm.XXXXXX")"
chmod 700 "${TMUX_SOCK_DIR}"
TMUX_TEST_SOCKS=()

# shellcheck disable=SC2317
cleanup() {
  local sock
  if command -v tmux >/dev/null 2>&1; then
    for sock in "${TMUX_TEST_SOCKS[@]:-}"; do
      if [[ -n "${sock}" && -S "${sock}" ]]; then
        tmux -S "${sock}" kill-server >/dev/null 2>&1 || true
      fi
    done
  fi
  if [[ -n "${TMUX_SOCK_DIR:-}" && -d "${TMUX_SOCK_DIR}" && "${TMUX_SOCK_DIR}" == "/tmp/dftm."* ]]; then
    rm -rf "${TMUX_SOCK_DIR}"
  fi
  if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR}" && "${TMP_DIR}" == *"/dotfiles_sec_tools_"* ]]; then
    rm -rf "${TMP_DIR}"
  fi
}
trap cleanup EXIT INT TERM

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
assert_nonzero "${rc}" "SEC-036: ssh/install.sh refuses symlinked ~/.ssh"
assert_file_mode "${SYMLINK_TARGET}" "755" "SEC-036: symlinked ~/.ssh target directory permissions untouched"

# Test 1b: Refuses non-directory ~/.ssh, symlinked log dir/file, and symlinked key paths
REG_FILE_HOME="${TMP_DIR}/reg_file_home"
mkdir -p "${REG_FILE_HOME}"
printf 'not-a-dir\n' > "${REG_FILE_HOME}/.ssh"
rc=0
HOME="${REG_FILE_HOME}" DOTFILES_LOG_DIR="${TMP_DIR}/reg_file_logs" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_nonzero "${rc}" "SEC-036: ssh/install.sh refuses non-directory ~/.ssh"

LOGDIR_SYM_HOME="${TMP_DIR}/logdir_sym_home"
LOGDIR_SYM_TARGET="${TMP_DIR}/logdir_sym_target"
mkdir -p "${LOGDIR_SYM_HOME}" "${LOGDIR_SYM_TARGET}"
ln -s "${LOGDIR_SYM_TARGET}" "${TMP_DIR}/logdir_sym_link"
rc=0
HOME="${LOGDIR_SYM_HOME}" DOTFILES_LOG_DIR="${TMP_DIR}/logdir_sym_link" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_nonzero "${rc}" "SEC-036: ssh/install.sh refuses symlinked DOTFILES_LOG_DIR"

LOGFILE_SYM_HOME="${TMP_DIR}/logfile_sym_home"
LOGFILE_SYM_LOGS="${TMP_DIR}/logfile_sym_logs"
mkdir -p "${LOGFILE_SYM_HOME}" "${LOGFILE_SYM_LOGS}"
touch "${TMP_DIR}/decoy_log"
ln -s "${TMP_DIR}/decoy_log" "${LOGFILE_SYM_LOGS}/ssh.install.log"
rc=0
HOME="${LOGFILE_SYM_HOME}" DOTFILES_LOG_DIR="${LOGFILE_SYM_LOGS}" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_nonzero "${rc}" "SEC-036: ssh/install.sh refuses symlinked ssh.install.log"

KEY_SYMLINK_HOME="${TMP_DIR}/key_symlink_home"
KEY_SYMLINK_LOGS="${TMP_DIR}/key_symlink_logs"
mkdir -p "${KEY_SYMLINK_HOME}"
mkdir -m 700 "${KEY_SYMLINK_HOME}/.ssh"
touch "${TMP_DIR}/decoy_key"
ln -s "${TMP_DIR}/decoy_key" "${KEY_SYMLINK_HOME}/.ssh/github"

rc=0
HOME="${KEY_SYMLINK_HOME}" DOTFILES_LOG_DIR="${KEY_SYMLINK_LOGS}" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_nonzero "${rc}" "SEC-036: ssh/install.sh refuses symlinked key path ~/.ssh/github"

PUB_SYMLINK_HOME="${TMP_DIR}/pub_symlink_home"
mkdir -p "${PUB_SYMLINK_HOME}"
mkdir -m 700 "${PUB_SYMLINK_HOME}/.ssh"
ln -s "${TMP_DIR}/decoy_key" "${PUB_SYMLINK_HOME}/.ssh/github.pub"
rc=0
HOME="${PUB_SYMLINK_HOME}" DOTFILES_LOG_DIR="${TMP_DIR}/pub_symlink_logs" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_nonzero "${rc}" "SEC-036: ssh/install.sh refuses symlinked key path ~/.ssh/github.pub"

GCE_SYMLINK_HOME="${TMP_DIR}/gce_symlink_home"
mkdir -p "${GCE_SYMLINK_HOME}"
mkdir -m 700 "${GCE_SYMLINK_HOME}/.ssh"
ln -s "${TMP_DIR}/decoy_key" "${GCE_SYMLINK_HOME}/.ssh/google_compute_engine"
rc=0
HOME="${GCE_SYMLINK_HOME}" DOTFILES_LOG_DIR="${TMP_DIR}/gce_symlink_logs" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_nonzero "${rc}" "SEC-036: ssh/install.sh refuses symlinked key path ~/.ssh/google_compute_engine"

# Test 1c: Non-interactive run skips keygen cleanly, creates 0700 dirs and 0600 log
NONINT_HOME="${TMP_DIR}/nonint_home"
NONINT_LOGS="${TMP_DIR}/nonint_logs"
mkdir -p "${NONINT_HOME}"

rc=0
HOME="${NONINT_HOME}" DOTFILES_LOG_DIR="${NONINT_LOGS}" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_eq 0 "${rc}" "SEC-006: ssh/install.sh exits 0 cleanly in non-interactive mode"
assert_not_exists "${NONINT_HOME}/.ssh/github" "SEC-006: ssh/install.sh does not generate unattended passphrase-less key"
assert_file_mode "${NONINT_HOME}/.ssh" "700" "SEC-036: ~/.ssh created with mode 0700"
assert_file_mode "${NONINT_LOGS}" "700" "SEC-036: DOTFILES_LOG_DIR created with mode 0700"
assert_file_exists "${NONINT_LOGS}/ssh.install.log" "SEC-036: ssh.install.log created inside DOTFILES_LOG_DIR"
assert_file_mode "${NONINT_LOGS}/ssh.install.log" "600" "SEC-036: ssh.install.log created with mode 0600"

# Test 1d: Enforces permissions on existing keys/config while leaving symlinked config.local untouched
EXIST_HOME="${TMP_DIR}/exist_home"
EXIST_LOGS="${TMP_DIR}/exist_logs"
LOCAL_SYMLINK_TARGET="${TMP_DIR}/local_cfg_target"
mkdir -p "${EXIST_HOME}"
mkdir -m 700 "${EXIST_HOME}/.ssh"
printf 'dummy-private\n' > "${EXIST_HOME}/.ssh/github"
printf 'dummy-public\n' > "${EXIST_HOME}/.ssh/github.pub"
printf 'Host *\n' > "${EXIST_HOME}/.ssh/config"
printf 'Host internal\n' > "${LOCAL_SYMLINK_TARGET}"
chmod 644 "${EXIST_HOME}/.ssh/github" "${EXIST_HOME}/.ssh/config" "${LOCAL_SYMLINK_TARGET}"
chmod 600 "${EXIST_HOME}/.ssh/github.pub"
ln -s "${LOCAL_SYMLINK_TARGET}" "${EXIST_HOME}/.ssh/config.local"

rc=0
HOME="${EXIST_HOME}" DOTFILES_LOG_DIR="${EXIST_LOGS}" bash "${SSH_INSTALL}" </dev/null >/dev/null 2>&1 || rc=$?
assert_eq 0 "${rc}" "SEC-036: ssh/install.sh exits 0 when tightening existing key/config permissions"
assert_file_mode "${EXIST_HOME}/.ssh/github" "600" "SEC-036: existing private key tightened to 0600"
assert_file_mode "${EXIST_HOME}/.ssh/github.pub" "644" "SEC-036: existing public key set to 0644"
assert_file_mode "${EXIST_HOME}/.ssh/config" "600" "SEC-036: existing ~/.ssh/config tightened to 0600"
assert_file_mode "${LOCAL_SYMLINK_TARGET}" "644" "SEC-036: symlinked ~/.ssh/config.local does not mutate target permissions"

# Helper to run ssh/install.sh on a real PTY via Python pty.openpty()
run_ssh_install_pty() {
  local pty_home="$1"
  local pty_logs="$2"
  local pty_path="$3"
  local pty_input="$4"
  local out_file="$5"

  python3 - "${SSH_INSTALL}" "${pty_home}" "${pty_logs}" "${pty_path}" "${pty_input}" "${out_file}" <<'PYEOF'
import os
import pty
import select
import subprocess
import sys

script, home, logs, path_val, user_input, out_file = sys.argv[1:7]
master_fd, slave_fd = pty.openpty()

env = {
    "HOME": home,
    "DOTFILES_LOG_DIR": logs,
    "PATH": path_val,
    "USER": os.environ.get("USER", "tester"),
    "TERM": "xterm-256color",
}

proc = subprocess.Popen(
    ["bash", script],
    stdin=slave_fd,
    stdout=slave_fd,
    stderr=slave_fd,
    env=env,
    preexec_fn=os.setsid,
    close_fds=True,
)
os.close(slave_fd)

sent = False
chunks = []
while True:
    rlist, _, _ = select.select([master_fd], [], [], 0.2)
    if master_fd in rlist:
        try:
            data = os.read(master_fd, 4096)
        except OSError:
            data = b""
        if not data:
            break
        chunks.append(data)
        if not sent and b"passphrase" in b"".join(chunks).lower():
            os.write(master_fd, user_input.encode("utf-8"))
            sent = True
    elif proc.poll() is not None:
        break

if not sent:
    try:
        os.write(master_fd, user_input.encode("utf-8"))
    except OSError:
        pass

while True:
    rlist, _, _ = select.select([master_fd], [], [], 0.05)
    if master_fd not in rlist:
        break
    try:
        data = os.read(master_fd, 4096)
    except OSError:
        break
    if not data:
        break
    chunks.append(data)

os.close(master_fd)
rc = proc.wait(timeout=5)
with open(out_file, "wb") as fh:
    fh.write(b"".join(chunks))
sys.exit(rc)
PYEOF
}

# Test 1e: Interactive PTY keygen accepted (with shimmed ssh-keygen)
PTY_ACC_HOME="${TMP_DIR}/pty_accept_home"
PTY_ACC_LOGS="${TMP_DIR}/pty_accept_logs"
PTY_ACC_BIN="${TMP_DIR}/pty_accept_bin"
PTY_ACC_ARGS="${TMP_DIR}/pty_accept_args.txt"
PTY_ACC_OUT="${TMP_DIR}/pty_accept_out.txt"
mkdir -p "${PTY_ACC_HOME}" "${PTY_ACC_BIN}"
mkdir -m 700 "${PTY_ACC_HOME}/.ssh"
printf 'Host *\n' > "${PTY_ACC_HOME}/.ssh/config"
chmod 644 "${PTY_ACC_HOME}/.ssh/config"

cat > "${PTY_ACC_BIN}/ssh-keygen" <<EOF
#!/bin/sh
if [ ! -t 0 ]; then
  echo "ssh-keygen shim: stdin is not a TTY" >&2
  exit 2
fi
printf '%s\n' "\$*" > "${PTY_ACC_ARGS}"
key_file=""
while [ "\$#" -gt 0 ]; do
  case "\$1" in
    -f) key_file="\$2"; shift 2 ;;
    *) shift ;;
  esac
done
printf 'Enter passphrase (empty for no passphrase): '
IFS= read -r pass
if [ -z "\$pass" ] || [ -z "\$key_file" ]; then
  exit 1
fi
printf 'DUMMY_TEST_ED25519_KEY_MATERIAL\n' > "\$key_file"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDummy test@sandbox\n' > "\${key_file}.pub"
chmod 644 "\$key_file"
chmod 600 "\${key_file}.pub"
exit 0
EOF
chmod +x "${PTY_ACC_BIN}/ssh-keygen"

rc=0
run_ssh_install_pty "${PTY_ACC_HOME}" "${PTY_ACC_LOGS}" "${PTY_ACC_BIN}:${PATH}" $'strong-passphrase\n' "${PTY_ACC_OUT}" || rc=$?
assert_eq 0 "${rc}" "SEC-006: ssh/install.sh interactive PTY keygen succeeds when accepted"
assert_file_exists "${PTY_ACC_HOME}/.ssh/github" "SEC-006: interactive PTY run created ~/.ssh/github"
assert_file_exists "${PTY_ACC_HOME}/.ssh/github.pub" "SEC-006: interactive PTY run created ~/.ssh/github.pub"
assert_file_mode "${PTY_ACC_HOME}/.ssh" "700" "SEC-036: interactive PTY ~/.ssh mode is 0700"
assert_file_mode "${PTY_ACC_HOME}/.ssh/github" "600" "SEC-036: interactive PTY private key tightened from 0644 to 0600"
assert_file_mode "${PTY_ACC_HOME}/.ssh/github.pub" "644" "SEC-036: interactive PTY public key set from 0600 to 0644"
assert_file_mode "${PTY_ACC_HOME}/.ssh/config" "600" "SEC-036: interactive PTY ~/.ssh/config tightened to 0600"
pty_acc_args="$(cat "${PTY_ACC_ARGS}" 2>/dev/null || true)"
assert_contains "-a 100 -o -t ed25519" "${pty_acc_args}" "SEC-006: ssh-keygen invoked with -a 100 -o -t ed25519"
assert_contains "-f ${PTY_ACC_HOME}/.ssh/github" "${pty_acc_args}" "SEC-006: ssh-keygen targets ~/.ssh/github"
assert_not_contains "-N" "${pty_acc_args}" "SEC-006: ssh-keygen invoked without -N empty-passphrase flag"
assert_file_mode "${PTY_ACC_LOGS}/ssh.install.log" "600" "SEC-036: interactive PTY ssh.install.log mode is 0600"
assert_contains "Generated interactive SSH key: ${PTY_ACC_HOME}/.ssh/github" "$(cat "${PTY_ACC_LOGS}/ssh.install.log")" "SEC-006: ssh.install.log records interactive key generation"

# Test 1f: Interactive PTY keygen declined/canceled fails cleanly without creating key
PTY_DEC_HOME="${TMP_DIR}/pty_decline_home"
PTY_DEC_LOGS="${TMP_DIR}/pty_decline_logs"
PTY_DEC_BIN="${TMP_DIR}/pty_decline_bin"
PTY_DEC_OUT="${TMP_DIR}/pty_decline_out.txt"
mkdir -p "${PTY_DEC_HOME}" "${PTY_DEC_BIN}"

cat > "${PTY_DEC_BIN}/ssh-keygen" <<'EOF'
#!/bin/sh
printf 'Enter passphrase (empty for no passphrase): '
IFS= read -r _unused || true
exit 1
EOF
chmod +x "${PTY_DEC_BIN}/ssh-keygen"

rc=0
run_ssh_install_pty "${PTY_DEC_HOME}" "${PTY_DEC_LOGS}" "${PTY_DEC_BIN}:${PATH}" $'\n' "${PTY_DEC_OUT}" || rc=$?
assert_nonzero "${rc}" "SEC-006: ssh/install.sh exits non-zero when interactive PTY keygen is declined/canceled"
assert_not_exists "${PTY_DEC_HOME}/.ssh/github" "SEC-006: declined PTY keygen creates no private key"
assert_not_exists "${PTY_DEC_HOME}/.ssh/github.pub" "SEC-006: declined PTY keygen creates no public key"
pty_dec_log=""
[[ -f "${PTY_DEC_LOGS}/ssh.install.log" ]] && pty_dec_log="$(cat "${PTY_DEC_LOGS}/ssh.install.log")"
assert_not_contains "Generated interactive SSH key" "${pty_dec_log}" "SEC-006: declined PTY keygen does not log key generation"

# Test 1g: Interactive PTY preserves existing keys without calling ssh-keygen
PTY_EXIST_HOME="${TMP_DIR}/pty_exist_home"
PTY_EXIST_LOGS="${TMP_DIR}/pty_exist_logs"
PTY_EXIST_BIN="${TMP_DIR}/pty_exist_bin"
PTY_EXIST_SENTINEL="${TMP_DIR}/pty_exist_keygen_called"
PTY_EXIST_OUT="${TMP_DIR}/pty_exist_out.txt"
mkdir -p "${PTY_EXIST_HOME}" "${PTY_EXIST_BIN}"
mkdir -m 700 "${PTY_EXIST_HOME}/.ssh"
printf 'keep-existing-private-key\n' > "${PTY_EXIST_HOME}/.ssh/github"
printf 'keep-existing-public-key\n' > "${PTY_EXIST_HOME}/.ssh/github.pub"
chmod 644 "${PTY_EXIST_HOME}/.ssh/github"
chmod 600 "${PTY_EXIST_HOME}/.ssh/github.pub"

cat > "${PTY_EXIST_BIN}/ssh-keygen" <<EOF
#!/bin/sh
touch "${PTY_EXIST_SENTINEL}"
exit 99
EOF
chmod +x "${PTY_EXIST_BIN}/ssh-keygen"

rc=0
run_ssh_install_pty "${PTY_EXIST_HOME}" "${PTY_EXIST_LOGS}" "${PTY_EXIST_BIN}:${PATH}" $'\n' "${PTY_EXIST_OUT}" || rc=$?
assert_eq 0 "${rc}" "SEC-036: interactive PTY preserves existing key and exits 0"
assert_not_exists "${PTY_EXIST_SENTINEL}" "SEC-006: ssh-keygen not invoked when ~/.ssh/github already exists"
assert_eq "keep-existing-private-key" "$(cat "${PTY_EXIST_HOME}/.ssh/github")" "SEC-036: existing private key contents preserved"
assert_file_mode "${PTY_EXIST_HOME}/.ssh/github" "600" "SEC-036: existing private key tightened to 0600 on PTY run"
assert_file_mode "${PTY_EXIST_HOME}/.ssh/github.pub" "644" "SEC-036: existing public key set to 0644 on PTY run"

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

for host in localhost github.com gist.github.com example.com; do
  if HOME="${SSH_TEST_HOME}" ssh -F "${SSH_CONFIG}" -G "${host}" >/dev/null 2>&1; then
    pass "ssh/config parses cleanly for host: ${host}"
  else
    fail "ssh/config parse: ${host}" "ssh -F ssh/config -G ${host} failed"
  fi
done

CFG_EXAMPLE="$(ssh_eval example.com)"
CFG_GITHUB="$(ssh_eval github.com)"
CFG_GIST="$(ssh_eval gist.github.com)"

# SEC-023: VerifyHostKeyDNS no & UpdateHostKeys yes
assert_eq "false" "$(get_ssh_opt "${CFG_EXAMPLE}" verifyhostkeydns)" "SEC-023: verifyhostkeydns is false on example.com"
assert_eq "true" "$(get_ssh_opt "${CFG_EXAMPLE}" updatehostkeys)" "SEC-023: updatehostkeys is true on example.com"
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

# Behavioral Include ~/.ssh/config.local first-match-wins override + inherited global hardening
SSH_LOCAL_HOME="${TMP_DIR}/ssh_local_home"
mkdir -p "${SSH_LOCAL_HOME}"
mkdir -m 700 "${SSH_LOCAL_HOME}/.ssh"
cat > "${SSH_LOCAL_HOME}/.ssh/config.local" <<'EOF'
Host db.internal
    HostName 10.20.30.40
    User deploy
    Port 2222
    IdentityFile ~/.ssh/id_internal
EOF
chmod 600 "${SSH_LOCAL_HOME}/.ssh/config.local"

CFG_LOCAL="$(HOME="${SSH_LOCAL_HOME}" ssh -F "${SSH_CONFIG}" -G db.internal 2>/dev/null)"
assert_eq "10.20.30.40" "$(get_ssh_opt "${CFG_LOCAL}" hostname)" "SEC-034: ~/.ssh/config.local overrides HostName for db.internal"
assert_eq "deploy" "$(get_ssh_opt "${CFG_LOCAL}" user)" "SEC-034: ~/.ssh/config.local overrides User for db.internal"
assert_eq "2222" "$(get_ssh_opt "${CFG_LOCAL}" port)" "SEC-034: ~/.ssh/config.local overrides Port for db.internal"
assert_contains "/.ssh/id_internal" "$(get_ssh_opt "${CFG_LOCAL}" identityfile)" "SEC-034: ~/.ssh/config.local sets IdentityFile for db.internal"
assert_eq "no" "$(get_ssh_opt "${CFG_LOCAL}" forwardagent)" "SEC-034: global ForwardAgent no still applies to ~/.ssh/config.local hosts"
assert_eq "no" "$(get_ssh_opt "${CFG_LOCAL}" passwordauthentication)" "SEC-034: global PasswordAuthentication no still applies to ~/.ssh/config.local hosts"

# ==============================================================================
# 3. SEC-025, SEC-026, SEC-037: git/gitconfig.symlink (Static + Real Behavioral)
# ==============================================================================
info "3. Testing git/gitconfig.symlink (SEC-025, SEC-026, SEC-037)"

GITCONFIG="${PROJECT_ROOT}/git/gitconfig.symlink"
GLOBAL_IGNORE="${PROJECT_ROOT}/git/gitignore_global.symlink"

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

# Real sandbox Git behavioral tests (linked ~/.gitconfig & ~/.gitignore_global)
GIT_SANDBOX_BASE="${TMP_DIR}/git_sandbox_home"
make_sandbox_home "${GIT_SANDBOX_BASE}"
ln -s "${GITCONFIG}" "${SANDBOX_HOME}/.gitconfig"
ln -s "${GLOBAL_IGNORE}" "${SANDBOX_HOME}/.gitignore_global"

git_sb() {
  env -u GIT_CONFIG_GLOBAL HOME="${SANDBOX_HOME}" GIT_CONFIG_NOSYSTEM=1 git "$@"
}

# Verify [include] ~/.gitconfig.local behavior without modifying tracked gitconfig.symlink
assert_eq "m3drano@gmail.com" "$(git_sb config --get user.email)" "Git sandbox reads base user.email before .gitconfig.local"

cat > "${SANDBOX_HOME}/.gitconfig.local" <<'EOF'
[user]
	name = Sandbox Tester
	email = sandbox@example.test
[commit]
	gpgsign = false
[tag]
	gpgsign = false
[sandbox]
	marker = local-override-active
EOF

assert_eq "Sandbox Tester" "$(git_sb config --get user.name)" "SEC-025: [include] ~/.gitconfig.local overrides user.name"
assert_eq "sandbox@example.test" "$(git_sb config --get user.email)" "SEC-025: [include] ~/.gitconfig.local overrides user.email"
assert_eq "local-override-active" "$(git_sb config --get sandbox.marker)" "SEC-025: [include] ~/.gitconfig.local adds custom settings"
assert_contains ".gitconfig.local" "$(git_sb config --show-origin --get user.name)" "SEC-025: git config --show-origin resolves override to .gitconfig.local"
assert_eq "m3drano@gmail.com" "$(git_cfg_get user.email)" "SEC-025: tracked git/gitconfig.symlink remains unmodified"

# Verify init.defaultBranch = main, global ignore in real git status, and aliases
GIT_WORK_REPO="${TMP_DIR}/git_work_repo"
git_sb init -q "${GIT_WORK_REPO}"
assert_eq "main" "$(git_sb -C "${GIT_WORK_REPO}" symbolic-ref --short HEAD)" "Git honors init.defaultBranch = main"

touch \
  "${GIT_WORK_REPO}/.DS_Store" \
  "${GIT_WORK_REPO}/module.pyc" \
  "${GIT_WORK_REPO}/draft.txt~" \
  "${GIT_WORK_REPO}/.env" \
  "${GIT_WORK_REPO}/key.age" \
  "${GIT_WORK_REPO}/.netrc" \
  "${GIT_WORK_REPO}/id_ed25519.pub" \
  "${GIT_WORK_REPO}/edit.swp" \
  "${GIT_WORK_REPO}/compiled.elc" \
  "${GIT_WORK_REPO}/Cargo.lock" \
  "${GIT_WORK_REPO}/poetry.lock"
printf 'line one\n' > "${GIT_WORK_REPO}/README.md"

status_out="$(git_sb -C "${GIT_WORK_REPO}" status --porcelain)"
assert_contains "?? README.md" "${status_out}" "Git status shows normal untracked README.md"
assert_contains "?? Cargo.lock" "${status_out}" "SEC-027: Git status does not globally ignore Cargo.lock"
assert_contains "?? poetry.lock" "${status_out}" "SEC-027: Git status does not globally ignore poetry.lock"
for ignored_art in ".DS_Store" "module.pyc" "draft.txt~" ".env" "key.age" ".netrc" "id_ed25519.pub" "edit.swp" "compiled.elc"; do
  assert_not_contains "${ignored_art}" "${status_out}" "SEC-033: real git status hides globally ignored ${ignored_art}"
done

ls_ignored_out="$(git_sb -C "${GIT_WORK_REPO}" ls-ignored)"
assert_contains ".DS_Store" "${ls_ignored_out}" "Git alias ls-ignored reports .DS_Store"
assert_contains "module.pyc" "${ls_ignored_out}" "Git alias ls-ignored reports module.pyc"
assert_contains "draft.txt~" "${ls_ignored_out}" "Git alias ls-ignored reports draft.txt~"
assert_not_contains "Cargo.lock" "${ls_ignored_out}" "Git alias ls-ignored excludes Cargo.lock"

# Real aliases: st, unstage, ci, co, br, last, lg
git_sb -C "${GIT_WORK_REPO}" add README.md
assert_contains "A  README.md" "$(git_sb -C "${GIT_WORK_REPO}" st --short)" "Git alias 'st' reports staged README.md"
git_sb -C "${GIT_WORK_REPO}" unstage README.md >/dev/null
assert_contains "?? README.md" "$(git_sb -C "${GIT_WORK_REPO}" st --short)" "Git alias 'unstage' unstages README.md"

git_sb -C "${GIT_WORK_REPO}" add README.md Cargo.lock poetry.lock
git_sb -C "${GIT_WORK_REPO}" ci -q -m "first commit"
printf 'line two\n' >> "${GIT_WORK_REPO}/README.md"
git_sb -C "${GIT_WORK_REPO}" add README.md
git_sb -C "${GIT_WORK_REPO}" ci -q -m "second commit"

assert_eq "second commit" "$(git_sb -C "${GIT_WORK_REPO}" last --format=%s)" "Git alias 'last' returns latest commit subject"
assert_contains "second commit" "$(git_sb -C "${GIT_WORK_REPO}" lg)" "Git alias 'lg' renders commit graph log"
assert_contains "main" "$(git_sb -C "${GIT_WORK_REPO}" br)" "Git alias 'br' lists main branch"

# core.fileMode = false (unset repo-local core.filemode written by git init so ~/.gitconfig takes effect)
assert_eq "false" "$(git_sb config --global --get core.fileMode)" "Git ~/.gitconfig sets core.fileMode = false"
git_sb -C "${GIT_WORK_REPO}" config --unset core.filemode
chmod +x "${GIT_WORK_REPO}/README.md"
assert_not_contains "README.md" "$(git_sb -C "${GIT_WORK_REPO}" status --porcelain)" "Git honors core.fileMode = false on chmod +x"

# diff.mnemonicprefix = true
printf 'unstaged line\n' >> "${GIT_WORK_REPO}/README.md"
diff_out="$(git_sb -C "${GIT_WORK_REPO}" diff --no-color)"
assert_contains "diff --git i/README.md w/README.md" "${diff_out}" "Git honors diff.mnemonicprefix = true (i/ vs w/)"
git_sb -C "${GIT_WORK_REPO}" checkout -- README.md

# merge.conflictstyle = zdiff3
git_sb -C "${GIT_WORK_REPO}" co -q -b conflict-branch
printf 'branch change\n' > "${GIT_WORK_REPO}/README.md"
git_sb -C "${GIT_WORK_REPO}" add README.md
git_sb -C "${GIT_WORK_REPO}" ci -q -m "branch edit"
git_sb -C "${GIT_WORK_REPO}" co -q main
printf 'main change\n' > "${GIT_WORK_REPO}/README.md"
git_sb -C "${GIT_WORK_REPO}" add README.md
git_sb -C "${GIT_WORK_REPO}" ci -q -m "main edit"

merge_rc=0
git_sb -C "${GIT_WORK_REPO}" merge conflict-branch >/dev/null 2>&1 || merge_rc=$?
assert_nonzero "${merge_rc}" "Git merge detects conflict on diverging lines"
assert_contains "|||||||" "$(cat "${GIT_WORK_REPO}/README.md")" "Git honors merge.conflictstyle = zdiff3 (common ancestor markers)"
git_sb -C "${GIT_WORK_REPO}" merge --abort

# pull.rebase = true
UPSTREAM_BARE="${TMP_DIR}/upstream_bare.git"
CLONE_A="${TMP_DIR}/clone_a"
CLONE_B="${TMP_DIR}/clone_b"
git_sb init -q --bare "${UPSTREAM_BARE}"
git_sb -C "${GIT_WORK_REPO}" remote add origin "${UPSTREAM_BARE}"
git_sb -C "${GIT_WORK_REPO}" push -q -u origin main 2>/dev/null
git_sb clone -q "${UPSTREAM_BARE}" "${CLONE_A}"
git_sb clone -q "${UPSTREAM_BARE}" "${CLONE_B}"

printf 'remote-b\n' > "${CLONE_B}/b.txt"
git_sb -C "${CLONE_B}" add b.txt
git_sb -C "${CLONE_B}" ci -q -m "commit from B"
git_sb -C "${CLONE_B}" push -q origin main 2>/dev/null

printf 'local-a\n' > "${CLONE_A}/a.txt"
git_sb -C "${CLONE_A}" add a.txt
git_sb -C "${CLONE_A}" ci -q -m "commit from A"
git_sb -C "${CLONE_A}" pull -q --no-edit
assert_eq "" "$(git_sb -C "${CLONE_A}" log --merges --oneline)" "Git honors pull.rebase = true (linear history, zero merge commits)"
assert_contains "commit from A" "$(git_sb -C "${CLONE_A}" log --oneline)" "Git pull.rebase preserves local commit"
assert_contains "commit from B" "$(git_sb -C "${CLONE_A}" log --oneline)" "Git pull.rebase integrates upstream commit"

# safe.bareRepository = explicit
rc=0
bare_err="$(git_sb -C "${UPSTREAM_BARE}" status 2>&1)" || rc=$?
assert_nonzero "${rc}" "SEC-026: safe.bareRepository = explicit rejects implicit bare repo status"
assert_contains "bare repository" "${bare_err}" "SEC-026: implicit bare repository error explains bare rejection"
assert_eq "true" "$(git_sb --git-dir="${UPSTREAM_BARE}" rev-parse --is-bare-repository)" "SEC-026: explicit --git-dir works with bare repository"

# protocol.ext.allow = never & protocol.git.allow = never
rc=0
ext_err="$(git_sb ls-remote "ext::echo pwned" 2>&1)" || rc=$?
assert_nonzero "${rc}" "SEC-037: protocol.ext.allow = never rejects ext:: transport"
assert_contains "not allowed" "${ext_err}" "SEC-037: ext:: transport rejection message verified"

rc=0
git_proto_err="$(git_sb ls-remote "git://127.0.0.1:1/nonexistent.git" 2>&1)" || rc=$?
assert_nonzero "${rc}" "SEC-037: protocol.git.allow = never rejects git:// transport"
assert_contains "not allowed" "${git_proto_err}" "SEC-037: git:// transport rejection message verified"

# commit.gpgsign = true behavioral enforcement (separate sandbox without .gitconfig.local override)
SIGNED_HOME="${TMP_DIR}/git_signed_home"
SIGNED_REPO="${TMP_DIR}/git_signed_repo"
make_sandbox_home "${SIGNED_HOME}"
ln -s "${GITCONFIG}" "${SIGNED_HOME}/.gitconfig"
env -u GIT_CONFIG_GLOBAL HOME="${SIGNED_HOME}" GIT_CONFIG_NOSYSTEM=1 GNUPGHOME="${SIGNED_HOME}/gnupg" git init -q "${SIGNED_REPO}"
printf 'signed?\n' > "${SIGNED_REPO}/file.txt"
env -u GIT_CONFIG_GLOBAL HOME="${SIGNED_HOME}" GIT_CONFIG_NOSYSTEM=1 GNUPGHOME="${SIGNED_HOME}/gnupg" git -C "${SIGNED_REPO}" add file.txt
rc=0
sign_err="$(env -u GIT_CONFIG_GLOBAL HOME="${SIGNED_HOME}" GIT_CONFIG_NOSYSTEM=1 GNUPGHOME="${SIGNED_HOME}/gnupg" git -C "${SIGNED_REPO}" commit -m "unsigned test" 2>&1)" || rc=$?
assert_nonzero "${rc}" "SEC-025: commit.gpgsign = true blocks unsigned commit when no GPG key exists"
assert_contains "gpg" "${sign_err}" "SEC-025: git commit invokes gpg signing when commit.gpgsign = true"

# ==============================================================================
# 4. SEC-027 & SEC-033: gitignore_global.symlink, .gitignore, ssh/.gitignore
# ==============================================================================
info "4. Testing gitignore rules (SEC-027, SEC-033)"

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
  VIM_HOME="${TMP_DIR}/vim_sandbox_home"
  VIM_WORK="${TMP_DIR}/vim_work"
  make_sandbox_home "${VIM_HOME}"
  mkdir -p "${VIM_WORK}"
  ln -s "${VIMRC}" "${VIM_HOME}/.vimrc"

  # 5a: Verify exact effective Vim option values
  VIM_OPTS_OUT="$(HOME="${VIM_HOME}" vim -Nu "${VIMRC}" -i NONE -Es \
    -c 'redir => g:vopts | silent echo printf("compat=%d|bs=%s|si=%d|ml=%d|mls=%d|exrc=%d|sec=%d|swp=%d|bk=%d|wbk=%d|ts=%d|et=%d|vi=%s|swpname=%s", &compatible, &backspace, &smartindent, &modeline, &modelines, &exrc, &secure, &swapfile, &backup, &writebackup, &tabstop, &expandtab, &viminfo, swapname("%")) | redir END | put=g:vopts | %print | qa!' \
    2>/dev/null)"
  assert_contains "compat=0" "${VIM_OPTS_OUT}" "Vim enforces nocompatible (&compatible=0)"
  assert_contains "bs=2" "${VIM_OPTS_OUT}" "Vim enforces backspace=2"
  assert_contains "si=1" "${VIM_OPTS_OUT}" "Vim enforces smartindent=1"
  assert_contains "ml=0" "${VIM_OPTS_OUT}" "SEC-029: Vim enforces nomodeline (&modeline=0)"
  assert_contains "mls=0" "${VIM_OPTS_OUT}" "SEC-029: Vim enforces modelines=0"
  assert_contains "exrc=0" "${VIM_OPTS_OUT}" "SEC-029: Vim enforces noexrc (&exrc=0)"
  assert_contains "sec=1" "${VIM_OPTS_OUT}" "SEC-029: Vim enforces secure (&secure=1)"
  assert_contains "swp=0" "${VIM_OPTS_OUT}" "SEC-048: Vim enforces noswapfile (&swapfile=0)"
  assert_contains "bk=0" "${VIM_OPTS_OUT}" "SEC-048: Vim enforces nobackup (&backup=0)"
  assert_contains "wbk=0" "${VIM_OPTS_OUT}" "SEC-048: Vim enforces nowritebackup (&writebackup=0)"
  assert_contains "vi='20,<0,s1,h" "${VIM_OPTS_OUT}" "SEC-048: Vim restricts viminfo='20,<0,s1,h"
  assert_contains "swpname=" "${VIM_OPTS_OUT}" "SEC-048: Vim swapname('%') is empty with noswapfile"
  assert_not_contains ".swp" "${VIM_OPTS_OUT}" "SEC-048: Vim does not allocate a swapfile name"

  # 5b: Real file edit & write WITHOUT -n, verifying edit persists and zero swap/backup/undo artifacts exist
  VIM_EDIT_FILE="${VIM_WORK}/note.txt"
  printf 'alpha line\n' > "${VIM_EDIT_FILE}"
  rc=0
  HOME="${VIM_HOME}" vim -Nu "${VIMRC}" -i NONE -Es "${VIM_EDIT_FILE}" -c 's/alpha/omega/' -c 'wq!' >/dev/null 2>&1 || rc=$?
  assert_eq 0 "${rc}" "Vim real edit and write exited 0"
  assert_eq "omega line" "$(cat "${VIM_EDIT_FILE}")" "Vim edit persisted to disk"
  assert_not_exists "${VIM_WORK}/.note.txt.swp" "SEC-048: Vim created no .swp file during edit"
  assert_not_exists "${VIM_WORK}/note.txt~" "SEC-048: Vim created no ~ backup file during write"
  assert_not_exists "${VIM_WORK}/.note.txt.un~" "SEC-048: Vim created no .un~ undo file"
  assert_eq "note.txt" "$(ls -A "${VIM_WORK}")" "SEC-048: Vim working directory contains only the edited file"

  # 5c: Behavioral modeline + local .exrc/.vimrc attack neutralization
  VIM_ATTACK_DIR="${TMP_DIR}/vim_attack"
  mkdir -p "${VIM_ATTACK_DIR}"
  VIM_ATTACK_FILE="${VIM_ATTACK_DIR}/target.c"
  VIM_PWNED_SENTINEL="${VIM_ATTACK_DIR}/modeline_pwned"
  cat > "${VIM_ATTACK_FILE}" <<EOF
/* vim: set ts=2 et foldmethod=expr foldexpr=writefile(['PWNED'],'${VIM_PWNED_SENTINEL}') : */
int main(void) { return 0; }
EOF
  printf 'let g:pwned_exrc = 1\nset tabstop=2\n' > "${VIM_ATTACK_DIR}/.exrc"
  printf 'let g:pwned_exrc = 1\nset tabstop=2\n' > "${VIM_ATTACK_DIR}/.vimrc"

  rc=0
  VIM_ATK_OUT="$(
    cd "${VIM_ATTACK_DIR}" && \
    HOME="${VIM_HOME}" vim -Nu "${VIMRC}" -i NONE -Es "${VIM_ATTACK_FILE}" \
      -c 'redir => g:vatk | silent echo printf("ts=%d|et=%d|fm=%s|pwn=%d", &ts, &et, &foldmethod, exists("g:pwned_exrc")) | redir END | put=g:vatk | %print | qa!' \
      2>/dev/null
  )" || rc=$?
  assert_eq 0 "${rc}" "SEC-029: Vim opens file with malicious modeline and local .exrc cleanly"
  assert_contains "ts=8" "${VIM_ATK_OUT}" "SEC-029: malicious modeline and local .exrc/.vimrc did not alter tabstop"
  assert_contains "et=0" "${VIM_ATK_OUT}" "SEC-029: malicious modeline did not enable expandtab"
  assert_contains "fm=manual" "${VIM_ATK_OUT}" "SEC-029: malicious modeline did not set foldmethod=expr"
  assert_contains "pwn=0" "${VIM_ATK_OUT}" "SEC-029: noexrc blocked local .exrc/.vimrc execution"
  assert_not_exists "${VIM_PWNED_SENTINEL}" "SEC-029: malicious modeline foldexpr did not write sentinel file"

  # 5d: Behavioral ~/.vimrc symlink load (without -i NONE) verifying viminfo doesn't persist >0 lines of registers
  VIM_INFO_FILE="${VIM_WORK}/reg_test.txt"
  printf 'secret_reg_line_1\nsecret_reg_line_2\n' > "${VIM_INFO_FILE}"
  rc=0
  HOME="${VIM_HOME}" vim -Es "${VIM_INFO_FILE}" -c '1,2y a' -c 'wq!' >/dev/null 2>&1 || rc=$?
  assert_eq 0 "${rc}" "SEC-048: Vim with symlinked ~/.vimrc and viminfo exits 0"
  if [[ -f "${VIM_HOME}/.viminfo" ]]; then
    assert_not_contains "secret_reg_line_1" "$(cat "${VIM_HOME}/.viminfo")" "SEC-048: viminfo (<0) does not persist yanked register contents"
  else
    pass "SEC-048: viminfo (<0) persisted no register lines"
  fi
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
  # Build controlled minimal PATH without host wl-copy/xclip/pbcopy so all 4 branches are deterministic
  TMUX_BASE_BIN="${TMP_DIR}/tmux_base_bin"
  mkdir -p "${TMUX_BASE_BIN}"
  for cmd in sh bash sleep tmux env dirname basename cat true false id uname; do
    if cmd_path="$(command -v "${cmd}" 2>/dev/null)"; then
      ln -sf "${cmd_path}" "${TMUX_BASE_BIN}/${cmd}"
    fi
  done

  make_clip_mock() {
    local dir="$1"
    local tool="$2"
    mkdir -p "${dir}"
    printf '#!/bin/sh\nexit 0\n' > "${dir}/${tool}"
    chmod +x "${dir}/${tool}"
  }

  start_tmux_branch() {
    local sock_suffix="$1"
    local path_env="$2"
    local expect_pattern="${3:-}"
    local sock="${TMUX_SOCK_DIR}/${sock_suffix}.sock"
    TMUX_TEST_SOCKS+=("${sock}")

    local rc=0
    local tmux_err=""
    tmux_err="$(
      PATH="${path_env}" \
        tmux -S "${sock}" -f "${TMUX_CONF}" new-session -d -s sec_test 'sleep 30' 2>&1
    )" || rc=$?
    if [[ "${rc}" -ne 0 ]]; then
      printf "     [Debug] tmux (%s) failed: %s\n" "${sock_suffix}" "${tmux_err:0:300}" >&2
    fi
    assert_eq 0 "${rc}" "SEC-047: tmux (${sock_suffix}) starts cleanly with tmux.conf.symlink"

    # Wait deterministically for background if-shell -b completion
    local i=0
    local keys_probe=""
    while [[ "${i}" -lt 30 ]]; do
      if [[ -n "${expect_pattern}" ]]; then
        keys_probe="$(tmux -S "${sock}" list-keys -T copy-mode 2>/dev/null || true)"
        if [[ "${keys_probe}" == *"${expect_pattern}"* ]]; then
          break
        fi
      elif [[ "${i}" -ge 4 ]]; then
        break
      fi
      sleep 0.05
      i=$((i + 1))
    done

    TMUX_ACTIVE_SOCK="${sock}"
  }

  query_tmux_copy_keys() {
    local sock="$1"
    local tbl="$2"
    tmux -S "${sock}" list-keys -T "${tbl}" 2>/dev/null || true
  }

  stop_tmux_branch() {
    local sock="$1"
    local label="$2"
    tmux -S "${sock}" kill-server >/dev/null 2>&1 || true
    local list_rc=0
    tmux -S "${sock}" list-sessions >/dev/null 2>&1 || list_rc=$?
    assert_nonzero "${list_rc}" "tmux (${label}) server cleanly stopped (no leftover session)"
  }

  # Branch 1: wl-copy (even when xclip & pbcopy also exist, wl-copy must win)
  WL_BIN="${TMP_DIR}/clip_wl_bin"
  make_clip_mock "${WL_BIN}" "wl-copy"
  make_clip_mock "${WL_BIN}" "xclip"
  make_clip_mock "${WL_BIN}" "pbcopy"
  start_tmux_branch "wl" "${WL_BIN}:${TMUX_BASE_BIN}" "wl-copy"
  SOCK_WL="${TMUX_ACTIVE_SOCK}"

  WL_CM="$(query_tmux_copy_keys "${SOCK_WL}" copy-mode)"
  WL_CME="$(query_tmux_copy_keys "${SOCK_WL}" copy-mode-emacs)"
  WL_CMV="$(query_tmux_copy_keys "${SOCK_WL}" copy-mode-vi)"
  assert_match 'copy-mode[[:space:]]+M-w.*copy-pipe-and-cancel.*wl-copy' "${WL_CM}" "SEC-047 (wl-copy): copy-mode M-w pipes to wl-copy"
  assert_match 'copy-mode[[:space:]]+C-w.*copy-pipe-and-cancel.*wl-copy' "${WL_CM}" "SEC-047 (wl-copy): copy-mode C-w pipes to wl-copy"
  assert_match 'copy-mode-emacs[[:space:]]+M-w.*copy-pipe-and-cancel.*wl-copy' "${WL_CME}" "SEC-047 (wl-copy): copy-mode-emacs M-w pipes to wl-copy"
  assert_match 'copy-mode-emacs[[:space:]]+C-w.*copy-pipe-and-cancel.*wl-copy' "${WL_CME}" "SEC-047 (wl-copy): copy-mode-emacs C-w pipes to wl-copy"
  assert_not_contains "xclip" "${WL_CM}${WL_CME}" "SEC-047 (wl-copy): wl-copy takes priority over xclip"
  assert_not_contains "pbcopy" "${WL_CM}${WL_CME}" "SEC-047 (wl-copy): wl-copy takes priority over pbcopy"
  if printf '%s\n%s\n%s\n' "${WL_CM}" "${WL_CME}" "${WL_CMV}" | grep -E 'MouseDragEnd1Pane.*(wl-copy|xclip|pbcopy)' >/dev/null 2>&1; then
    fail "SEC-047 (wl-copy): MouseDragEnd1Pane must not pipe to OS clipboard" "found OS clipboard pipe"
  else
    pass "SEC-047 (wl-copy): MouseDragEnd1Pane does not pipe to OS clipboard across copy-mode tables"
  fi
  stop_tmux_branch "${SOCK_WL}" "wl-copy"

  # Branch 2: xclip (no wl-copy; xclip & pbcopy present -> xclip must win)
  XC_BIN="${TMP_DIR}/clip_xclip_bin"
  make_clip_mock "${XC_BIN}" "xclip"
  make_clip_mock "${XC_BIN}" "pbcopy"
  start_tmux_branch "xclip" "${XC_BIN}:${TMUX_BASE_BIN}" "xclip"
  SOCK_XC="${TMUX_ACTIVE_SOCK}"

  XC_CM="$(query_tmux_copy_keys "${SOCK_XC}" copy-mode)"
  XC_CME="$(query_tmux_copy_keys "${SOCK_XC}" copy-mode-emacs)"
  assert_match 'copy-mode[[:space:]]+M-w.*copy-pipe-and-cancel.*xclip -selection clipboard -in' "${XC_CM}" "SEC-047 (xclip): copy-mode M-w pipes to xclip"
  assert_match 'copy-mode[[:space:]]+C-w.*copy-pipe-and-cancel.*xclip -selection clipboard -in' "${XC_CM}" "SEC-047 (xclip): copy-mode C-w pipes to xclip"
  assert_match 'copy-mode-emacs[[:space:]]+M-w.*copy-pipe-and-cancel.*xclip -selection clipboard -in' "${XC_CME}" "SEC-047 (xclip): copy-mode-emacs M-w pipes to xclip"
  assert_match 'copy-mode-emacs[[:space:]]+C-w.*copy-pipe-and-cancel.*xclip -selection clipboard -in' "${XC_CME}" "SEC-047 (xclip): copy-mode-emacs C-w pipes to xclip"
  assert_not_contains "pbcopy" "${XC_CM}${XC_CME}" "SEC-047 (xclip): xclip takes priority over pbcopy"
  stop_tmux_branch "${SOCK_XC}" "xclip"

  # Branch 3: pbcopy (only pbcopy present)
  PB_BIN="${TMP_DIR}/clip_pb_bin"
  make_clip_mock "${PB_BIN}" "pbcopy"
  start_tmux_branch "pbcopy" "${PB_BIN}:${TMUX_BASE_BIN}" "pbcopy"
  SOCK_PB="${TMUX_ACTIVE_SOCK}"

  PB_CM="$(query_tmux_copy_keys "${SOCK_PB}" copy-mode)"
  PB_CME="$(query_tmux_copy_keys "${SOCK_PB}" copy-mode-emacs)"
  assert_match 'copy-mode[[:space:]]+M-w.*copy-pipe-and-cancel.*pbcopy' "${PB_CM}" "SEC-047 (pbcopy): copy-mode M-w pipes to pbcopy"
  assert_match 'copy-mode[[:space:]]+C-w.*copy-pipe-and-cancel.*pbcopy' "${PB_CM}" "SEC-047 (pbcopy): copy-mode C-w pipes to pbcopy"
  assert_match 'copy-mode-emacs[[:space:]]+M-w.*copy-pipe-and-cancel.*pbcopy' "${PB_CME}" "SEC-047 (pbcopy): copy-mode-emacs M-w pipes to pbcopy"
  assert_match 'copy-mode-emacs[[:space:]]+C-w.*copy-pipe-and-cancel.*pbcopy' "${PB_CME}" "SEC-047 (pbcopy): copy-mode-emacs C-w pipes to pbcopy"
  stop_tmux_branch "${SOCK_PB}" "pbcopy"

  # Branch 4: Fallback when none of wl-copy/xclip/pbcopy exist
  start_tmux_branch "none" "${TMUX_BASE_BIN}" ""
  SOCK_NONE="${TMUX_ACTIVE_SOCK}"
  # Ensure nested if-shell -b checks finished via a short synchronous run-shell
  tmux -S "${SOCK_NONE}" run-shell 'true' >/dev/null 2>&1 || true

  NONE_CM="$(query_tmux_copy_keys "${SOCK_NONE}" copy-mode)"
  NONE_CME="$(query_tmux_copy_keys "${SOCK_NONE}" copy-mode-emacs)"
  NONE_CMV="$(query_tmux_copy_keys "${SOCK_NONE}" copy-mode-vi)"
  NONE_ALL="${NONE_CM}"$'\n'"${NONE_CME}"$'\n'"${NONE_CMV}"
  assert_not_contains "wl-copy" "${NONE_ALL}" "SEC-047 (none): no wl-copy binding when no clipboard tool exists"
  assert_not_contains "xclip" "${NONE_ALL}" "SEC-047 (none): no xclip binding when no clipboard tool exists"
  assert_not_contains "pbcopy" "${NONE_ALL}" "SEC-047 (none): no pbcopy binding when no clipboard tool exists"
  if printf '%s\n' "${NONE_ALL}" | grep -E '(M-w|C-w).*copy-pipe-and-cancel[[:space:]]+[^[:space:]]' >/dev/null 2>&1; then
    fail "SEC-047 (none): no external clipboard pipe added to M-w/C-w" "unexpected command passed to copy-pipe-and-cancel"
  else
    pass "SEC-047 (none): M-w and C-w carry no external clipboard command when none exist"
  fi

  # Also verify live tmux server/session/window options and prefix keybindings on this server
  TMUX_SRV_OPTS="$(tmux -S "${SOCK_NONE}" show-options -s 2>/dev/null || true)"
  TMUX_GLOB_OPTS="$(tmux -S "${SOCK_NONE}" show-options -g 2>/dev/null || true)"
  TMUX_WIN_OPTS="$(tmux -S "${SOCK_NONE}" show-window-options -g 2>/dev/null || true)"
  TMUX_PREFIX_KEYS="$(tmux -S "${SOCK_NONE}" list-keys -T prefix 2>/dev/null || true)"
  TMUX_WIN_INDICES="$(tmux -S "${SOCK_NONE}" list-windows -t sec_test -F '#{window_index}' 2>/dev/null || true)"

  assert_contains "set-clipboard off" "${TMUX_SRV_OPTS}" "SEC-047: tmux server set-clipboard is off"
  assert_contains "escape-time 0" "${TMUX_SRV_OPTS}" "tmux server escape-time is 0"
  assert_contains "default-terminal tmux-256color" "${TMUX_SRV_OPTS}" "tmux server default-terminal is tmux-256color"
  assert_contains "extended-keys on" "${TMUX_SRV_OPTS}" "tmux server extended-keys is on"
  assert_contains "focus-events on" "${TMUX_SRV_OPTS}" "tmux server focus-events is on"

  assert_contains "allow-passthrough off" "${TMUX_GLOB_OPTS}"$'\n'"${TMUX_WIN_OPTS}" "SEC-047: tmux allow-passthrough is off"
  assert_contains "base-index 1" "${TMUX_GLOB_OPTS}" "tmux global base-index is 1"
  assert_eq "1" "${TMUX_WIN_INDICES}" "tmux live initial window actually uses 1-based index (1)"
  assert_contains "history-limit 50000" "${TMUX_GLOB_OPTS}" "tmux history-limit is 50000"
  assert_contains "mouse on" "${TMUX_GLOB_OPTS}" "tmux mouse is on"
  assert_contains "renumber-windows on" "${TMUX_GLOB_OPTS}" "tmux renumber-windows is on"
  assert_contains "status on" "${TMUX_GLOB_OPTS}" "tmux status is on"
  assert_contains "status-keys emacs" "${TMUX_GLOB_OPTS}" "tmux status-keys is emacs"
  assert_contains "status-position bottom" "${TMUX_GLOB_OPTS}" "tmux status-position is bottom"
  assert_contains "set-titles on" "${TMUX_GLOB_OPTS}" "tmux set-titles is on"

  assert_contains "allow-rename off" "${TMUX_WIN_OPTS}" "SEC-047: tmux allow-rename is off"
  assert_contains "mode-keys emacs" "${TMUX_WIN_OPTS}" "tmux window mode-keys is emacs"
  assert_contains "pane-base-index 1" "${TMUX_WIN_OPTS}" "tmux pane-base-index is 1"
  assert_contains "monitor-activity on" "${TMUX_WIN_OPTS}" "tmux monitor-activity is on"
  assert_contains "xterm-keys on" "${TMUX_WIN_OPTS}" "tmux xterm-keys is on"

  assert_match 'prefix[[:space:]]+b[[:space:]]+send-prefix' "${TMUX_PREFIX_KEYS}" "tmux prefix binding 'b' -> send-prefix active"
  assert_match 'prefix[[:space:]]+C-b[[:space:]]+last-window' "${TMUX_PREFIX_KEYS}" "tmux prefix binding 'C-b' -> last-window active"
  assert_match 'prefix[[:space:]]+v[[:space:]]+split-window -h' "${TMUX_PREFIX_KEYS}" "tmux prefix binding 'v' -> horizontal split active"
  assert_match 'prefix[[:space:]]+s[[:space:]]+split-window -v' "${TMUX_PREFIX_KEYS}" "tmux prefix binding 's' -> vertical split active"
  assert_match 'prefix[[:space:]]+c[[:space:]]+new-window' "${TMUX_PREFIX_KEYS}" "tmux prefix binding 'c' -> new-window active"
  assert_match 'prefix[[:space:]]+e[[:space:]]+split-window' "${TMUX_PREFIX_KEYS}" "tmux prefix binding 'e' -> emacs split active"
  assert_match 'prefix[[:space:]]+E[[:space:]]+split-window -h' "${TMUX_PREFIX_KEYS}" "tmux prefix binding 'E' -> emacs h-split active"
  assert_match 'prefix[[:space:]]+i[[:space:]]+new-window irssi' "${TMUX_PREFIX_KEYS}" "tmux prefix binding 'i' -> irssi active"

  stop_tmux_branch "${SOCK_NONE}" "none/opts"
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

  eval_latexmkrc() {
    local fake_os="$1"
    perl -e '
      use strict;
      use warnings;
      local $^O = $ARGV[1];
      our ($pdflatex, $pdf_previewer, $pdf_mode, $clean_ext);
      my $rc = do $ARGV[0];
      die "do failed: " . ($@ || $!) unless defined $rc;
      print "PDFLATEX=" . ($pdflatex // "") . "\n";
      print "PREVIEWER=" . ($pdf_previewer // "") . "\n";
      print "PDF_MODE=" . (defined $pdf_mode ? $pdf_mode : "UNDEF") . "\n";
      print "CLEAN_EXT=" . ($clean_ext // "") . "\n";
    ' "${LATEXMKRC}" "${fake_os}"
  }

  LATEX_LINUX="$(eval_latexmkrc "linux")"
  LATEX_DARWIN="$(eval_latexmkrc "darwin")"

  linux_pdflatex="$(printf '%s\n' "${LATEX_LINUX}" | sed -n 's/^PDFLATEX=//p')"
  linux_preview="$(printf '%s\n' "${LATEX_LINUX}" | sed -n 's/^PREVIEWER=//p')"
  linux_mode="$(printf '%s\n' "${LATEX_LINUX}" | sed -n 's/^PDF_MODE=//p')"
  linux_clean="$(printf '%s\n' "${LATEX_LINUX}" | sed -n 's/^CLEAN_EXT=//p')"

  darwin_pdflatex="$(printf '%s\n' "${LATEX_DARWIN}" | sed -n 's/^PDFLATEX=//p')"
  darwin_preview="$(printf '%s\n' "${LATEX_DARWIN}" | sed -n 's/^PREVIEWER=//p')"
  darwin_mode="$(printf '%s\n' "${LATEX_DARWIN}" | sed -n 's/^PDF_MODE=//p')"
  darwin_clean="$(printf '%s\n' "${LATEX_DARWIN}" | sed -n 's/^CLEAN_EXT=//p')"

  assert_eq "pdflatex -interaction=nonstopmode -synctex=1 %O -no-shell-escape %S" "${linux_pdflatex}" "SEC-049 (linux): \$pdflatex evaluates with -no-shell-escape after %O"
  assert_eq "pdflatex -interaction=nonstopmode -synctex=1 %O -no-shell-escape %S" "${darwin_pdflatex}" "SEC-049 (darwin): \$pdflatex evaluates with -no-shell-escape after %O"
  assert_match '%O[[:space:]]+-no-shell-escape[[:space:]]+%S' "${linux_pdflatex}" "SEC-049: -no-shell-escape follows %O"
  if [[ "${linux_pdflatex}" =~ (^|[[:space:]])-shell-escape([[:space:]]|$) ]]; then
    fail "SEC-049: -shell-escape enabled" "found enabled -shell-escape in ${linux_pdflatex}"
  else
    pass "SEC-049: -shell-escape is not enabled in evaluated \$pdflatex"
  fi

  assert_eq "start xdg-open %S" "${linux_preview}" "SEC-049 (linux): \$pdf_previewer evaluates to 'start xdg-open %S'"
  assert_not_contains "2>/dev/null" "${linux_preview}" "SEC-049 (linux): \$pdf_previewer contains no shell stderr redirect"
  assert_not_contains "&" "${linux_preview}" "SEC-049 (linux): \$pdf_previewer contains no shell background '&'"
  assert_not_contains "skim" "${linux_preview}" "SEC-049 (linux): \$pdf_previewer does not select macOS skim"

  assert_eq "open -a skim" "${darwin_preview}" "SEC-049 (darwin): \$pdf_previewer evaluates to 'open -a skim'"
  assert_not_contains "xdg-open" "${darwin_preview}" "SEC-049 (darwin): \$pdf_previewer does not select Linux xdg-open"

  assert_eq "UNDEF" "${linux_mode}" "SEC-049 (linux): \$pdf_mode left unset (default)"
  assert_eq "UNDEF" "${darwin_mode}" "SEC-049 (darwin): \$pdf_mode left unset (default)"
  assert_eq "bbl rel %R-blx.bib %R.synctex.gz" "${linux_clean}" "SEC-049 (linux): \$clean_ext evaluated accurately"
  assert_eq "bbl rel %R-blx.bib %R.synctex.gz" "${darwin_clean}" "SEC-049 (darwin): \$clean_ext evaluated accurately"
else
  fail "SEC-049: perl binary required for verification" "perl not found in PATH"
fi

# ==============================================================================
# Summary
# ==============================================================================
enforce_no_skips_in_ci
TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "${TIER_START}" "${TIER_END}")
tier_summary "${TIER_NAME}" "${SLA_MS}" "${TIER_DURATION}"

if [[ "${TIER_FAILED}" -gt 0 ]]; then
  exit 1
fi
exit 0
