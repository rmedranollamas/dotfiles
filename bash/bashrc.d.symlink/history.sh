#!/bin/bash
# -*- mode: sh -*-
# Options governing the shell command history, mostly for bash.

# Append to the history file, multi-line command handling, and verify history expansion.
shopt -s cmdhist histappend lithist histverify

# History format, size, and control options.
HISTCONTROL='ignoreboth:erasedups'
HISTTIMEFORMAT='%F %T  '
HISTSIZE=25000
HISTFILESIZE=50000
HISTIGNORE='&:[bf]g:exit:quit:q:clear:cls:history:pwd:ls:l:ll:la:*PASSWORD=*:*PASSWD=*:*TOKEN=*:*SECRET=*:*API_KEY=*:*AUTHORIZATION*'

_dotfiles_history_is_trusted_path() {
  local target="$1"
  local prefix="${2:-}"
  local my_uid="${UID:-$(id -u)}"
  local p info owner mode

  [[ -n "$target" && "$target" == /* && -f "$target" && -r "$target" ]] || return 1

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

# Integration with fzf key-bindings across multiple distros and package managers.
fzf_bindings=(
  "/usr/share/doc/fzf/examples/key-bindings.bash"
  "/usr/share/fzf/shell/key-bindings.bash"
  "/usr/share/fzf/key-bindings.bash"
  "/opt/homebrew/opt/fzf/shell/key-bindings.bash"
  "/usr/local/opt/fzf/shell/key-bindings.bash"
  "${HOMEBREW_PREFIX:+$HOMEBREW_PREFIX/opt/fzf/shell/key-bindings.bash}"
  "/home/linuxbrew/.linuxbrew/opt/fzf/shell/key-bindings.bash"
  "${HOME}/.linuxbrew/opt/fzf/shell/key-bindings.bash"
  "${HOME}/.fzf.bash"
  "${HOME}/.fzf/shell/key-bindings.bash"
)

for fzf_binding in "${fzf_bindings[@]}"; do
  if [[ -n "$fzf_binding" && -r "$fzf_binding" ]]; then
    fzf_prefix=""
    if [[ -n "${HOMEBREW_PREFIX:-}" && "$fzf_binding" == "${HOMEBREW_PREFIX}/"* ]]; then
      fzf_prefix="${HOMEBREW_PREFIX}"
    elif [[ "$fzf_binding" == "/home/linuxbrew/.linuxbrew/"* ]]; then
      fzf_prefix="/home/linuxbrew/.linuxbrew"
    elif [[ "$fzf_binding" == "${HOME}/.linuxbrew/"* ]]; then
      fzf_prefix="${HOME}/.linuxbrew"
    fi
    if _dotfiles_history_is_trusted_path "$fzf_binding" "$fzf_prefix"; then
      # shellcheck disable=SC1090
      source "$fzf_binding"
      break
    fi
  fi
done
unset fzf_bindings fzf_binding fzf_prefix
unset -f _dotfiles_history_is_trusted_path
