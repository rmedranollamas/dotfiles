#!/bin/bash
# -*- mode: sh -*-

log_dir="${DOTFILES_LOG_DIR:-${DOTFILES_ROOT:-$HOME/dotfiles}/logs}"
# shellcheck disable=SC2174  # umask 077 ensures intermediate directories are also 0700
(umask 077 && mkdir -m 700 -p "${log_dir}")
chmod 700 "${log_dir}"
log="${log_dir}/os.install.log"
if [[ -L "${log}" ]]; then
  echo "Refusing to write to symlinked log file: ${log}" >&2
  exit 1
fi
(umask 077 && touch "${log}")
chmod 600 "${log}"

# Installs packages in Debian / Ubuntu.
if command -v apt-get &>/dev/null; then
  packages=(tmux emacs-nox colordiff ripgrep fd-find fzf curl git jq)
  missing=()
  for pkg in "${packages[@]}"; do
    if ! dpkg -s "$pkg" &>/dev/null; then
      missing+=("$pkg")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    # shellcheck disable=SC2024  # Intentionally redirect output to user-owned private log
    sudo -n apt-get update -q -y >> "${log}" 2>&1 || true
    # shellcheck disable=SC2024  # Intentionally redirect output to user-owned private log
    sudo -n apt-get install -q -y "${missing[@]}" >> "${log}" 2>&1 || true
  fi
fi

unset log log_dir
