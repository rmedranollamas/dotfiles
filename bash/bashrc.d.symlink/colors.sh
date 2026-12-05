#!/bin/bash
# -*- mode: sh -*-
# Sets colors for the terminal.

export CLICOLOR=yes
export COLORTERM=truecolor

if command -v dircolors >/dev/null 2>&1; then
  if [[ -r "${HOME}/.dir_colors" ]]; then
    _dotfiles_dc_safe_path() {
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

    _dc_root="${XDG_CACHE_HOME:-$HOME/.cache}"
    _dc_dir="${_dc_root}/dotfiles"
    _dc_cache="${_dc_dir}/dircolors.cache"
    _dc_dir_safe=0

    if [[ ! -e "$_dc_root" && ! -L "$_dc_root" ]]; then
      (umask 077 && mkdir -p "$_dc_root") 2>/dev/null || true
    fi
    if [[ -d "$_dc_root" ]] && _dotfiles_dc_safe_path "$_dc_root"; then
      if [[ ! -e "$_dc_dir" && ! -L "$_dc_dir" ]]; then
        mkdir -m 700 "$_dc_dir" 2>/dev/null || true
      fi
      if [[ -d "$_dc_dir" ]] && _dotfiles_dc_safe_path "$_dc_dir"; then
        _dc_dir_safe=1
      fi
    fi

    if [[ "$_dc_dir_safe" -eq 1 && ! -L "$_dc_cache" ]]; then
      if [[ ! -f "$_dc_cache" || "${HOME}/.dir_colors" -nt "$_dc_cache" ]]; then
        _dc_tmp="$(mktemp "${_dc_dir}/.dircolors.XXXXXX" 2>/dev/null || true)"
        if [[ -n "$_dc_tmp" ]]; then
          chmod 600 "$_dc_tmp" 2>/dev/null || true
          if dircolors -b "${HOME}/.dir_colors" > "$_dc_tmp" 2>/dev/null && [[ -s "$_dc_tmp" ]]; then
            chmod 600 "$_dc_tmp" 2>/dev/null && mv -f "$_dc_tmp" "$_dc_cache" 2>/dev/null || rm -f "$_dc_tmp"
          else
            rm -f "$_dc_tmp"
          fi
        fi
        unset _dc_tmp
      fi
    fi

    if [[ "$_dc_dir_safe" -eq 1 && -f "$_dc_cache" && -r "$_dc_cache" ]] && _dotfiles_dc_safe_path "$_dc_cache"; then
      # shellcheck disable=SC1090
      source "$_dc_cache"
    else
      eval "$(dircolors -b "${HOME}/.dir_colors")"
    fi

    unset _dc_root _dc_dir _dc_cache _dc_dir_safe
    unset -f _dotfiles_dc_safe_path
  else
    eval "$(dircolors -b)"
  fi
fi
