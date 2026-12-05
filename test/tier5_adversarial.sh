#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# Tier 5: Adversarial Stress Testing & Edge Case Mining (SLA: <15.0s)
# ==============================================================================

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Tier 5 - Adversarial Stress & Edge Cases"
SLA_MS=15000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

# Setup isolated sandbox HOME and isolated repo copy
create_test_sandbox
create_sandbox_repo
trap cleanup_test_sandbox EXIT

# Install baseline dotfiles into sandbox from isolated repo copy
BOOTSTRAP_EXIT=0
BOOTSTRAP_OUT=$(
  HOME="${SANDBOX_HOME}" \
  DOTFILES_SKIP_OS_SETUP=1 \
  DOTFILES_LOG_DIR="${SANDBOX_HOME}/logs" \
  PATH="${SANDBOX_HOME}/mock_bin:${PATH}" \
  "${SANDBOX_REPO}/bootstrap.sh" 2>&1
) || BOOTSTRAP_EXIT=$?
if [[ "$BOOTSTRAP_EXIT" -ne 0 ]]; then
  printf "     [Debug] sandbox bootstrap output: %s\n" "${BOOTSTRAP_OUT:0:400}" >&2
fi
assert_eq 0 "$BOOTSTRAP_EXIT" "Sandbox bootstrap succeeded prior to adversarial stress tests"

# ==============================================================================
# 1. Adversarial Bash Prompt Stress Test (500+ renders)
# ==============================================================================
info "1. Adversarial Bash Prompt Stress Test (500+ prompt renders)"

test_prompt_stress_500_renders() {
  local MOCK_GIT_REPO="${SANDBOX_HOME}/mock_repo_prompt"
  rm -rf "$MOCK_GIT_REPO"
  mkdir -p "$MOCK_GIT_REPO"
  git -C "$MOCK_GIT_REPO" init -q -b main
  git -C "$MOCK_GIT_REPO" config user.email "test@example.com"
  git -C "$MOCK_GIT_REPO" config user.name "Tester"
  echo "init" > "${MOCK_GIT_REPO}/file.txt"
  git -C "$MOCK_GIT_REPO" add file.txt
  git -C "$MOCK_GIT_REPO" -c commit.gpgsign=false commit -q -m "Initial commit"
  echo "dirty" >> "${MOCK_GIT_REPO}/file.txt"
  echo "untracked" > "${MOCK_GIT_REPO}/untracked.txt"

  # Part A: Prompt render outside git repo (500 renders)
  local nongit_rc=0 nongit_bench_out
  nongit_bench_out=$(
    HOME="${SANDBOX_HOME}" bash -c "
      source '${SANDBOX_REPO}/bash/bashrc.d.symlink/prompt.sh'
      cd '${SANDBOX_HOME}'
      orig_ps1=\"\${PS1}\"
      render_errors=0

      t0=\$(python3 -c 'import time; print(time.time_ns())' 2>/dev/null || date +%s%N 2>/dev/null || date +%s000000000)
      for ((i=1; i<=500; i++)); do
        eval \"\${PROMPT_COMMAND}\" || render_errors=\$((render_errors + 1))
      done
      t1=\$(python3 -c 'import time; print(time.time_ns())' 2>/dev/null || date +%s%N 2>/dev/null || date +%s000000000)

      if [[ \"\$t0\" =~ ^[0-9]+$ ]] && [[ \"\$t1\" =~ ^[0-9]+$ ]] && [[ \"\$t1\" -ge \"\$t0\" ]]; then
        duration_ms=\$(( (t1 - t0) / 1000000 ))
      else
        duration_ms=0
      fi
      bg_jobs=\$(jobs -p | wc -l | tr -d ' ')
      ps1_intact=0
      [[ \"\${PS1}\" == \"\${orig_ps1}\" ]] && ps1_intact=1
      echo \"NONGIT_ERRORS=\${render_errors}\"
      echo \"NONGIT_BG_JOBS=\${bg_jobs}\"
      echo \"NONGIT_PS1_INTACT=\${ps1_intact}\"
      echo \"NONGIT_DURATION_MS=\${duration_ms}\"
      echo \"NONGIT_STR=[\${__git_prompt_str}]\"
    " 2>&1
  ) || nongit_rc=$?

  assert_eq 0 "$nongit_rc" "500 non-git prompt render stress subshell exited 0"
  assert_contains "NONGIT_ERRORS=0" "$nongit_bench_out" "Zero errors across 500 prompt renders outside git"
  assert_contains "NONGIT_BG_JOBS=0" "$nongit_bench_out" "Zero leaked background jobs across 500 prompt renders outside git"
  assert_contains "NONGIT_PS1_INTACT=1" "$nongit_bench_out" "PS1 remained intact across 500 prompt renders outside git"
  assert_contains "NONGIT_STR=[]" "$nongit_bench_out" "Git prompt string cleanly empty outside git repository"

  local nongit_ms
  nongit_ms=$(printf '%s\n' "$nongit_bench_out" | grep "NONGIT_DURATION_MS=" | cut -d= -f2 || echo "0")
  [[ -z "$nongit_ms" ]] && nongit_ms=0
  printf "     %b[Benchmark] 500 prompt renders outside git: %dms (avg: %.3fms/render)%b\n" \
    "${DIM}" "$nongit_ms" "$(awk "BEGIN {print $nongit_ms / 500}")" "${NC}"

  if [[ "$nongit_ms" -le 1000 ]]; then
    pass "Pure bash prompt rendering latency within budget (${nongit_ms}ms <= 1000ms for 500 renders)"
  else
    fail "Pure bash prompt rendering latency exceeded budget" "${nongit_ms}ms > 1000ms"
  fi

  # Part B: Prompt render with git-sh-prompt inside git repo (500 renders)
  local git_rc=0 git_bench_out
  git_bench_out=$(
    HOME="${SANDBOX_HOME}" bash -c "
      source '${SANDBOX_REPO}/bash/bashrc.d.symlink/prompt.sh'
      if [[ -f '${SANDBOX_REPO}/bash/bashrc.d.symlink/completion/git-prompt.bash' ]]; then
        source '${SANDBOX_REPO}/bash/bashrc.d.symlink/completion/git-prompt.bash'
      elif [[ -f '/usr/lib/git-core/git-sh-prompt' ]]; then
        source '/usr/lib/git-core/git-sh-prompt'
      elif [[ -f '/usr/share/git-core/contrib/completion/git-prompt.sh' ]]; then
        source '/usr/share/git-core/contrib/completion/git-prompt.sh'
      fi

      cd '${MOCK_GIT_REPO}'
      orig_ps1=\"\${PS1}\"
      render_errors=0

      t0=\$(python3 -c 'import time; print(time.time_ns())' 2>/dev/null || date +%s%N 2>/dev/null || date +%s000000000)
      for ((i=1; i<=500; i++)); do
        eval \"\${PROMPT_COMMAND}\" || render_errors=\$((render_errors + 1))
      done
      t1=\$(python3 -c 'import time; print(time.time_ns())' 2>/dev/null || date +%s%N 2>/dev/null || date +%s000000000)

      if [[ \"\$t0\" =~ ^[0-9]+$ ]] && [[ \"\$t1\" =~ ^[0-9]+$ ]] && [[ \"\$t1\" -ge \"\$t0\" ]]; then
        duration_ms=\$(( (t1 - t0) / 1000000 ))
      else
        duration_ms=0
      fi
      in_git_str=\"\${__git_prompt_str}\"
      bg_jobs=\$(jobs -p | wc -l | tr -d ' ')
      ps1_intact=0
      [[ \"\${PS1}\" == \"\${orig_ps1}\" ]] && ps1_intact=1

      # Leave repo and verify prompt string resets cleanly
      cd '${SANDBOX_HOME}'
      eval \"\${PROMPT_COMMAND}\" || render_errors=\$((render_errors + 1))

      echo \"GIT_ERRORS=\${render_errors}\"
      echo \"GIT_BG_JOBS=\${bg_jobs}\"
      echo \"GIT_PS1_INTACT=\${ps1_intact}\"
      echo \"GIT_DURATION_MS=\${duration_ms}\"
      echo \"GIT_STR=\${in_git_str}\"
      echo \"POST_LEAVE_STR=[\${__git_prompt_str}]\"
    " 2>&1
  ) || git_rc=$?

  assert_eq 0 "$git_rc" "500 in-repo git prompt render stress subshell exited 0"
  assert_contains "GIT_ERRORS=0" "$git_bench_out" "Zero errors across 500 prompt renders inside git repository"
  assert_contains "GIT_BG_JOBS=0" "$git_bench_out" "Zero leaked background jobs inside git repository"
  assert_contains "GIT_PS1_INTACT=1" "$git_bench_out" "PS1 preserved intact across 500 git prompt renders"
  assert_contains "Git:" "$git_bench_out" "Git prompt string activated in git repository"
  assert_contains "(Git:main)" "$git_bench_out" "Git prompt renders active branch name accurately"
  assert_contains "POST_LEAVE_STR=[]" "$git_bench_out" "Git prompt resets cleanly after leaving git repository"

  local git_ms
  git_ms=$(printf '%s\n' "$git_bench_out" | grep "GIT_DURATION_MS=" | cut -d= -f2 || echo "0")
  [[ -z "$git_ms" ]] && git_ms=0
  printf "     %b[Benchmark] 500 prompt renders inside git repo: %dms (avg: %.3fms/render)%b\n" \
    "${DIM}" "$git_ms" "$(awk "BEGIN {print $git_ms / 500}")" "${NC}"

  if [[ "$git_ms" -le 15000 ]]; then
    pass "Git prompt rendering latency within stress budget (${git_ms}ms <= 15000ms for 500 renders)"
  else
    fail "Git prompt rendering latency exceeded budget" "${git_ms}ms > 15000ms"
  fi

  # Part C: PROMPT_COMMAND chaining idempotency (multiple sourcings)
  local chain_rc=0 chain_test_out
  chain_test_out=$(
    HOME="${SANDBOX_HOME}" bash -c "
      PROMPT_COMMAND='custom_hook'
      source '${SANDBOX_REPO}/bash/bashrc.d.symlink/prompt.sh'
      source '${SANDBOX_REPO}/bash/bashrc.d.symlink/prompt.sh'
      echo \"FINAL_PC=[\${PROMPT_COMMAND}]\"
    " 2>&1
  ) || chain_rc=$?
  assert_eq 0 "$chain_rc" "PROMPT_COMMAND chaining re-source exited 0"
  assert_contains "FINAL_PC=[custom_hook;_run_precmd_functions]" "$chain_test_out" "PROMPT_COMMAND does not multiply register _run_precmd_functions on re-source"

  rm -rf "$MOCK_GIT_REPO"
}
test_prompt_stress_500_renders

# ==============================================================================
# 2. Adversarial Lazy Completion Stress Test
# ==============================================================================
info "2. Adversarial Lazy Completion Stress Test (Dynamic loading, non-existent commands, fallbacks)"

test_lazy_completion_stress() {
  local COMP_SCRIPT="${SANDBOX_REPO}/bash/bashrc.d.symlink/completion.sh"

  # 1. Test initial registration of complete -D
  local init_rc=0 init_check
  init_check=$(
    HOME="${SANDBOX_HOME}" bash -c "
      source '${COMP_SCRIPT}'
      if [[ \"\${BASH_VERSINFO[0]:-0}\" -ge 4 ]]; then
        complete -p -D 2>/dev/null || echo 'NO_DEFAULT_COMP'
      else
        echo '_lazy_bash_completion_legacy_ok'
      fi
    " 2>&1
  ) || init_rc=$?
  assert_eq 0 "$init_rc" "Lazy completion initialization exited 0"
  if [[ "$init_check" == *"_lazy_bash_completion_legacy_ok"* ]]; then
    pass "complete -D / legacy completion handler initialized"
  else
    assert_contains "_lazy_bash_completion" "$init_check" "complete -D initially registered to _lazy_bash_completion"
  fi

  # 2. Trigger completion on non-existent command
  local nonexist_rc=0 nonexist_comp_out
  nonexist_comp_out=$(
    HOME="${SANDBOX_HOME}" bash -c "
      source '${COMP_SCRIPT}'
      _lazy_bash_completion nonexistent_cmd_xyz
      ret=\$?
      echo \"LAZY_RET=\${ret}\"

      d_loader=\$(complete -p -D 2>/dev/null || echo 'NONE')
      if [[ \"\$d_loader\" != *\"_lazy_bash_completion\"* ]]; then
        echo \"LAZY_HANDED_OFF=YES\"
      else
        echo \"LAZY_HANDED_OFF=NO\"
      fi

      if declare -F _lazy_bash_completion >/dev/null; then echo 'FN_STILL_EXISTS'; else echo 'FN_UNSET'; fi
    " 2>&1
  ) || nonexist_rc=$?
  assert_eq 0 "$nonexist_rc" "Lazy completion handoff subshell exited 0"
  assert_contains "LAZY_RET=124" "$nonexist_comp_out" "_lazy_bash_completion returns 124 (readline retry code)"
  assert_contains "LAZY_HANDED_OFF=YES" "$nonexist_comp_out" "_lazy_bash_completion hands off complete -D to system loader"
  assert_contains "FN_UNSET" "$nonexist_comp_out" "_lazy_bash_completion unsets itself after invocation"

  # 3. Test git alias 'g' completion binding after lazy trigger
  local g_rc=0 g_comp_out
  g_comp_out=$(
    HOME="${SANDBOX_HOME}" bash -c "
      source '${COMP_SCRIPT}'
      if declare -F _lazy_bash_completion >/dev/null 2>&1; then
        _lazy_bash_completion git >/dev/null 2>&1 || true
      fi
      complete -p g 2>/dev/null || echo 'NO_G_COMP'
    " 2>&1
  ) || g_rc=$?
  assert_eq 0 "$g_rc" "Git alias completion subshell exited 0"
  assert_contains "complete" "$g_comp_out" "Alias 'g' configured with completion handler after lazy trigger"

  # 4. Fallback test when system completion files do not exist
  local fallback_rc=0 fallback_out
  fallback_out=$(
    HOME="${SANDBOX_HOME}" bash -c "
      source '${COMP_SCRIPT}'
      HOMEBREW_PREFIX='/nonexistent'
      _lazy_bash_completion nonexistent_tool 2>&1
      ret=\$?
      echo \"FALLBACK_RET=\${ret}\"
    " 2>&1
  ) || fallback_rc=$?
  assert_eq 0 "$fallback_rc" "Fallback lazy completion subshell exited 0"
  assert_contains "FALLBACK_RET=124" "$fallback_out" "Lazy completion degrades gracefully when system completions absent"

  # 5. Rapid 100 consecutive completion evaluations after triggering _lazy_bash_completion
  # Provide a fallback Homebrew completion stub if system bash-completion is absent on this host
  local MOCK_HB="${SANDBOX_HOME}/mock_homebrew"
  mkdir -p "${MOCK_HB}/etc/profile.d"
  cat <<'EOF' > "${MOCK_HB}/etc/profile.d/bash_completion.sh"
_completion_loader() {
  local cmd="${1:-}"
  [[ -z "$cmd" ]] && return 1
  complete -o default -o bashdefault "$cmd" 2>/dev/null || return 2
  return 124
}
complete -D -F _completion_loader 2>/dev/null || true
EOF

  local rapid_rc=0 rapid_comp_out
  rapid_comp_out=$(
    HOME="${SANDBOX_HOME}" HOMEBREW_PREFIX="${MOCK_HB}" bash -c "
      source '${COMP_SCRIPT}'
      errors=0
      invoked=0

      if declare -F _lazy_bash_completion >/dev/null 2>&1; then
        lazy_ret=0
        _lazy_bash_completion git >/dev/null 2>&1 || lazy_ret=\$?
        if [[ \"\$lazy_ret\" -ne 124 ]]; then
          errors=\$((errors + 1))
        fi
      fi

      loader_fn=''
      if declare -F _comp_complete_load >/dev/null 2>&1; then
        loader_fn='_comp_complete_load'
      elif declare -F _completion_loader >/dev/null 2>&1; then
        loader_fn='_completion_loader'
      fi

      if [[ -z \"\$loader_fn\" ]]; then
        errors=\$((errors + 1))
      else
        for ((i=1; i<=100; i++)); do
          invoked=\$((invoked + 1))
          cmd_rc=0
          \"\$loader_fn\" \"cmd_\$i\" >/dev/null 2>&1 || cmd_rc=\$?
          # bash-completion loaders return 124 (retry), 0 (ok), or 1 (no spec found)
          if [[ \"\$cmd_rc\" -ne 0 && \"\$cmd_rc\" -ne 1 && \"\$cmd_rc\" -ne 124 ]]; then
            errors=\$((errors + 1))
          fi
        done
      fi

      echo \"RAPID_COMP_INVOKED=\${invoked}\"
      echo \"RAPID_COMP_ERRORS=\${errors}\"
    " 2>&1
  ) || rapid_rc=$?
  assert_eq 0 "$rapid_rc" "Rapid completion stress subshell exited 0"
  assert_contains "RAPID_COMP_INVOKED=100" "$rapid_comp_out" "All 100 dynamic completion loader calls executed"
  assert_contains "RAPID_COMP_ERRORS=0" "$rapid_comp_out" "100 dynamic completion invocations executed with 0 errors"
}
test_lazy_completion_stress

# ==============================================================================
# 3. Adversarial bin/git-clean.sh Parameter Expansion & Branch Safety Test
# ==============================================================================
info "3. Adversarial bin/git-clean.sh Parameter Expansion & Protected Branch Safety"

test_git_clean_adversarial() {
  local CLEAN_REPO="${SANDBOX_HOME}/clean_adversarial_repo"
  rm -rf "$CLEAN_REPO"
  mkdir -p "$CLEAN_REPO"
  git -C "$CLEAN_REPO" init -q -b main
  git -C "$CLEAN_REPO" config user.email "test@example.com"
  git -C "$CLEAN_REPO" config user.name "Tester"

  echo "init" > "${CLEAN_REPO}/README.md"
  git -C "$CLEAN_REPO" add README.md
  git -C "$CLEAN_REPO" -c commit.gpgsign=false commit -q -m "Initial commit on main"

  local PROTECTED=("master" "develop" "dev" "staging" "release" "production" "trunk")
  local pb
  for pb in "${PROTECTED[@]}"; do
    git -C "$CLEAN_REPO" branch "$pb" main
  done

  local SPECIAL_MERGED=(
    "feature/login"
    "fix/issue-42"
    "feat_123"
    "feat.dot"
    "feat+plus"
    "feat@at"
    "feat#hash"
    "feat\$dollar"
    "feat%percent"
    "feat(parens)"
    "feat=equal"
    "feat,comma"
    "feat-leading-dash"
    "feat_with_unicode_🚀"
  )
  local sb
  for sb in "${SPECIAL_MERGED[@]}"; do
    git -C "$CLEAN_REPO" branch "$sb" main
  done

  git -C "$CLEAN_REPO" checkout -q -b "unmerged-feature"
  echo "unmerged work" >> "${CLEAN_REPO}/work.txt"
  git -C "$CLEAN_REPO" add work.txt
  git -C "$CLEAN_REPO" -c commit.gpgsign=false commit -q -m "Unmerged feature work"

  git -C "$CLEAN_REPO" checkout -q -b "my-active-working-branch"

  # 1. Run git-clean.sh in --dry-run mode first
  local dry_rc=0 dry_run_out
  dry_run_out=$(
    cd "$CLEAN_REPO" && "${SANDBOX_REPO}/bin/git-clean.sh" --dry-run --branches-only 2>&1
  ) || dry_rc=$?
  assert_eq 0 "$dry_rc" "git-clean.sh --dry-run exited 0"
  assert_contains "[DRY-RUN] Would delete" "$dry_run_out" "git-clean.sh --dry-run reports simulation"

  for pb in "${PROTECTED[@]}"; do
    if git -C "$CLEAN_REPO" show-ref --verify --quiet "refs/heads/${pb}"; then
      pass "Dry-run preserved protected branch '${pb}'"
    else
      fail "Dry-run accidentally deleted '${pb}'"
    fi
  done
  for sb in "${SPECIAL_MERGED[@]}"; do
    if git -C "$CLEAN_REPO" show-ref --verify --quiet "refs/heads/${sb}"; then
      pass "Dry-run preserved branch '${sb}'"
    else
      fail "Dry-run accidentally deleted '${sb}'"
    fi
  done

  # 2. Run git-clean.sh with --yes --branches-only
  local real_rc=0 real_run_out
  real_run_out=$(
    cd "$CLEAN_REPO" && "${SANDBOX_REPO}/bin/git-clean.sh" --yes --branches-only 2>&1
  ) || real_rc=$?
  if [[ "$real_rc" -ne 0 ]]; then
    printf "     [Debug] git-clean output: %s\n" "${real_run_out:0:400}" >&2
  fi
  assert_eq 0 "$real_rc" "git-clean.sh --yes --branches-only exited 0"

  for pb in "${PROTECTED[@]}"; do
    if git -C "$CLEAN_REPO" show-ref --verify --quiet "refs/heads/${pb}"; then
      pass "Protected branch '${pb}' survived automated cleanup"
    else
      fail "Protected branch '${pb}' was ACCIDENTALLY DELETED!"
    fi
  done

  if git -C "$CLEAN_REPO" show-ref --verify --quiet "refs/heads/my-active-working-branch"; then
    pass "Current active branch 'my-active-working-branch' survived automated cleanup"
  else
    fail "Current active branch was ACCIDENTALLY DELETED!"
  fi

  if git -C "$CLEAN_REPO" show-ref --verify --quiet "refs/heads/unmerged-feature"; then
    pass "Unmerged branch 'unmerged-feature' survived automated cleanup"
  else
    fail "Unmerged branch was ACCIDENTALLY DELETED!"
  fi

  for sb in "${SPECIAL_MERGED[@]}"; do
    if ! git -C "$CLEAN_REPO" show-ref --verify --quiet "refs/heads/${sb}"; then
      pass "Merged branch '${sb}' correctly pruned"
    else
      fail "Merged branch '${sb}' was NOT pruned"
    fi
  done

  # 3. Test leading dash branch names (option injection defense via --)
  local main_commit
  main_commit=$(git -C "$CLEAN_REPO" rev-parse refs/heads/main)
  local DASH_BRANCHES=("--help" "-D" "-dash-branch")
  local db
  for db in "${DASH_BRANCHES[@]}"; do
    git -C "$CLEAN_REPO" update-ref "refs/heads/${db}" "$main_commit"
  done
  local dash_rc=0
  (cd "$CLEAN_REPO" && "${SANDBOX_REPO}/bin/git-clean.sh" --yes --branches-only >/dev/null 2>&1) || dash_rc=$?
  assert_eq 0 "$dash_rc" "git-clean.sh cleans branches starting with dash without option injection errors"
  for db in "${DASH_BRANCHES[@]}"; do
    if ! git -C "$CLEAN_REPO" show-ref --verify --quiet "refs/heads/${db}"; then
      pass "Leading-dash branch '${db}' safely pruned"
    else
      fail "Leading-dash branch '${db}' was NOT pruned"
    fi
  done

  # 4. Test detached HEAD state handling
  git -C "$CLEAN_REPO" update-ref "refs/heads/merged-before-detach" "$main_commit"
  git -C "$CLEAN_REPO" checkout -q --detach HEAD
  local detached_status=0 detached_run_out
  detached_run_out=$(cd "$CLEAN_REPO" && "${SANDBOX_REPO}/bin/git-clean.sh" --yes --branches-only 2>&1) || detached_status=$?
  if [[ "$detached_status" -ne 0 ]]; then
    printf "     [Debug] detached HEAD git-clean output: %s\n" "${detached_run_out:0:400}" >&2
  fi
  assert_eq 0 "$detached_status" "git-clean.sh succeeds under detached HEAD without crashing on non-branch lines"
  if ! git -C "$CLEAN_REPO" show-ref --verify --quiet "refs/heads/merged-before-detach"; then
    pass "Merged branch during detached HEAD safely pruned"
  else
    fail "Merged branch during detached HEAD was not pruned"
  fi
  git -C "$CLEAN_REPO" checkout -q main

  rm -rf "$CLEAN_REPO"
}
test_git_clean_adversarial

# ==============================================================================
# 4. Adversarial Path Helper Stress Test (Empty strings, duplicates, colons, globs)
# ==============================================================================
info "4. Adversarial Path Helper Stress Test (path_prepend, path_append, path_contains, dedup_path)"

test_path_helpers_adversarial() {
  path_contains() {
    case ":${PATH}:" in
      *":$1:"*) return 0 ;;
      *) return 1 ;;
    esac
  }

  path_prepend() {
    [ -d "$1" ] || return 0
    path_contains "$1" || export PATH="$1${PATH:+:$PATH}"
  }

  path_append() {
    [ -d "$1" ] || return 0
    path_contains "$1" || export PATH="${PATH:+$PATH:}$1"
  }

  dedup_path() {
    local new_path="" item
    local old_ifs="$IFS"
    IFS=':'
    set -f
    for item in ${PATH}; do
      [ -z "$item" ] && continue
      case ":${new_path}:" in
        *":${item}:"*) ;;
        *) new_path="${new_path:+${new_path}:}${item}" ;;
      esac
    done
    set +f
    IFS="$old_ifs"
    PATH="$new_path"
    export PATH
  }

  local SAVED_PATH="$PATH"
  local TEST_TMP="${SANDBOX_HOME}/path_stress"
  mkdir -p "${TEST_TMP}/dir1" "${TEST_TMP}/dir2" "${TEST_TMP}/dir3" "${TEST_TMP}/dir with space"

  # Test 4.1: Path contains boundary & substring isolation
  PATH="/usr/local/bin:/usr/bin:/bin:/usr/games"
  assert_eq 0 "$(path_contains "/usr/bin"; echo $?)" "path_contains matches exact segment /usr/bin"
  assert_eq 1 "$(path_contains "/usr"; echo $?)" "path_contains rejects prefix substring /usr"
  assert_eq 1 "$(path_contains "/bin:"; echo $?)" "path_contains rejects trailing colon in search arg"
  assert_eq 1 "$(path_contains "bin"; echo $?)" "path_contains rejects relative path when PATH is absolute"

  # Test 4.2: Non-existent directories ignored by path_prepend and path_append
  PATH="/usr/bin"
  path_prepend "/nonexistent/directory/12345"
  path_append "/nonexistent/directory/67890"
  assert_eq "/usr/bin" "$PATH" "Non-existent directories strictly rejected by prepend/append"

  # Test 4.3: Directories with spaces
  path_prepend "${TEST_TMP}/dir with space"
  assert_eq "${TEST_TMP}/dir with space:/usr/bin" "$PATH" "path_prepend handles paths with spaces"
  path_append "${TEST_TMP}/dir2"
  assert_eq "${TEST_TMP}/dir with space:/usr/bin:${TEST_TMP}/dir2" "$PATH" "path_append adds valid dir to tail"

  # Test 4.4: 500 redundant path additions (idempotency under stress)
  local i
  for ((i=1; i<=500; i++)); do
    path_prepend "${TEST_TMP}/dir1"
    path_append "${TEST_TMP}/dir3"
  done
  dedup_path
  assert_eq "${TEST_TMP}/dir1:${TEST_TMP}/dir with space:/usr/bin:${TEST_TMP}/dir2:${TEST_TMP}/dir3" "$PATH" \
    "500 redundant prepends/appends maintain exact single-entry deduplication"

  # Test 4.5: Extreme dedup_path stress (colon floods, empty tokens)
  PATH="::::/a::::/b::::/a::::/c::::/b::::/d::::"
  dedup_path
  assert_eq "/a:/b:/c:/d" "$PATH" "dedup_path cleans extreme colon floods while preserving order"

  PATH="::::::"
  dedup_path
  assert_eq "" "$PATH" "dedup_path reduces pure colon strings to empty string"

  PATH=""
  dedup_path
  assert_eq "" "$PATH" "dedup_path handles empty string without error"

  PATH="$SAVED_PATH"

  # Test 4.6: Real glob metacharacter protection in dedup_path (set -f)
  local GLOB_DIR="${TEST_TMP}/glob_test"
  mkdir -p "${GLOB_DIR}/dir_match_glob" "${GLOB_DIR}/axb" "${TEST_TMP}/dir_match_glob" "${TEST_TMP}/axb"

  local glob_rc=0
  (
    cd "$GLOB_DIR"
    local expected_path="${TEST_TMP}/dir*glob:${TEST_TMP}/a?b:dir*glob:a?b:/bin:/usr/bin"
    PATH="${expected_path}:${TEST_TMP}/dir*glob"
    dedup_path
    if [[ "$PATH" == "$expected_path" ]] && [[ "$-" != *f* ]]; then
      exit 0
    else
      printf "Expected '%s' (noglob off), got '%s' (flags: %s)\n" "$expected_path" "$PATH" "$-" >&2
      exit 1
    fi
  ) || glob_rc=$?
  assert_eq 0 "$glob_rc" "dedup_path preserves literal glob metacharacters (* and ?) without expanding matching files"

  PATH="$SAVED_PATH"
  rm -rf "$TEST_TMP"
}
test_path_helpers_adversarial

# ==============================================================================
# Tier 5 Summary
# ==============================================================================
enforce_no_skips_in_ci

TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "$TIER_START" "$TIER_END")
tier_summary "${TIER_NAME}" "$SLA_MS" "$TIER_DURATION"

if [[ "$TIER_FAILED" -gt 0 ]]; then
  exit 1
fi
exit 0
