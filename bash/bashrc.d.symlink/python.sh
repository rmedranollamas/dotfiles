#!/bin/bash
# -*- mode:sh -*-
# Python REPL configuration.

export PYTHONSAFEPATH=1
export PYTHONSTARTUP="${HOME}/.pythonrc"

# Created by `pipx`
if [[ -d "${HOME}/.local/bin" && ":$PATH:" != *":${HOME}/.local/bin:"* ]]; then
  export PATH="${HOME}/.local/bin${PATH:+:${PATH}}"
fi

# Lazy load pipenv completion only when pipenv resolves to a trusted binary
if command -v pipenv >/dev/null 2>&1; then
  _pipenv_completion() {
    local pipenv_bin pipenv_real pipenv_dir cwd_real info owner mode my_uid comp_script
    pipenv_bin="$(type -P pipenv 2>/dev/null || true)"
    if [[ -z "$pipenv_bin" || "$pipenv_bin" != /* || ! -f "$pipenv_bin" ]]; then
      return 1
    fi
    cwd_real="$(pwd -P 2>/dev/null || printf '%s' "$PWD")"
    pipenv_real="$(readlink -f "$pipenv_bin" 2>/dev/null || printf '%s' "$pipenv_bin")"
    case "$pipenv_bin" in
      "${PWD}/"*|"${cwd_real}/"*|./*) return 1 ;;
    esac
    case "$pipenv_real" in
      "${PWD}/"*|"${cwd_real}/"*|./*) return 1 ;;
    esac

    my_uid="${UID:-$(id -u)}"
    pipenv_dir="${pipenv_real%/*}"
    local check_path
    for check_path in "$pipenv_real" "$pipenv_dir"; do
      info="$(stat -L -c '%u %a' "$check_path" 2>/dev/null || stat -L -f '%u %Lp' "$check_path" 2>/dev/null || true)"
      owner="${info%% *}"
      mode="${info#* }"
      if [[ -z "$info" ]] || [[ "$owner" != "0" && "$owner" != "$my_uid" ]]; then
        return 1
      fi
      case "$mode" in
        ""|*[!0-7]*|*[2367]?|*[2367]) return 1 ;;
      esac
    done

    comp_script="$(_PIPENV_COMPLETE=bash_source "$pipenv_real" 2>/dev/null)" || return 1
    [[ -n "$comp_script" ]] || return 1
    eval "$comp_script"
    complete -F _pipenv_completion pipenv
  }
  complete -F _pipenv_completion pipenv
fi

# Safely upgrade locally installed pinned pip packages (skips editable/VCS/URL entries)
pip-update() {
  if ! command -v pip3 >/dev/null 2>&1; then
    echo "pip-update: pip3 not found" >&2
    return 1
  fi
  local pkgs=()
  local line
  while IFS= read -r line; do
    if [[ "$line" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*== ]]; then
      pkgs+=("${line%%==*}")
    fi
  done < <(pip3 freeze --local)
  if [[ ${#pkgs[@]} -eq 0 ]]; then
    echo "pip-update: no pinned local packages found to upgrade." >&2
    return 0
  fi
  pip3 install -U -- "${pkgs[@]}"
}
