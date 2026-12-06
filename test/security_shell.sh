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
  local pos_out pos_rc=0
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
    ' _ "$git_prompt_lib" "$prompt_sh" "$repo" 2>&1
  ) || pos_rc=$?
  assert_exit_code 0 "$pos_rc" "SEC-001: normal branch git-prompt invocation exits 0"
  assert_contains "STR=[(Git:main) ]" "$pos_out" "SEC-001: normal branch 'main' renders '(Git:main) '"

  # Negative test A: malicious .git/rebase-merge/msgnum under promptvars ON and OFF
  mkdir -p "${repo}/.git/rebase-merge"
  printf 'refs/heads/main\n' > "${repo}/.git/rebase-merge/head-name"
  printf '$(touch %s)\n' "$sentinel_rebase" > "${repo}/.git/rebase-merge/msgnum"
  printf '1\n' > "${repo}/.git/rebase-merge/end"
  printf '1\n' > "${repo}/.git/rebase-merge/interactive"

  local mode mode_rc
  for mode in "-s" "-u"; do
    mode_rc=0
    bash -c '
      shopt "$1" promptvars
      source "$2"
      source "$3"
      cd "$4"
      _update_git_prompt
      if [[ "${BASH_VERSINFO[0]}" -ge 5 || ( "${BASH_VERSINFO[0]}" -eq 4 && "${BASH_VERSINFO[1]}" -ge 4 ) ]]; then
        _expanded="${PS1@P}"
      fi
    ' _ "$mode" "$git_prompt_lib" "$prompt_sh" "$repo" >/dev/null 2>&1 || mode_rc=$?
    assert_exit_code 0 "$mode_rc" "SEC-001: malicious msgnum prompt evaluation exits 0 (promptvars ${mode})"
  done

  assert_not_exists "$sentinel_rebase" "SEC-001: malicious .git/rebase-merge/msgnum created zero sentinel files (promptvars ON & OFF)"
  rm -rf "${repo}/.git/rebase-merge"

  # Negative test B: malicious branch name containing $(touch ...)
  local evil_branch_cmd="evil-\$(touch\${IFS}${sentinel_branch})"
  git -C "$repo" checkout -q -b "$evil_branch_cmd"
  for mode in "-s" "-u"; do
    mode_rc=0
    bash -c '
      shopt "$1" promptvars
      source "$2"
      source "$3"
      cd "$4"
      _update_git_prompt
      if [[ "${BASH_VERSINFO[0]}" -ge 5 || ( "${BASH_VERSINFO[0]}" -eq 4 && "${BASH_VERSINFO[1]}" -ge 4 ) ]]; then
        _expanded="${PS1@P}"
      fi
    ' _ "$mode" "$git_prompt_lib" "$prompt_sh" "$repo" >/dev/null 2>&1 || mode_rc=$?
    assert_exit_code 0 "$mode_rc" "SEC-001: malicious branch prompt evaluation exits 0 (promptvars ${mode})"
  done

  assert_not_exists "$sentinel_branch" "SEC-001: malicious branch name with command substitution created zero sentinel files (promptvars ON & OFF)"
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
  assert_not_exists "$sentinel_hit" "SEC-007: pythonrc.symlink never imported hostile CWD modules (readline/rlcompleter/os/atexit)"

  assert_file_mode "${py_home}/.python_history" "600" "SEC-042: ~/.python_history tightened and enforced to mode 600"

  # Test fresh ~/.python_history creation (when absent) creates 0600
  rm -f "${py_home}/.python_history"
  local pyrc_fresh_rc=0
  (
    cd "$hostile_cwd"
    HOME="$py_home" PYTHONDONTWRITEBYTECODE=1 env -u PYTHONSAFEPATH python3 -c '
import sys
with open(sys.argv[1], "r") as f:
    exec(compile(f.read(), sys.argv[1], "exec"), {"__name__": "__main__"})
' "$pyrc" >/dev/null 2>&1
  ) || pyrc_fresh_rc=$?
  assert_exit_code 0 "$pyrc_fresh_rc" "SEC-042: pythonrc.symlink fresh history initialization exits 0"
  assert_file_mode "${py_home}/.python_history" "600" "SEC-042: newly created ~/.python_history has mode 600"

  # Real interactive Python session (PTY + PYTHONSTARTUP) verifying atexit writes ~/.python_history with mode 0600
  local int_home="${WORK_TMP}/py_int_home"
  make_sandbox_home "$int_home"
  local int_rc=0
  HOME="$int_home" PYTHONSTARTUP="$pyrc" PYTHONDONTWRITEBYTECODE=1 PYTHON_BASIC_REPL=1 env -u PYTHONSAFEPATH python3 -c '
import os, pty, select, subprocess, time
master, slave = pty.openpty()
proc = subprocess.Popen(
    ["python3", "-i", "-q"],
    stdin=slave, stdout=slave, stderr=slave,
    close_fds=True, start_new_session=True,
)
os.close(slave)
def read_until_prompt(expected_count, deadline):
    buf = bytearray()
    while time.time() < deadline and buf.count(b">>>") < expected_count:
        r, _, _ = select.select([master], [], [], 0.1)
        if r:
            try:
                chunk = os.read(master, 4096)
                if not chunk:
                    break
                buf.extend(chunk)
            except OSError:
                break
    return buf
deadline = time.time() + 5
read_until_prompt(1, deadline)
os.write(master, b"_sec_hist_probe_1337=1337\n")
read_until_prompt(1, deadline)
os.write(master, b"exit()\n")
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        try:
            if not os.read(master, 4096):
                break
        except OSError:
            break
    elif proc.poll() is not None:
        break
rc = proc.wait(timeout=5)
os.close(master)
raise SystemExit(rc)
' >/dev/null 2>&1 || int_rc=$?
  assert_exit_code 0 "$int_rc" "SEC-042: interactive python3 -i PTY session with PYTHONSTARTUP exits 0"
  assert_file_exists "${int_home}/.python_history" "SEC-042: interactive atexit writes ~/.python_history"
  assert_file_mode "${int_home}/.python_history" "600" "SEC-042: interactive atexit ~/.python_history has strict mode 600"
  if [[ -f "${int_home}/.python_history" ]]; then
    # Use space-free identifier so macOS BSD libedit (\040 space escaping) matches identically to GNU readline
    assert_contains "_sec_hist_probe_1337" "$(cat "${int_home}/.python_history")" "SEC-042: interactive atexit persisted command to ~/.python_history"
  fi

  # Symlinked ~/.python_history refusal: pre-create ~/.python_history -> decoy_file and verify decoy is untouched
  local sym_hist_home="${WORK_TMP}/py_sym_hist_home"
  local decoy_hist="${WORK_TMP}/py_hist_decoy"
  make_sandbox_home "$sym_hist_home"
  printf 'DECOY_INTACT\n' > "$decoy_hist"
  chmod 644 "$decoy_hist"
  ln -s "$decoy_hist" "${sym_hist_home}/.python_history"

  local sym_hist_rc=0
  HOME="$sym_hist_home" PYTHONSTARTUP="$pyrc" PYTHONDONTWRITEBYTECODE=1 PYTHON_BASIC_REPL=1 env -u PYTHONSAFEPATH python3 -c '
import os, pty, select, subprocess, time
master, slave = pty.openpty()
proc = subprocess.Popen(
    ["python3", "-i", "-q"],
    stdin=slave, stdout=slave, stderr=slave,
    close_fds=True, start_new_session=True,
)
os.close(slave)
buf = bytearray()
deadline = time.time() + 5
while time.time() < deadline and b">>>" not in buf:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        buf.extend(os.read(master, 4096))
os.write(master, b"_symlink_hist_probe = 999\nexit()\n")
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        try:
            if not os.read(master, 4096):
                break
        except OSError:
            break
    elif proc.poll() is not None:
        break
rc = proc.wait(timeout=5)
os.close(master)
raise SystemExit(rc)
' >/dev/null 2>&1 || sym_hist_rc=$?
  assert_exit_code 0 "$sym_hist_rc" "SEC-042: interactive python3 -i exits cleanly when ~/.python_history is a symlink"
  assert_symlink "${sym_hist_home}/.python_history" "$decoy_hist" "SEC-042: symlinked ~/.python_history was not replaced"
  assert_eq "DECOY_INTACT" "$(cat "$decoy_hist")" "SEC-042: symlinked ~/.python_history refusal kept decoy content untouched"
  assert_not_contains "_symlink_hist_probe" "$(cat "$decoy_hist")" "SEC-042: symlinked ~/.python_history did not append REPL history to decoy"
  assert_file_mode "$decoy_hist" "644" "SEC-042: symlinked ~/.python_history refusal did not chmod decoy target"

  # Real CWD-symlink sys.path sanitization: CWD is a symlink pointing to hostile dir, and sys.path has "", ".", relative, sym_cwd, real_cwd
  local real_sym_cwd="${WORK_TMP}/py_real_sym_cwd"
  local sym_cwd="${WORK_TMP}/py_link_cwd"
  local sym_sentinel="${WORK_TMP}/py_sym_cwd_sentinel"
  local sym_home="${WORK_TMP}/py_sym_cwd_home"
  mkdir -p "${real_sym_cwd}/sub" "$sym_home"
  ln -s "$real_sym_cwd" "$sym_cwd"
  for mod in readline rlcompleter atexit; do
    cat <<EOF > "${real_sym_cwd}/${mod}.py"
with open("${sym_sentinel}", "a") as _f:
    _f.write("${mod}\\n")
raise RuntimeError("hostile ${mod}.py imported via symlinked CWD!")
EOF
  done

  local sym_cwd_out sym_cwd_rc=0
  sym_cwd_out=$(
    HOME="$sym_home" PYTHONDONTWRITEBYTECODE=1 env -u PYTHONSAFEPATH python3 -c '
import os, sys
pyrc, sym_cwd, real_cwd = sys.argv[1], sys.argv[2], sys.argv[3]
stdlib_dir = os.path.dirname(os.__file__)
os.chdir(sym_cwd)
sys.path.insert(0, "")
sys.path.insert(0, ".")
sys.path.insert(0, "sub/..")
sys.path.insert(0, sym_cwd)
sys.path.insert(0, real_cwd)
orig = list(sys.path)
with open(pyrc, "r") as f:
    exec(compile(f.read(), pyrc, "exec"), {"__name__": "__main__"})
import readline, rlcompleter, atexit
assert sys.path == orig, "sys.path not restored"
assert stdlib_dir in sys.path, "stdlib path stripped from sys.path"
for mod in (readline, rlcompleter, atexit):
    if mod.__name__ in sys.builtin_module_names:
        continue
    mfile = getattr(mod, "__file__", "")
    assert os.path.realpath(mfile).startswith(os.path.realpath(stdlib_dir)), f"unexpected origin for {mod}: {mfile}"
print("SYM_CWD_OK")
' "$pyrc" "$sym_cwd" "$real_sym_cwd" 2>&1
  ) || sym_cwd_rc=$?
  assert_exit_code 0 "$sym_cwd_rc" "SEC-007: pythonrc.symlink succeeds from symlinked CWD with CWD/symlink/relative entries in sys.path"
  assert_contains "SYM_CWD_OK" "$sym_cwd_out" "SEC-007: pythonrc.symlink strips CWD/symlink entries while preserving stdlib paths"
  assert_not_exists "$sym_sentinel" "SEC-007: pythonrc.symlink never imported hostile modules from symlinked CWD"

  # Test pdbrc.symlink in hostile CWD with non-TTY stdin (< /dev/null)
  cp "$pdbrc" "${py_home}/.pdbrc"
  cat <<'EOF' > "${WORK_TMP}/sample_target.py"
x = 1
EOF
  local pdb_out pdb_rc=0
  pdb_out=$(
    cd "$hostile_cwd"
    HOME="$py_home" PYTHONDONTWRITEBYTECODE=1 env -u PYTHONSAFEPATH python3 -m pdb "${WORK_TMP}/sample_target.py" < /dev/null 2>&1
  ) || pdb_rc=$?

  assert_eq 0 "$pdb_rc" "SEC-028: pdbrc.symlink exits 0 with < /dev/null"
  assert_not_contains "termios.error" "$pdb_out" "SEC-028: pdbrc.symlink runs cleanly with < /dev/null without termios.error"
  assert_not_contains "Traceback" "$pdb_out" "SEC-028: pdbrc.symlink runs cleanly with < /dev/null without traceback"
  assert_not_exists "$sentinel_hit" "SEC-007/028: pdbrc.symlink never imported hostile CWD rlcompleter.py/termios.py on startup"

  # Also test invoking opt-in fixecho alias inside pdb on non-TTY stdin in hostile CWD
  local pdb_fix_out pdb_fix_rc=0
  pdb_fix_out=$(
    cd "$hostile_cwd"
    HOME="$py_home" PYTHONDONTWRITEBYTECODE=1 env -u PYTHONSAFEPATH python3 -m pdb "${WORK_TMP}/sample_target.py" <<< $'fixecho\nquit\n' 2>&1
  ) || pdb_fix_rc=$?
  assert_exit_code 0 "$pdb_fix_rc" "SEC-028: opt-in pdbrc fixecho exits 0 on non-TTY stdin"
  assert_not_contains "termios.error" "$pdb_fix_out" "SEC-028: opt-in pdbrc fixecho is TTY-guarded without termios.error"
  assert_not_contains "hostile" "$pdb_fix_out" "SEC-028: opt-in pdbrc fixecho does not trigger hostile imports"
  assert_not_exists "$sentinel_hit" "SEC-007/028: opt-in pdbrc fixecho never imports hostile CWD modules"

  # Real PTY behavioral test for python/pdbrc.symlink:
  # 1) Startup does NOT mutate ECHO when ECHO is disabled on the PTY slave fd
  # 2) Invoking fixecho via real pdb on the PTY ACTUALLY restores termios.ECHO while sanitizing CWD from sys.path
  local pty_pdb_out pty_pdb_rc=0
  pty_pdb_out=$(
    HOME="$py_home" PYTHONDONTWRITEBYTECODE=1 PYTHONSAFEPATH=1 PYTHON_BASIC_REPL=1 NO_COLOR=1 python3 -c '
import os, pty, select, subprocess, sys, termios, time

hostile_cwd, target = sys.argv[1], sys.argv[2]
child_env = os.environ.copy()
child_env.pop("PYTHONSAFEPATH", None)

def drain_until(master, needle, deadline):
    buf = bytearray()
    while time.time() < deadline:
        r, _, _ = select.select([master], [], [], 0.05)
        if r:
            try:
                chunk = os.read(master, 4096)
                if not chunk:
                    break
                buf.extend(chunk)
                if needle and needle in buf:
                    break
            except OSError:
                break
        elif not needle:
            break
    return buf

def run_pdb_pty(commands):
    master, slave = pty.openpty()
    # Disable ECHO inside child AFTER pdb.Pdb().__init__() (so macOS BSD libedit
    # rl_initialize() cannot re-enable ECHO before .pdbrc executes) and BEFORE
    # p.run() executes ~/.pdbrc rcLines. Strip CWD from initial sys.path before
    # pdb.__init__ (matching python3 -m pdb target when target is outside CWD);
    # the fixecho case explicitly re-injects "." and CWD before running fixecho.
    child_code = (
        "import sys; "
        "sys.path = [x for x in sys.path if x not in (\"\", \".\")]; "
        "import pdb, termios; p = pdb.Pdb(); p.use_rawinput = False; "
        "a = termios.tcgetattr(0); a[3] &= ~termios.ECHO; "
        "termios.tcsetattr(0, termios.TCSANOW, a); "
        "assert not (termios.tcgetattr(0)[3] & termios.ECHO), \"ECHO failed to disable\"; "
        "del termios, a; sys.modules.pop(\"termios\", None); "
        "p.run(compile(open(sys.argv[1]).read(), sys.argv[1], \"exec\"))"
    )
    proc = subprocess.Popen(
        ["python3", "-c", child_code, target],
        stdin=slave, stdout=slave, stderr=slave,
        cwd=hostile_cwd, env=child_env,
        close_fds=True, start_new_session=True,
    )
    deadline = time.time() + 5
    transcript = bytearray()
    buf = drain_until(master, b"(Pdb)", deadline)
    transcript.extend(buf)
    assert b"(Pdb)" in buf, f"missing (Pdb) prompt: {bytes(transcript)!r}"
    # Drain master continuously after each command: on macOS BSD TTYs, termios.TCSADRAIN
    # in fixecho blocks until the PTY master has read all pending slave output.
    for cmd in commands[:-1]:
        os.write(master, cmd)
        transcript.extend(drain_until(master, b"(Pdb)", deadline))
    # Inspect ECHO on the live PTY while parked at (Pdb), after .pdbrc and commands ran
    echo_live = bool(termios.tcgetattr(slave)[3] & termios.ECHO)
    os.write(master, commands[-1])
    while time.time() < deadline:
        r, _, _ = select.select([master], [], [], 0.05)
        if r:
            try:
                chunk = os.read(master, 4096)
                if not chunk:
                    break
                transcript.extend(chunk)
            except OSError:
                break
        if proc.poll() is not None:
            break
    rc = proc.wait(timeout=2)
    os.close(slave)
    os.close(master)
    return rc, echo_live, bytes(transcript)

rc_no_fix, echo_no_fix, tr_no_fix = run_pdb_pty([b"quit\n"])
assert rc_no_fix == 0, f"pdb quit rc={rc_no_fix} tr={tr_no_fix!r}"
assert not echo_no_fix, f"pdb startup unexpectedly re-enabled ECHO without fixecho: tr={tr_no_fix!r}"

rc_fix, echo_fix, tr_fix = run_pdb_pty([
    b"!import sys, os; sys.path.insert(0, \".\"); sys.path.insert(0, os.getcwd())\n",
    b"fixecho\n",
    b"quit\n",
])
assert rc_fix == 0, f"pdb fixecho+quit rc={rc_fix} tr={tr_fix!r}"
assert echo_fix, f"fixecho failed to restore termios.ECHO on PTY (py={sys.version.split()[0]}): tr={tr_fix!r}"
print("PDB_PTY_ECHO_OK")
' "$hostile_cwd" "${WORK_TMP}/sample_target.py" 2>&1
  ) || pty_pdb_rc=$?
  if [[ "$pty_pdb_rc" -ne 0 ]]; then
    printf "     [Debug] pdbrc PTY output: %s\n" "${pty_pdb_out:0:1200}" >&2
  fi
  assert_exit_code 0 "$pty_pdb_rc" "SEC-028: real PTY pdbrc fixecho test exits 0"
  assert_contains "PDB_PTY_ECHO_OK" "$pty_pdb_out" "SEC-028: pdbrc startup preserves masked ECHO and fixecho restores termios.ECHO on real PTY"
  assert_not_exists "$sentinel_hit" "SEC-007/028: real PTY pdbrc fixecho never imported hostile CWD modules"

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

  local pip_out pip_rc=0
  pip_out=$(
    PATH="${mock_pip_dir}:/usr/bin:/bin" bash -c '
      source "$1"
      pip-update
    ' _ "$py_sh" 2>&1
  ) || pip_rc=$?
  assert_exit_code 0 "$pip_rc" "SEC-041: pip-update exits 0 with mocked pip3"
  assert_contains "PIP_INSTALL_ARGS: [install] [-U] [--]" "$pip_out" "SEC-041: pip-update passes -- terminator to pip3 install -U"
  assert_contains "[requests]" "$pip_out" "SEC-041: pip-update upgrades valid pinned packages"
  assert_not_contains "evil" "$pip_out" "SEC-041: pip-update excludes editable VCS entries"
  assert_not_contains "pkg-url" "$pip_out" "SEC-041: pip-update excludes direct URL entries"
  assert_not_contains "--malicious-flag" "$pip_out" "SEC-041: pip-update excludes leading-dash entries"

  # Test _pipenv_completion refuses group-writable or CWD pipenv
  local evil_pipenv_dir="${WORK_TMP}/evil_pipenv"
  local pipenv_sentinel="${WORK_TMP}/pipenv_pwn"
  mkdir -p "$evil_pipenv_dir"
  cat <<EOF > "${evil_pipenv_dir}/pipenv"
#!/bin/sh
echo "touch '${pipenv_sentinel}'"
EOF
  chmod 775 "${evil_pipenv_dir}/pipenv"
  local pipenv_rc=0
  (
    cd "$evil_pipenv_dir"
    PATH="${evil_pipenv_dir}:/usr/bin:/bin" bash -c '
      source "$1"
      _pipenv_completion
    ' _ "$py_sh" >/dev/null 2>&1
  ) || pipenv_rc=$?
  assert_nonzero "$pipenv_rc" "SEC-007: _pipenv_completion returns non-zero when refusing untrusted pipenv"
  assert_not_exists "$pipenv_sentinel" "SEC-007: _pipenv_completion refuses CWD / group-writable pipenv binary"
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

  local out out_rc=0
  out=$(PATH="${mock_bin}:/usr/bin:/bin" "$script" "--fix" 2>&1) || out_rc=$?
  assert_exit_code 0 "$out_rc" "SEC-008: epylint.sh with mocked ruff exits 0"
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

  out_rc=0
  out=$(PATH="${mock_bin}:/usr/bin:/bin" "$script" "--init-hook=import os" 2>&1) || out_rc=$?
  assert_exit_code 0 "$out_rc" "SEC-008: epylint.sh with mocked epylint exits 0"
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

  out_rc=0
  out=$(PATH="${mock_bin}:/usr/bin:/bin" "$script" "--load-plugins=evil" 2>&1) || out_rc=$?
  assert_exit_code 0 "$out_rc" "SEC-008: epylint.sh with mocked pylint exits 0"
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

  # Runtime behavioral tests for os/Darwin/install.sh using sandboxed shims
  local darwin_mock="${WORK_TMP}/sec014_mock_bin"
  local darwin_home="${WORK_TMP}/sec014_home"
  make_sandbox_home "$darwin_home"
  mkdir -p "$darwin_mock"

  cat <<'EOF' > "${darwin_mock}/sudo"
#!/bin/sh
printf '%s\n' "$*" >> "${DARWIN_MOCK_LOG_DIR}/sudo.log"
exit 0
EOF
  cat <<'EOF' > "${darwin_mock}/defaults"
#!/bin/sh
printf '%s\n' "$*" >> "${DARWIN_MOCK_LOG_DIR}/defaults.log"
exit 0
EOF
  cat <<'EOF' > "${darwin_mock}/killall"
#!/bin/sh
printf '%s\n' "$*" >> "${DARWIN_MOCK_LOG_DIR}/killall.log"
exit 0
EOF
  chmod +x "${darwin_mock}/sudo" "${darwin_mock}/defaults" "${darwin_mock}/killall"

  # Negative: symlinked os.install.log must be refused BEFORE touching decoy or invoking sudo/defaults
  local sym_log_dir="${WORK_TMP}/sec014_sym_logs"
  local sym_mock_logs="${WORK_TMP}/sec014_sym_mock"
  local decoy_log="${WORK_TMP}/sec014_decoy.log"
  mkdir -p "$sym_log_dir" "$sym_mock_logs"
  printf 'DECOY_LOG\n' > "$decoy_log"
  chmod 644 "$decoy_log"
  ln -s "$decoy_log" "${sym_log_dir}/os.install.log"

  local sym_out sym_rc=0
  sym_out=$(
    PATH="${darwin_mock}:/usr/bin:/bin" \
    HOME="$darwin_home" \
    DOTFILES_LOG_DIR="$sym_log_dir" \
    DARWIN_MOCK_LOG_DIR="$sym_mock_logs" \
      bash "$darwin_install" < /dev/null 2>&1
  ) || sym_rc=$?
  assert_exit_code 1 "$sym_rc" "SEC-014: os/Darwin/install.sh refuses symlinked os.install.log with exit 1"
  assert_contains "Refusing to write to symlinked log file" "$sym_out" "SEC-014: os/Darwin/install.sh emits symlink refusal error"
  assert_eq "DECOY_LOG" "$(cat "$decoy_log")" "SEC-014: symlinked os.install.log target content remained untouched"
  assert_file_mode "$decoy_log" "644" "SEC-014: symlinked os.install.log target permissions remained untouched"
  assert_not_exists "${sym_mock_logs}/sudo.log" "SEC-014: symlinked log refusal aborted before sudo"
  assert_not_exists "${sym_mock_logs}/defaults.log" "SEC-014: symlinked log refusal aborted before defaults"

  # Positive (non-TTY): creates 0700 log_dir & 0600 os.install.log, calls sudo -k, skips killall
  local clean_log_dir="${WORK_TMP}/sec014_clean_logs"
  local clean_mock_logs="${WORK_TMP}/sec014_clean_mock"
  mkdir -p "$clean_mock_logs"
  local nontty_rc=0
  PATH="${darwin_mock}:/usr/bin:/bin" \
  HOME="$darwin_home" \
  DOTFILES_LOG_DIR="$clean_log_dir" \
  DARWIN_MOCK_LOG_DIR="$clean_mock_logs" \
    bash "$darwin_install" < /dev/null >/dev/null 2>&1 || nontty_rc=$?
  assert_exit_code 0 "$nontty_rc" "SEC-014: os/Darwin/install.sh runs cleanly in sandboxed non-TTY mode"
  assert_file_mode "$clean_log_dir" "700" "SEC-014: os/Darwin/install.sh creates DOTFILES_LOG_DIR with mode 700"
  assert_file_mode "${clean_log_dir}/os.install.log" "600" "SEC-014: os/Darwin/install.sh creates os.install.log with mode 600"
  assert_contains "-k" "$(cat "${clean_mock_logs}/sudo.log")" "SEC-014: os/Darwin/install.sh executes sudo -k at runtime"
  assert_contains "com.apple.Safari AutoOpenSafeDownloads -bool false" "$(cat "${clean_mock_logs}/defaults.log")" "SEC-014: os/Darwin/install.sh applies Safari download hardening"
  assert_not_exists "${clean_mock_logs}/killall.log" "SEC-014: os/Darwin/install.sh skips killall when stdin is not a TTY"

  # Positive (TTY): executes killall for Finder/Dock but NEVER Terminal
  local tty_log_dir="${WORK_TMP}/sec014_tty_logs"
  local tty_mock_logs="${WORK_TMP}/sec014_tty_mock"
  mkdir -p "$tty_mock_logs"
  local tty_rc=0
  PATH="${darwin_mock}:/usr/bin:/bin" \
  HOME="$darwin_home" \
  DOTFILES_LOG_DIR="$tty_log_dir" \
  DARWIN_MOCK_LOG_DIR="$tty_mock_logs" \
    python3 -c '
import os, pty, select, subprocess, sys, time
master, slave = pty.openpty()
proc = subprocess.Popen(
    ["bash", sys.argv[1]],
    stdin=slave, stdout=slave, stderr=slave,
    close_fds=True, start_new_session=True,
)
os.close(slave)
deadline = time.time() + 10
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            if not os.read(master, 4096):
                break
        except OSError:
            break
    elif proc.poll() is not None:
        break
rc = proc.wait(timeout=5)
os.close(master)
raise SystemExit(rc)
' "$darwin_install" >/dev/null 2>&1 || tty_rc=$?
  assert_exit_code 0 "$tty_rc" "SEC-014: os/Darwin/install.sh runs cleanly under PTY stdin"
  assert_file_exists "${tty_mock_logs}/killall.log" "SEC-014: os/Darwin/install.sh invokes killall under TTY stdin"
  if [[ -f "${tty_mock_logs}/killall.log" ]]; then
    local ka_log
    ka_log="$(cat "${tty_mock_logs}/killall.log")"
    assert_contains "Finder" "$ka_log" "SEC-014: TTY run restarts Finder"
    assert_not_contains "Terminal" "$ka_log" "SEC-014: TTY run never kills Terminal"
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

  local sym_out sym_rc=0
  sym_out=$(
    PATH="$dc_path" TERM="xterm-256color" HOME="$dc_home" XDG_CACHE_HOME="$dc_cache_home" bash -c '
      source "$1"
      printf "LS_LEN=%d\n" "${#LS_COLORS}"
    ' _ "$colors_sh" 2>&1
  ) || sym_rc=$?
  assert_exit_code 0 "$sym_rc" "SEC-015: colors.sh exits 0 on symlinked cache fallback"
  assert_eq "touch ${pwn_sym}" "$(cat "$victim")" "SEC-015: symlinked dircolors.cache target was NOT overwritten"
  assert_not_exists "$pwn_sym" "SEC-015: symlinked dircolors.cache was NOT sourced"
  assert_ne "LS_LEN=0" "$sym_out" "SEC-015: colors.sh fell back to direct eval when cache was symlink"

  # Negative B: group-writable (0664) cache file newer than ~/.dir_colors must NEVER be sourced
  rm -f "${dc_dotfiles_dir}/dircolors.cache"
  local pwn_gw="${WORK_TMP}/sec015_pwn_gw"
  printf 'touch %q\n' "$pwn_gw" > "${dc_dotfiles_dir}/dircolors.cache"
  chmod 664 "${dc_dotfiles_dir}/dircolors.cache"
  touch -t 203501010000 "${dc_dotfiles_dir}/dircolors.cache"

  local gw_out gw_rc=0
  gw_out=$(
    PATH="$dc_path" TERM="xterm-256color" HOME="$dc_home" XDG_CACHE_HOME="$dc_cache_home" bash -c '
      source "$1"
      printf "LS_LEN=%d\n" "${#LS_COLORS}"
    ' _ "$colors_sh" 2>&1
  ) || gw_rc=$?
  assert_exit_code 0 "$gw_rc" "SEC-015: colors.sh exits 0 on group-writable cache fallback"
  assert_not_exists "$pwn_gw" "SEC-015: group-writable (0664) dircolors.cache was NOT sourced"
  assert_ne "LS_LEN=0" "$gw_out" "SEC-015: colors.sh fell back to direct eval on group-writable cache"

  # Positive: pristine XDG_CACHE_HOME creates 0700 dotfiles dir and 0600 dircolors.cache
  local clean_xdg="${WORK_TMP}/sec015_clean_xdg"
  touch "${dc_home}/.dir_colors"
  local clean_dc_rc=0
  PATH="$dc_path" TERM="xterm-256color" HOME="$dc_home" XDG_CACHE_HOME="$clean_xdg" bash -c 'source "$1"' _ "$colors_sh" || clean_dc_rc=$?
  assert_exit_code 0 "$clean_dc_rc" "SEC-015: colors.sh creates private cache cleanly"
  assert_file_mode "${clean_xdg}/dotfiles" "700" "SEC-015: private dotfiles cache directory created with mode 700"
  assert_file_mode "${clean_xdg}/dotfiles/dircolors.cache" "600" "SEC-015: dircolors.cache created with mode 600"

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

  local brew_out brew_rc=0
  brew_out=$(
    HOME="$brew_home" XDG_CACHE_HOME="$brew_xdg" OSTYPE="linux-gnu" bash -c '
      source "$1"
      printf "BREW=%s\n" "${MOCK_BREW_LOADED:-0}"
    ' _ "$linux_sh" 2>&1
  ) || brew_rc=$?
  assert_exit_code 0 "$brew_rc" "SEC-015: Linux.sh exits 0 with trusted brew shellenv"
  assert_contains "BREW=1" "$brew_out" "SEC-015: Linux.sh loads trusted brew shellenv cleanly"

  local arch expected_brew_cache
  arch="$(uname -m)"
  expected_brew_cache="${brew_xdg}/dotfiles/brew_shellenv_linux-gnu_${arch}.cache"
  assert_file_exists "$expected_brew_cache" "SEC-015: brew shellenv cache keyed by OS and arch"
  assert_file_mode "$expected_brew_cache" "600" "SEC-015: brew shellenv cache created with mode 600"

  # Poison brew cache with group-writable 0664
  local brew_pwn="${WORK_TMP}/sec015_brew_pwn"
  printf 'touch %q\n' "$brew_pwn" > "$expected_brew_cache"
  chmod 664 "$expected_brew_cache"
  touch -t 203501010000 "$expected_brew_cache"

  local gw_brew_rc=0
  HOME="$brew_home" XDG_CACHE_HOME="$brew_xdg" OSTYPE="linux-gnu" bash -c 'source "$1"' _ "$linux_sh" || gw_brew_rc=$?
  assert_exit_code 0 "$gw_brew_rc" "SEC-015: Linux.sh exits 0 while refusing group-writable brew cache"
  assert_not_exists "$brew_pwn" "SEC-015: group-writable brew shellenv cache was NOT sourced"
}
test_sec015_caches

# ==============================================================================
# 6. SEC-016: sudoedit Alias Verification
# ==============================================================================
info "6. [SEC-016] Testing aliases.sh se alias uses sudoedit"

test_sec016_aliases() {
  local aliases_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/aliases.sh"
  local se_out se_rc=0
  se_out=$(
    bash -c '
      shopt -s expand_aliases
      source "$1"
      alias se
    ' _ "$aliases_sh" 2>&1
  ) || se_rc=$?
  assert_exit_code 0 "$se_rc" "SEC-016: alias se lookup exits 0"
  assert_contains "se='sudoedit'" "$se_out" "SEC-016: alias se expands to sudoedit"
  assert_not_contains "sudo -E" "$se_out" "SEC-016: alias se does not invoke sudo -E"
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

  local lf_out lf_rc=0
  lf_out=$(
    bash -c '
      source "$1"
      link_file "$2" "$3"
    ' _ "$boot" "${lf_dir}/src.txt" "${lf_dir}/dest.txt" 2>&1
  ) || lf_rc=$?
  assert_exit_code 0 "$lf_rc" "SEC-017: sourced link_file exits 0"
  assert_contains "Backing up" "$lf_out" "SEC-017: sourced link_file logs backup creation"
  assert_symlink "${lf_dir}/dest.txt" "${lf_dir}/src.txt" "SEC-017: sourced link_file creates symlink cleanly"

  # Ensure old-dest was NOT nested inside dest.txt.bak/
  assert_not_exists "${lf_dir}/dest.txt.bak/dest.txt" "SEC-017: link_file did not nest backup inside existing .bak directory"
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
  assert_file_mode "$external_ssh_target" "755" "SEC-017: setup_ssh unlinked ~/.ssh before setup_directories (external dir mode untouched)"
  assert_file_mode "${boot_home}/.ssh" "700" "SEC-017: ~/.ssh directory has mode 700"
  assert_file_mode "${boot_state}/emacs" "700" "SEC-020: XDG_STATE_HOME/emacs created with mode 700"
  assert_file_mode "${boot_state}/emacs/auto-saves" "700" "SEC-020: XDG_STATE_HOME/emacs/auto-saves created with mode 700"
  assert_file_mode "${boot_home}/.config/shell" "700" "SEC-017: ~/.config/shell created with mode 700"
  assert_file_mode "$boot_logs" "700" "SEC-017: DOTFILES_LOG_DIR created with mode 700"

  # Verify setup_directories skips symlinked ~/.saves and $XDG_STATE_HOME/emacs without chmodding targets,
  # and never creates ~/.emacs.d/auto-saves inside symlinked repo
  local iso_home="${WORK_TMP}/sec020_iso_home"
  local iso_state="${WORK_TMP}/sec020_iso_state"
  local ext_saves="${WORK_TMP}/sec020_ext_saves"
  local ext_emacs_state="${WORK_TMP}/sec020_ext_emacs_state"
  mkdir -p "${iso_home}/.emacs.d" "$iso_state" "$ext_saves" "$ext_emacs_state"
  chmod 755 "$ext_saves" "$ext_emacs_state"
  ln -s "$ext_saves" "${iso_home}/.saves"
  ln -s "$ext_emacs_state" "${iso_state}/emacs"

  local iso_out iso_rc=0
  iso_out=$(HOME="$iso_home" XDG_STATE_HOME="$iso_state" bash -c 'source "$1"; setup_directories' _ "$boot" 2>&1) || iso_rc=$?
  assert_exit_code 0 "$iso_rc" "SEC-017/020: setup_directories exits 0 while skipping symlinked dirs"
  assert_contains "Refusing to chmod symlinked directory" "$iso_out" "SEC-017: setup_directories logs refusal on symlinked directory"
  assert_file_mode "$ext_saves" "755" "SEC-017: setup_directories did not chmod symlinked ~/.saves target"
  assert_file_mode "$ext_emacs_state" "755" "SEC-020: setup_directories did not chmod symlinked XDG_STATE_HOME/emacs target"
  assert_not_exists "${iso_home}/.emacs.d/auto-saves" "SEC-020: setup_directories never creates ~/.emacs.d/auto-saves"
  if ! grep -q '\.emacs\.d/auto-saves' "$boot"; then
    pass "SEC-020: bootstrap.sh does not reference ~/.emacs.d/auto-saves"
  else
    fail "SEC-020: bootstrap.sh still references ~/.emacs.d/auto-saves!"
  fi

  # Verify install() and bootstrap.sh propagate failure exit code when ssh/install.sh fails
  local fail_home="${WORK_TMP}/sec017_fail_home"
  local fail_repo="${WORK_TMP}/sec017_fail_repo"
  local fail_logs="${WORK_TMP}/sec017_fail_logs"
  make_sandbox_home "$fail_home"
  mkdir -p "$fail_repo"
  (
    cd "${PROJECT_ROOT}" && tar --exclude='.git' --exclude='./logs' --exclude='./emacs/emacs.d.symlink/elpa' --exclude='./emacs/emacs.d.symlink/auto-saves' -cf - .
  ) | (cd "${fail_repo}" && tar -xf -)
  cat <<'EOF' > "${fail_repo}/ssh/install.sh"
#!/bin/sh
echo "simulated ssh/install.sh failure" >&2
exit 42
EOF
  chmod +x "${fail_repo}/ssh/install.sh"

  local inst_fail_rc=0
  DOTFILES_ROOT="$fail_repo" HOME="$fail_home" DOTFILES_LOG_DIR="$fail_logs" \
    bash -ec 'source "$1"; install' _ "${fail_repo}/bootstrap.sh" >/dev/null 2>&1 || inst_fail_rc=$?
  assert_exit_code 42 "$inst_fail_rc" "SEC-017: install() propagates ssh/install.sh failure exit code 42"

  local boot_fail_rc=0
  HOME="$fail_home" DOTFILES_LOG_DIR="$fail_logs" DOTFILES_SKIP_OS_SETUP=1 \
    bash "${fail_repo}/bootstrap.sh" >/dev/null 2>&1 || boot_fail_rc=$?
  assert_exit_code 42 "$boot_fail_rc" "SEC-017: bootstrap.sh aborts and propagates ssh/install.sh failure exit code 42"
  assert_not_exists "${fail_home}/.bashrc" "SEC-017: bootstrap.sh stops before symlink() when install() fails"

  # Verify symlinked DOTFILES_LOG_DIR is not chmodded by bootstrap.sh and is rejected by ssh/install.sh
  local sym_boot_home="${WORK_TMP}/sec017_symlog_home"
  local ext_log_dir="${WORK_TMP}/sec017_ext_log_dir"
  local sym_log_link="${WORK_TMP}/sec017_sym_log_link"
  make_sandbox_home "$sym_boot_home"
  mkdir -p "$ext_log_dir"
  chmod 755 "$ext_log_dir"
  ln -s "$ext_log_dir" "$sym_log_link"

  local symlog_out symlog_rc=0
  symlog_out=$(
    HOME="$sym_boot_home" DOTFILES_LOG_DIR="$sym_log_link" DOTFILES_SKIP_OS_SETUP=1 \
      bash "${boot_repo}/bootstrap.sh" 2>&1
  ) || symlog_rc=$?
  assert_nonzero "$symlog_rc" "SEC-017: bootstrap.sh fails closed when DOTFILES_LOG_DIR is a symlink"
  assert_contains "refusing to use symlinked log directory" "$symlog_out" "SEC-017: ssh/install.sh refuses symlinked DOTFILES_LOG_DIR during bootstrap"
  assert_file_mode "$ext_log_dir" "755" "SEC-017: symlinked DOTFILES_LOG_DIR target mode remained untouched"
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

  local warn_out warn_rc=0
  warn_out=$(cd "$repo_color" && "$gc_script" --yes --branches-only 2>&1) || warn_rc=$?
  assert_exit_code 0 "$warn_rc" "SEC-018: git-clean.sh exits 0 after warning on undeletable branch"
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

  local out644 rc644=0
  out644=$(
    HOME="$sec_home" bash -c '
      unset TEST_SECRET_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "VAL=[%s]\n" "${TEST_SECRET_VAL:-}"
    ' 2>&1
  ) || rc644=$?
  assert_exit_code 0 "$rc644" "SEC-038: profile.symlink exits 0 when skipping chmod 644 secrets.sh"
  assert_contains "VAL=[]" "$out644" "SEC-038: chmod 644 secrets.sh is NOT sourced"
  assert_contains "too permissive" "$out644" "SEC-038: chmod 644 secrets.sh emits warning on stderr"

  # Negative B: symlink secrets.sh skips sourcing with warning
  mv "${sec_home}/.config/shell/secrets.sh" "${sec_home}/.config/shell/secrets_real.sh"
  chmod 600 "${sec_home}/.config/shell/secrets_real.sh"
  ln -s "${sec_home}/.config/shell/secrets_real.sh" "${sec_home}/.config/shell/secrets.sh"
  local out_sym rc_sym=0
  out_sym=$(
    HOME="$sec_home" bash -c '
      unset TEST_SECRET_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "VAL=[%s]\n" "${TEST_SECRET_VAL:-}"
    ' 2>&1
  ) || rc_sym=$?
  assert_exit_code 0 "$rc_sym" "SEC-038: profile.symlink exits 0 when skipping symlinked secrets.sh"
  assert_contains "VAL=[]" "$out_sym" "SEC-038: symlinked secrets.sh is NOT sourced"
  rm -f "${sec_home}/.config/shell/secrets.sh"
  mv "${sec_home}/.config/shell/secrets_real.sh" "${sec_home}/.config/shell/secrets.sh"

  # Positive: chmod 600 secrets.sh sources cleanly
  chmod 600 "${sec_home}/.config/shell/secrets.sh"
  local out600 rc600=0
  out600=$(
    HOME="$sec_home" bash -c '
      unset TEST_SECRET_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "VAL=[%s]\n" "${TEST_SECRET_VAL:-}"
    ' 2>&1
  ) || rc600=$?
  assert_exit_code 0 "$rc600" "SEC-038: profile.symlink exits 0 sourcing chmod 600 secrets.sh"
  assert_contains "VAL=[top-secret-value]" "$out600" "SEC-038: chmod 600 secrets.sh sources cleanly"

  # Positive/Negative for optional local.sh
  cat <<'EOF' > "${sec_home}/.config/shell/local.sh"
export TEST_LOCAL_VAL="local-ok"
EOF
  chmod 664 "${sec_home}/.config/shell/local.sh"
  local out_loc_bad rc_loc_bad=0
  out_loc_bad=$(
    HOME="$sec_home" bash -c '
      unset TEST_LOCAL_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "LOC=[%s]\n" "${TEST_LOCAL_VAL:-}"
    ' 2>&1
  ) || rc_loc_bad=$?
  assert_exit_code 0 "$rc_loc_bad" "SEC-034: profile.symlink exits 0 when skipping group-writable local.sh"
  assert_contains "LOC=[]" "$out_loc_bad" "SEC-034: group-writable local.sh is NOT sourced"

  chmod 600 "${sec_home}/.config/shell/local.sh"
  local out_loc_ok rc_loc_ok=0
  out_loc_ok=$(
    HOME="$sec_home" bash -c '
      unset TEST_LOCAL_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.profile"
      printf "LOC=[%s]\n" "${TEST_LOCAL_VAL:-}"
    ' 2>&1
  ) || rc_loc_ok=$?
  assert_exit_code 0 "$rc_loc_ok" "SEC-034: profile.symlink exits 0 sourcing private local.sh"
  assert_contains "LOC=[local-ok]" "$out_loc_ok" "SEC-034: private local.sh sources cleanly"

  # Non-interactive bashrc sourcing must NOT source .profile or secrets.sh
  local out_nonint rc_nonint=0
  out_nonint=$(
    HOME="$sec_home" bash -c '
      unset PS1 TEST_SECRET_VAL DOTFILES_PROFILE_LOADED
      source "${HOME}/.bashrc"
      printf "NONINT_VAL=[%s] LOADED=[%s]\n" "${TEST_SECRET_VAL:-}" "${DOTFILES_PROFILE_LOADED:-}"
    ' 2>&1
  ) || rc_nonint=$?
  assert_exit_code 0 "$rc_nonint" "SEC-038: non-interactive bashrc returns 0"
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
  local darwin_path darwin_rc=0
  darwin_path=$(
    HOME="$darwin_home" OSTYPE="darwin23" bash -c '
      PATH=""
      source "$1"
      printf "%s" "$PATH"
    ' _ "$darwin_sh" 2>/dev/null
  ) || darwin_rc=$?
  assert_exit_code 0 "$darwin_rc" "SEC-039: Darwin.sh exits 0 with empty PATH"
  if [[ "$darwin_path" != :* && "$darwin_path" != *: && "$darwin_path" != *::* && -n "$darwin_path" ]]; then
    pass "SEC-039: Darwin.sh with empty PATH produces zero leading/trailing/empty PATH segments ('$darwin_path')"
  else
    fail "SEC-039: Darwin.sh produced empty PATH segment" "PATH='$darwin_path'"
  fi

  # profile.symlink appends ~/.bin rather than prepending it before /usr/bin
  local prof_home="${WORK_TMP}/sec039_prof_home"
  mkdir -p "${prof_home}/.bin"
  local prof_path prof_rc=0
  prof_path=$(
    HOME="$prof_home" PATH="/usr/bin:/bin" bash -c '
      unset DOTFILES_PROFILE_LOADED
      source "$1"
      printf "%s" "$PATH"
    ' _ "$profile" 2>/dev/null
  ) || prof_rc=$?
  assert_exit_code 0 "$prof_rc" "SEC-039: profile.symlink exits 0"
  assert_match "^/usr/bin:.*:${prof_home}/\\.bin" "$prof_path" "SEC-039: profile.symlink appends ~/.bin after system PATH"

  # bashrc.symlink does not add non-existent PNPM_HOME/bin to PATH
  local pnpm_home="${WORK_TMP}/sec039_pnpm_home"
  mkdir -p "$pnpm_home"
  local pnpm_path pnpm_rc=0
  pnpm_path=$(
    HOME="$pnpm_home" PATH="/usr/bin:/bin" bash -c '
      PS1="$ "
      DOTFILES_PROFILE_LOADED=1
      source "$1"
      printf "%s" "$PATH"
    ' _ "$bashrc" 2>/dev/null
  ) || pnpm_rc=$?
  assert_exit_code 0 "$pnpm_rc" "SEC-039: bashrc.symlink exits 0 without PNPM_HOME/bin"
  assert_not_contains ".local/share/pnpm/bin" "$pnpm_path" "SEC-039: bashrc.symlink does not add non-existent PNPM_HOME/bin to PATH"

  # history.sh refuses group-writable fzf binding under HOMEBREW_PREFIX
  local evil_brew="${WORK_TMP}/sec039_evil_brew"
  local fzf_pwn="${WORK_TMP}/sec039_fzf_pwn"
  mkdir -p "${evil_brew}/opt/fzf/shell"
  printf 'touch %q\n' "$fzf_pwn" > "${evil_brew}/opt/fzf/shell/key-bindings.bash"
  chmod 664 "${evil_brew}/opt/fzf/shell/key-bindings.bash"
  local hist_brew_rc=0
  HOMEBREW_PREFIX="$evil_brew" HOME="${WORK_TMP}/sec039_empty_home" bash -c '
    source "$1"
  ' _ "$history_sh" >/dev/null 2>&1 || hist_brew_rc=$?
  assert_exit_code 0 "$hist_brew_rc" "SEC-039: history.sh exits 0 while refusing untrusted fzf binding"
  assert_not_exists "$fzf_pwn" "SEC-039: history.sh refuses group-writable fzf binding under HOMEBREW_PREFIX"

  # Positive: trusted 0755 HOMEBREW_PREFIX with 0644 fzf key-bindings.bash IS sourced (when system fzf absent)
  if [[ ! -r "/usr/share/doc/fzf/examples/key-bindings.bash" && ! -r "/usr/share/fzf/shell/key-bindings.bash" && ! -r "/usr/share/fzf/key-bindings.bash" ]]; then
    local good_brew="${WORK_TMP}/sec039_good_brew"
    mkdir -p "${good_brew}/opt/fzf/shell"
    chmod 755 "$good_brew" "${good_brew}/opt" "${good_brew}/opt/fzf" "${good_brew}/opt/fzf/shell"
    printf 'export MOCK_FZF_SOURCED=1\n' > "${good_brew}/opt/fzf/shell/key-bindings.bash"
    chmod 644 "${good_brew}/opt/fzf/shell/key-bindings.bash"
    local good_fzf_out good_fzf_rc=0
    good_fzf_out=$(
      HOMEBREW_PREFIX="$good_brew" HOME="${WORK_TMP}/sec039_empty_home" bash -c '
        source "$1"
        printf "FZF=%s\n" "${MOCK_FZF_SOURCED:-0}"
      ' _ "$history_sh" 2>&1
    ) || good_fzf_rc=$?
    assert_exit_code 0 "$good_fzf_rc" "SEC-039: history.sh exits 0 sourcing trusted fzf key-bindings"
    assert_contains "FZF=1" "$good_fzf_out" "SEC-039: history.sh sources trusted 0644 fzf binding under 0755 HOMEBREW_PREFIX"
  fi
}
test_sec039_path_hygiene

# ==============================================================================
# 10b. completion.sh Security & Behavioral Tests
# ==============================================================================
info "10b. Testing completion.sh POSIX guard, HOMEBREW_PREFIX trust validation, and git-prompt cascade"

test_completion_security() {
  local comp_sh="${PROJECT_ROOT}/bash/bashrc.d.symlink/completion.sh"
  local repo_git_prompt="${PROJECT_ROOT}/bash/bashrc.d.symlink/completion/git-prompt.bash"

  # 1. bash --posix guard cleanly returns without error and skips _lazy_bash_completion registration
  local posix_home="${WORK_TMP}/comp_posix_home"
  make_sandbox_home "$posix_home"
  local posix_out posix_rc=0
  posix_out=$(
    HOME="$posix_home" bash --posix -c '
      source "$1"
      if declare -F _lazy_bash_completion >/dev/null 2>&1; then
        echo "LAZY_DEFINED=1"
      else
        echo "LAZY_DEFINED=0"
      fi
    ' _ "$comp_sh" 2>&1
  ) || posix_rc=$?
  assert_exit_code 0 "$posix_rc" "completion.sh: sourcing under bash --posix exits 0 cleanly"
  assert_contains "LAZY_DEFINED=0" "$posix_out" "completion.sh: shopt -oq posix guard skips _lazy_bash_completion under bash --posix"

  # 2. _dotfiles_comp_trusted_path extracted from completion.sh rejects untrusted prefixes & accepts 0755 owned prefix
  local comp_trust_fn
  comp_trust_fn=$(
    awk '
      /^[[:space:]]*_dotfiles_comp_trusted_path\(\)[[:space:]]*\{/ { in_fn = 1 }
      in_fn {
        print
        if (/^[[:space:]]*\}[[:space:]]*$/) { in_fn = 0 }
      }
    ' "$comp_sh"
  )
  assert_contains "_dotfiles_comp_trusted_path" "$comp_trust_fn" "completion.sh: extracted _dotfiles_comp_trusted_path function"

  local brew_base="${WORK_TMP}/comp_brew_trust"
  local trusted_prefix="${brew_base}/trusted"
  local world_prefix="${brew_base}/world"
  local group_prefix="${brew_base}/group"
  local sym_target="${brew_base}/sym_target_777"
  local sym_prefix="${brew_base}/sym_prefix"
  mkdir -p "${trusted_prefix}/etc/profile.d" \
           "${world_prefix}/etc/profile.d" \
           "${group_prefix}/etc/profile.d" \
           "${sym_target}/etc/profile.d"
  printf 'export COMP_OK=1\n' > "${trusted_prefix}/etc/profile.d/bash_completion.sh"
  printf 'export COMP_PWN=1\n' > "${world_prefix}/etc/profile.d/bash_completion.sh"
  printf 'export COMP_PWN=1\n' > "${group_prefix}/etc/profile.d/bash_completion.sh"
  printf 'export COMP_PWN=1\n' > "${sym_target}/etc/profile.d/bash_completion.sh"

  chmod 755 "$trusted_prefix" "${trusted_prefix}/etc" "${trusted_prefix}/etc/profile.d"
  chmod 644 "${trusted_prefix}/etc/profile.d/bash_completion.sh"

  chmod 777 "$world_prefix"
  chmod 755 "${world_prefix}/etc" "${world_prefix}/etc/profile.d"
  chmod 644 "${world_prefix}/etc/profile.d/bash_completion.sh"

  chmod 775 "$group_prefix"
  chmod 755 "${group_prefix}/etc" "${group_prefix}/etc/profile.d"
  chmod 644 "${group_prefix}/etc/profile.d/bash_completion.sh"

  chmod 777 "$sym_target"
  ln -s "$sym_target" "$sym_prefix"

  # Also test group-writable completion file and symlinked completion file pointing to 0664 inside trusted prefix
  local gw_file="${trusted_prefix}/etc/profile.d/gw_comp.sh"
  local sym_file_target="${brew_base}/sym_file_664.sh"
  local sym_file="${trusted_prefix}/etc/profile.d/sym_comp.sh"
  printf 'export COMP_PWN=1\n' > "$gw_file"
  chmod 664 "$gw_file"
  printf 'export COMP_PWN=1\n' > "$sym_file_target"
  chmod 664 "$sym_file_target"
  ln -s "$sym_file_target" "$sym_file"

  local trust_ok_rc=0 trust_ww_rc=0 trust_gw_prefix_rc=0 trust_sym_prefix_rc=0 trust_gw_file_rc=0 trust_sym_file_rc=0 trust_rel_rc=0
  bash -c "${comp_trust_fn}"$'\n_dotfiles_comp_trusted_path "$1" "$2"' _ "${trusted_prefix}/etc/profile.d/bash_completion.sh" "$trusted_prefix" || trust_ok_rc=$?
  bash -c "${comp_trust_fn}"$'\n_dotfiles_comp_trusted_path "$1" "$2"' _ "${world_prefix}/etc/profile.d/bash_completion.sh" "$world_prefix" || trust_ww_rc=$?
  bash -c "${comp_trust_fn}"$'\n_dotfiles_comp_trusted_path "$1" "$2"' _ "${group_prefix}/etc/profile.d/bash_completion.sh" "$group_prefix" || trust_gw_prefix_rc=$?
  bash -c "${comp_trust_fn}"$'\n_dotfiles_comp_trusted_path "$1" "$2"' _ "${sym_prefix}/etc/profile.d/bash_completion.sh" "$sym_prefix" || trust_sym_prefix_rc=$?
  bash -c "${comp_trust_fn}"$'\n_dotfiles_comp_trusted_path "$1" "$2"' _ "$gw_file" "$trusted_prefix" || trust_gw_file_rc=$?
  bash -c "${comp_trust_fn}"$'\n_dotfiles_comp_trusted_path "$1" "$2"' _ "$sym_file" "$trusted_prefix" || trust_sym_file_rc=$?
  bash -c "${comp_trust_fn}"$'\n_dotfiles_comp_trusted_path "$1" "$2"' _ "${trusted_prefix}/etc/profile.d/bash_completion.sh" "./relative_prefix" || trust_rel_rc=$?

  assert_exit_code 0 "$trust_ok_rc" "completion.sh: _dotfiles_comp_trusted_path accepts 0755 owned HOMEBREW_PREFIX and 0644 script"
  assert_nonzero "$trust_ww_rc" "completion.sh: _dotfiles_comp_trusted_path rejects world-writable (0777) HOMEBREW_PREFIX"
  assert_nonzero "$trust_gw_prefix_rc" "completion.sh: _dotfiles_comp_trusted_path rejects group-writable (0775) HOMEBREW_PREFIX"
  assert_nonzero "$trust_sym_prefix_rc" "completion.sh: _dotfiles_comp_trusted_path rejects symlinked HOMEBREW_PREFIX pointing to 0777 dir"
  assert_nonzero "$trust_gw_file_rc" "completion.sh: _dotfiles_comp_trusted_path rejects group-writable (0664) completion file"
  assert_nonzero "$trust_sym_file_rc" "completion.sh: _dotfiles_comp_trusted_path rejects symlinked completion file pointing to 0664 target"
  assert_nonzero "$trust_rel_rc" "completion.sh: _dotfiles_comp_trusted_path rejects relative HOMEBREW_PREFIX"

  # End-to-end _lazy_bash_completion test when system bash-completion files are not present
  if [[ ! -r '/usr/share/bash-completion/bash_completion' && ! -r '/etc/bash_completion' ]]; then
    local lazy_sentinel="${WORK_TMP}/comp_lazy_pwn"
    printf 'touch %q\n' "$lazy_sentinel" > "${world_prefix}/etc/profile.d/bash_completion.sh"
    local lazy_bad_rc=0
    HOME="$posix_home" HOMEBREW_PREFIX="$world_prefix" bash -c '
      source "$1"
      _lazy_bash_completion git
    ' _ "$comp_sh" >/dev/null 2>&1 || lazy_bad_rc=$?
    assert_exit_code 124 "$lazy_bad_rc" "completion.sh: _lazy_bash_completion returns 124 on untrusted HOMEBREW_PREFIX"
    assert_not_exists "$lazy_sentinel" "completion.sh: _lazy_bash_completion did not source world-writable HOMEBREW_PREFIX"

    local lazy_good_out lazy_good_rc=0
    lazy_good_out=$(
      HOME="$posix_home" HOMEBREW_PREFIX="$trusted_prefix" bash -c '
        source "$1"
        _lazy_bash_completion git || true
        printf "COMP_OK=%s\n" "${COMP_OK:-0}"
      ' _ "$comp_sh" 2>&1
    ) || lazy_good_rc=$?
    assert_exit_code 0 "$lazy_good_rc" "completion.sh: _lazy_bash_completion runs cleanly with trusted HOMEBREW_PREFIX"
    assert_contains "COMP_OK=1" "$lazy_good_out" "completion.sh: _lazy_bash_completion sources trusted 0755 HOMEBREW_PREFIX"
  fi

  # 3. Eager git-prompt fallback cascade
  local gp_home="${WORK_TMP}/comp_gp_home"
  make_sandbox_home "$gp_home"
  mkdir -p "${gp_home}/.bashrc.d/completion"
  cp "$repo_git_prompt" "${gp_home}/.bashrc.d/completion/git-prompt.bash"

  local gp_out gp_rc=0
  gp_out=$(
    HOME="$gp_home" bash -c '
      source "$1"
      declare -F __git_ps1 >/dev/null 2>&1 && echo "GIT_PS1=ok" || echo "GIT_PS1=missing"
      echo "COMP_DIR=[${COMP_DIR:-unset}]"
      declare -F _dotfiles_comp_eager_trusted >/dev/null 2>&1 && echo "HELPER=leaked" || echo "HELPER=clean"
    ' _ "$comp_sh" 2>&1
  ) || gp_rc=$?
  assert_exit_code 0 "$gp_rc" "completion.sh: standard sourcing exits 0"
  assert_contains "GIT_PS1=ok" "$gp_out" "completion.sh: eager git-prompt defines __git_ps1"
  assert_contains "COMP_DIR=[unset]" "$gp_out" "completion.sh: unsets COMP_DIR after sourcing"
  assert_contains "HELPER=clean" "$gp_out" "completion.sh: unsets _dotfiles_comp_eager_trusted after sourcing"

  # Test fallback cascade to ~/.bashrc.d/completion/git-prompt.{bash,sh} when system/brew git-prompt paths are absent
  local comp_cascade="${WORK_TMP}/completion_cascade.sh"
  sed \
    -e "s|/usr/lib/git-core/git-sh-prompt|${WORK_TMP}/no_such_1|g" \
    -e "s|/usr/share/git-core/contrib/completion/git-prompt.sh|${WORK_TMP}/no_such_2|g" \
    -e "s|/opt/homebrew/etc/bash_completion.d/git-prompt.sh|${WORK_TMP}/no_such_3|g" \
    -e "s|/usr/local/etc/bash_completion.d/git-prompt.sh|${WORK_TMP}/no_such_4|g" \
    "$comp_sh" > "$comp_cascade"

  local casc_bash_out casc_bash_rc=0
  casc_bash_out=$(
    HOME="$gp_home" bash -c '
      source "$1"
      declare -F __git_ps1 >/dev/null 2>&1 && echo "CASCADE_BASH=ok" || echo "CASCADE_BASH=missing"
    ' _ "$comp_cascade" 2>&1
  ) || casc_bash_rc=$?
  assert_exit_code 0 "$casc_bash_rc" "completion.sh: git-prompt.bash fallback cascade exits 0"
  assert_contains "CASCADE_BASH=ok" "$casc_bash_out" "completion.sh: fallback cascade loads ~/.bashrc.d/completion/git-prompt.bash"

  rm -f "${gp_home}/.bashrc.d/completion/git-prompt.bash"
  printf '__git_ps1() { printf "FALLBACK_SH"; }\n' > "${gp_home}/.bashrc.d/completion/git-prompt.sh"
  local casc_sh_out casc_sh_rc=0
  casc_sh_out=$(
    HOME="$gp_home" bash -c '
      source "$1"
      printf "CASCADE_SH=%s\n" "$(__git_ps1)"
    ' _ "$comp_cascade" 2>&1
  ) || casc_sh_rc=$?
  assert_exit_code 0 "$casc_sh_rc" "completion.sh: git-prompt.sh fallback cascade exits 0"
  assert_contains "CASCADE_SH=FALLBACK_SH" "$casc_sh_out" "completion.sh: fallback cascade loads ~/.bashrc.d/completion/git-prompt.sh when .bash absent"
}
test_completion_security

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

  local less_out less_rc=0
  less_out=$(
    bash -c '
      export LESSCLOSE="stale_value"
      source "$1"
      printf "LESSCLOSE=[%s]\n" "${LESSCLOSE:-}"
    ' _ "$less_sh" 2>&1
  ) || less_rc=$?
  assert_exit_code 0 "$less_rc" "SEC-040: less.sh exits 0 cleanly"
  if [[ -x /usr/bin/lesspipe ]]; then
    assert_contains "LESSCLOSE=[]" "$less_out" "SEC-040: less.sh unsets LESSCLOSE when /usr/bin/lesspipe is present"
  else
    assert_not_contains "%s" "$less_out" "SEC-040: less.sh cleanly leaves LESSCLOSE unexported without %s"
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

  # Behavioral readline parse verification via bind -f
  local bind_out bind_rc=0
  bind_out=$(
    bash -c '
      set -o emacs
      bind -f "$1"
      echo "BASH_MAJOR=${BASH_VERSINFO[0]}"
      echo "BASH_MINOR=${BASH_VERSINFO[1]}"
      bind -v
    ' _ "$inputrc" 2>&1
  ) || bind_rc=$?
  assert_exit_code 0 "$bind_rc" "SEC-042: readline bind -f inputrc.symlink exits 0"
  assert_contains "set completion-ignore-case on" "$bind_out" "SEC-042: readline applies completion-ignore-case from inputrc.symlink"
  assert_contains "set bell-style none" "$bind_out" "SEC-042: readline applies bell-style none from inputrc.symlink"
  if [[ "$bind_out" == *"set enable-bracketed-paste "* ]] || ! [[ "$bind_out" == *"BASH_MAJOR=3"* ]]; then
    assert_contains "set enable-bracketed-paste on" "$bind_out" "SEC-042: readline actually enables bracketed paste from inputrc.symlink"
  else
    pass "SEC-042: Bash 3.x (Readline 5.2) parses inputrc.symlink cleanly (bracketed paste requires Readline 7.0+)"
  fi

  local hist_out hist_rc=0
  hist_out=$(
    HOME="${WORK_TMP}/sec042_home" bash -c '
      source "$1"
      printf "HISTSIZE=%s\nHISTFILESIZE=%s\nHISTIGNORE=%s\n" "$HISTSIZE" "$HISTFILESIZE" "$HISTIGNORE"
    ' _ "$history_sh" 2>&1
  ) || hist_rc=$?
  assert_exit_code 0 "$hist_rc" "SEC-042: history.sh exits 0"
  assert_contains "HISTSIZE=25000" "$hist_out" "SEC-042: history.sh sets HISTSIZE=25000"
  assert_contains "HISTFILESIZE=50000" "$hist_out" "SEC-042: history.sh sets HISTFILESIZE=50000"
  assert_contains "*PASSWORD=*" "$hist_out" "SEC-042: history.sh HISTIGNORE filters PASSWORD="
  assert_contains "*TOKEN=*" "$hist_out" "SEC-042: history.sh HISTIGNORE filters TOKEN="
  assert_contains "*SECRET=*" "$hist_out" "SEC-042: history.sh HISTIGNORE filters SECRET="
  assert_contains "*API_KEY=*" "$hist_out" "SEC-042: history.sh HISTIGNORE filters API_KEY="

  # Behavioral PTY verification that HISTIGNORE actually suppresses secret commands from HISTFILE
  local hist_pty_home="${WORK_TMP}/sec042_pty_home"
  make_sandbox_home "$hist_pty_home"
  local hist_file="${hist_pty_home}/.bash_history"
  local hist_pty_rc=0
  HOME="$hist_pty_home" HISTFILE="$hist_file" python3 -c '
import os, pty, select, subprocess, sys, time
master, slave = pty.openpty()
proc = subprocess.Popen(
    ["bash", "--norc", "--noprofile", "-i"],
    stdin=slave, stdout=slave, stderr=slave,
    close_fds=True, start_new_session=True,
)
os.close(slave)
time.sleep(0.1)
os.write(master, f"source {sys.argv[1]}\n".encode())
os.write(master, b"MY_PASSWORD=supersecret123\n")
os.write(master, b"MY_TOKEN=tok_secret_999\n")
os.write(master, b"echo safe_history_cmd\n")
os.write(master, b"history -a\nexit\n")
deadline = time.time() + 5
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            if not os.read(master, 4096):
                break
        except OSError:
            break
    elif proc.poll() is not None:
        break
rc = proc.wait(timeout=5)
os.close(master)
raise SystemExit(rc)
' "$history_sh" >/dev/null 2>&1 || hist_pty_rc=$?
  assert_exit_code 0 "$hist_pty_rc" "SEC-042: interactive bash PTY HISTIGNORE test exits 0"
  assert_file_exists "$hist_file" "SEC-042: interactive bash writes non-secret commands to HISTFILE"
  if [[ -f "$hist_file" ]]; then
    local hf_content
    hf_content="$(cat "$hist_file")"
    assert_contains "safe_history_cmd" "$hf_content" "SEC-042: HISTIGNORE preserves normal commands in HISTFILE"
    assert_not_contains "supersecret123" "$hf_content" "SEC-042: HISTIGNORE suppresses PASSWORD= command from HISTFILE"
    assert_not_contains "tok_secret_999" "$hf_content" "SEC-042: HISTIGNORE suppresses TOKEN= command from HISTFILE"
  fi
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
