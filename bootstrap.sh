#!/bin/bash
# -*- mode: sh -*-
#
# Bootstrap script to install the dotfiles.
#
# This script will install the bootfiles by looking into each of the topical
# directories and sourcing the install.sh found there.

DOTFILES_ROOT="${DOTFILES_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd -P)}"
export DOTFILES_ROOT

log_info () {
  printf "\r\033[2K  [\033[00;34mINFO\033[0m] %s\n" "$1"
}

log_ok () {
  printf "\r\033[2K  [ \033[00;32mOK\033[0m ] %s\n" "$1"
}

log_sys () {
  printf "\r\033[2K  [ \033[0;31mOS\033[0m ] %s\n" "$1"
}

link_file() {
  local src="$1"
  local dest="$2"

  if [[ -L "$dest" ]] && [[ "$(readlink -f "$dest" 2>/dev/null || readlink "$dest" 2>/dev/null)" == "$(readlink -f "$src" 2>/dev/null || echo "$src")" ]]; then
    log_ok "$dest already points to $src"
    return 0
  fi

  if [[ -e "$dest" || -L "$dest" ]]; then
    local backup="${dest}.bak"
    if [[ -e "${backup}" || -L "${backup}" ]]; then
      local stamp
      stamp="$(date +%Y%m%d%H%M%S)"
      backup="${dest}.bak.${stamp}.$$"
      local n=1
      while [[ -e "${backup}" || -L "${backup}" ]]; do
        backup="${dest}.bak.${stamp}.$$.${n}"
        n=$((n + 1))
      done
    fi
    log_info "Backing up ${dest} to ${backup}"
    mv -- "${dest}" "${backup}"
  fi

  ln -sfn -- "$src" "$dest"
  log_ok "symlink $dest -> $src created"
}

setup_ssh() {
  local ssh_dir="${HOME}/.ssh"
  local ssh_config_src="${DOTFILES_ROOT}/ssh/config"
  local ssh_config_dest="${ssh_dir}/config"

  if [[ -L "${ssh_dir}" ]]; then
    log_info "Unlinking symlinked ${ssh_dir}"
    rm -f -- "${ssh_dir}"
  fi

  # shellcheck disable=SC2174  # umask 077 ensures intermediate directories are also 0700
  (umask 077 && mkdir -m 700 -p "${ssh_dir}")
  chmod 700 "${ssh_dir}"

  if [[ -f "${ssh_config_src}" && ! -L "${ssh_config_src}" ]]; then
    link_file "${ssh_config_src}" "${ssh_config_dest}"
    chmod 600 "${ssh_config_src}"
    chmod 600 "${ssh_config_dest}"
  fi
}

setup_directories() {
  local state_home="${XDG_STATE_HOME:-${HOME}/.local/state}"
  local dir
  for dir in \
    "${HOME}/.ssh" \
    "${HOME}/.saves" \
    "${state_home}/emacs" \
    "${state_home}/emacs/auto-saves" \
    "${HOME}/.config/shell"; do
    if [[ -L "${dir}" ]]; then
      log_info "Refusing to chmod symlinked directory ${dir}; skipping"
      continue
    fi
    if [[ ! -d "${dir}" ]]; then
      # shellcheck disable=SC2174  # umask 077 ensures intermediate directories are also 0700
      (umask 077 && mkdir -m 700 -p "${dir}")
    fi
    chmod 700 "${dir}"
  done
}

install() {
  local file
  while IFS= read -r -d '' file; do
    log_info "running ${file}..."
    bash "${file}"
  done < <(find "${DOTFILES_ROOT}" -maxdepth 2 -type f -name 'install.sh' ! -path '*/.git/*' -print0)
}

system_setup() {
  local sys_name os_script
  sys_name="$(uname -s)"
  os_script="${DOTFILES_ROOT}/os/${sys_name}/install.sh"
  if [[ -f "${os_script}" && ! -L "${os_script}" ]]; then
    log_sys "setting up ${os_script}..."
    bash "${os_script}"
  fi
}

symlink() {
  local file
  while IFS= read -r -d '' file; do
    link_file "${file}" "${HOME}/.$(basename "${file%.*}")"
  done < <(find "${DOTFILES_ROOT}" -maxdepth 2 \( -type f -o -type d \) -name '*.symlink' ! -path '*/.git/*' -print0)
}

bootstrap() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    echo "Error: Refusing to run bootstrap.sh as root." >&2
    exit 1
  fi

  # Create a private logs dir.
  DOTFILES_LOG_DIR="${DOTFILES_LOG_DIR:-${DOTFILES_ROOT}/logs}"
  export DOTFILES_LOG_DIR
  if [[ ! -L "${DOTFILES_LOG_DIR}" ]]; then
    # shellcheck disable=SC2174  # umask 077 ensures intermediate directories are also 0700
    (umask 077 && mkdir -m 700 -p "${DOTFILES_LOG_DIR}")
    chmod 700 "${DOTFILES_LOG_DIR}"
  fi

  # Use first system tools, since those in bin might have dependencies.
  export PATH="${PATH:+${PATH}:}${DOTFILES_ROOT}/bin"

  local used_sudo=0
  if command -v sudo >/dev/null 2>&1 && sudo -n -v &>/dev/null; then
    used_sudo=1
    log_ok 'sudo credentials renewed'
  fi

  setup_ssh
  setup_directories
  if [[ "${DOTFILES_SKIP_OS_SETUP:-0}" == "1" ]]; then
    log_info "Skipping OS setup (DOTFILES_SKIP_OS_SETUP=1)"
  else
    system_setup
    if [[ "${used_sudo}" -eq 1 ]] || (command -v sudo >/dev/null 2>&1 && sudo -n -v &>/dev/null); then
      sudo -k 2>/dev/null || true
    fi
  fi
  echo ''
  link_file "${DOTFILES_ROOT}/bin" "${HOME}/.bin"
  echo ''
  install
  echo ''
  symlink
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  # Make bash exit if some command does not return 0.
  set -e

  echo ''

  bootstrap

  echo ''
fi
