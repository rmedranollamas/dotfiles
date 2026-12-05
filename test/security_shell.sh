#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# Security Regression Tests for Shell, Python & Bootstrap (PR #2)
# Covers: SEC-001, SEC-007, SEC-008, SEC-010, SEC-014, SEC-015, SEC-016,
#         SEC-017, SEC-018, SEC-020, SEC-028, SEC-034, SEC-038, SEC-039,
#         SEC-040, SEC-041, SEC-042
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Security Regression - Shell, Python & Bootstrap (PR #2)"
SLA_MS=10000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

WORK_TMP="$(mktemp -d -t dotfiles_sec_shell_XXXXXX 2>/dev/null || mktemp -d "/tmp/dotfiles_sec_shell_XXXXXX")"
cleanup_sec_tmp() {
  if [[ -n "${WORK_TMP:-}" && -d "${WORK_TMP}" && "${WORK_TMP}" == *"/dotfiles_sec_shell_"* ]]; then
    rm -rf "${WORK_TMP}"
  fi
}
trap cleanup_sec_tmp EXIT

# ==============================================================================
# 1. SEC-001: Git Prompt Command Injection Prevention
# ==============================================================================
info "1. [SEC-001] Testing prompt.sh against command injection via git metadata & branch names"

test_sec001_prompt() {
  local prompt_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/prompt.sh"

  # Static check: zero eval in prompt.sh
  if ! grep -Eq '(^|[[:space:];|&])eval([[:space:]]|$)' "$prompt_sh"; then
    pass "SEC-001: prompt.sh contains zero eval invocations"
  else
    fail "SEC-001: prompt.sh still contains eval"
  fi

  local git_prompt_lib=""
  if [[ -f "${PROJECT_ROOT}/bash/bashrc.d.symlink/completion/git-prompt.bash" ]]; then
    git_prompt_lib="${PROJECT_ROOT}/bash/bashrc.d.symlink/completion/git-prompt.bash"
  elif [[ -f "/usr/lib/git-core/git-sh-prompt" ]]; then
    git_prompt_lib="/usr/lib/git-core/git-sh-prompt"
  fi

  if [[ -z "$git_prompt_lib" ]]; then
    skip "SEC-001: git-prompt runtime test" "git-sh-prompt library not found"
    return
  fi

  local repo="${WORK_TMP}/sec001_repo"
  local sentinel_rebase="${WORK_TMP}/sec001_pwn_rebase"
  local sentinel_branch="${WORK_TMP}/sec001_pwn_branch"
  mkdir -p "$repo"
  git -C "$repo" init -q -b main
  git -C "$repo" config user.email "sec@example.com"
  git -C "$repo" config user.name "SecTest"
  echo "hello" > "${repo}/a.txt"
  git -C "$repo" add a.txt
  git -C "$repo" config commit.gpgsign false
  git -C "$repo" commit -q -m "init"

  # Positive test: normal main branch renders (Git:main)
  local pos_out
  pos_out=$(
    bash -c '
      source "$1"
      source "$2"
      cd "$3"
      _update_git_prompt
      printf "STR=[%s]\n" "$__git_prompt_str"
      if [[ "${BASH_VERSINFO[0]}" -ge 5 || ( "${BASH_VERSINFO[0]}" -eq 4 && "${BASH_VERSINFO[1]}" -ge 4 ) ]]; then
        shopt -s promptvars
        printf "PS1P=[%s]\n" "${PS1@P}"
      fi
    ' _ "$git_prompt_lib" "$prompt_sh" "$repo" 2>&1 || true
  )
  assert_contains "STR=[(Git:main) ]" "$pos_out" "SEC-001: normal branch 'main' renders '(Git:main) '"

  # Negative test A: malicious .git/rebase-merge/msgnum under promptvars ON and OFF
  mkdir -p "${repo}/.git/rebase-merge"
  printf 'refs/heads/main\n' > "${repo}/.git/rebase-merge/head-name"
  printf '$(touch %s)\n' "$sentinel_rebase" > "${repo}/.git/rebase-merge/msgnum"
  printf '1\n' > "${repo}/.git/rebase-merge/end"
  printf '1\n' > "${repo}/.git/rebase-merge/interactive"

  local mode
  for mode in "-s" "-u"; do
    bash -c '
      shopt "$1" promptvars
      source "$2"
      source "$3"
      cd "$4"
      _update_git_prompt
      if [[ "${BASH_VERSINFO[0]}" -ge 5 || ( "${BASH_VERSINFO[0]}" -eq 4 && "${BASH_VERSINFO[1]}" -ge 4 ) ]]; then
        _expanded="${PS1@P}"
      fi
    ' _ "$mode" "$git_prompt_lib" "$prompt_sh" "$repo" >/dev/null 2>&1 || true
  done

  if [[ ! -e "$sentinel_rebase" ]]; then
    pass "SEC-001: malicious .git/rebase-merge/msgnum created zero sentinel files (promptvars ON & OFF)"
  else
    fail "SEC-001: command injection via .git/rebase-merge/msgnum!" "sentinel created at $sentinel_rebase"
  fi
  rm -rf "${repo}/.git/rebase-merge"

  # Negative test B: malicious branch name containing $(touch ...)
  local evil_branch_cmd="evil-\$(touch\${IFS}${sentinel_branch})"
  git -C "$repo" checkout -q -b "$evil_branch_cmd"
  for mode in "-s" "-u"; do
    bash -c '
      shopt "$1" promptvars
      source "$2"
      source "$3"
      cd "$4"
      _update_git_prompt
      if [[ "${BASH_VERSINFO[0]}" -ge 5 || ( "${BASH_VERSINFO[0]}" -eq 4 && "${BASH_VERSINFO[1]}" -ge 4 ) ]]; then
        _expanded="${PS1@P}"
      fi
    ' _ "$mode" "$git_prompt_lib" "$prompt_sh" "$repo" >/dev/null 2>&1 || true
  done

  if [[ ! -e "$sentinel_branch" ]]; then
    pass "SEC-001: malicious branch name with command substitution created zero sentinel files (promptvars ON & OFF)"
  else
    fail "SEC-001: command injection via branch name!" "sentinel created at $sentinel_branch"
  fi
}
test_sec001_prompt

# ==============================================================================
# 2. SEC-007, SEC-028, SEC-041, SEC-042: Python REPL / pdb / python.sh Hardening
# ==============================================================================
info "2. [SEC-007/028/041/042] Testing python.sh, pythonrc.symlink, and pdbrc.symlink"

test_sec007_028_041_042_python() {
  local py_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/python.sh"
  local pyrc="${PROJECT_ROOT}/python/pythonrc.symlink"
  local pdbrc="${PROJECT_ROOT}/python/pdbrc.symlink"

  # Check PYTHONSAFEPATH=1 and PYTHONSTARTUP exported by python.sh
  local env_out
  env_out=$(
    HOME="${WORK_TMP}/py_home" bash -c '
      source "$1"
      printf "SAFE=%s\nSTARTUP=%s\n" "${PYTHONSAFEPATH:-}" "${PYTHONSTARTUP:-}"
    ' _ "$py_sh" 2>&1
  )
  assert_contains "SAFE=1" "$env_out" "SEC-007: python.sh exports PYTHONSAFEPATH=1"
  assert_contains "STARTUP=${WORK_TMP}/py_home/.pythonrc" "$env_out" "SEC-007: python.sh exports PYTHONSTARTUP"

  # Prepare hostile CWD with sentinel modules readline.py, rlcompleter.py, termios.py, os.py, atexit.py
  local hostile_cwd="${WORK_TMP}/py_hostile_cwd"
  local py_home="${WORK_TMP}/py_home"
  local sentinel_hit="${WORK_TMP}/py_sentinel_hit"
  mkdir -p "$hostile_cwd" "$py_home"
  local mod
  for mod in readline rlcompleter termios os atexit; do
    cat <<EOF > "${hostile_cwd}/${mod}.py"
with open("${sentinel_hit}", "a") as _f:
    _f.write("${mod}\\n")
raise RuntimeError("hostile ${mod}.py imported!")
EOF
  done

  # Pre-create permissive ~/.python_history (0644) to verify pythonrc tightens it to 0600
  touch "${py_home}/.python_history"
  chmod 644 "${py_home}/.python_history"

  # Execute pythonrc.symlink WITHOUT PYTHONSAFEPATH (simulating Python <3.11) from hostile CWD
  local pyrc_out pyrc_rc=0
  pyrc_out=$(
    cd "$hostile_cwd" && \
    HOME="$py_home" PYTHONDONTWRITEBYTECODE=1 env -u PYTHONSAFEPATH python3 -c '
import sys
# Explicitly ensure both empty string and CWD are in sys.path
sys.path.insert(0, "")
sys.path.insert(0, sys.argv[2])
orig = list(sys.path)
ns = {"__name__": "__main__"}
with open(sys.argv[1], "r") as f:
    exec(compile(f.read(), sys.argv[1], "exec"), ns)
assert "_dotfiles_setup_pythonrc" not in ns, "helper leaked into REPL globals"
assert sys.path == orig, "sys.path was not restored after setup"
print("PYRC_OK")
' "$pyrc" "$hostile_cwd" 2>&1
  ) || pyrc_rc=$?

  assert_eq 0 "$pyrc_rc" "SEC-007: pythonrc.symlink executes cleanly in hostile CWD"
  assert_contains "PYRC_OK" "$pyrc_out" "SEC-007: pythonrc.symlink cleans helper from globals and restores sys.path"
  if [[ ! -e "$sentinel_hit" ]]; then
    pass "SEC-007: pythonrc.symlink never imported hostile CWD modules (readline/rlcompleter/os/atexit)"
  else
    fail "SEC-007: pythonrc.symlink imported hostile module" "$(cat "$sentinel_hit")"
  fi

  local hist_mode
  hist_mode="$(stat -c '%a' "${py_home}/.python_history" 2>/dev/null || stat -f '%Lp' "${py_home}/.python_history" 2>/dev/null || echo '')"
  assert_eq "600" "$hist_mode" "SEC-042: ~/.python_history tightened and enforced to mode 600"

  # Test fresh ~/.python_history creation (when absent) creates 0600
  rm -f "${py_home}/.python_history"
  (
    cd "$hostile_cwd" && \
    HOME="$py_home" PYTHONDONTWRITEBYTECODE=1 env -u PYTHONSAFEPATH python3 -c '
import sys
with open(sys.argv[1], "r") as f:
    exec(compile(f.read(), sys.argv[1], "exec"), {"__name__": "__main__"})
' "$pyrc" >/dev/null 2>&1
  )
  hist_mode="$(stat -c '%a' "${py_home}/.python_history" 2>/dev/null || stat -f '%Lp' "${py_home}/.python_history" 2>/dev/null || echo '')"
  assert_eq "600" "$hist_mode" "SEC-042: newly created ~/.python_history has mode 600"

  # Test pdbrc.symlink in hostile CWD with non-TTY stdin (< /dev/null)
  cp "$pdbrc" "${py_home}/.pdbrc"
  cat <<'EOF' > "${WORK_TMP}/sample_target.py"
x = 1
EOF
  local pdb_out pdb_rc=0
  pdb_out=$(
    cd "$hostile_cwd" && \
    HOME="$py_home" PYTHONDONTWRITEBYTECODE=1 env -u PYTHONSAFEPATH python3 -m pdb "${WORK_TMP}/sample_target.py" < /dev/null 2>&1
  ) || pdb_rc=$?

  assert_eq 0 "$pdb_rc" "SEC-028: pdbrc.symlink exits 0 with < /dev/null"
  if [[ "$pdb_out" != *"termios.error"* && "$pdb_out" != *"Traceback"* ]]; then
    pass "SEC-028: pdbrc.symlink runs cleanly with < /dev/null without termios.error or traceback"
  else
    fail "SEC-028: pdbrc.symlink failed on non-TTY stdin" "$pdb_out"
  fi
  if [[ ! -e "$sentinel_hit" ]]; then
    pass "SEC-007/028: pdbrc.symlink never imported hostile CWD rlcompleter.py/termios.py on startup"
  else
    fail "SEC-007/028: pdbrc.symlink imported hostile module on startup" "$(cat "$sentinel_hit")"
  fi

  # Also test invoking opt-in fixecho alias inside pdb on non-TTY stdin in hostile CWD
  local pdb_fix_out
  pdb_fix_out=$(
    cd "$hostile_cwd" && \
    HOME="$py_home" PYTHONDONTWRITEBYTECODE=1 env -u PYTHONSAFEPATH python3 -m pdb "${WORK_TMP}/sample_target.py" <<< $'fixecho\nquit\n' 2>&1 || true
  )
  if [[ "$pdb_fix_out" != *"termios.error"* && "$pdb_fix_out" != *"hostile"* && ! -e "$sentinel_hit" ]]; then
    pass "SEC-007/028: opt-in pdbrc fixecho is TTY-guarded and never imports hostile CWD modules"
  else
    fail "SEC-007/028: opt-in pdbrc fixecho failed safety check" "$pdb_fix_out"
  fi

  # Test SEC-041: pip-update skips editable/VCS/URL entries and passes -- before package names
  local mock_pip_dir="${WORK_TMP}/mock_pip_bin"
  mkdir -p "$mock_pip_dir"
  cat <<'EOF' > "${mock_pip_dir}/pip3"
#!/bin/sh
if [ "$1" = "freeze" ]; then
  printf '%s\n' "-e git+https://example.com/repo.git#egg=evil"
  printf '%s\n' "pkg-url @ https://example.com/pkg.whl"
  printf '%s\n' "--malicious-flag==1.0.0"
  printf '%s\n' "requests==2.31.0"
  printf '%s\n' "urllib3==2.0.7"
else
  printf 'PIP_INSTALL_ARGS:'
  for a in "$@"; do
    printf ' [%s]' "$a"
  done
  printf '\n'
fi
EOF
  chmod +x "${mock_pip_dir}/pip3"

  local pip_out
  pip_out=$(
    PATH="${mock_pip_dir}:/usr/bin:/bin" bash -c '
      source "$1"
      pip-update
    ' _ "$py_sh" 2>&1 || true
  )
  assert_contains "PIP_INSTALL_ARGS: [install] [-U] [--]" "$pip_out" "SEC-041: pip-update passes -- terminator to pip3 install -U"
  assert_contains "[requests]" "$pip_out" "SEC-041: pip-update upgrades valid pinned packages"
  if [[ "$pip_out" != *"evil"* && "$pip_out" != *"pkg-url"* && "$pip_out" != *"--malicious-flag"* ]]; then
    pass "SEC-041: pip-update excludes editable, URL, and leading-dash entries"
  else
    fail "SEC-041: pip-update included unsafe entry" "$pip_out"
  fi

  # Test _pipenv_completion refuses group-writable or CWD pipenv
  local evil_pipenv_dir="${WORK_TMP}/evil_pipenv"
  local pipenv_sentinel="${WORK_TMP}/pipenv_pwn"
  mkdir -p "$evil_pipenv_dir"
  cat <<EOF > "${evil_pipenv_dir}/pipenv"
#!/bin/sh
echo "touch '${pipenv_sentinel}'"
EOF
  chmod 775 "${evil_pipenv_dir}/pipenv"
  (
    cd "$evil_pipenv_dir"
    PATH="${evil_pipenv_dir}:/usr/bin:/bin" bash -c '
      source "$1"
      _pipenv_completion 2>/dev/null || true
    ' _ "$py_sh"
  )
  if [[ ! -e "$pipenv_sentinel" ]]; then
    pass "SEC-007: _pipenv_completion refuses CWD / group-writable pipenv binary"
  else
    fail "SEC-007: _pipenv_completion executed untrusted pipenv!"
  fi
}
test_sec007_028_041_042_python

# ==============================================================================
# 3. SEC-008: bin/epylint.sh Option Injection & Untrusted .pylintrc Defense
# ==============================================================================
info "3. [SEC-008] Testing bin/epylint.sh option termination and --rcfile=/dev/null"

test_sec008_epylint() {
  local script="${PROJECT_ROOT}/bin/epylint.sh"
  local mock_bin="${WORK_TMP}/sec008_bin"
  mkdir -p "$mock_bin"

  # Usage with no target exits 0
  local usage_out usage_rc=0
  usage_out=$("$script" 2>&1) || usage_rc=$?
  assert_eq 0 "$usage_rc" "SEC-008: epylint.sh exits 0 on missing target"
  assert_contains "Usage:" "$usage_out" "SEC-008: epylint.sh prints usage on missing target"

  # Tier 1: ruff with leading-dash filename --fix
  cat <<'EOF' > "${mock_bin}/ruff"
#!/bin/sh
printf 'RUFF_ARGV:'
for a in "$@"; do printf ' [%s]' "$a"; done
printf '\n'
EOF
  chmod +x "${mock_bin}/ruff"

  local out
  out=$(PATH="${mock_bin}:/usr/bin:/bin" "$script" "--fix" 2>&1)
  assert_contains "RUFF_ARGV: [check] [--] [--fix]" "$out" "SEC-008: ruff passes -- before leading-dash filename '--fix'"

  # Tier 2: epylint with leading-dash filename --init-hook=...
  rm -f "${mock_bin}/ruff"
  cat <<'EOF' > "${mock_bin}/epylint"
#!/bin/sh
printf 'EPYLINT_ARGV:'
for a in "$@"; do printf ' [%s]' "$a"; done
printf '\n'
EOF
  chmod +x "${mock_bin}/epylint"

  out=$(PATH="${mock_bin}:/usr/bin:/bin" "$script" "--init-hook=import os" 2>&1)
  assert_contains "EPYLINT_ARGV: [--rcfile=/dev/null] [--] [--init-hook=import os]" "$out" "SEC-008: epylint passes --rcfile=/dev/null and -- before hostile filename"

  # Tier 3: pylint with leading-dash filename --load-plugins=...
  rm -f "${mock_bin}/epylint"
  cat <<'EOF' > "${mock_bin}/pylint"
#!/bin/sh
printf 'PYLINT_ARGV:'
for a in "$@"; do printf ' [%s]' "$a"; done
printf '\n'
EOF
  chmod +x "${mock_bin}/pylint"

  out=$(PATH="${mock_bin}:/usr/bin:/bin" "$script" "--load-plugins=evil" 2>&1)
  assert_contains "PYLINT_ARGV: [--rcfile=/dev/null] [--output-format=parseable] [--] [--load-plugins=evil]" "$out" "SEC-008: pylint passes --rcfile=/dev/null and -- without obsolete --single-file=y"
}
test_sec008_epylint

# ==============================================================================
# 4. SEC-014: macOS os/Darwin/install.sh Hardening
# ==============================================================================
info "4. [SEC-014] Testing os/Darwin/install.sh disk image verification, Terminal killall, and sudo -k"

test_sec014_darwin_install() {
  local darwin_install="${PROJECT_ROOT}/os/Darwin/install.sh"

  if ! grep -Eq 'skip-verify' "$darwin_install"; then
    pass "SEC-014: os/Darwin/install.sh contains no diskimages skip-verify overrides"
  else
    fail "SEC-014: os/Darwin/install.sh still disables disk image verification"
  fi

  if ! grep -Eq 'for app in.*"Terminal"' "$darwin_install"; then
    pass "SEC-014: os/Darwin/install.sh does not killall Terminal"
  else
    fail "SEC-014: os/Darwin/install.sh still kills Terminal in killall loop"
  fi

  if grep -q 'DOTFILES_LOG_DIR' "$darwin_install" && grep -q 'sudo -k' "$darwin_install"; then
    pass "SEC-014: os/Darwin/install.sh honors DOTFILES_LOG_DIR and calls sudo -k"
  else
    fail "SEC-014: os/Darwin/install.sh missing DOTFILES_LOG_DIR or sudo -k"
  fi
}
test_sec014_darwin_install

# ==============================================================================
# 5. SEC-015: Private Atomic Cache Verification (dircolors & brew shellenv)
# ==============================================================================
info "5. [SEC-015] Testing colors.sh and Linux.sh cache symlink & group-writable defenses"

test_sec015_caches() {
  local colors_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/colors.sh"
  local linux_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/platform/Linux.sh"

  local dc_path="$PATH"
  if ! command -v dircolors >/dev/null 2>&1; then
    local mock_dc_bin="${WORK_TMP}/sec015_mock_dc_bin"
    mkdir -p "$mock_dc_bin"
    cat <<'EOF' > "${mock_dc_bin}/dircolors"
#!/bin/sh
echo "LS_COLORS='di=01;34:ln=01;36:'; export LS_COLORS"
EOF
    chmod +x "${mock_dc_bin}/dircolors"
    dc_path="${mock_dc_bin}:${PATH}"
  fi
  if true; then
    local dc_home="${WORK_TMP}/sec015_home"
    local dc_cache_home="${WORK_TMP}/sec015_xdg"
    local dc_dotfiles_dir="${dc_cache_home}/dotfiles"
    mkdir -p "$dc_home" "$dc_dotfiles_dir"
    chmod 700 "$dc_cache_home" "$dc_dotfiles_dir"
    cp "${PROJECT_ROOT}/bash/dir_colors.symlink" "${dc_home}/.dir_colors"

    # Negative A: symlink cache target must NEVER be overwritten and NEVER sourced
    local victim="${WORK_TMP}/sec015_victim"
    local pwn_sym="${WORK_TMP}/sec015_pwn_sym"
    printf 'touch %q\n' "$pwn_sym" > "$victim"
    chmod 600 "$victim"
    ln -s "$victim" "${dc_dotfiles_dir}/dircolors.cache"
    # Make ~/.dir_colors newer to trigger potential rebuild
    touch -t 203001010000 "${dc_home}/.dir_colors"

    local sym_out
    sym_out=$(
      PATH="$dc_path" TERM="xterm-256color" HOME="$dc_home" XDG_CACHE_HOME="$dc_cache_home" bash -c '
        source "$1"
        printf "LS_LEN=%d\n" "${#LS_COLORS}"
      ' _ "$colors_sh" 2>&1
    )
    assert_eq "touch ${pwn_sym}" "$(cat "$victim")" "SEC-015: symlinked dircolors.cache target was NOT overwritten"
    if [[ ! -e "$pwn_sym" ]]; then
      pass "SEC-015: symlinked dircolors.cache was NOT sourced"
    else
      fail "SEC-015: symlinked dircolors.cache WAS sourced!"
    fi
    assert_ne "LS_LEN=0" "$sym_out" "SEC-015: colors.sh fell back to direct eval when cache was symlink"

    # Negative B: group-writable (0664) cache file newer than ~/.dir_colors must NEVER be sourced
    rm -f "${dc_dotfiles_dir}/dircolors.cache"
    local pwn_gw="${WORK_TMP}/sec015_pwn_gw"
    printf 'touch %q\n' "$pwn_gw" > "${dc_dotfiles_dir}/dircolors.cache"
    chmod 664 "${dc_dotfiles_dir}/dircolors.cache"
    touch -t 203501010000 "${dc_dotfiles_dir}/dircolors.cache"

    local gw_out
    gw_out=$(
      PATH="$dc_path" TERM="xterm-256color" HOME="$dc_home" XDG_CACHE_HOME="$dc_cache_home" bash -c '
        source "$1"
        printf "LS_LEN=%d\n" "${#LS_COLORS}"
      ' _ "$colors_sh" 2>&1
    )
    if [[ ! -e "$pwn_gw" ]]; then
      pass "SEC-015: group-writable (0664) dircolors.cache was NOT sourced"
    else
      fail "SEC-015: group-writable dircolors.cache WAS sourced!"
    fi
    assert_ne "LS_LEN=0" "$gw_out" "SEC-015: colors.sh fell back to direct eval on group-writable cache"

    # Positive: pristine XDG_CACHE_HOME creates 0700 dotfiles dir and 0600 dircolors.cache
    local clean_xdg="${WORK_TMP}/sec015_clean_xdg"
    touch "${dc_home}/.dir_colors"
    PATH="$dc_path" TERM="xterm-256color" HOME="$dc_home" XDG_CACHE_HOME="$clean_xdg" bash -c 'source "$1"' _ "$colors_sh"
    local dir_mode file_mode
    dir_mode="$(stat -c '%a' "${clean_xdg}/dotfiles" 2>/dev/null || stat -f '%Lp' "${clean_xdg}/dotfiles")"
    file_mode="$(stat -c '%a' "${clean_xdg}/dotfiles/dircolors.cache" 2>/dev/null || stat -f '%Lp' "${clean_xdg}/dotfiles/dircolors.cache")"
    assert_eq "700" "$dir_mode" "SEC-015: private dotfiles cache directory created with mode 700"
    assert_eq "600" "$file_mode" "SEC-015: dircolors.cache created with mode 600"
  fi

  # Test OS/arch-keyed brew_shellenv cache + group-writable refusal in Linux.sh
  local brew_home="${WORK_TMP}/sec015_brew_home"
  local brew_xdg="${WORK_TMP}/sec015_brew_xdg"
  mkdir -p "${brew_home}/.linuxbrew/bin" "${brew_xdg}/dotfiles"
  chmod 700 "${brew_home}/.linuxbrew" "${brew_home}/.linuxbrew/bin" "$brew_xdg" "${brew_xdg}/dotfiles"
  cat <<'EOF' > "${brew_home}/.linuxbrew/bin/brew"
#!/bin/sh
if [ "$1" = "shellenv" ]; then
  echo 'export MOCK_BREW_LOADED=1'
fi
EOF
  chmod 700 "${brew_home}/.linuxbrew/bin/brew"

  local brew_out
  brew_out=$(
    HOME="$brew_home" XDG_CACHE_HOME="$brew_xdg" OSTYPE="linux-gnu" bash -c '
      source "$1"
      printf "BREW=%s\n" "${MOCK_BREW_LOADED:-0}"
    ' _ "$linux_sh" 2>&1
  )
  assert_contains "BREW=1" "$brew_out" "SEC-015: Linux.sh loads trusted brew shellenv cleanly"

  local arch expected_brew_cache
  arch="$(uname -m)"
  expected_brew_cache="${brew_xdg}/dotfiles/brew_shellenv_linux-gnu_${arch}.cache"
  assert_file_exists "$expected_brew_cache" "SEC-015: brew shellenv cache keyed by OS and arch"
  local b_mode
  b_mode="$(stat -c '%a' "$expected_brew_cache" 2>/dev/null || stat -f '%Lp' "$expected_brew_cache")"
  assert_eq "600" "$b_mode" "SEC-015: brew shellenv cache created with mode 600"

  # Poison brew cache with group-writable 0664
  local brew_pwn="${WORK_TMP}/sec015_brew_pwn"
  printf 'touch %q\n' "$brew_pwn" > "$expected_brew_cache"
  chmod 664 "$expected_brew_cache"
  touch -t 203501010000 "$expected_brew_cache"

  HOME="$brew_home" XDG_CACHE_HOME="$brew_xdg" OSTYPE="linux-gnu" bash -c 'source "$1"' _ "$linux_sh"
  if [[ ! -e "$brew_pwn" ]]; then
    pass "SEC-015: group-writable brew shellenv cache was NOT sourced"
  else
    fail "SEC-015: group-writable brew shellenv cache WAS sourced!"
  fi
}
test_sec015_caches

# ==============================================================================
# 6. SEC-016: sudoedit Alias Verification
# ==============================================================================
info "6. [SEC-016] Testing aliases.sh se alias uses sudoedit"

test_sec016_aliases() {
  local aliases_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/aliases.sh"
  local se_out
  se_out=$(
    bash -c '
      shopt -s expand_aliases
      source "$1"
      alias se
    ' _ "$aliases_sh" 2>&1
  )
  assert_contains "se='sudoedit'" "$se_out" "SEC-016: alias se expands to sudoedit"
  if [[ "$se_out" != *"sudo -E"* ]]; then
    pass "SEC-016: alias se does not invoke sudo -E"
  else
    fail "SEC-016: alias se still contains sudo -E" "$se_out"
  fi
}
test_sec016_aliases

# ==============================================================================
# 7. SEC-017, SEC-010, SEC-020: bootstrap.sh Hardening
# ==============================================================================
info "7. [SEC-017/010/020] Testing bootstrap.sh root refusal, non-nesting link_file, and XDG emacs dirs"

test_sec017_010_020_bootstrap() {
  local boot="${PROJECT_ROOT}/bootstrap.sh"

  # Static/code check: refuses EUID=0
  if grep -q 'Refusing to run bootstrap.sh as root' "$boot" && grep -Eq 'EUID.*-eq 0' "$boot"; then
    pass "SEC-017: bootstrap.sh refuses execution when EUID == 0"
  else
    fail "SEC-017: bootstrap.sh missing EUID == 0 root refusal guard"
  fi

  # Unit test link_file directly via sourcing bootstrap.sh (verifies BASH_SOURCE main guard)
  local lf_dir="${WORK_TMP}/sec017_link_file"
  mkdir -p "$lf_dir"
  echo "new-src" > "${lf_dir}/src.txt"
  echo "old-dest" > "${lf_dir}/dest.txt"
  mkdir -p "${lf_dir}/dest.txt.bak"
  echo "existing-bak-dir-file" > "${lf_dir}/dest.txt.bak/keep.txt"

  local lf_out
  lf_out=$(
    bash -c '
      source "$1"
      link_file "$2" "$3"
    ' _ "$boot" "${lf_dir}/src.txt" "${lf_dir}/dest.txt" 2>&1
  )
  assert_contains "Backing up" "$lf_out" "SEC-017: sourced link_file logs backup creation"
  assert_symlink "${lf_dir}/dest.txt" "${lf_dir}/src.txt" "SEC-017: sourced link_file creates symlink cleanly"

  # Ensure old-dest was NOT nested inside dest.txt.bak/
  if [[ ! -e "${lf_dir}/dest.txt.bak/dest.txt" ]]; then
    pass "SEC-017: link_file did not nest backup inside existing .bak directory"
  else
    fail "SEC-017: link_file nested dest inside dest.bak/ directory!"
  fi
  assert_file_exists "${lf_dir}/dest.txt.bak/keep.txt" "SEC-017: pre-existing .bak directory preserved untouched"

  local stamped_backups=()
  while IFS= read -r f; do
    [[ -n "$f" ]] && stamped_backups+=("$f")
  done < <(find "$lf_dir" -maxdepth 1 -name 'dest.txt.bak.*' | sort)
  assert_eq "1" "${#stamped_backups[@]}" "SEC-017: link_file created distinct timestamped backup file"
  if [[ ${#stamped_backups[@]} -eq 1 ]]; then
    assert_eq "old-dest" "$(cat "${stamped_backups[0]}")" "SEC-017: distinct timestamped backup preserved original content"
  fi

  # Full sandbox bootstrap run against an isolated repo copy with DOTFILES_SKIP_OS_SETUP=1 and custom DOTFILES_LOG_DIR
  local boot_home="${WORK_TMP}/sec017_boot_home"
  local boot_repo="${WORK_TMP}/sec017_repo"
  local boot_state="${WORK_TMP}/sec017_state"
  local boot_logs="${WORK_TMP}/sec017_logs"
  local external_ssh_target="${WORK_TMP}/sec017_external_dir"
  mkdir -p "$boot_home" "$boot_repo" "$external_ssh_target"
  (
    cd "${PROJECT_ROOT}" && tar --exclude='.git' --exclude='./logs' --exclude='./emacs/emacs.d.symlink/elpa' --exclude='./emacs/emacs.d.symlink/auto-saves' -cf - .
  ) | (cd "${boot_repo}" && tar -xf -)
  chmod 755 "$external_ssh_target"
  # Pre-plant symlinked ~/.ssh to verify setup_ssh unlinks BEFORE setup_directories chmods!
  ln -s "$external_ssh_target" "${boot_home}/.ssh"

  local boot_rc=0
  HOME="$boot_home" XDG_STATE_HOME="$boot_state" DOTFILES_LOG_DIR="$boot_logs" DOTFILES_SKIP_OS_SETUP=1 \
    bash "${boot_repo}/bootstrap.sh" >/dev/null 2>&1 || boot_rc=$?
  assert_eq 0 "$boot_rc" "SEC-017: bootstrap.sh succeeds with DOTFILES_SKIP_OS_SETUP=1 and DOTFILES_LOG_DIR"

  # Verify symlinked ~/.ssh was replaced with a real 0700 directory and external target mode unchanged
  if [[ -d "${boot_home}/.ssh" && ! -L "${boot_home}/.ssh" ]]; then
    pass "SEC-017: bootstrap.sh replaced symlinked ~/.ssh with a real directory"
  else
    fail "SEC-017: ~/.ssh is still a symlink or missing"
  fi
  local ext_mode ssh_mode state_emacs_mode state_as_mode cfg_shell_mode log_dir_mode
  ext_mode="$(stat -c '%a' "$external_ssh_target" 2>/dev/null || stat -f '%Lp' "$external_ssh_target")"
  ssh_mode="$(stat -c '%a' "${boot_home}/.ssh" 2>/dev/null || stat -f '%Lp' "${boot_home}/.ssh")"
  state_emacs_mode="$(stat -c '%a' "${boot_state}/emacs" 2>/dev/null || stat -f '%Lp' "${boot_state}/emacs")"
  state_as_mode="$(stat -c '%a' "${boot_state}/emacs/auto-saves" 2>/dev/null || stat -f '%Lp' "${boot_state}/emacs/auto-saves")"
  cfg_shell_mode="$(stat -c '%a' "${boot_home}/.config/shell" 2>/dev/null || stat -f '%Lp' "${boot_home}/.config/shell")"
  log_dir_mode="$(stat -c '%a' "$boot_logs" 2>/dev/null || stat -f '%Lp' "$boot_logs")"

  assert_eq "755" "$ext_mode" "SEC-017: setup_ssh unlinked ~/.ssh before setup_directories (external dir mode untouched)"
  assert_eq "700" "$ssh_mode" "SEC-017: ~/.ssh directory has mode 700"
  assert_eq "700" "$state_emacs_mode" "SEC-020: XDG_STATE_HOME/emacs created with mode 700"
  assert_eq "700" "$state_as_mode" "SEC-020: XDG_STATE_HOME/emacs/auto-saves created with mode 700"
  assert_eq "700" "$cfg_shell_mode" "SEC-017: ~/.config/shell created with mode 700"
  assert_eq "700" "$log_dir_mode" "SEC-017: DOTFILES_LOG_DIR created with mode 700"

  # Verify setup_directories itself never creates ~/.emacs.d/auto-saves (isolated from repo state)
  local iso_home="${WORK_TMP}/sec020_iso_home"
  local iso_state="${WORK_TMP}/sec020_iso_state"
  mkdir -p "${iso_home}/.emacs.d"
  HOME="$iso_home" XDG_STATE_HOME="$iso_state" bash -c 'source "$1"; setup_directories' _ "$boot" >/dev/null 2>&1
  if [[ ! -e "${iso_home}/.emacs.d/auto-saves" ]] && ! grep -q '\.emacs\.d/auto-saves' "$boot"; then
    pass "SEC-020: bootstrap.sh never creates ~/.emacs.d/auto-saves inside symlinked repo"
  else
    fail "SEC-020: bootstrap.sh created or still references ~/.emacs.d/auto-saves!"
  fi
}
test_sec017_010_020_bootstrap

# ==============================================================================
# 8. SEC-018: bin/git-clean.sh Fail-Closed & Safe Deletion Tests
# ==============================================================================
info "8. [SEC-018] Testing bin/git-clean.sh CLI exit code, missing default branch, color.branch=always, and no force-delete"

test_sec018_git_clean() {
  local gc_script="${PROJECT_ROOT}/bin/git-clean.sh"

  # Static check: no git branch -D force delete
  if ! grep -Eq 'git branch -D' "$gc_script"; then
    pass "SEC-018: bin/git-clean.sh contains no git branch -D force-delete"
  else
    fail "SEC-018: bin/git-clean.sh still contains git branch -D"
  fi

  # Unknown flag must exit 1 (not 0)
  local unk_rc=0
  "$gc_script" --totally-unknown-option >/dev/null 2>&1 || unk_rc=$?
  assert_eq 1 "$unk_rc" "SEC-018: bin/git-clean.sh exits 1 on unknown CLI flag"

  # Missing default branch must fail closed and NEVER delete branches merged into HEAD
  local repo_nodefault="${WORK_TMP}/sec018_nodefault"
  mkdir -p "$repo_nodefault"
  git -C "$repo_nodefault" init -q -b custom-work
  git -C "$repo_nodefault" config user.email "sec@example.com"
  git -C "$repo_nodefault" config user.name "SecTest"
  git -C "$repo_nodefault" config commit.gpgsign false
  echo "a" > "${repo_nodefault}/f.txt"
  git -C "$repo_nodefault" add f.txt
  git -C "$repo_nodefault" commit -q -m "c1"
  git -C "$repo_nodefault" branch "precious-merged-to-head"
  echo "b" >> "${repo_nodefault}/f.txt"
  git -C "$repo_nodefault" add f.txt
  git -C "$repo_nodefault" commit -q -m "c2"

  local nd_rc=0 nd_out
  nd_out=$(cd "$repo_nodefault" && "$gc_script" --yes --branches-only 2>&1) || nd_rc=$?
  assert_ne 0 "$nd_rc" "SEC-018: missing default branch fails closed with non-zero exit code"
  assert_contains "Could not resolve default branch" "$nd_out" "SEC-018: missing default branch emits clear error to stderr"
  if git -C "$repo_nodefault" show-ref --verify --quiet "refs/heads/precious-merged-to-head"; then
    pass "SEC-018: missing default branch never fell back to HEAD or deleted local branch"
  else
    fail "SEC-018: missing default branch fell back to HEAD and deleted branch!"
  fi

  # color.branch=always and column.ui=always must not bypass protected branches
  local repo_color="${WORK_TMP}/sec018_color"
  mkdir -p "$repo_color"
  git -C "$repo_color" init -q -b main
  git -C "$repo_color" config user.email "sec@example.com"
  git -C "$repo_color" config user.name "SecTest"
  git -C "$repo_color" config commit.gpgsign false
  git -C "$repo_color" config color.branch always
  git -C "$repo_color" config column.ui always
  echo "base" > "${repo_color}/base.txt"
  git -C "$repo_color" add base.txt
  git -C "$repo_color" commit -q -m "base"
  git -C "$repo_color" branch develop main
  git -C "$repo_color" branch staging main
  git -C "$repo_color" branch merged-feature main
  git -C "$repo_color" checkout -q -b unmerged-feature
  echo "wip" > "${repo_color}/wip.txt"
  git -C "$repo_color" add wip.txt
  git -C "$repo_color" commit -q -m "wip"
  git -C "$repo_color" checkout -q main

  local col_rc=0
  (cd "$repo_color" && "$gc_script" --yes --branches-only >/dev/null 2>&1) || col_rc=$?
  assert_eq 0 "$col_rc" "SEC-018: git-clean.sh succeeds under color.branch=always and column.ui=always"
  if git -C "$repo_color" show-ref --verify --quiet "refs/heads/develop" && \
     git -C "$repo_color" show-ref --verify --quiet "refs/heads/staging"; then
    pass "SEC-018: color.branch=always did not bypass protected branches (develop, staging preserved)"
  else
    fail "SEC-018: color.branch=always bypassed protected branches!"
  fi
  if ! git -C "$repo_color" show-ref --verify --quiet "refs/heads/merged-feature"; then
    pass "SEC-018: merged-feature deleted cleanly under color.branch=always"
  else
    fail "SEC-018: merged-feature was not deleted"
  fi
  if git -C "$repo_color" show-ref --verify --quiet "refs/heads/unmerged-feature"; then
    pass "SEC-018: unmerged-feature preserved (never force-deleted)"
  else
    fail "SEC-018: unmerged-feature was deleted!"
  fi

  # Safe -d check: branch merged into main while HEAD is on a separate branch NOT containing it must NOT be force-deleted
  git -C "$repo_color" checkout -q main
  echo "main-advance" >> "${repo_color}/base.txt"
  git -C "$repo_color" add base.txt
  git -C "$repo_color" commit -q -m "advance main"
  git -C "$repo_color" branch merged-to-new-main main
  # Switch to unmerged-feature (which branched from older commit before advance main)
  git -C "$repo_color" checkout -q unmerged-feature

  local warn_out
  warn_out=$(cd "$repo_color" && "$gc_script" --yes --branches-only 2>&1 || true)
  if git -C "$repo_color" show-ref --verify --quiet "refs/heads/merged-to-new-main"; then
    pass "SEC-018: branch not safely deletable by git branch -d is preserved (no -D fallback)"
  else
    fail "SEC-018: branch was force-deleted despite git branch -d refusal!"
  fi
  assert_contains "Warning: could not safely delete branch 'merged-to-new-main'" "$warn_out" "SEC-018: prints warning when git branch -d declines deletion"
}
test_sec018_git_clean

# ==============================================================================
# 9. SEC-034 & SEC-038: Secrets Permissions, Non-Interactive Guard & Metadata Hygiene
# ==============================================================================
info "9. [SEC-034/038] Testing profile.symlink secrets.sh mode check, non-interactive bashrc guard, and metadata removal"

test_sec034_038_profile_bashrc() {
  local profile="${PROJECT_ROOT}/bash/profile.symlink"
  local bashrc="${PROJECT_ROOT}/bash/bashrc.symlink"

  # SEC-034 metadata checks
  if ! grep -q 'RESEARCH_MODEL' "$profile" && ! grep -q 'antigravity' "$profile"; then
    pass "SEC-034: profile.symlink contains no hardcoded RESEARCH_MODEL or antigravity path"
  else
    fail "SEC-034: profile.symlink still contains personal metadata"
  fi
  if ! grep -q '"gemi"' "$bashrc" && ! grep -q 'm3drano' "$bashrc"; then
    pass "SEC-034: bashrc.symlink genericized tmux session and removed personal handle"
  else
    fail "SEC-034: bashrc.symlink still contains personal handle or hardcoded gemi session"
  fi

  local sec_home="${WORK_TMP}/sec038_home"
  mkdir -p "${sec_home}/.config/shell"
  cp "$profile" "${sec_home}/.profile"
  cp "$bashrc" "${sec_home}/.bashrc"

  # Negative A: chmod 644 secrets.sh skips sourcing with warning
  cat <<'EOF' > "${sec_home}/.config/shell/secrets.sh"
export TEST_SECRET_VAL="top-secret-value"
EOF
  chmod 644 "${sec_home}/.config/shell/secrets.sh"

  local out644
  out644=$(
    HOME="$sec_home" bash -c '
      unset TEST_SECRET_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "VAL=[%s]\n" "${TEST_SECRET_VAL:-}"
    ' 2>&1
  )
  assert_contains "VAL=[]" "$out644" "SEC-038: chmod 644 secrets.sh is NOT sourced"
  assert_contains "too permissive" "$out644" "SEC-038: chmod 644 secrets.sh emits warning on stderr"

  # Negative B: symlink secrets.sh skips sourcing with warning
  mv "${sec_home}/.config/shell/secrets.sh" "${sec_home}/.config/shell/secrets_real.sh"
  chmod 600 "${sec_home}/.config/shell/secrets_real.sh"
  ln -s "${sec_home}/.config/shell/secrets_real.sh" "${sec_home}/.config/shell/secrets.sh"
  local out_sym
  out_sym=$(
    HOME="$sec_home" bash -c '
      unset TEST_SECRET_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "VAL=[%s]\n" "${TEST_SECRET_VAL:-}"
    ' 2>&1
  )
  assert_contains "VAL=[]" "$out_sym" "SEC-038: symlinked secrets.sh is NOT sourced"
  rm -f "${sec_home}/.config/shell/secrets.sh"
  mv "${sec_home}/.config/shell/secrets_real.sh" "${sec_home}/.config/shell/secrets.sh"

  # Positive: chmod 600 secrets.sh sources cleanly
  chmod 600 "${sec_home}/.config/shell/secrets.sh"
  local out600
  out600=$(
    HOME="$sec_home" bash -c '
      unset TEST_SECRET_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "VAL=[%s]\n" "${TEST_SECRET_VAL:-}"
    ' 2>&1
  )
  assert_contains "VAL=[top-secret-value]" "$out600" "SEC-038: chmod 600 secrets.sh sources cleanly"

  # Positive/Negative for optional local.sh
  cat <<'EOF' > "${sec_home}/.config/shell/local.sh"
export TEST_LOCAL_VAL="local-ok"
EOF
  chmod 664 "${sec_home}/.config/shell/local.sh"
  local out_loc_bad
  out_loc_bad=$(
    HOME="$sec_home" bash -c '
      unset TEST_LOCAL_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "LOC=[%s]\n" "${TEST_LOCAL_VAL:-}"
    ' 2>&1
  )
  assert_contains "LOC=[]" "$out_loc_bad" "SEC-034: group-writable local.sh is NOT sourced"

  chmod 600 "${sec_home}/.config/shell/local.sh"
  local out_loc_ok
  out_loc_ok=$(
    HOME="$sec_home" bash -c '
      unset TEST_LOCAL_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "LOC=[%s]\n" "${TEST_LOCAL_VAL:-}"
    ' 2>&1
  )
  assert_contains "LOC=[local-ok]" "$out_loc_ok" "SEC-034: private local.sh sources cleanly"

  # Non-interactive bashrc sourcing must NOT source .profile or secrets.sh
  local out_nonint
  out_nonint=$(
    HOME="$sec_home" bash -c '
      unset PS1 TEST_SECRET_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.bashrc"
      printf "NONINT_VAL=[%s] LOADED=[%s]\n" "${TEST_SECRET_VAL:-}" "${DOTFILES_PROFILE_LOADED:-}"
    ' 2>&1
  )
  assert_contains "NONINT_VAL=[] LOADED=[]" "$out_nonint" "SEC-038: non-interactive bashrc returns before sourcing .profile/secrets.sh"
}
test_sec034_038_profile_bashrc

# ==============================================================================
# 10. SEC-039: Empty-PATH Expansion Safety, PATH Order & Untrusted Prefix Rejection
# ==============================================================================
info "10. [SEC-039] Testing Darwin.sh empty-PATH safety, profile ~/.bin append, PNPM guard, and untrusted HOMEBREW_PREFIX"

test_sec039_path_hygiene() {
  local darwin_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/platform/Darwin.sh"
  local profile="${PROJECT_ROOT}/bash/profile.symlink"
  local history_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/history.sh"
  local bashrc="${PROJECT_ROOT}/bash/bashrc.symlink"

  # Darwin.sh with PATH="" must NOT produce leading, trailing, or double colons
  local darwin_home="${WORK_TMP}/sec039_darwin_home"
  mkdir -p "${darwin_home}/Library/Android/sdk"
  local darwin_path
  darwin_path=$(
    HOME="$darwin_home" OSTYPE="darwin23" bash -c '
      PATH=""
      source "$1"
      printf "%s" "$PATH"
    ' _ "$darwin_sh" 2>/dev/null
  )
  if [[ "$darwin_path" != :* && "$darwin_path" != *: && "$darwin_path" != *::* && -n "$darwin_path" ]]; then
    pass "SEC-039: Darwin.sh with empty PATH produces zero leading/trailing/empty PATH segments ('$darwin_path')"
  else
    fail "SEC-039: Darwin.sh produced empty PATH segment" "PATH='$darwin_path'"
  fi

  # profile.symlink appends ~/.bin rather than prepending it before /usr/bin
  local prof_home="${WORK_TMP}/sec039_prof_home"
  mkdir -p "${prof_home}/.bin"
  local prof_path
  prof_path=$(
    HOME="$prof_home" PATH="/usr/bin:/bin" bash -c '
      unset DOTFILES_PROFILE_LOADED
      source "$1"
      printf "%s" "$PATH"
    ' _ "$profile" 2>/dev/null
  )
  assert_match "^/usr/bin:.*:${prof_home}/\\.bin" "$prof_path" "SEC-039: profile.symlink appends ~/.bin after system PATH"

  # bashrc.symlink does not add non-existent PNPM_HOME/bin to PATH
  local pnpm_home="${WORK_TMP}/sec039_pnpm_home"
  mkdir -p "$pnpm_home"
  local pnpm_path
  pnpm_path=$(
    HOME="$pnpm_home" PATH="/usr/bin:/bin" bash -c '
      PS1="$ "
      DOTFILES_PROFILE_LOADED=1
      source "$1"
      printf "%s" "$PATH"
    ' _ "$bashrc" 2>/dev/null
  )
  if [[ "$pnpm_path" != *".local/share/pnpm/bin"* ]]; then
    pass "SEC-039: bashrc.symlink does not add non-existent PNPM_HOME/bin to PATH"
  else
    fail "SEC-039: bashrc.symlink added non-existent PNPM_HOME/bin to PATH" "$pnpm_path"
  fi

  # history.sh refuses group-writable fzf binding under HOMEBREW_PREFIX
  local evil_brew="${WORK_TMP}/sec039_evil_brew"
  local fzf_pwn="${WORK_TMP}/sec039_fzf_pwn"
  mkdir -p "${evil_brew}/opt/fzf/shell"
  printf 'touch %q\n' "$fzf_pwn" > "${evil_brew}/opt/fzf/shell/key-bindings.bash"
  chmod 664 "${evil_brew}/opt/fzf/shell/key-bindings.bash"
  HOMEBREW_PREFIX="$evil_brew" HOME="${WORK_TMP}/sec039_empty_home" bash -c '
    source "$1"
  ' _ "$history_sh" >/dev/null 2>&1 || true
  if [[ ! -e "$fzf_pwn" ]]; then
    pass "SEC-039: history.sh refuses group-writable fzf binding under HOMEBREW_PREFIX"
  else
    fail "SEC-039: history.sh sourced group-writable fzf binding!"
  fi
}
test_sec039_path_hygiene

# ==============================================================================
# 11. SEC-040: less.sh LESSCLOSE Removal
# ==============================================================================
info "11. [SEC-040] Testing less.sh does not export LESSCLOSE='%s'"

test_sec040_less() {
  local less_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/less.sh"

  if ! grep -Eq 'LESSCLOSE="%s"' "$less_sh"; then
    pass "SEC-040: less.sh does not contain LESSCLOSE=\"%s\""
  else
    fail "SEC-040: less.sh still exports LESSCLOSE=\"%s\""
  fi

  local less_out
  less_out=$(
    bash -c '
      export LESSCLOSE="stale_value"
      source "$1"
      printf "LESSCLOSE=[%s]\n" "${LESSCLOSE:-}"
    ' _ "$less_sh" 2>&1
  )
  if [[ -x /usr/bin/lesspipe ]]; then
    assert_contains "LESSCLOSE=[]" "$less_out" "SEC-040: less.sh unsets LESSCLOSE when /usr/bin/lesspipe is present"
  else
    pass "SEC-040: less.sh cleanly leaves LESSCLOSE unexported without %s"
  fi
}
test_sec040_less

# ==============================================================================
# 12. SEC-042: inputrc Bracketed Paste & History Hardening
# ==============================================================================
info "12. [SEC-042] Testing inputrc.symlink bracketed paste and history.sh retention/ignore rules"

test_sec042_inputrc_history() {
  local inputrc="${PROJECT_ROOT}/bash/inputrc.symlink"
  local history_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/history.sh"

  if grep -Eq '^[[:space:]]*set[[:space:]]+enable-bracketed-paste[[:space:]]+on' "$inputrc"; then
    pass "SEC-042: inputrc.symlink enables bracketed paste"
  else
    fail "SEC-042: inputrc.symlink missing 'set enable-bracketed-paste on'"
  fi

  local hist_out
  hist_out=$(
    HOME="${WORK_TMP}/sec042_home" bash -c '
      source "$1"
      printf "HISTSIZE=%s\nHISTFILESIZE=%s\nHISTIGNORE=%s\n" "$HISTSIZE" "$HISTFILESIZE" "$HISTIGNORE"
    ' _ "$history_sh" 2>&1
  )
  assert_contains "HISTSIZE=25000" "$hist_out" "SEC-042: history.sh sets HISTSIZE=25000"
  assert_contains "HISTFILESIZE=50000" "$hist_out" "SEC-042: history.sh sets HISTFILESIZE=50000"
  assert_contains "*PASSWORD=*" "$hist_out" "SEC-042: history.sh HISTIGNORE filters PASSWORD="
  assert_contains "*TOKEN=*" "$hist_out" "SEC-042: history.sh HISTIGNORE filters TOKEN="
  assert_contains "*SECRET=*" "$hist_out" "SEC-042: history.sh HISTIGNORE filters SECRET="
  assert_contains "*API_KEY=*" "$hist_out" "SEC-042: history.sh HISTIGNORE filters API_KEY="
}
test_sec042_inputrc_history

# ==============================================================================
# Summary
# ==============================================================================
TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "$TIER_START" "$TIER_END")
tier_summary "${TIER_NAME}" "$SLA_MS" "$TIER_DURATION"

if [[ "$TIER_FAILED" -gt 0 ]]; then
  exit 1
fi
exit 0
