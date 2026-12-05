#!/bin/bash
# -*- mode: sh -*-
# Configuration for Linux machines.

if [[ "$OSTYPE" == linux* ]]; then
  # Standard Linux paths
  # Snap
  if [[ -d "/snap/bin" && ":$PATH:" != *":/snap/bin:"* ]]; then
    export PATH="${PATH:+${PATH}:}/snap/bin"
  fi

  # Flatpak
  if [[ -d "/var/lib/flatpak/exports/bin" && ":$PATH:" != *":/var/lib/flatpak/exports/bin:"* ]]; then
    export PATH="${PATH:+${PATH}:}/var/lib/flatpak/exports/bin"
  fi
  if [[ -d "${HOME}/.local/share/flatpak/exports/bin" && ":$PATH:" != *":${HOME}/.local/share/flatpak/exports/bin:"* ]]; then
    export PATH="${PATH:+${PATH}:}${HOME}/.local/share/flatpak/exports/bin"
  fi

  _dotfiles_linux_trusted_path() {
    local target="$1"
    local prefix="${2:-}"
    local my_uid="${UID:-$(id -u)}"
    local p info owner mode
    [[ -n "$target" && "$target" == /* && -e "$target" ]] || return 1
    if [[ -L "$target" ]]; then
      owner="$(stat -c '%u' "$target" 2>/dev/null || stat -f '%u' "$target" 2>/dev/null || true)"
      [[ -n "$owner" && ( "$owner" == "0" || "$owner" == "$my_uid" ) ]] || return 1
    fi
    local check_paths=("$target" "${target%/*}")
    if [[ -n "$prefix" ]]; then
      [[ "$prefix" == /* && -d "$prefix" ]] || return 1
      check_paths+=("$prefix")
    fi
    for p in "${check_paths[@]}"; do
      info="$(stat -L -c '%u %a' "$p" 2>/dev/null || stat -L -f '%u %Lp' "$p" 2>/dev/null || true)"
      owner="${info%% *}"
      mode="${info#* }"
      if [[ -z "$info" ]] || [[ "$owner" != "0" && "$owner" != "$my_uid" ]]; then
        return 1
      fi
      case "$mode" in
        ""|*[!0-7]*|*[2367]?|*[2367]) return 1 ;;
      esac
    done
    return 0
  }

  _dotfiles_linux_safe_cache_path() {
    local p="$1"
    local info owner mode my_uid
    [[ -e "$p" && ! -L "$p" && -O "$p" ]] || return 1
    info="$(stat -c '%u %a' "$p" 2>/dev/null || stat -f '%u %Lp' "$p" 2>/dev/null || true)"
    owner="${info%% *}"
    mode="${info#* }"
    my_uid="${UID:-$(id -u)}"
    [[ -n "$info" && "$owner" == "$my_uid" ]] || return 1
    case "$mode" in
      ""|*[!0-7]*|*[2367]?|*[2367]) return 1 ;;
    esac
    return 0
  }

  # Linuxbrew with mtime-checked private shellenv cache
  brew_bin=""
  if [[ -x "/home/linuxbrew/.linuxbrew/bin/brew" ]] && _dotfiles_linux_trusted_path "/home/linuxbrew/.linuxbrew/bin/brew" "/home/linuxbrew/.linuxbrew"; then
    brew_bin="/home/linuxbrew/.linuxbrew/bin/brew"
  elif [[ -x "${HOME}/.linuxbrew/bin/brew" ]] && _dotfiles_linux_trusted_path "${HOME}/.linuxbrew/bin/brew" "${HOME}/.linuxbrew"; then
    brew_bin="${HOME}/.linuxbrew/bin/brew"
  elif command -v brew &>/dev/null; then
    brew_candidate="$(command -v brew)"
    if _dotfiles_linux_trusted_path "$brew_candidate"; then
      brew_bin="$brew_candidate"
    fi
    unset brew_candidate
  fi

  if [[ -n "$brew_bin" ]]; then
    _brew_os="${OSTYPE//[^A-Za-z0-9._-]/_}"
    _brew_arch="$(uname -m 2>/dev/null || echo unknown)"
    _brew_arch="${_brew_arch//[^A-Za-z0-9._-]/_}"
    _brew_root="${XDG_CACHE_HOME:-$HOME/.cache}"
    _brew_dir="${_brew_root}/dotfiles"
    brew_cache="${_brew_dir}/brew_shellenv_${_brew_os}_${_brew_arch}.cache"
    _brew_dir_safe=0

    if [[ ! -e "$_brew_root" && ! -L "$_brew_root" ]]; then
      (umask 077 && mkdir -p "$_brew_root") 2>/dev/null || true
    fi
    if [[ -d "$_brew_root" ]] && _dotfiles_linux_safe_cache_path "$_brew_root"; then
      if [[ ! -e "$_brew_dir" && ! -L "$_brew_dir" ]]; then
        mkdir -m 700 "$_brew_dir" 2>/dev/null || true
      fi
      if [[ -d "$_brew_dir" ]] && _dotfiles_linux_safe_cache_path "$_brew_dir"; then
        _brew_dir_safe=1
      fi
    fi

    if [[ "$_brew_dir_safe" -eq 1 && ! -L "$brew_cache" ]]; then
      if [[ ! -f "$brew_cache" || "$brew_bin" -nt "$brew_cache" ]]; then
        _brew_tmp="$(mktemp "${_brew_dir}/.brew_shellenv.XXXXXX" 2>/dev/null || true)"
        if [[ -n "$_brew_tmp" ]]; then
          chmod 600 "$_brew_tmp" 2>/dev/null || true
          if "$brew_bin" shellenv > "$_brew_tmp" 2>/dev/null && [[ -s "$_brew_tmp" ]]; then
            chmod 600 "$_brew_tmp" 2>/dev/null && mv -f "$_brew_tmp" "$brew_cache" 2>/dev/null || rm -f "$_brew_tmp"
          else
            rm -f "$_brew_tmp"
          fi
        fi
        unset _brew_tmp
      fi
    fi

    if [[ "$_brew_dir_safe" -eq 1 && -f "$brew_cache" && -r "$brew_cache" ]] && _dotfiles_linux_safe_cache_path "$brew_cache"; then
      # shellcheck disable=SC1090
      source "$brew_cache"
    else
      eval "$("$brew_bin" shellenv)"
    fi
    unset brew_cache _brew_os _brew_arch _brew_root _brew_dir _brew_dir_safe
  fi
  unset brew_bin
  unset -f _dotfiles_linux_trusted_path _dotfiles_linux_safe_cache_path

  # Command-not-found handler fallback
  if ! declare -F command_not_found_handle >/dev/null 2>&1; then
    if [[ -x "/usr/lib/command-not-found" ]]; then
      command_not_found_handle() {
        /usr/lib/command-not-found -- "$1"
        return $?
      }
    elif [[ -r "/usr/share/command-not-found/command-not-found.sh" ]]; then
      # shellcheck disable=SC1091
      source "/usr/share/command-not-found/command-not-found.sh"
    fi
  fi

  # GPG TTY
  if [[ -t 0 ]]; then
    GPG_TTY="$(tty 2>/dev/null || true)"
    export GPG_TTY
  fi
fi
