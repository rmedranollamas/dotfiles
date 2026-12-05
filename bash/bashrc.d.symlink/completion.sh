#!/bin/bash
# -*- mode: sh -*-
# Loads git completion and prompt from system or local fallbacks

COMP_DIR="${HOME}/.bashrc.d/completion"

_dotfiles_comp_eager_trusted() {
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

# Always source git-prompt eagerly as it is needed for the prompt.
if [[ -f '/usr/lib/git-core/git-sh-prompt' ]]; then
  # shellcheck disable=SC1091
  source '/usr/lib/git-core/git-sh-prompt'
elif [[ -f '/usr/share/git-core/contrib/completion/git-prompt.sh' ]]; then
  # shellcheck disable=SC1091
  source '/usr/share/git-core/contrib/completion/git-prompt.sh'
elif [[ -f '/opt/homebrew/etc/bash_completion.d/git-prompt.sh' ]] && _dotfiles_comp_eager_trusted '/opt/homebrew/etc/bash_completion.d/git-prompt.sh' '/opt/homebrew'; then
  # shellcheck disable=SC1091
  source '/opt/homebrew/etc/bash_completion.d/git-prompt.sh'
elif [[ -f '/usr/local/etc/bash_completion.d/git-prompt.sh' ]] && _dotfiles_comp_eager_trusted '/usr/local/etc/bash_completion.d/git-prompt.sh' '/usr/local'; then
  # shellcheck disable=SC1091
  source '/usr/local/etc/bash_completion.d/git-prompt.sh'
elif [[ -f "${COMP_DIR}/git-prompt.bash" ]]; then
  # shellcheck disable=SC1090
  source "${COMP_DIR}/git-prompt.bash"
elif [[ -f "${COMP_DIR}/git-prompt.sh" ]]; then
  # shellcheck disable=SC1090
  source "${COMP_DIR}/git-prompt.sh"
fi
unset COMP_DIR

# Lazy-load system programmable completion and configure Git completion on first completion request
if ! shopt -oq posix; then
  _lazy_bash_completion() {
    # Remove lazy completion handler to avoid recursive loops
    complete -r -D 2>/dev/null
    unset -f _lazy_bash_completion

    _dotfiles_comp_trusted_path() {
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

    # Load system bash completion
    if [[ -r '/usr/share/bash-completion/bash_completion' ]]; then
      # shellcheck disable=SC1091
      source '/usr/share/bash-completion/bash_completion'
    elif [[ -r '/etc/bash_completion' ]]; then
      # shellcheck disable=SC1091
      source '/etc/bash_completion'
    elif [[ -n "${HOMEBREW_PREFIX:-}" && -r "${HOMEBREW_PREFIX}/etc/profile.d/bash_completion.sh" ]] && _dotfiles_comp_trusted_path "${HOMEBREW_PREFIX}/etc/profile.d/bash_completion.sh" "${HOMEBREW_PREFIX}"; then
      # shellcheck disable=SC1091
      source "${HOMEBREW_PREFIX}/etc/profile.d/bash_completion.sh"
    elif [[ -n "${HOMEBREW_PREFIX:-}" && -r "${HOMEBREW_PREFIX}/share/bash-completion/bash_completion" ]] && _dotfiles_comp_trusted_path "${HOMEBREW_PREFIX}/share/bash-completion/bash_completion" "${HOMEBREW_PREFIX}"; then
      # shellcheck disable=SC1091
      source "${HOMEBREW_PREFIX}/share/bash-completion/bash_completion"
    elif [[ -r '/opt/homebrew/etc/profile.d/bash_completion.sh' ]] && _dotfiles_comp_trusted_path '/opt/homebrew/etc/profile.d/bash_completion.sh' '/opt/homebrew'; then
      # shellcheck disable=SC1091
      source '/opt/homebrew/etc/profile.d/bash_completion.sh'
    elif [[ -r '/usr/local/etc/profile.d/bash_completion.sh' ]] && _dotfiles_comp_trusted_path '/usr/local/etc/profile.d/bash_completion.sh' '/usr/local'; then
      # shellcheck disable=SC1091
      source '/usr/local/etc/profile.d/bash_completion.sh'
    elif [[ -r '/home/linuxbrew/.linuxbrew/etc/profile.d/bash_completion.sh' ]] && _dotfiles_comp_trusted_path '/home/linuxbrew/.linuxbrew/etc/profile.d/bash_completion.sh' '/home/linuxbrew/.linuxbrew'; then
      # shellcheck disable=SC1091
      source '/home/linuxbrew/.linuxbrew/etc/profile.d/bash_completion.sh'
    elif [[ -r "${HOME}/.linuxbrew/etc/profile.d/bash_completion.sh" ]] && _dotfiles_comp_trusted_path "${HOME}/.linuxbrew/etc/profile.d/bash_completion.sh" "${HOME}/.linuxbrew"; then
      # shellcheck disable=SC1091
      source "${HOME}/.linuxbrew/etc/profile.d/bash_completion.sh"
    fi

    # Trigger dynamic completion loader for the requested command
    if declare -F _comp_complete_load >/dev/null 2>&1; then
      _comp_complete_load "$@"
    elif declare -F _completion_loader >/dev/null 2>&1; then
      _completion_loader "$@"
    fi

    # Ensure git completion is loaded if available
    if ! declare -F __git_complete >/dev/null 2>&1 && ! declare -F _git >/dev/null 2>&1; then
      if [[ -r '/opt/homebrew/etc/bash_completion.d/git-completion.bash' ]] && _dotfiles_comp_trusted_path '/opt/homebrew/etc/bash_completion.d/git-completion.bash' '/opt/homebrew'; then
        # shellcheck disable=SC1091
        source '/opt/homebrew/etc/bash_completion.d/git-completion.bash'
      elif [[ -r '/usr/local/etc/bash_completion.d/git-completion.bash' ]] && _dotfiles_comp_trusted_path '/usr/local/etc/bash_completion.d/git-completion.bash' '/usr/local'; then
        # shellcheck disable=SC1091
        source '/usr/local/etc/bash_completion.d/git-completion.bash'
      elif [[ -r '/Library/Developer/CommandLineTools/usr/share/git-core/git-completion.bash' ]]; then
        # shellcheck disable=SC1091
        source '/Library/Developer/CommandLineTools/usr/share/git-core/git-completion.bash'
      elif [[ -r '/usr/share/bash-completion/completions/git' ]]; then
        # shellcheck disable=SC1091
        source '/usr/share/bash-completion/completions/git'
      elif [[ -r '/etc/bash_completion.d/git-prompt' ]]; then
        # shellcheck disable=SC1091
        source '/etc/bash_completion.d/git-prompt'
      fi
    fi

    unset -f _dotfiles_comp_trusted_path

    # Configure alias 'g' for git completion
    if declare -F __git_complete >/dev/null 2>&1; then
      __git_complete g git 2>/dev/null || true
    elif declare -F _git >/dev/null 2>&1; then
      complete -o bashdefault -o default -o nospace -F _git g 2>/dev/null \
        || complete -o default -o nospace -F _git g 2>/dev/null || true
    else
      complete -o default -o bashdefault g 2>/dev/null || true
    fi

    return 124
  }

  if [[ "${BASH_VERSINFO[0]:-0}" -ge 4 ]]; then
    complete -D -F _lazy_bash_completion 2>/dev/null || true
  else
    # Legacy fallback for Bash 3.2 (macOS default system bash)
    if [[ -r '/opt/homebrew/etc/profile.d/bash_completion.sh' ]] && _dotfiles_comp_eager_trusted '/opt/homebrew/etc/profile.d/bash_completion.sh' '/opt/homebrew'; then
      # shellcheck disable=SC1091
      source '/opt/homebrew/etc/profile.d/bash_completion.sh'
    elif [[ -r '/usr/local/etc/bash_completion' ]] && _dotfiles_comp_eager_trusted '/usr/local/etc/bash_completion' '/usr/local'; then
      # shellcheck disable=SC1091
      source '/usr/local/etc/bash_completion'
    elif [[ -r '/etc/bash_completion' ]]; then
      # shellcheck disable=SC1091
      source '/etc/bash_completion'
    fi
    if declare -F _git >/dev/null 2>&1; then
      complete -o default -o nospace -F _git g 2>/dev/null || true
    fi
  fi
fi

unset -f _dotfiles_comp_eager_trusted
