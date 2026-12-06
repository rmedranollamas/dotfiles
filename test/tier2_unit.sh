#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# Tier 2: Unit & Component Isolation (SLA: <1.0s)
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Tier 2 - Unit & Component Isolation"
SLA_MS=8000
TIER_START=$(get_time_ns)

# Consolidate all temporary directories under a single trapped root
TIER2_TMP=$(mktemp -d -t dotfiles_tier2_XXXXXX 2>/dev/null || mktemp -d "/tmp/dotfiles_tier2_XXXXXX")
trap 'rm -rf "$TIER2_TMP"' EXIT

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

PROFILE_SCRIPT="${PROJECT_ROOT}/bash/profile.symlink"
BASHRC_SCRIPT="${PROJECT_ROOT}/bash/bashrc.symlink"
ALIAS_SCRIPT="${PROJECT_ROOT}/bash/bashrc.d.symlink/aliases.sh"
LESS_SCRIPT="${PROJECT_ROOT}/bash/bashrc.d.symlink/less.sh"
BASH_MOD_SCRIPT="${PROJECT_ROOT}/bash/bashrc.d.symlink/bash.sh"
COLORS_SCRIPT="${PROJECT_ROOT}/bash/bashrc.d.symlink/colors.sh"
HISTORY_SCRIPT="${PROJECT_ROOT}/bash/bashrc.d.symlink/history.sh"
PYTHON_SCRIPT="${PROJECT_ROOT}/bash/bashrc.d.symlink/python.sh"
GIT_CLEAN_SCRIPT="${PROJECT_ROOT}/bin/git-clean.sh"
EPYLINT_SCRIPT="${PROJECT_ROOT}/bin/epylint.sh"

# ------------------------------------------------------------------------------
# 1. Unit Tests: profile.symlink Path Helpers & Behavioral Sourcing
# ------------------------------------------------------------------------------
info "1. Testing profile.symlink Path Helpers and Behavioral Sourcing"

# Dynamically load the real path_* and dedup_path functions from bash/profile.symlink
load_profile_path_helpers "${PROFILE_SCRIPT}"

# Test path_contains
test_path_contains() {
  local SAVED_PATH="$PATH"

  PATH="/usr/bin:/bin:/usr/local/bin"
  if path_contains "/usr/bin"; then
    pass "path_contains matches head item (/usr/bin)"
  else
    fail "path_contains head item"
  fi

  if path_contains "/bin"; then
    pass "path_contains matches middle item (/bin)"
  else
    fail "path_contains middle item"
  fi

  if path_contains "/usr/local/bin"; then
    pass "path_contains matches tail item (/usr/local/bin)"
  else
    fail "path_contains tail item"
  fi

  if ! path_contains "/usr"; then
    pass "path_contains rejects substring prefix (/usr)"
  else
    fail "path_contains substring rejection (/usr)"
  fi

  if ! path_contains "/local/bin"; then
    pass "path_contains rejects substring suffix (/local/bin)"
  else
    fail "path_contains substring rejection (/local/bin)"
  fi

  # shellcheck disable=SC2123
  PATH=""
  if ! path_contains "/usr/bin"; then
    pass "path_contains returns 1 for empty PATH"
  else
    fail "path_contains empty PATH"
  fi

  PATH="$SAVED_PATH"
}
test_path_contains

# Test path_prepend and path_append
test_path_prepend_and_append() {
  local SAVED_PATH="$PATH"
  local MOCK_DIR="${TIER2_TMP}/mock_path"
  mkdir -p "${MOCK_DIR}/dirA" "${MOCK_DIR}/dirB" "${MOCK_DIR}/dirC"

  # shellcheck disable=SC2123
  PATH=""
  path_prepend "${MOCK_DIR}/dirA"
  assert_eq "${MOCK_DIR}/dirA" "$PATH" "path_prepend sets PATH when initially empty"

  path_prepend "${MOCK_DIR}/dirB"
  assert_eq "${MOCK_DIR}/dirB:${MOCK_DIR}/dirA" "$PATH" "path_prepend prepends dirB to head"

  # Prepend existing dir should not duplicate
  path_prepend "${MOCK_DIR}/dirA"
  assert_eq "${MOCK_DIR}/dirB:${MOCK_DIR}/dirA" "$PATH" "path_prepend avoids duplicating existing item"

  # Prepend non-existent dir should be a no-op
  path_prepend "${MOCK_DIR}/nonexistent_dir"
  assert_eq "${MOCK_DIR}/dirB:${MOCK_DIR}/dirA" "$PATH" "path_prepend ignores non-existent directory"

  # Test path_append
  path_append "${MOCK_DIR}/dirC"
  assert_eq "${MOCK_DIR}/dirB:${MOCK_DIR}/dirA:${MOCK_DIR}/dirC" "$PATH" "path_append appends dirC to tail"

  path_append "${MOCK_DIR}/dirB"
  assert_eq "${MOCK_DIR}/dirB:${MOCK_DIR}/dirA:${MOCK_DIR}/dirC" "$PATH" "path_append avoids duplicating existing item"

  path_append "${MOCK_DIR}/nonexistent_dir"
  assert_eq "${MOCK_DIR}/dirB:${MOCK_DIR}/dirA:${MOCK_DIR}/dirC" "$PATH" "path_append ignores non-existent directory"

  PATH="$SAVED_PATH"
}
test_path_prepend_and_append

# Test dedup_path
test_dedup_path() {
  local SAVED_PATH="$PATH"

  PATH="/bin:/usr/bin:/bin:/usr/local/bin:/usr/bin:/sbin"
  dedup_path
  assert_eq "/bin:/usr/bin:/usr/local/bin:/sbin" "$PATH" "dedup_path eliminates duplicate path segments in first-seen order"

  PATH="::/bin::/usr/bin::"
  dedup_path
  assert_eq "/bin:/usr/bin" "$PATH" "dedup_path cleans empty and consecutive colons"

  # shellcheck disable=SC2123
  PATH="/single"
  dedup_path
  assert_eq "/single" "$PATH" "dedup_path preserves single entry PATH"

  # shellcheck disable=SC2123
  PATH=""
  dedup_path
  assert_eq "" "$PATH" "dedup_path handles empty PATH gracefully"

  PATH="$SAVED_PATH"
}
test_dedup_path

# Clean up loaded helpers in parent harness before end-to-end sourcing tests
unset -f path_contains path_prepend path_append dedup_path

test_profile_sourcing_behavioral() {
  local p_home="${TIER2_TMP}/profile_home"
  make_sandbox_home "$p_home"
  mkdir -p "${p_home}/.local/bin" "${p_home}/.bin" "${p_home}/go/bin" "${p_home}/.cargo" "${p_home}/.config/shell"
  chmod 700 "${p_home}/.config/shell"

  # Cargo env marker
  printf 'export CARGO_ENV_SOURCED=yes\n' > "${p_home}/.cargo/env"
  chmod 644 "${p_home}/.cargo/env"

  # local.sh with mode 640 (group-readable, not group/world-writable -> allowed)
  printf 'export LOCAL_SH_MARKER=loaded_640\n' > "${p_home}/.config/shell/local.sh"
  chmod 640 "${p_home}/.config/shell/local.sh"

  # secrets.sh with mode 400 (strictly 400/600 -> allowed)
  printf 'export SECRETS_SH_MARKER=loaded_400\n' > "${p_home}/.config/shell/secrets.sh"
  chmod 400 "${p_home}/.config/shell/secrets.sh"

  local rc=0 out
  out=$(
    env -i HOME="$p_home" PATH="/usr/bin:/bin" LANG="" LC_ALL="" bash -c '
      source "$1"
      echo "LOADED=${DOTFILES_PROFILE_LOADED:-}"
      echo "EDITOR=${EDITOR:-}"
      echo "LANG=${LANG:-}"
      echo "LC_ALL=${LC_ALL:-}"
      echo "CARGO=${CARGO_ENV_SOURCED:-}"
      echo "LOCAL=${LOCAL_SH_MARKER:-}"
      echo "SECRETS=${SECRETS_SH_MARKER:-}"
      echo "PATH_VAL=${PATH}"
      leaked=""
      for fn in path_contains path_prepend path_append dedup_path _source_private_file; do
        declare -F "$fn" >/dev/null 2>&1 && leaked="${leaked}${fn},"
      done
      echo "LEAKED=[${leaked}]"
    ' _ "$PROFILE_SCRIPT" 2>&1
  ) || rc=$?

  assert_eq 0 "$rc" "profile.symlink sources cleanly in isolated home"
  assert_contains "LOADED=1" "$out" "profile.symlink exports DOTFILES_PROFILE_LOADED=1"
  assert_contains "EDITOR=emacsclient -nw" "$out" "profile.symlink sets EDITOR"
  assert_contains "LANG=en_US.UTF-8" "$out" "profile.symlink falls back empty LANG to en_US.UTF-8"
  assert_contains "LC_ALL=en_US.UTF-8" "$out" "profile.symlink falls back empty LC_ALL to en_US.UTF-8"
  assert_contains "CARGO=yes" "$out" "profile.symlink sources ~/.cargo/env"
  assert_contains "LOCAL=loaded_640" "$out" "profile.symlink sources local.sh at mode 640"
  assert_contains "SECRETS=loaded_400" "$out" "profile.symlink sources secrets.sh at mode 400"
  assert_contains "PATH_VAL=${p_home}/.local/bin:" "$out" "profile.symlink prepends ~/.local/bin"
  assert_contains ":${p_home}/.bin:" "$out" "profile.symlink appends ~/.bin"
  assert_contains ":${p_home}/go/bin" "$out" "profile.symlink appends GOPATH/bin"
  assert_contains "LEAKED=[]" "$out" "profile.symlink unsets all helper functions after sourcing"

  # Test en_CH* locale fallback and preserved custom locale
  rc=0
  out=$(
    env -i HOME="$p_home" PATH="/usr/bin:/bin" LANG="en_CH.UTF-8" LC_ALL="en_CH.UTF-8" bash -c '
      source "$1"
      echo "LANG=${LANG}"
      echo "LC_ALL=${LC_ALL}"
    ' _ "$PROFILE_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "profile.symlink handles en_CH* locales"
  assert_contains "LANG=en_US.UTF-8" "$out" "profile.symlink normalizes en_CH.UTF-8 LANG to en_US.UTF-8"
  assert_contains "LC_ALL=en_US.UTF-8" "$out" "profile.symlink normalizes en_CH.UTF-8 LC_ALL to en_US.UTF-8"

  rc=0
  out=$(
    env -i HOME="$p_home" PATH="/usr/bin:/bin" LANG="C.UTF-8" LC_ALL="C.UTF-8" bash -c '
      source "$1"
      echo "LANG=${LANG}"
      echo "LC_ALL=${LC_ALL}"
    ' _ "$PROFILE_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "profile.symlink preserves non-fallback locales"
  assert_contains "LANG=C.UTF-8" "$out" "profile.symlink preserves LANG=C.UTF-8"

  # Test permission rejections: secrets.sh 640 (too permissive), local.sh 660 (group-writable), local.sh as directory
  chmod 640 "${p_home}/.config/shell/secrets.sh"
  chmod 660 "${p_home}/.config/shell/local.sh"
  rc=0
  out=$(
    env -i HOME="$p_home" PATH="/usr/bin:/bin" bash -c '
      source "$1"
      echo "LOCAL=${LOCAL_SH_MARKER:-unset}"
      echo "SECRETS=${SECRETS_SH_MARKER:-unset}"
    ' _ "$PROFILE_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "profile.symlink continues cleanly when refusing insecure private files"
  assert_contains "group/world-writable" "$out" "profile.symlink rejects local.sh with mode 660"
  assert_contains "too permissive" "$out" "profile.symlink rejects secrets.sh with mode 640"
  assert_contains "LOCAL=unset" "$out" "profile.symlink does not source rejected 660 local.sh"
  assert_contains "SECRETS=unset" "$out" "profile.symlink does not source rejected 640 secrets.sh"

  # local.sh as directory must be refused
  rm -f "${p_home}/.config/shell/local.sh" "${p_home}/.config/shell/secrets.sh"
  mkdir -p "${p_home}/.config/shell/local.sh"
  rc=0
  out=$(
    env -i HOME="$p_home" PATH="/usr/bin:/bin" bash -c 'source "$1"' _ "$PROFILE_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "profile.symlink handles directory local.sh cleanly"
  assert_contains "must be a regular non-symlink file" "$out" "profile.symlink refuses directory local.sh"
}
test_profile_sourcing_behavioral

# ------------------------------------------------------------------------------
# 2. Unit Tests: aliases.sh Fallback Cascades
# ------------------------------------------------------------------------------
info "2. Testing aliases.sh Fallback Cascades (eza/lsd/ls, bat/batcat/cat, Darwin, core)"

test_aliases_eza() {
  local MOCK_BIN="${TIER2_TMP}/mock_eza"
  mkdir -p "$MOCK_BIN"
  printf '#!/bin/sh\nexit 0\n' > "${MOCK_BIN}/eza"
  chmod +x "${MOCK_BIN}/eza"

  local rc=0 res
  res=$(
    PATH="${MOCK_BIN}" "$BASH" -c "
      shopt -s expand_aliases
      source '${ALIAS_SCRIPT}'
      alias ls l ll tree
    " 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "aliases.sh: eza cascade exits 0"
  assert_contains "eza --group-directories-first" "$res" "aliases.sh: eza prioritized for ls alias"
  assert_contains "eza --tree" "$res" "aliases.sh: eza prioritized for tree alias"
}
test_aliases_eza

test_aliases_lsd() {
  local MOCK_BIN="${TIER2_TMP}/mock_lsd"
  mkdir -p "$MOCK_BIN"
  printf '#!/bin/sh\nexit 0\n' > "${MOCK_BIN}/lsd"
  chmod +x "${MOCK_BIN}/lsd"

  local rc=0 res
  res=$(
    PATH="${MOCK_BIN}" "$BASH" -c "
      shopt -s expand_aliases
      source '${ALIAS_SCRIPT}'
      alias ls l ll tree
    " 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "aliases.sh: lsd cascade exits 0"
  assert_contains "lsd --group-dirs first" "$res" "aliases.sh: lsd fallback active when eza missing"
  assert_contains "lsd --tree" "$res" "aliases.sh: lsd fallback configures tree alias"
}
test_aliases_lsd

test_aliases_plain_ls_and_darwin() {
  local EMPTY_BIN="${TIER2_TMP}/mock_empty_aliases"
  mkdir -p "$EMPTY_BIN"

  local rc=0 res
  res=$(
    OSTYPE="linux-gnu" PATH="${EMPTY_BIN}" "$BASH" -c "
      shopt -s expand_aliases
      source '${ALIAS_SCRIPT}'
      alias ls l ll rm
      echo \"CAT_TYPE=\$(type -t cat || true)\"
    " 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "aliases.sh: plain ls fallback exits 0"
  assert_contains "ls='ls -Fh --color=auto'" "$res" "aliases.sh: plain Linux ls fallback active when eza/lsd absent"
  assert_contains "l='ls -l'" "$res" "aliases.sh: plain l alias defined"
  assert_contains "ll='ls -lA'" "$res" "aliases.sh: plain ll alias defined"
  assert_contains "rm='rm -I'" "$res" "aliases.sh: Linux sets rm -I"
  assert_not_contains "alias cat=" "$res" "aliases.sh: cat unaliased when bat and batcat absent"

  # Darwin branch
  rc=0
  res=$(
    OSTYPE="darwin23.0" PATH="${EMPTY_BIN}" "$BASH" -c "
      shopt -s expand_aliases
      unset CLICOLOR
      source '${ALIAS_SCRIPT}'
      echo \"CLICOLOR=\${CLICOLOR:-unset}\"
      alias ls rm
    " 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "aliases.sh: OSTYPE=darwin* branch exits 0"
  assert_contains "CLICOLOR=1" "$res" "aliases.sh: Darwin sets CLICOLOR=1 on plain ls fallback"
  assert_contains "ls='ls -GFh'" "$res" "aliases.sh: Darwin sets ls -GFh"
  assert_contains "rm='rm -i'" "$res" "aliases.sh: Darwin sets rm -i"
}
test_aliases_plain_ls_and_darwin

test_aliases_bat_and_batcat() {
  local MOCK_BIN="${TIER2_TMP}/mock_bat"
  mkdir -p "$MOCK_BIN"
  printf '#!/bin/sh\nexit 0\n' > "${MOCK_BIN}/bat"
  chmod +x "${MOCK_BIN}/bat"

  local rc=0 res
  res=$(
    PATH="${MOCK_BIN}" "$BASH" -c "
      shopt -s expand_aliases
      source '${ALIAS_SCRIPT}'
      alias cat preview
    " 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "aliases.sh: bat cascade exits 0"
  assert_contains "bat --paging=never" "$res" "aliases.sh: bat sets cat to 'bat --paging=never'"
  assert_contains "preview='bat'" "$res" "aliases.sh: preview aliased to bat"

  # batcat fallback when bat absent
  local MOCK_BATCAT="${TIER2_TMP}/mock_batcat"
  mkdir -p "$MOCK_BATCAT"
  printf '#!/bin/sh\nexit 0\n' > "${MOCK_BATCAT}/batcat"
  chmod +x "${MOCK_BATCAT}/batcat"

  rc=0
  res=$(
    PATH="${MOCK_BATCAT}" "$BASH" -c "
      shopt -s expand_aliases
      source '${ALIAS_SCRIPT}'
      alias bat cat preview
    " 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "aliases.sh: batcat cascade exits 0"
  assert_contains "bat='batcat'" "$res" "aliases.sh: batcat sets bat='batcat'"
  assert_contains "cat='batcat --paging=never'" "$res" "aliases.sh: batcat sets cat='batcat --paging=never'"
  assert_contains "preview='batcat'" "$res" "aliases.sh: batcat sets preview='batcat'"
}
test_aliases_bat_and_batcat

test_aliases_core() {
  local rc=0 res
  res=$(
    bash -c "
      shopt -s expand_aliases
      source '${ALIAS_SCRIPT}'
      alias cp mv mkdir g py emacsserver killemacs
    " 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "aliases.sh: core aliases load cleanly"
  assert_contains "cp='cp -i'" "$res" "aliases.sh: cp aliased to 'cp -i'"
  assert_contains "mv='mv -i'" "$res" "aliases.sh: mv aliased to 'mv -i'"
  assert_contains "mkdir='mkdir -pv'" "$res" "aliases.sh: mkdir aliased to 'mkdir -pv'"
  assert_contains "g='git '" "$res" "aliases.sh: g aliased to 'git '"
  assert_contains "py='python3'" "$res" "aliases.sh: py aliased to 'python3'"
  assert_contains "kill-emacs" "$res" "aliases.sh: killemacs helper aliased"
}
test_aliases_core

# ------------------------------------------------------------------------------
# 3. Unit Tests: bash/ Modules (less, bash, colors, history, python, bashrc)
# ------------------------------------------------------------------------------
info "3. Testing bash/ Modules (less.sh, bash.sh, colors.sh, history.sh, python.sh, bashrc.symlink)"

test_less_module() {
  local MOCK_BIN="${TIER2_TMP}/mock_less"
  mkdir -p "$MOCK_BIN"
  cat <<'EOF' > "${MOCK_BIN}/man"
#!/bin/sh
echo "MAN_ARGS=$*"
echo "MB=${LESS_TERMCAP_mb:-}"
echo "MD=${LESS_TERMCAP_md:-}"
echo "ME=${LESS_TERMCAP_me:-}"
echo "SE=${LESS_TERMCAP_se:-}"
echo "SO=${LESS_TERMCAP_so:-}"
echo "UE=${LESS_TERMCAP_ue:-}"
echo "US=${LESS_TERMCAP_us:-}"
EOF
  chmod +x "${MOCK_BIN}/man"

  local rc=0 out
  out=$(
    PATH="${MOCK_BIN}:/usr/bin:/bin" bash -c '
      unset LESS LESSOPEN LESS_TERMCAP_mb LESS_TERMCAP_md LESS_TERMCAP_so
      export LESSCLOSE="keep-me"
      source "$1"
      echo "LESS=${LESS:-}"
      echo "LESSOPEN=${LESSOPEN:-unset}"
      echo "LESSCLOSE=${LESSCLOSE:-unset}"
      man -k ls
      echo "PARENT_MB=${LESS_TERMCAP_mb:-unset}"
      echo "PARENT_SO=${LESS_TERMCAP_so:-unset}"
    ' _ "$LESS_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "less.sh sources and invokes man() cleanly"
  assert_contains "LESS=-R" "$out" "less.sh exports LESS='-R'"
  assert_contains "MAN_ARGS=-k ls" "$out" "less.sh man() forwards all arguments"
  assert_contains $'MB=\e[1;31m' "$out" "less.sh man() injects LESS_TERMCAP_mb"
  assert_contains $'SO=\e[1;44;33m' "$out" "less.sh man() injects LESS_TERMCAP_so"
  assert_contains $'US=\e[1;32m' "$out" "less.sh man() injects LESS_TERMCAP_us"
  assert_contains "PARENT_MB=unset" "$out" "less.sh man() does not leak LESS_TERMCAP_mb to parent"
  assert_contains "PARENT_SO=unset" "$out" "less.sh man() does not leak LESS_TERMCAP_so to parent"
  if [[ -x /usr/bin/lesspipe ]]; then
    assert_contains "LESSOPEN=| /usr/bin/lesspipe %s" "$out" "less.sh configures LESSOPEN when lesspipe exists"
    assert_contains "LESSCLOSE=unset" "$out" "less.sh unsets LESSCLOSE when lesspipe exists"
  else
    assert_contains "LESSOPEN=unset" "$out" "less.sh skips LESSOPEN cleanly when lesspipe absent"
  fi
}
test_less_module

test_bash_module() {
  local rc=0 out
  out=$(
    env -u TMUX bash -c '
      source "$1" </dev/null
      src_rc=$?
      echo "SRC_RC=${src_rc}"
      echo "TERM=${TERM}"
      echo "BASH_MAJOR=${BASH_VERSINFO[0]}"
      shopt -q checkwinsize && echo "CW=on"
      if (( BASH_VERSINFO[0] >= 4 )); then
        shopt -q globstar && echo "GS=on"
      fi
      exit "$src_rc"
    ' _ "$BASH_MOD_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "bash.sh exits 0 with TMUX unset and non-TTY stdin"
  assert_contains "SRC_RC=0" "$out" "bash.sh source returns 0 on current Bash version"
  assert_contains "TERM=xterm-256color" "$out" "bash.sh sets TERM=xterm-256color when TMUX unset"
  assert_contains "CW=on" "$out" "bash.sh enables shopt checkwinsize"
  if [[ "$out" == *"BASH_MAJOR=3"* ]]; then
    assert_not_contains "invalid shell option" "$out" "bash.sh skips globstar cleanly on Bash 3.x without error"
  else
    assert_contains "GS=on" "$out" "bash.sh enables shopt globstar on Bash 4+"
  fi

  rc=0
  out=$(
    TMUX="/tmp/tmux-1000/default,42,0" bash -c '
      source "$1" </dev/null
      echo "TERM=${TERM}"
    ' _ "$BASH_MOD_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "bash.sh exits 0 when TMUX is set"
  assert_contains "TERM=tmux-256color" "$out" "bash.sh sets TERM=tmux-256color when TMUX is set"

  # Test stty stop undef inside a real PTY via kernel termios VSTOP == PC_VDISABLE
  rc=0
  out=$(
    python3 - "$BASH_MOD_SCRIPT" <<'PY'
import os, pty, subprocess, sys, termios
master, slave = pty.openpty()
try:
    vdisable = os.fpathconf(slave, "PC_VDISABLE")
    p = subprocess.run(
        ["bash", "-c", 'source "$1"', "_", sys.argv[1]],
        stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=5
    )
    vstop = termios.tcgetattr(slave)[6][termios.VSTOP]
    vstop_byte = vstop[0] if isinstance(vstop, (bytes, bytearray)) else ord(vstop)
    print(f"RC={p.returncode}")
    print(f"VSTOP_DISABLED={1 if vstop_byte == vdisable else 0}")
    if p.stderr:
        print(f"STDERR={p.stderr.strip()}")
finally:
    os.close(slave)
    os.close(master)
PY
  ) || rc=$?
  assert_eq 0 "$rc" "bash.sh PTY stty check exited 0"
  assert_contains "RC=0" "$out" "bash.sh succeeded in real PTY"
  assert_contains "VSTOP_DISABLED=1" "$out" "bash.sh disables XOFF (VSTOP == PC_VDISABLE) on TTY"
}
test_bash_module

test_colors_module() {
  local c_home="${TIER2_TMP}/colors_home"
  local c_bin="${TIER2_TMP}/colors_bin"
  make_sandbox_home "$c_home"
  mkdir -p "$c_bin"

  local counter_file="${TIER2_TMP}/dircolors_calls"
  echo "0" > "$counter_file"
  cat <<EOF > "${c_bin}/dircolors"
#!/usr/bin/env bash
n=\$(cat '${counter_file}')
echo \$((n + 1)) > '${counter_file}'
echo "LS_COLORS='di=01;34:ARGS=\$*:';"
echo "export LS_COLORS"
EOF
  chmod +x "${c_bin}/dircolors"

  printf 'DIR 01;34\n' > "${c_home}/.dir_colors"

  # 1. Cold source -> invokes dircolors (count=1) and writes 0600 cache
  local rc=0 out
  out=$(
    HOME="$c_home" XDG_CACHE_HOME="$SANDBOX_XDG_CACHE_HOME" PATH="${c_bin}:/usr/bin:/bin" bash -c '
      unset LS_COLORS
      source "$1"
      echo "CLICOLOR=${CLICOLOR:-}"
      echo "COLORTERM=${COLORTERM:-}"
      echo "LS_COLORS=${LS_COLORS:-}"
      declare -F _dotfiles_dc_safe_path >/dev/null 2>&1 && echo "LEAK=yes" || echo "LEAK=no"
    ' _ "$COLORS_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "colors.sh cold source exited 0"
  assert_contains "CLICOLOR=yes" "$out" "colors.sh exports CLICOLOR=yes"
  assert_contains "COLORTERM=truecolor" "$out" "colors.sh exports COLORTERM=truecolor"
  assert_contains "ARGS=-b ${c_home}/.dir_colors" "$out" "colors.sh invokes dircolors -b ~/.dir_colors on cold cache"
  assert_contains "LEAK=no" "$out" "colors.sh unsets _dotfiles_dc_safe_path helper"
  assert_eq "1" "$(cat "$counter_file")" "colors.sh invoked dircolors exactly once on cold start"
  local cache_file="${SANDBOX_XDG_CACHE_HOME}/dotfiles/dircolors.cache"
  assert_file_exists "$cache_file" "colors.sh creates dircolors.cache"
  assert_file_mode "$cache_file" "600" "colors.sh sets dircolors.cache mode to 600"

  # 2. Warm cache hit -> MUST NOT re-invoke dircolors (count remains 1)
  rc=0
  out=$(
    HOME="$c_home" XDG_CACHE_HOME="$SANDBOX_XDG_CACHE_HOME" PATH="${c_bin}:/usr/bin:/bin" bash -c '
      unset LS_COLORS
      source "$1"
      echo "LS_COLORS=${LS_COLORS:-}"
    ' _ "$COLORS_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "colors.sh warm cache source exited 0"
  assert_contains "LS_COLORS=di=01;34:" "$out" "colors.sh loads LS_COLORS from cache"
  assert_eq "1" "$(cat "$counter_file")" "colors.sh cache HIT does not re-invoke dircolors"

  # 3. Mtime invalidation -> older cache triggers regeneration (count=2)
  touch -t 202001010000 "$cache_file"
  rc=0
  out=$(
    HOME="$c_home" XDG_CACHE_HOME="$SANDBOX_XDG_CACHE_HOME" PATH="${c_bin}:/usr/bin:/bin" bash -c '
      unset LS_COLORS
      source "$1"
      echo "LS_COLORS=${LS_COLORS:-}"
    ' _ "$COLORS_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "colors.sh mtime invalidation source exited 0"
  assert_eq "2" "$(cat "$counter_file")" "colors.sh regenerates cache when ~/.dir_colors is newer"

  # 4. Missing ~/.dir_colors fallback -> calls dircolors -b without file
  rm -f "${c_home}/.dir_colors"
  rc=0
  out=$(
    HOME="$c_home" XDG_CACHE_HOME="$SANDBOX_XDG_CACHE_HOME" PATH="${c_bin}:/usr/bin:/bin" bash -c '
      unset LS_COLORS
      source "$1"
      echo "LS_COLORS=${LS_COLORS:-}"
    ' _ "$COLORS_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "colors.sh missing ~/.dir_colors fallback exited 0"
  assert_contains "ARGS=-b:" "$out" "colors.sh invokes dircolors -b when ~/.dir_colors is missing"
  assert_eq "3" "$(cat "$counter_file")" "colors.sh invokes dircolors -b fallback without file"
}
test_colors_module

test_history_module() {
  local h_home="${TIER2_TMP}/history_home"
  make_sandbox_home "$h_home"
  printf 'export DOTFILES_FZF_BINDINGS_LOADED=1\n' > "${h_home}/.fzf.bash"
  chmod 600 "${h_home}/.fzf.bash"

  local sys_fzf_present=0 p
  for p in \
    "/usr/share/doc/fzf/examples/key-bindings.bash" \
    "/usr/share/fzf/shell/key-bindings.bash" \
    "/usr/share/fzf/key-bindings.bash" \
    "/opt/homebrew/opt/fzf/shell/key-bindings.bash" \
    "/usr/local/opt/fzf/shell/key-bindings.bash" \
    "/home/linuxbrew/.linuxbrew/opt/fzf/shell/key-bindings.bash"; do
    if [[ -r "$p" ]]; then
      sys_fzf_present=1
      break
    fi
  done

  local rc=0 out
  out=$(
    HOME="$h_home" env -u HOMEBREW_PREFIX bash -c '
      source "$1"
      shopt -q cmdhist histappend lithist histverify && echo "SHOPT_OK=1"
      echo "HISTCONTROL=${HISTCONTROL}"
      echo "HISTSIZE=${HISTSIZE}"
      echo "HISTFILESIZE=${HISTFILESIZE}"
      echo "FZF=${DOTFILES_FZF_BINDINGS_LOADED:-0}"
      declare -F _dotfiles_history_is_trusted_path >/dev/null 2>&1 && echo "LEAK=yes" || echo "LEAK=no"
    ' _ "$HISTORY_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "history.sh sources cleanly"
  assert_contains "SHOPT_OK=1" "$out" "history.sh enables cmdhist, histappend, lithist, histverify"
  assert_contains "HISTCONTROL=ignoreboth:erasedups" "$out" "history.sh sets HISTCONTROL"
  assert_contains "HISTSIZE=25000" "$out" "history.sh sets HISTSIZE=25000"
  assert_contains "HISTFILESIZE=50000" "$out" "history.sh sets HISTFILESIZE=50000"
  if [[ "$sys_fzf_present" -eq 0 ]]; then
    assert_contains "FZF=1" "$out" "history.sh sources trusted ~/.fzf.bash"
  else
    # System fzf key-bindings take precedence over ~/.fzf.bash and break out of the loop;
    # verify interactive sourcing actually loads real system fzf bindings.
    local sys_rc=0 sys_out
    sys_out=$(
      HOME="$h_home" env -u HOMEBREW_PREFIX bash --norc -i -c '
        source "$1"
        if declare -F | grep -qi fzf; then
          echo "SYS_FZF=1"
        fi
      ' _ "$HISTORY_SCRIPT" 2>&1
    ) || sys_rc=$?
    assert_eq 0 "$sys_rc" "history.sh sources system fzf key-bindings cleanly in interactive shell"
    assert_contains "SYS_FZF=1" "$sys_out" "history.sh loads real system fzf key-binding functions"
  fi
  assert_contains "LEAK=no" "$out" "history.sh unsets _dotfiles_history_is_trusted_path"
}
test_history_module

test_python_module() {
  local py_home="${TIER2_TMP}/python_home"
  local py_bin="${TIER2_TMP}/python_bin"
  local empty_bin="${TIER2_TMP}/python_empty_bin"
  make_sandbox_home "$py_home"
  mkdir -p "$py_bin" "$empty_bin"
  chmod 700 "$py_bin"

  # 1. Missing pip3 -> pip-update returns 1
  local rc=0 out
  out=$(
    HOME="$py_home" PATH="$empty_bin" "$BASH" -c '
      source "$1"
      echo "SAFE=${PYTHONSAFEPATH:-}"
      echo "STARTUP=${PYTHONSTARTUP:-}"
      pip-update
    ' _ "$PYTHON_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 1 "$rc" "python.sh pip-update returns 1 when pip3 missing"
  assert_contains "SAFE=1" "$out" "python.sh exports PYTHONSAFEPATH=1"
  assert_contains "STARTUP=${py_home}/.pythonrc" "$out" "python.sh exports PYTHONSTARTUP"
  assert_contains "pip3 not found" "$out" "python.sh pip-update reports missing pip3"

  # 2. Empty pip3 freeze -> pip-update returns 0 without calling install
  cat <<'EOF' > "${py_bin}/pip3"
#!/bin/sh
if [ "$1" = "freeze" ]; then
  exit 0
fi
echo "UNEXPECTED_PIP3_CALL: $*" >&2
exit 99
EOF
  chmod 700 "${py_bin}/pip3"

  rc=0
  out=$(
    HOME="$py_home" PATH="${py_bin}:/usr/bin:/bin" "$BASH" -c '
      source "$1"
      pip-update
    ' _ "$PYTHON_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "python.sh pip-update exits 0 on empty pip3 freeze"
  assert_contains "no pinned local packages found" "$out" "python.sh pip-update prints empty freeze notice"
  assert_not_contains "UNEXPECTED_PIP3_CALL" "$out" "python.sh pip-update skips install on empty freeze"

  # 3. Realistic pip3 freeze (pinned + editable + URL) -> installs only pinned names
  cat <<'EOF' > "${py_bin}/pip3"
#!/bin/sh
if [ "$1" = "freeze" ]; then
  printf '%s\n' "requests==2.31.0" "-e git+https://github.com/org/repo.git#egg=localpkg" "other @ https://example.com/a.whl" "pytest==8.2.0"
  exit 0
fi
echo "PIP3_INSTALL_ARGS=$*"
EOF
  chmod 700 "${py_bin}/pip3"

  rc=0
  out=$(
    HOME="$py_home" PATH="${py_bin}:/usr/bin:/bin" "$BASH" -c '
      source "$1"
      pip-update
    ' _ "$PYTHON_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "python.sh pip-update exits 0 on realistic freeze list"
  assert_contains "PIP3_INSTALL_ARGS=install -U -- requests pytest" "$out" "python.sh pip-update upgrades only pinned packages"

  # 4. Positive trusted _pipenv_completion sourcing (PWD must not contain py_bin)
  cat <<'EOF' > "${py_bin}/pipenv"
#!/bin/sh
if [ "${_PIPENV_COMPLETE:-}" = "bash_source" ]; then
  printf 'DOTFILES_PIPENV_COMP=loaded; COMPREPLY=(ok_comp)\n'
  exit 0
fi
exit 0
EOF
  chmod 700 "${py_bin}/pipenv"

  rc=0
  out=$(
    cd "$py_home" && HOME="$py_home" PATH="${py_bin}:/usr/bin:/bin" "$BASH" -c '
      source "$1"
      complete -p pipenv
      _pipenv_completion
      echo "COMP=${DOTFILES_PIPENV_COMP:-unset}"
      echo "REPLY=${COMPREPLY[0]:-}"
    ' _ "$PYTHON_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "python.sh trusted _pipenv_completion exits 0"
  assert_contains "_pipenv_completion" "$out" "python.sh registers _pipenv_completion for pipenv"
  assert_contains "COMP=loaded" "$out" "python.sh evaluates trusted pipenv completion output"
  assert_contains "REPLY=ok_comp" "$out" "python.sh trusted pipenv completion populates COMPREPLY"
}
test_python_module

test_bashrc_source_all_and_nvm() {
  local b_home="${TIER2_TMP}/bashrc_home"
  make_sandbox_home "$b_home"
  mkdir -p "${b_home}/.bashrc.d/platform" "${b_home}/.nvm"
  printf 'export DOTFILES_SH_SOURCED=1\n' > "${b_home}/.bashrc.d/01-first.sh"
  printf 'export DOTFILES_BASH_SOURCED=1\n' > "${b_home}/.bashrc.d/02-second.bash"
  printf 'export DOTFILES_TXT_SOURCED=1\n' > "${b_home}/.bashrc.d/03-ignore.txt"

  # NVM lazy-load stub targets
  cat <<'EOF' > "${b_home}/.nvm/nvm.sh"
nvm() { echo "REAL_NVM:$*"; }
node() { echo "REAL_NODE:$*"; }
npm() { echo "REAL_NPM:$*"; }
EOF
  printf 'export NVM_COMPLETION_SOURCED=1\n' > "${b_home}/.nvm/bash_completion"

  # Test nullglob initially OFF -> restored to OFF, .sh & .bash sourced, _load_nvm works
  local rc=0 out
  out=$(
    env -u NVM_DIR -u SSH_CONNECTION -u TMUX HOME="$b_home" bash -c '
      cd "$HOME"
      PS1="$ "
      shopt -u nullglob
      source "$1"
      shopt -q nullglob && echo "NG_AFTER=on" || echo "NG_AFTER=off"
      echo "SH=${DOTFILES_SH_SOURCED:-0}"
      echo "BASH=${DOTFILES_BASH_SOURCED:-0}"
      echo "TXT=${DOTFILES_TXT_SOURCED:-0}"
      declare -F source_all >/dev/null 2>&1 && echo "SA_LEAK=yes" || echo "SA_LEAK=no"
      declare -F _load_nvm >/dev/null 2>&1 && echo "NVM_STUB=yes" || echo "NVM_STUB=no"
      node --version -e "ok"
      declare -F _load_nvm >/dev/null 2>&1 && echo "NVM_AFTER=yes" || echo "NVM_AFTER=no"
      echo "NVMC=${NVM_COMPLETION_SOURCED:-0}"
      nvm use 20
      npm install --save-dev
    ' _ "$BASHRC_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "bashrc.symlink nullglob-off and _load_nvm subshell exited 0"
  assert_contains "NG_AFTER=off" "$out" "bashrc.symlink source_all restores nullglob=off"
  assert_contains "SH=1" "$out" "bashrc.symlink source_all sources .sh files"
  assert_contains "BASH=1" "$out" "bashrc.symlink source_all sources .bash files"
  assert_contains "TXT=0" "$out" "bashrc.symlink source_all ignores non-.sh/.bash files"
  assert_contains "SA_LEAK=no" "$out" "bashrc.symlink unsets source_all"
  assert_contains "NVM_STUB=yes" "$out" "bashrc.symlink defines _load_nvm before first invocation"
  assert_contains "REAL_NODE:--version -e ok" "$out" "bashrc.symlink _load_nvm forwards args to node"
  assert_contains "NVM_AFTER=no" "$out" "bashrc.symlink _load_nvm self-unsets after loading"
  assert_contains "NVMC=1" "$out" "bashrc.symlink _load_nvm sources nvm bash_completion"
  assert_contains "REAL_NVM:use 20" "$out" "bashrc.symlink _load_nvm loads real nvm"
  assert_contains "REAL_NPM:install --save-dev" "$out" "bashrc.symlink _load_nvm loads real npm"

  # Test nullglob initially ON -> preserved as ON
  rc=0
  out=$(
    env -u SSH_CONNECTION -u TMUX HOME="$b_home" bash -c '
      PS1="$ "
      shopt -s nullglob
      source "$1"
      shopt -q nullglob && echo "NG_AFTER=on" || echo "NG_AFTER=off"
    ' _ "$BASHRC_SCRIPT" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "bashrc.symlink nullglob-on subshell exited 0"
  assert_contains "NG_AFTER=on" "$out" "bashrc.symlink source_all preserves pre-existing nullglob=on"
}
test_bashrc_source_all_and_nvm

# ------------------------------------------------------------------------------
# 4. Unit Tests: bin/git-clean.sh Real Behavioral Tests
# ------------------------------------------------------------------------------
info "4. Testing bin/git-clean.sh Behavioral Branch Protection, Prompts, Precedence, and GC"

test_git_clean_cli_flags() {
  local rc=0 help_out
  help_out=$("${GIT_CLEAN_SCRIPT}" --help 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh --help exits 0"
  assert_contains "Usage:" "$help_out" "git-clean.sh --help displays usage manual"
  assert_contains "Protected branches" "$help_out" "git-clean.sh --help lists protected branches"

  rc=0
  local h_out
  h_out=$("${GIT_CLEAN_SCRIPT}" -h 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -h exits 0"
  assert_contains "Usage:" "$h_out" "git-clean.sh -h displays usage manual"

  rc=0
  local mutex_out
  mutex_out=$("${GIT_CLEAN_SCRIPT}" --branches-only --gc-only 2>&1) || rc=$?
  assert_nonzero "$rc" "git-clean.sh rejects mutually exclusive flags with non-zero exit"
  assert_contains "mutually exclusive" "$mutex_out" "git-clean.sh detects mutually exclusive flags"

  rc=0
  local unknown_out
  unknown_out=$("${GIT_CLEAN_SCRIPT}" --invalid-flag 2>&1) || rc=$?
  assert_nonzero "$rc" "git-clean.sh exits non-zero on unknown flag"
  assert_contains "Unknown option" "$unknown_out" "git-clean.sh handles unknown option"

  local TMP_NONGIT="${TIER2_TMP}/nongit"
  mkdir -p "$TMP_NONGIT"
  rc=0
  local nongit_out
  nongit_out=$(cd "$TMP_NONGIT" && "${GIT_CLEAN_SCRIPT}" 2>&1) || rc=$?
  assert_nonzero "$rc" "git-clean.sh exits non-zero outside git repository"
  assert_contains "not a Git repository" "$nongit_out" "git-clean.sh safely aborts outside git repository"
}
test_git_clean_cli_flags

# Helper to create a real local + bare remote git repo for behavioral tests
_make_git_clean_sandbox() {
  local root="$1"
  rm -rf "$root"
  mkdir -p "$root"
  git init --bare -q -b main "${root}/origin.git"
  git clone -q "${root}/origin.git" "${root}/local" 2>/dev/null || {
    git init -q -b main "${root}/local"
    git -C "${root}/local" remote add origin "${root}/origin.git"
  }
  git -C "${root}/local" config user.email "test@example.com"
  git -C "${root}/local" config user.name "Tester"
  echo "v1" > "${root}/local/README.md"
  git -C "${root}/local" add README.md
  git -C "${root}/local" -c commit.gpgsign=false commit -q -m "Initial commit"
  git -C "${root}/local" push -q -u origin main 2>/dev/null || true
  git -C "${root}/origin.git" symbolic-ref HEAD refs/heads/main
  git -C "${root}/local" remote set-head origin main >/dev/null 2>&1 || true
}

test_git_clean_protected_and_prompts() {
  local g_root="${TIER2_TMP}/git_clean_prot"
  _make_git_clean_sandbox "$g_root"
  local repo="${g_root}/local"

  # Create all 8 protected branches + current working branch + unmerged + merged branches
  local pb
  for pb in master develop dev staging release production trunk; do
    git -C "$repo" branch "$pb" main
  done
  git -C "$repo" branch merged-feat-1 main
  git -C "$repo" branch feature/login main
  git -C "$repo" branch hotfix/urgent main

  git -C "$repo" checkout -q -b unmerged-feat main
  echo "wip" > "${repo}/wip.txt"
  git -C "$repo" add wip.txt
  git -C "$repo" -c commit.gpgsign=false commit -q -m "Unmerged"

  git -C "$repo" checkout -q -b active-branch main

  # 1. Interactive 'n' and empty '\n' preserve merged branches
  local rc=0 out
  out=$(cd "$repo" && printf 'n\n' | "${GIT_CLEAN_SCRIPT}" -b 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -b with 'n' exits 0"
  assert_contains "Skipping branch deletion" "$out" "git-clean.sh -b with 'n' skips deletion"
  if git -C "$repo" show-ref --verify --quiet refs/heads/merged-feat-1; then
    pass "git-clean.sh 'n' preserves merged-feat-1"
  else
    fail "git-clean.sh 'n' deleted merged-feat-1"
  fi

  rc=0
  out=$(cd "$repo" && printf '\n' | "${GIT_CLEAN_SCRIPT}" -b 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -b with empty Enter exits 0"
  assert_contains "Skipping branch deletion" "$out" "git-clean.sh -b defaults to N on empty input"
  if git -C "$repo" show-ref --verify --quiet refs/heads/feature/login; then
    pass "git-clean.sh empty input preserves feature/login"
  else
    fail "git-clean.sh empty input deleted feature/login"
  fi

  # 2. Interactive 'yes' deletes merged branches while keeping protected/current/unmerged
  rc=0
  out=$(cd "$repo" && printf 'yes\n' | "${GIT_CLEAN_SCRIPT}" -b 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -b with 'yes' exits 0"
  assert_contains "Branch cleanup complete" "$out" "git-clean.sh -b with 'yes' completes deletion"

  for pb in main master develop dev staging release production trunk active-branch unmerged-feat; do
    if git -C "$repo" show-ref --verify --quiet "refs/heads/${pb}"; then
      pass "git-clean.sh protects '${pb}'"
    else
      fail "git-clean.sh failed to protect '${pb}'"
    fi
  done
  local mb
  for mb in merged-feat-1 feature/login hotfix/urgent; do
    if ! git -C "$repo" show-ref --verify --quiet "refs/heads/${mb}"; then
      pass "git-clean.sh deletes merged unprotected branch '${mb}'"
    else
      fail "git-clean.sh failed to delete '${mb}'"
    fi
  done

  # 3. Interactive 'y' works identically
  git -C "$repo" branch merged-feat-y main
  rc=0
  out=$(cd "$repo" && printf 'y\n' | "${GIT_CLEAN_SCRIPT}" -b 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -b with 'y' exits 0"
  if ! git -C "$repo" show-ref --verify --quiet refs/heads/merged-feat-y; then
    pass "git-clean.sh interactive 'y' deletes merged-feat-y"
  else
    fail "git-clean.sh interactive 'y' failed to delete merged-feat-y"
  fi
}
test_git_clean_protected_and_prompts

test_git_clean_default_precedence_and_gc() {
  local g_root="${TIER2_TMP}/git_clean_prec"
  _make_git_clean_sandbox "$g_root"
  local repo="${g_root}/local"

  # Create a commit on develop that is NOT on main, plus merged-into-develop branch
  git -C "$repo" checkout -q -b develop main
  echo "dev1" > "${repo}/dev.txt"
  git -C "$repo" add dev.txt
  git -C "$repo" -c commit.gpgsign=false commit -q -m "Develop commit"
  git -C "$repo" push -q origin develop
  git -C "$repo" branch merged-on-dev develop
  git -C "$repo" checkout -q main

  # Set origin/HEAD -> origin/develop (takes precedence over local main)
  git -C "${g_root}/origin.git" symbolic-ref HEAD refs/heads/develop
  git -C "$repo" remote set-head origin develop >/dev/null 2>&1

  local rc=0 out
  out=$(cd "$repo" && "${GIT_CLEAN_SCRIPT}" -n -b 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -n -b exits 0"
  assert_contains "against 'develop'" "$out" "get_default_branch prioritizes origin/HEAD (develop) over local main"
  assert_contains "merged-on-dev" "$out" "git-clean.sh resolves merged branches against origin/HEAD target"

  # Remove origin/HEAD; local main takes precedence over develop/master
  git -C "$repo" remote set-head origin -d >/dev/null 2>&1
  git -C "$repo" branch master main
  rc=0
  out=$(cd "$repo" && "${GIT_CLEAN_SCRIPT}" -n -b 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -n -b without origin/HEAD exits 0"
  assert_contains "against 'main'" "$out" "get_default_branch falls back to local main when origin/HEAD unset"

  # Remote-only origin/main fallback when local main is deleted
  git -C "$repo" checkout -q develop
  git -C "$repo" branch -D main >/dev/null
  git -C "$repo" branch -q --no-track merged-on-origin-main origin/main
  git -C "$repo" remote set-head origin main >/dev/null 2>&1
  rc=0
  out=$(cd "$repo" && "${GIT_CLEAN_SCRIPT}" -y -b 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh falls back to refs/remotes/origin/main when local main absent"
  if ! git -C "$repo" show-ref --verify --quiet refs/heads/merged-on-origin-main; then
    pass "git-clean.sh deletes branch merged into remote-only origin/main"
  else
    fail "git-clean.sh did not delete branch merged into remote-only origin/main"
  fi

  # GC testing: create an unreachable commit + reflog entry
  git -C "$repo" checkout -q -b temp-orphan develop
  echo "orphan" > "${repo}/orphan.txt"
  git -C "$repo" add orphan.txt
  git -C "$repo" -c commit.gpgsign=false commit -q -m "Orphan commit"
  local orphan_oid
  orphan_oid=$(git -C "$repo" rev-parse HEAD)
  git -C "$repo" checkout -q develop
  git -C "$repo" branch -D temp-orphan >/dev/null

  # Dry-run GC preserves unreachable object and reflog
  rc=0
  out=$(cd "$repo" && "${GIT_CLEAN_SCRIPT}" -n -g 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -n -g exits 0"
  assert_contains "[DRY-RUN] git reflog expire" "$out" "git-clean.sh -n -g reports dry-run reflog expire"
  assert_contains "[DRY-RUN] git gc --aggressive" "$out" "git-clean.sh -n -g reports dry-run gc"
  if git -C "$repo" cat-file -e "$orphan_oid" 2>/dev/null; then
    pass "git-clean.sh -n -g preserves unreachable commit"
  else
    fail "git-clean.sh -n -g deleted unreachable commit"
  fi

  # Interactive 'n' skips GC
  rc=0
  out=$(cd "$repo" && printf 'n\n' | "${GIT_CLEAN_SCRIPT}" -g 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -g with 'n' exits 0"
  assert_contains "Skipping repository garbage collection" "$out" "git-clean.sh -g with 'n' skips GC"
  if git -C "$repo" cat-file -e "$orphan_oid" 2>/dev/null; then
    pass "git-clean.sh -g 'n' preserves unreachable commit"
  else
    fail "git-clean.sh -g 'n' deleted unreachable commit"
  fi

  # Real GC (-g -y) expires reflog and prunes unreachable commit
  rc=0
  out=$(cd "$repo" && "${GIT_CLEAN_SCRIPT}" -g -y 2>&1) || rc=$?
  assert_eq 0 "$rc" "git-clean.sh -g -y exits 0"
  assert_contains "Repository optimization complete" "$out" "git-clean.sh -g -y completes GC"
  local reflog_lines
  reflog_lines=$(git -C "$repo" reflog --all | wc -l | tr -d ' ')
  assert_eq "0" "$reflog_lines" "git-clean.sh -g -y expires all reflogs"
  if ! git -C "$repo" cat-file -e "$orphan_oid" 2>/dev/null; then
    pass "git-clean.sh -g -y prunes unreachable commit"
  else
    fail "git-clean.sh -g -y failed to prune unreachable commit"
  fi
}
test_git_clean_default_precedence_and_gc

# ------------------------------------------------------------------------------
# 5. Unit Tests: bin/epylint.sh Multi-Tier Linter Cascade & Behavioral Output
# ------------------------------------------------------------------------------
info "5. Testing bin/epylint.sh Multi-Tier Linter Cascade, Sed Rewrite, and Exit 0"

test_epylint_usage() {
  local rc=0 usage_out
  usage_out=$("${EPYLINT_SCRIPT}" 2>&1) || rc=$?
  assert_eq 0 "$rc" "epylint.sh exits 0 when invoked without target"
  assert_contains "Usage:" "$usage_out" "epylint.sh displays usage when invoked without target"
}
test_epylint_usage

test_epylint_cascades() {
  local MOCK_BIN="${TIER2_TMP}/epylint_mock"
  local EMPTY_BIN="${TIER2_TMP}/epylint_empty_bin"
  mkdir -p "$MOCK_BIN" "$EMPTY_BIN"

  # Controlled minimal PATH with ONLY basename and sed
  local tool_bin tool
  for tool in basename sed; do
    tool_bin="$(command -v "$tool")"
    ln -sfn "$tool_bin" "${EMPTY_BIN}/${tool}"
  done

  # Priority 1: ruff (multi-arg forwarding + non-zero exit suppression)
  cat <<'EOF' > "${MOCK_BIN}/ruff"
#!/bin/sh
printf 'RUFF_ARGC=%d ARGS=' "$#"
for a in "$@"; do printf '[%s]' "$a"; done
printf '\n'
exit 1
EOF
  chmod +x "${MOCK_BIN}/ruff"

  local rc=0 out
  out=$(PATH="${MOCK_BIN}:${EMPTY_BIN}" "${EPYLINT_SCRIPT}" "my file (1).py" "--select=E" 2>&1) || rc=$?
  assert_eq 0 "$rc" "epylint.sh suppresses non-zero ruff exit code (exits 0)"
  assert_contains "RUFF_ARGC=4 ARGS=[check][--][my file (1).py][--select=E]" "$out" "epylint.sh forwards all args and spaces cleanly to ruff"

  # Priority 2: epylint (multi-arg forwarding + non-zero exit suppression)
  rm -f "${MOCK_BIN}/ruff"
  cat <<'EOF' > "${MOCK_BIN}/epylint"
#!/bin/sh
printf 'EPYLINT_ARGC=%d ARGS=' "$#"
for a in "$@"; do printf '[%s]' "$a"; done
printf '\n'
exit 2
EOF
  chmod +x "${MOCK_BIN}/epylint"

  rc=0
  out=$(PATH="${MOCK_BIN}:${EMPTY_BIN}" "${EPYLINT_SCRIPT}" "my file (1).py" "extra.py" 2>&1) || rc=$?
  assert_eq 0 "$rc" "epylint.sh suppresses non-zero epylint exit code (exits 0)"
  assert_contains "EPYLINT_ARGC=4 ARGS=[--rcfile=/dev/null][--][my file (1).py][extra.py]" "$out" "epylint.sh forwards all args to epylint"

  # Priority 3: pylint (sed [W]/[C] rewrite, stderr suppression, exit 0, L19 $target behavior)
  rm -f "${MOCK_BIN}/epylint"
  cat <<'EOF' > "${MOCK_BIN}/pylint"
#!/bin/sh
printf 'PYLINT_ARGC=%d ARGS=' "$#"
for a in "$@"; do printf '[%s]' "$a"; done
printf '\n'
printf 'foo.py:1: [W0611(unused-import), ] Unused import os\n'
printf 'foo.py:2: [C0114(missing-module-docstring), ] Missing docstring\n'
printf 'foo.py:3: [E0602(undefined-variable), ] Undefined name x\n'
printf 'NOISY_STDERR_LINE\n' >&2
exit 4
EOF
  chmod +x "${MOCK_BIN}/pylint"

  rc=0
  out=$(PATH="${MOCK_BIN}:${EMPTY_BIN}" "${EPYLINT_SCRIPT}" "my file (1).py" "extra.py" 2>&1) || rc=$?
  assert_eq 0 "$rc" "epylint.sh suppresses non-zero pylint exit code (exits 0)"
  assert_contains "PYLINT_ARGC=4 ARGS=[--rcfile=/dev/null][--output-format=parseable][--][my file (1).py]" "$out" "epylint.sh passes --rcfile=/dev/null, --output-format=parseable, -- and target to pylint"
  assert_contains "foo.py:1: warning [W0611" "$out" "epylint.sh sed rewrites [W to warning [W"
  assert_contains "foo.py:2: warning [C0114" "$out" "epylint.sh sed rewrites [C to warning [C"
  assert_contains "foo.py:3: [E0602" "$out" "epylint.sh leaves [E errors untouched"
  assert_not_contains "warning [E0602" "$out" "epylint.sh does not rewrite [E as warning"
  assert_not_contains "NOISY_STDERR_LINE" "$out" "epylint.sh silences pylint stderr"

  # Fallback: No linters available
  rm -f "${MOCK_BIN}/pylint"
  rc=0
  out=$(PATH="${EMPTY_BIN}" "${EPYLINT_SCRIPT}" "test_file.py" 2>&1) || rc=$?
  assert_eq 0 "$rc" "epylint.sh exits 0 when no linters exist"
  assert_contains "No supported Python linter found" "$out" "epylint.sh warns cleanly when no linters exist"
}
test_epylint_cascades

# ------------------------------------------------------------------------------
# 6. Unit Tests: bootstrap.sh link_file Idempotency & Conflict Management
# ------------------------------------------------------------------------------
info "6. Testing bootstrap.sh link_file Idempotency and Conflict Management"

test_bootstrap_link_file() {
  local MOCK_FS="${TIER2_TMP}/mock_fs"
  mkdir -p "$MOCK_FS"

  local SRC_FILE="${MOCK_FS}/source.symlink"
  local SRC_ALT="${MOCK_FS}/source_alt.symlink"
  local DEST_FILE="${MOCK_FS}/target_link"
  echo "content-v1" > "$SRC_FILE"
  echo "content-alt" > "$SRC_ALT"

  # Step 1: Create new symlink
  local out1
  out1=$(DOTFILES_LOG_DIR="${TIER2_TMP}/logs" bash -c 'source "$1" && link_file "$2" "$3"' _ "${PROJECT_ROOT}/bootstrap.sh" "$SRC_FILE" "$DEST_FILE")
  assert_contains "created" "$out1" "link_file creates symlink when target does not exist"
  assert_symlink "$DEST_FILE" "$SRC_FILE" "link_file created valid symlink"

  # Step 2: Idempotent second invocation
  local out2
  out2=$(DOTFILES_LOG_DIR="${TIER2_TMP}/logs" bash -c 'source "$1" && link_file "$2" "$3"' _ "${PROJECT_ROOT}/bootstrap.sh" "$SRC_FILE" "$DEST_FILE")
  assert_contains "already points to" "$out2" "link_file detects existing correct symlink idempotently"

  # Step 3: Re-pointing existing symlink pointing to a DIFFERENT valid target
  local out_repoint
  out_repoint=$(DOTFILES_LOG_DIR="${TIER2_TMP}/logs" bash -c 'source "$1" && link_file "$2" "$3"' _ "${PROJECT_ROOT}/bootstrap.sh" "$SRC_ALT" "$DEST_FILE")
  assert_contains "Backing up" "$out_repoint" "link_file backs up symlink pointing to different target"
  assert_symlink "$DEST_FILE" "$SRC_ALT" "link_file re-points symlink to new target"
  assert_symlink "${DEST_FILE}.bak" "$SRC_FILE" "link_file backup preserves previous symlink target"
  rm -f "${DEST_FILE}.bak"

  # Step 4: Conflict handling when regular file exists
  rm -f "$DEST_FILE"
  echo "pre-existing user file" > "$DEST_FILE"
  local out3
  out3=$(DOTFILES_LOG_DIR="${TIER2_TMP}/logs" bash -c 'source "$1" && link_file "$2" "$3"' _ "${PROJECT_ROOT}/bootstrap.sh" "$SRC_FILE" "$DEST_FILE")
  assert_contains "Backing up" "$out3" "link_file creates backup (.bak) on conflicting regular file"
  assert_file_exists "${DEST_FILE}.bak" "backup file exists"
  assert_symlink "$DEST_FILE" "$SRC_FILE" "symlink correctly replaced regular file"

  # Step 5: Broken symlink replacement
  rm -f "$SRC_FILE" "$DEST_FILE" "${DEST_FILE}.bak"
  ln -s "/nonexistent/old_file" "$DEST_FILE"
  echo "content-v2" > "$SRC_FILE"
  DOTFILES_LOG_DIR="${TIER2_TMP}/logs" bash -c 'source "$1" && link_file "$2" "$3"' _ "${PROJECT_ROOT}/bootstrap.sh" "$SRC_FILE" "$DEST_FILE" >/dev/null
  assert_symlink "$DEST_FILE" "$SRC_FILE" "link_file replaces broken symlink cleanly"
}
test_bootstrap_link_file

# ------------------------------------------------------------------------------
# Tier 2 Summary
# ------------------------------------------------------------------------------
enforce_no_skips_in_ci

TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "$TIER_START" "$TIER_END")
tier_summary "${TIER_NAME}" "$SLA_MS" "$TIER_DURATION"

if [[ "$TIER_FAILED" -gt 0 ]]; then
  exit 1
fi
exit 0
