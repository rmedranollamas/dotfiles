#!/bin/bash
set -euo pipefail
umask 077

ssh_dir="${HOME}/.ssh"
if [[ -L "${ssh_dir}" ]]; then
  printf 'Error: refusing to operate on symlinked SSH directory: %s\n' "${ssh_dir}" >&2
  exit 1
fi
if [[ -e "${ssh_dir}" && ! -d "${ssh_dir}" ]]; then
  printf 'Error: %s exists and is not a directory\n' "${ssh_dir}" >&2
  exit 1
fi
mkdir -m 700 -p "${ssh_dir}"
chmod 700 "${ssh_dir}"

default_root="${DOTFILES_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd -P)}"
log_dir="${DOTFILES_LOG_DIR:-${default_root}/logs}"
if [[ -L "${log_dir}" ]]; then
  printf 'Error: refusing to use symlinked log directory: %s\n' "${log_dir}" >&2
  exit 1
fi
mkdir -m 700 -p "${log_dir}"
chmod 700 "${log_dir}"

log="${log_dir}/ssh.install.log"
if [[ -L "${log}" ]]; then
  printf 'Error: refusing to write to symlinked log file: %s\n' "${log}" >&2
  exit 1
fi

hostname_f="$(hostname -f 2>/dev/null || hostname)"
comment="${SSH_KEY_COMMENT:-${USER:-user}@${hostname_f}}"

assert_not_symlink() {
  local path="$1"
  if [[ -L "${path}" ]]; then
    printf 'Error: refusing to operate on symlinked SSH path: %s\n' "${path}" >&2
    exit 1
  fi
}

enforce_key_permissions() {
  local key_path="$1"
  assert_not_symlink "${key_path}"
  assert_not_symlink "${key_path}.pub"
  if [[ -f "${key_path}" ]]; then
    chmod 600 "${key_path}"
  fi
  if [[ -f "${key_path}.pub" ]]; then
    chmod 644 "${key_path}.pub"
  fi
}

# Primary GitHub key path (for hardware-backed FIDO2 keys, prefer:
#   ssh-keygen -t ed25519-sk -C "${comment}" -f "${ssh_dir}/github"
# Additional personal/cloud keys should be generated interactively and
# referenced from ~/.ssh/config.local.)
key_path="${ssh_dir}/github"
assert_not_symlink "${key_path}"
assert_not_symlink "${key_path}.pub"

if [[ ! -f "${key_path}" ]]; then
  if [[ -t 0 ]]; then
    printf 'Generating encrypted Ed25519 SSH key at %s (enter a strong passphrase; or cancel and use -t ed25519-sk for FIDO2)\n' "${key_path}"
    ssh-keygen -a 100 -o -t ed25519 -C "${comment}" -f "${key_path}"
    printf '[%s] Generated interactive SSH key: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${key_path}" >> "${log}"
  else
    printf '[%s] Skipping unattended SSH key generation for %s (non-interactive session; run ssh/install.sh interactively to set a passphrase or use -t ed25519-sk)\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${key_path}" >> "${log}"
  fi
else
  printf '[%s] Existing SSH key present at %s; enforcing permissions\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${key_path}" >> "${log}"
fi

# Enforce strict permissions on existing key files (refusing symlinks)
enforce_key_permissions "${ssh_dir}/github"
enforce_key_permissions "${ssh_dir}/google_compute_engine"

if [[ -f "${ssh_dir}/config" ]]; then
  chmod 600 "${ssh_dir}/config"
fi
if [[ -f "${ssh_dir}/config.local" && ! -L "${ssh_dir}/config.local" ]]; then
  chmod 600 "${ssh_dir}/config.local"
fi
if [[ -f "${log}" && ! -L "${log}" ]]; then
  chmod 600 "${log}"
fi
