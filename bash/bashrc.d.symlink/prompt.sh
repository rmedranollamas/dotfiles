#!/bin/bash
# -*- mode: sh -*-
# Configuration of the prompt for bash.

_update_git_prompt() {
  __git_prompt_str=""
  if declare -F __git_ps1 >/dev/null 2>&1; then
    __git_prompt_str="$(__git_ps1 "(Git:%s) ")"
  fi
}

# Always use colors - all ANSI escapes wrapped in \[...\]
# shellcheck disable=SC2016  # PS1 must expand ${__git_prompt_str} once at prompt time as literal data
PS1='\[\e[0;34m\]${__git_prompt_str}\[\e[0m\]\[\e[1;34m\]\W\[\e[0m\] \[\e[0;32m\]\$\[\e[0m\] '
PS2='\[\e[0;31m\]>\[\e[0m\] '

precmd() {
  :
}

precmd_func() {
  history -a 2>/dev/null || true
}

_add_precmd_func() {
  local f="$1"
  for existing in "${precmd_functions[@]}"; do
    [[ "$existing" == "$f" ]] && return 0
  done
  precmd_functions+=("$f")
}

_add_precmd_func precmd_func
_add_precmd_func _update_git_prompt
unset -f _add_precmd_func

_run_precmd_functions() {
  local f
  for f in "${precmd_functions[@]}"; do
    if declare -F "$f" >/dev/null 2>&1; then
      "$f"
    fi
  done
}

case ";${PROMPT_COMMAND};" in
  *";_run_precmd_functions;"*) ;;
  *)
    if [[ -z "${PROMPT_COMMAND}" ]]; then
      PROMPT_COMMAND="_run_precmd_functions"
    else
      PROMPT_COMMAND="${PROMPT_COMMAND};_run_precmd_functions"
    fi
    ;;
esac
