#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# Tier 1: Static & Syntax Validation (SLA: <10.0s)
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Tier 1 - Static & Syntax Validation"
SLA_MS=25000
TIER_START=$(get_time_ns)

TIER1_TMP=""
cleanup_tier1() {
  if [[ -n "${TIER1_TMP}" && -d "${TIER1_TMP}" ]]; then
    rm -rf "${TIER1_TMP}"
  fi
}
trap cleanup_tier1 EXIT

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

# ------------------------------------------------------------------------------
# 1. Shell Script Syntax Validation (bash -n)
# ------------------------------------------------------------------------------
info "1. Validating Shell Script Syntax (bash -n)"

SHELL_FILES=()
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -n "$line" ]] && SHELL_FILES+=("$line")
done < <(
  find "${PROJECT_ROOT}" \
    -maxdepth 4 \
    \( -name "*.sh" -o -name "git-prompt.bash" -o -path "*/bash/*.symlink" \) \
    ! -path "*/.git/*" \
    ! -path "*/.agents/*" \
    ! -path "*/elpa/*" \
    ! -path "*/logs/*" \
    ! -name "*dir_colors.symlink" \
    ! -name "*inputrc.symlink" \
    -type f | LC_ALL=C sort
)

if [[ "${#SHELL_FILES[@]}" -eq 0 ]]; then
  fail "Shell script discovery" "found 0 shell scripts to validate"
else
  for file in "${SHELL_FILES[@]}"; do
    rel_path="${file#"${PROJECT_ROOT}/"}"
    bash_rc=0
    bash_err=$(bash -n "$file" 2>&1) || bash_rc=$?
    if [[ "$bash_rc" -eq 0 ]]; then
      pass "Shell syntax (bash -n): ${rel_path}"
    else
      fail "Shell syntax (bash -n): ${rel_path}" "syntax error: ${bash_err:0:200}"
    fi
  done
fi

# ------------------------------------------------------------------------------
# 2. Emacs Lisp Syntax Validation (S-expression parsing)
# ------------------------------------------------------------------------------
info "2. Validating Emacs Lisp Syntax (S-expression reader)"

if command -v emacs >/dev/null 2>&1; then
  ELISP_FILES=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] && ELISP_FILES+=("$line")
  done < <(
    find "${PROJECT_ROOT}/emacs" \
      -maxdepth 4 \
      \( -name "*.el" -o -name "emacs.symlink" \) \
      ! -path "*/elpa/*" \
      ! -path "*/auto-saves/*" \
      -type f | LC_ALL=C sort
  )

  if [[ "${#ELISP_FILES[@]}" -eq 0 ]]; then
    fail "Emacs Lisp file discovery" "found 0 Emacs Lisp files to validate"
  else
    EMACS_PARSE_SCRIPT='
(let ((errors nil)
      (count 0))
  (dolist (f command-line-args-left)
    (when (file-exists-p f)
      (setq count (1+ count))
      (condition-case err
          (with-temp-buffer
            (insert-file-contents f)
            (goto-char (point-min))
            (while (< (point) (point-max))
              (read (current-buffer))))
        (end-of-file nil)
        (error
         (push (format "%s: %s" (file-name-nondirectory f) (error-message-string err)) errors)))))
  (if errors
      (progn
        (dolist (e errors) (message "FAIL: %s" e))
        (kill-emacs 1))
    (message "OK:%d" count)))
'
    emacs_rc=0
    EMACS_OUTPUT=$(emacs -Q --batch --eval "${EMACS_PARSE_SCRIPT}" "${ELISP_FILES[@]}" 2>&1) || emacs_rc=$?
    if [[ "$emacs_rc" -eq 0 && "$EMACS_OUTPUT" == *"OK:"* ]]; then
      parsed_count="${EMACS_OUTPUT##*OK:}"
      parsed_count="${parsed_count%%$'\n'*}"
      if [[ "$parsed_count" =~ ^[0-9]+$ && "$parsed_count" -gt 0 ]]; then
        pass "Emacs Lisp syntax valid across all ${parsed_count} configuration files"
      else
        fail "Emacs Lisp syntax validation" "parsed_count was '${parsed_count}' (expected > 0)"
      fi
    else
      fail "Emacs Lisp syntax validation" "exit=${emacs_rc}: ${EMACS_OUTPUT:0:300}"
    fi
  fi
else
  skip "Emacs Lisp syntax validation" "emacs binary not found in PATH"
fi

# ------------------------------------------------------------------------------
# 3. SSH Configuration Syntax & Core Security Directives (ssh -F ssh/config -G)
# ------------------------------------------------------------------------------
info "3. Validating SSH Configuration Syntax and Security Directives"

SSH_CONFIG="${PROJECT_ROOT}/ssh/config"
if [[ -f "$SSH_CONFIG" ]]; then
  # Verify ssh/config contains no stale personal domain references
  if grep -qi 'm3drano' "$SSH_CONFIG"; then
    fail "SSH config domain hygiene" "found stale personal domain reference in ssh/config"
  else
    pass "SSH config contains no stale personal domain references"
  fi

  if grep -qE '^Include[[:space:]]+~/.ssh/config\.local$' "$SSH_CONFIG"; then
    pass "SSH config declares Include ~/.ssh/config.local"
  else
    fail "SSH config Include directive" "missing Include ~/.ssh/config.local"
  fi

  if command -v ssh >/dev/null 2>&1; then
    SSH_HOSTS=(
      "localhost"
      "example.com"
      "github.com"
      "gist.github.com"
    )
    for host in "${SSH_HOSTS[@]}"; do
      ssh_rc=0
      ssh_out=$(ssh -F "$SSH_CONFIG" -G "$host" 2>/dev/null) || ssh_rc=$?
      if [[ "$ssh_rc" -ne 0 ]]; then
        ssh_err=$(ssh -F "$SSH_CONFIG" -G "$host" 2>&1 || true)
        fail "SSH config syntax (${host})" "exit=${ssh_rc}: ${ssh_err:0:200}"
        continue
      fi
      pass "SSH config syntax validation: ${host}"

      # Assert core hardened directives across every tested host
      missing_directives=()
      for directive in \
        "forwardagent no" \
        "forwardx11 no" \
        "identitiesonly yes" \
        "passwordauthentication no" \
        "hashknownhosts yes"; do
        if ! printf '%s\n' "$ssh_out" | grep -qx "$directive"; then
          missing_directives+=("$directive")
        fi
      done
      if ! printf '%s\n' "$ssh_out" | grep -qxE 'stricthostkeychecking (ask|yes)'; then
        missing_directives+=("stricthostkeychecking ask|yes")
      fi

      if [[ "$host" == "github.com" || "$host" == "gist.github.com" ]]; then
        printf '%s\n' "$ssh_out" | grep -qx "controlmaster auto" || missing_directives+=("controlmaster auto")
        printf '%s\n' "$ssh_out" | grep -qx "controlpersist 300" || missing_directives+=("controlpersist 300")
      else
        printf '%s\n' "$ssh_out" | grep -qxE "controlmaster (no|false)" || missing_directives+=("controlmaster no|false")
        printf '%s\n' "$ssh_out" | grep -qx "controlpersist no" || missing_directives+=("controlpersist no")
      fi

      if [[ "${#missing_directives[@]}" -eq 0 ]]; then
        pass "SSH security & host directives enforced for ${host}"
      else
        fail "SSH security directives (${host})" "missing/weak: ${missing_directives[*]}"
      fi
    done
  else
    skip "SSH config validation" "ssh binary not found in PATH"
  fi

  # Check repository file permissions fail-closed (reject group/world writable modes like 664)
  if ssh_mode=$(get_file_mode "$SSH_CONFIG"); then
    if [[ "$ssh_mode" =~ ^(600|640|644)$ ]]; then
      pass "SSH config repository file mode (${ssh_mode}) is secure"
    else
      fail "SSH config file mode" "unexpected repository mode '${ssh_mode}' (expected 600, 640, or 644)"
    fi
  else
    fail "SSH config file mode" "unable to determine file mode via stat"
  fi
else
  fail "SSH config existence" "missing ${SSH_CONFIG}"
fi

# ------------------------------------------------------------------------------
# 4. Symlink Source Declarations & Integrity
# ------------------------------------------------------------------------------
info "4. Validating Symlink Sources and Target Naming Conventions"

if [[ ! -d "${PROJECT_ROOT}/screen" && -d "${PROJECT_ROOT}/tmux" && -f "${PROJECT_ROOT}/tmux/tmux.conf.symlink" ]]; then
  pass "Directory structure: screen/ migrated to tmux/ (tmux.conf.symlink present)"
else
  fail "Directory structure" "screen/ still present or tmux/tmux.conf.symlink missing"
fi

SYMLINK_SOURCES=()
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -n "$line" ]] && SYMLINK_SOURCES+=("$line")
done < <(find "${PROJECT_ROOT}" -maxdepth 2 -name "*.symlink" | LC_ALL=C sort)

EXPECTED_SYMLINKS=(
  "bash/bash_profile.symlink"
  "bash/bashrc.d.symlink"
  "bash/bashrc.symlink"
  "bash/dir_colors.symlink"
  "bash/inputrc.symlink"
  "bash/profile.symlink"
  "emacs/emacs.d.symlink"
  "emacs/emacs.symlink"
  "git/gitconfig.symlink"
  "git/gitignore_global.symlink"
  "misc/hushlogin.symlink"
  "misc/latexmkrc.symlink"
  "python/pdbrc.symlink"
  "python/pythonrc.symlink"
  "tmux/tmux.conf.symlink"
  "vi/vimrc.symlink"
)

assert_eq "${#EXPECTED_SYMLINKS[@]}" "${#SYMLINK_SOURCES[@]}" "Discovered exactly ${#EXPECTED_SYMLINKS[@]} *.symlink sources"

for sym_rel in "${EXPECTED_SYMLINKS[@]}"; do
  full_path="${PROJECT_ROOT}/${sym_rel}"
  if [[ -e "$full_path" ]]; then
    target_dotfile=".$(basename "${sym_rel%.symlink}")"
    pass "Symlink source present: ${sym_rel} -> \$HOME/${target_dotfile}"
  else
    fail "Symlink source missing: ${sym_rel}" "file not found"
  fi
done

# ------------------------------------------------------------------------------
# 5. Executable Permissions Bit Verification
# ------------------------------------------------------------------------------
info "5. Validating Executable (+x) Permissions on Scripts and Binaries"

EXECUTABLE_TARGETS=(
  "bootstrap.sh"
  "bin/epylint.sh"
  "bin/git-clean.sh"
  "ssh/install.sh"
  "os/Linux/install.sh"
  "os/Darwin/install.sh"
  "test/test_dotfiles.sh"
  "test/tier1_static.sh"
  "test/tier2_unit.sh"
  "test/tier3_integration.sh"
  "test/tier4_perf.sh"
  "test/tier5_adversarial.sh"
)

SEC_SCRIPT_COUNT=0
while IFS= read -r sec_file || [[ -n "$sec_file" ]]; do
  if [[ -n "$sec_file" ]]; then
    EXECUTABLE_TARGETS+=("${sec_file#"${PROJECT_ROOT}/"}")
    SEC_SCRIPT_COUNT=$((SEC_SCRIPT_COUNT + 1))
  fi
done < <(find "${PROJECT_ROOT}/test" -maxdepth 1 -name "security_*.sh" -type f | LC_ALL=C sort)

if [[ "$SEC_SCRIPT_COUNT" -eq 0 ]]; then
  fail "Security test discovery" "no test/security_*.sh files found"
fi

for exe_rel in "${EXECUTABLE_TARGETS[@]}"; do
  exe_full="${PROJECT_ROOT}/${exe_rel}"
  if [[ -f "$exe_full" && -x "$exe_full" ]]; then
    pass "Executable permission (+x) verified: ${exe_rel}"
  elif [[ -f "$exe_full" ]]; then
    fail "Executable permission (+x) missing: ${exe_rel}" "file is not executable"
  else
    fail "Required executable missing: ${exe_rel}" "file not found at ${exe_full}"
  fi
done

# ------------------------------------------------------------------------------
# 6. Additional Language & Config Syntax Checks (Python, Git, Perl, YAML)
# ------------------------------------------------------------------------------
info "6. Validating Python, Git, Perl, and YAML Configuration Syntax"

if command -v python3 >/dev/null 2>&1; then
  TIER1_TMP=$(mktemp -d -t dotfiles_tier1_XXXXXX 2>/dev/null || mktemp -d "/tmp/dotfiles_tier1_XXXXXX")
  py_rc=0
  py_err=$(PYTHONPYCACHEPREFIX="${TIER1_TMP}" python3 -m py_compile "${PROJECT_ROOT}/python/pythonrc.symlink" 2>&1) || py_rc=$?
  if [[ "$py_rc" -eq 0 ]]; then
    pass "Python syntax (py_compile): python/pythonrc.symlink"
  else
    fail "Python syntax (py_compile): python/pythonrc.symlink" "${py_err:0:200}"
  fi

  pdb_rc=0
  pdb_err=$(
    PYTHONPYCACHEPREFIX="${TIER1_TMP}" python3 - "${PROJECT_ROOT}/python/pdbrc.symlink" "${TIER1_TMP}/pdbrc_check.py" 2>&1 <<'PY'
import py_compile, re, sys
src, dst = sys.argv[1], sys.argv[2]
out_lines = []
with open(src, "r", encoding="utf-8") as fh:
    for line in fh:
        stripped = line.lstrip()
        if not stripped or stripped.startswith("#"):
            out_lines.append(line)
        else:
            m = re.match(r"^alias\s+[A-Za-z_][A-Za-z0-9_]*\s+(.*)$", line.rstrip("\r\n"))
            out_lines.append((m.group(1) if m else line.rstrip("\r\n")) + "\n")
with open(dst, "w", encoding="utf-8") as fh:
    fh.writelines(out_lines)
py_compile.compile(dst, doraise=True)
PY
  ) || pdb_rc=$?
  if [[ "$pdb_rc" -eq 0 ]]; then
    pass "Python syntax (py_compile): python/pdbrc.symlink"
  else
    fail "Python syntax (py_compile): python/pdbrc.symlink" "${pdb_err:0:200}"
  fi
else
  skip "Python syntax check" "python3 binary not found in PATH"
fi

if command -v git >/dev/null 2>&1; then
  git_rc=0
  git_err=$(git config --file "${PROJECT_ROOT}/git/gitconfig.symlink" --list 2>&1) || git_rc=$?
  if [[ "$git_rc" -eq 0 ]]; then
    pass "Git config syntax (git config --list): git/gitconfig.symlink"
  else
    fail "Git config syntax: git/gitconfig.symlink" "exit=${git_rc} ${git_err:0:200}"
  fi
else
  skip "Git config syntax check" "git binary not found in PATH"
fi

if command -v perl >/dev/null 2>&1; then
  perl_rc=0
  perl_err=$(perl -c "${PROJECT_ROOT}/misc/latexmkrc.symlink" 2>&1) || perl_rc=$?
  if [[ "$perl_rc" -eq 0 ]]; then
    pass "Perl syntax (perl -c): misc/latexmkrc.symlink"
  else
    fail "Perl syntax (perl -c): misc/latexmkrc.symlink" "${perl_err:0:200}"
  fi
else
  skip "Perl syntax check" "perl binary not found in PATH"
fi

YAML_PARSER=""
if command -v python3 >/dev/null 2>&1 && python3 -c "import yaml" >/dev/null 2>&1; then
  YAML_PARSER="python3"
elif [[ -x /usr/bin/python3 ]] && /usr/bin/python3 -c "import yaml" >/dev/null 2>&1; then
  YAML_PARSER="/usr/bin/python3"
elif command -v ruby >/dev/null 2>&1 && ruby -ryaml -e '' >/dev/null 2>&1; then
  YAML_PARSER="ruby"
fi

YAML_TARGETS=(
  ".github/workflows/ci.yml"
  ".github/dependabot.yml"
  ".pre-commit-config.yaml"
)

if [[ -n "$YAML_PARSER" ]]; then
  for yaml_rel in "${YAML_TARGETS[@]}"; do
    yaml_abs="${PROJECT_ROOT}/${yaml_rel}"
    if [[ ! -f "$yaml_abs" ]]; then
      fail "YAML existence: ${yaml_rel}" "file not found"
      continue
    fi
    yaml_rc=0
    yaml_err=""
    if [[ "$YAML_PARSER" == "ruby" ]]; then
      yaml_err=$(ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$yaml_abs" 2>&1) || yaml_rc=$?
    else
      yaml_err=$("$YAML_PARSER" -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1], "r", encoding="utf-8"))' "$yaml_abs" 2>&1) || yaml_rc=$?
    fi
    if [[ "$yaml_rc" -eq 0 ]]; then
      pass "YAML syntax valid (${YAML_PARSER}): ${yaml_rel}"
    else
      fail "YAML syntax valid (${YAML_PARSER}): ${yaml_rel}" "${yaml_err:0:200}"
    fi
  done
else
  skip "YAML syntax validation" "no YAML parser (PyYAML or Ruby YAML) available"
fi

# ------------------------------------------------------------------------------
# 7. ShellCheck & Format-String Security Lint
# ------------------------------------------------------------------------------
info "7. Running ShellCheck, Printf Format-String Audit, and Gitignore Checks"

if command -v shellcheck >/dev/null 2>&1; then
  SC_SH_FILES=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] && SC_SH_FILES+=("$line")
  done < <(
    find "${PROJECT_ROOT}" \
      -maxdepth 4 \
      -name "*.sh" \
      ! -path "*/.git/*" \
      ! -path "*/.agents/*" \
      ! -path "*/elpa/*" \
      ! -path "*/logs/*" \
      ! -name "git-prompt.bash" \
      -type f | LC_ALL=C sort
  )

  SC_SYMLINK_FILES=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] && SC_SYMLINK_FILES+=("$line")
  done < <(
    find "${PROJECT_ROOT}/bash" \
      -maxdepth 2 \
      -name "*.symlink" \
      ! -name "*dir_colors.symlink" \
      ! -name "*inputrc.symlink" \
      -type f | LC_ALL=C sort
  )

  sc_rc=0
  sc_out=""
  if [[ "${#SC_SH_FILES[@]}" -gt 0 ]]; then
    sc_out=$(shellcheck -S error "${SC_SH_FILES[@]}" 2>&1) || sc_rc=$?
  fi
  if [[ "$sc_rc" -eq 0 ]]; then
    pass "ShellCheck (-S error) clean across ${#SC_SH_FILES[@]} *.sh script(s)"
  else
    fail "ShellCheck (-S error) on *.sh scripts" "${sc_out:0:400}"
  fi

  sc_sym_rc=0
  sc_sym_out=""
  if [[ "${#SC_SYMLINK_FILES[@]}" -gt 0 ]]; then
    sc_sym_out=$(shellcheck -S error -s bash "${SC_SYMLINK_FILES[@]}" 2>&1) || sc_sym_rc=$?
  fi
  if [[ "$sc_sym_rc" -eq 0 ]]; then
    pass "ShellCheck (-S error -s bash) clean across ${#SC_SYMLINK_FILES[@]} bash/*.symlink file(s)"
  else
    fail "ShellCheck (-S error -s bash) on bash/*.symlink" "${sc_sym_out:0:400}"
  fi
else
  skip "ShellCheck static analysis" "shellcheck binary not found in PATH"
fi

# Fail-closed printf format-string audit across -maxdepth 4 (excludes vendored git-prompt.bash)
UNSAFE_PRINTF_MATCHES=()
while IFS= read -r script_file || [[ -n "$script_file" ]]; do
  [[ -z "$script_file" ]] && continue
  rel_path="${script_file#"${PROJECT_ROOT}/"}"
  matches=$(
    grep -n -E '^[[:space:]]*[^#]*\bprintf[[:space:]]+(-v[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]+)?"[^"]*\$[0-9A-Za-z_{]' \
      "$script_file" 2>/dev/null || true
  )
  if [[ -n "$matches" ]]; then
    while IFS= read -r mline; do
      [[ -n "$mline" ]] && UNSAFE_PRINTF_MATCHES+=("${rel_path}:${mline%%:*}")
    done <<< "$matches"
  fi
done < <(
  find "${PROJECT_ROOT}" \
    -maxdepth 4 \
    \( -name "*.sh" -o -path "*/bash/*.symlink" \) \
    ! -path "*/.git/*" \
    ! -path "*/.agents/*" \
    ! -path "*/elpa/*" \
    ! -path "*/logs/*" \
    ! -name "*dir_colors.symlink" \
    ! -name "*inputrc.symlink" \
    ! -name "git-prompt.bash" \
    -type f | LC_ALL=C sort
)

if [[ "${#UNSAFE_PRINTF_MATCHES[@]}" -eq 0 ]]; then
  pass "Printf format-string safety check passed (0 unsafe format strings)"
else
  fail "Printf format-string safety check" "unsafe printf format string(s) at: ${UNSAFE_PRINTF_MATCHES[*]}"
fi

# Verify that sensitive files are ignored by git in .gitignore
if grep -q "custom.el" "${PROJECT_ROOT}/.gitignore" && grep -q "secrets.sh" "${PROJECT_ROOT}/git/gitignore_global.symlink"; then
  pass "Security ignore rules: custom.el and secrets.sh ignored in .gitignore / gitignore_global"
else
  fail "Security ignore rules" "missing custom.el or secrets.sh in gitignore definitions"
fi

# ------------------------------------------------------------------------------
# Tier 1 Summary
# ------------------------------------------------------------------------------
enforce_no_skips_in_ci

TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "$TIER_START" "$TIER_END")
tier_summary "${TIER_NAME}" "$SLA_MS" "$TIER_DURATION"

if [[ "$TIER_FAILED" -gt 0 ]]; then
  exit 1
fi
exit 0
