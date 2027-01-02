#!/usr/bin/env -S zsh -f
# Zi runs deferred loads in the foreground after the first prompt, so a download
# there leaves a prompt that does not answer. This test starts zshrc.zsh in an
# ordinary terminal and fails if a `curl` or `wget` download there keeps a typed
# command waiting, in Warp or outside it. It also fails if either one is started
# through `PATH`.
#
# It starts the real configuration in an interactive terminal that is neither a
# login shell nor an SSH session, with every tracked profile on, while `curl` and
# `wget` hang. A stand-in for Zi, which downloads nothing, evaluates `if:` and runs
# `atinit` and `atload` hooks of the Zi calls that zshrc.zsh makes there, the
# deferred ones after the first prompt. Then it types a command.
#
# It covers only the code that runs in that terminal on the computer that runs
# the test, not code for a login shell, an SSH session, or another system, nor
# network calls by a plugin's own code or by `atclone` and `atpull` hooks. It sees
# `curl` and `wget` only when they are found through `PATH`, and no other network
# client, such as `git`.
#
# The stand-in for Zi evaluates `if:` but ignores the result, and does not read
# `has:`, so it runs hooks whether or not the `if:` or `has:` condition holds. A
# hook that cannot run against the stand-ins fails the test. The check for hooks
# that did not run credits each hook to the last `zi` before it, so it is right only
# for hooks written directly in their Zi call.

emulate -L zsh
setopt errexit nounset pipefail extended_glob

readonly repo_root=${0:A:h:h}
readonly zsh_bin=${commands[zsh]:A}
readonly terminal=deferred-load
# A startup may take a while on a slow runner; an answer may not.
readonly startup_timeout_seconds=30
readonly answer_timeout_seconds=5

source $repo_root/tests/tracked-profiles.zsh

zmodload zsh/datetime zsh/zpty zsh/zselect
zmodload -F zsh/files b:zf_ln
tmpdir=$(mktemp -d)
readonly tmpdir
readonly loaded_file=$tmpdir/loaded
readonly output=$tmpdir/output
readonly started_file=$tmpdir/started
readonly shell_pid_file=$tmpdir/shell-pid
readonly hooks_file=$tmpdir/hooks
readonly hook_errors_file=$tmpdir/hook-errors

function stop_terminal {
  local pid command_line
  # Stop the shell first, so that it cannot start another stand-in.
  if [[ -s $shell_pid_file ]]; then
    kill -KILL $(<$shell_pid_file) 2>/dev/null || true
    rm -f -- $shell_pid_file
  fi
  if [[ -e $started_file ]]; then
    while read -r pid command_line; do
      kill -KILL $pid 2>/dev/null || true
    done <$started_file
  fi
  zpty -d $terminal 2>/dev/null || true
}

function clean_up {
  stop_terminal
  rm -rf -- $tmpdir
}
trap clean_up EXIT
# When a signal arrives inside nested functions, zsh skips the EXIT trap.
trap 'clean_up; exit 1' HUP INT TERM

function fail {
  if [[ -s $started_file ]]; then
    local -a started=(${(f)"$(<$started_file)"})
    print -ru2 -- "started: ${(j:; :)${(@)started#* }}"
  fi
  [[ ! -s $hook_errors_file ]] ||
    print -ru2 -- "hook errors:"$'\n'"$(<$hook_errors_file)"
  if [[ -s $output ]]; then
    print -ru2 -- 'last terminal output:'
    LC_ALL=C tr -d '\000-\010\013-\037' <$output >&2
    print -ru2
  fi
  print -ru2 -- "deferred load test failed: $1"
  # Not `return 1`: when errexit ends the script from inside a function, zsh
  # does not run the EXIT trap.
  exit 1
}

# Where Git can read the checkout, require that tests/tracked-profiles.zsh names
# exactly the tracked profiles. Git must not start a file system monitor that the
# checkout configures.
if [[ -e $repo_root/.git ]] && (( $+commands[git] )) &&
  tracked_files=$(
    env -i PATH=$PATH GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
      git -C $repo_root -c core.fsmonitor=false ls-files -z -- \
      ':(glob)profile.d/*.zshenv' ':(glob)profile.d/*.zshrc' 2>/dev/null
  )
then
  typeset -a found_profiles=( ${${(0)tracked_files}#profile.d/} )
  typeset -a unlisted_profiles=( ${found_profiles:|tracked_profiles} )
  typeset -a untracked_profiles=( ${tracked_profiles:|found_profiles} )
  (( ! $#unlisted_profiles )) ||
    fail "add these tracked profiles to tracked_profiles: ${(j:, :)unlisted_profiles}"
  (( ! $#untracked_profiles )) ||
    fail "remove these from tracked_profiles, as Git does not track them: ${(j:, :)untracked_profiles}"
else
  print -r -- 'skipped the check of the profile list: Git is missing or cannot read this checkout'
fi

readonly fixture_home=$tmpdir/home
readonly fixture_zdotdir=$fixture_home/.config/zsh
readonly fixture_zi=$fixture_home/.local/share/zi/bin
# The PATH policy keeps this directory first.
readonly fixture_bin=$fixture_home/.local/lib/secret-exec/bin
readonly system_bin=$tmpdir/system-bin
mkdir -p -- $fixture_zdotdir $fixture_zi $fixture_bin $fixture_home/.vite-plus $system_bin
mkdir -m 700 -- $fixture_home/run

ln -s -- $repo_root/zshenv.zsh $fixture_zdotdir/.zshenv
ln -s -- $repo_root/zshrc.zsh $fixture_zdotdir/.zshrc
for source_file in \
  environment.zsh profiles.zsh startup.zsh p10k-fancy.zsh p10k-plain.zsh
do
  ln -s -- $repo_root/$source_file $fixture_zdotdir/$source_file
done
# Link the tracked profiles without their `.disabled` markers, so that every one
# of them is on.
link_tracked_profiles $repo_root $fixture_zdotdir ||
  fail 'could not link the tracked profiles'

# zshrc.zsh asks Zi for `vivid` only where neither it nor `cargo` is installed,
# so offer every system program but those two.
for program in /usr/bin/*(N) /bin/*(N); do
  [[ ${program:t} == (cargo|vivid) || -h $system_bin/${program:t} ]] ||
    zf_ln -s -- $program $system_bin/${program:t}
done

# This stand-in for Zi loads no plugin. It runs the hooks of each call at once, or
# after the first prompt for a call with `wait`, in the order of the wait times.
cat >$fixture_zi/zi.zsh <<'EOF'
zmodload zsh/sched
autoload -Uz add-zsh-hook
ZI[PLUGINS_DIR]=$ZI[HOME_DIR]/plugins
typeset -ga zi_levels zi_kinds zi_wheres zi_codes

function zi {
  # The line of the caller, which identifies the call.
  local where=${funcfiletrace[1]:t} arg level= id=
  local -a atinit atload
  for arg; do
    case $arg in
      (wait*) level=${${arg#wait}#[:=]}; level=${level:-0} ;;
      (id-as[:=]*) id=${arg#id-as?} ;;
      # Zi evaluates this when it reads the call. Run the hooks either way.
      (if*) eval "${${arg#if}#[:=]}" || true ;;
      (atinit*|\!atinit*) atinit+=( "${${${arg#*atinit}#[:=]}#[\!+]}" ) ;;
      (atload*|\!atload*) atload+=( "${${${arg#*atload}#[:=]}#[\!+]}" ) ;;
    esac
  done
  # Zi makes the plugin's directory when it installs it; hooks write there.
  [[ -z $id ]] || command mkdir -p -- $ZI[PLUGINS_DIR]/$id

  local code
  for code in "${atinit[@]}"; do
    zi_step atinit $where $code
  done
  # The Elm plugin defines a function that downloads. Stand in for it.
  [[ " $* " != *' kraklin/elm.plugin.zsh '* ]] ||
    zi_step load $where 'function elm-completion-update { curl https://package.elm-lang.org/search.json }'
  for code in "${atload[@]}"; do
    zi_step atload $where $code
  done
}

# Run a step of a Zi call now, or queue it if the call has `wait`.
function zi_step {
  if [[ -z $level ]]; then
    zi_run "$@"
  else
    zi_levels+=( $level ) zi_kinds+=( $1 ) zi_wheres+=( $2 ) zi_codes+=( $3 )
  fi
}

function zi_run {
  [[ $1 != load ]] || { eval $3; return }
  local zi_kind=$1 zi_where=$2
  # A script from outside the fixture is stood in for, as the plugins are.
  function source {
    local zi_script=$1
    shift
    [[ $zi_script == (/opt|/usr)/* ]] || builtin source $zi_script "$@"
  }
  function command_not_found_handler {
    print -r -- "command not found: $1" >>|$HOOK_ERRORS_FILE
    return 127
  }
  eval $3 2>>|$HOOK_ERRORS_FILE ||
    print -r -- "$zi_where $zi_kind: failed with status $?" >>|$HOOK_ERRORS_FILE
  unfunction source command_not_found_handler
  print -r -- "$zi_where $zi_kind" >>|$HOOKS_FILE
}

function zi_run_deferred {
  : >|$LOADED_FILE
  local zi_level
  integer i
  for zi_level in ${(onu)zi_levels}; do
    for (( i = 1; i <= $#zi_levels; i++ )); do
      [[ $zi_levels[i] != $zi_level ]] || zi_run $zi_kinds[i] $zi_wheres[i] $zi_codes[i]
    done
  done
  typeset -g zi_deferred_done=1
}

function zi_first_prompt {
  add-zsh-hook -d precmd zi_first_prompt
  sched +1 zi_run_deferred
}
add-zsh-hook precmd zi_first_prompt

# Commands that the hooks take from Zi and from plugins.
function zicompinit_fast zicdreplay fast-theme { : }
EOF

# `curl` and `wget` record their process ID and command line, then hang.
for cli in curl wget; do
  print -rl -- \
    '#!/bin/sh' \
    'printf "%s %s %s\n" "$$" "${0##*/}" "$*" >>"$STARTED_FILE"' \
    'exec sleep 300' \
    >$fixture_bin/$cli
done

# The other programs that the hooks run answer at once.
cat >$fixture_bin/fnm <<'EOF'
#!/bin/sh
[ "$1" = env ] || exit 0
printf 'export PATH="%s/bin:$PATH"\n' "$HOME/fnm-multishell"
printf 'export FNM_MULTISHELL_PATH="%s"\n' "$HOME/fnm-multishell"
for name in VERSION_FILE_STRATEGY DIR LOGLEVEL NODE_DIST_MIRROR COREPACK_ENABLED \
  RESOLVE_ENGINES ARCH; do
  printf 'export FNM_%s="fixture"\n' "$name"
done
EOF
print -rl -- '#!/bin/sh' 'echo /usr/share/man' >$fixture_bin/manpath
print -rl -- '#!/bin/sh' 'echo "  runtime: /usr/share/nvim/runtime"' >$fixture_bin/nvim-qt
# Stand-ins for the SSH and GnuPG agents, so that no real one starts.
print -rl -- '#!/bin/sh' 'exit 0' >$fixture_bin/ssh-tpm-agent
print -rl -- '#!/bin/sh' 'exit 0' >$fixture_bin/gpg-connect-agent
print -rl -- '#!/bin/sh' "echo 'SSH_AUTH_SOCK=fixture; export SSH_AUTH_SOCK'" >$fixture_bin/ssh-agent
chmod +x $fixture_bin/*
print -r -- 'export VITE_PLUS_FIXTURE=1' >$fixture_home/.vite-plus/env

# There is no SSH_CONNECTION, so the configuration also runs what it keeps for a
# terminal outside SSH. Ubuntu's global zshrc runs compinit unless told not to,
# and its question about insecure directories would swallow the typed command.
# HOMEBREW_PREFIX keeps Homebrew's programs off PATH.
readonly -a fixture_env=(
  env -i
  HOME=$fixture_home
  ZDOTDIR=$fixture_zdotdir
  XDG_CONFIG_HOME=$fixture_home/.config
  XDG_CACHE_HOME=$fixture_home/.cache
  XDG_DATA_HOME=$fixture_home/.local/share
  XDG_STATE_HOME=$fixture_home/.local/state
  XDG_RUNTIME_DIR=$fixture_home/run
  GIT_CONFIG_GLOBAL=/dev/null
  HOMEBREW_PREFIX=$tmpdir/no-homebrew
  LC_ALL=C.UTF-8
  FIXTURE_BIN=$fixture_bin
  HOOKS_FILE=$hooks_file
  HOOK_ERRORS_FILE=$hook_errors_file
  LOADED_FILE=$loaded_file
  PATH=$fixture_bin:$system_bin
  SHELL_PID_FILE=$shell_pid_file
  STARTED_FILE=$started_file
  TERM=xterm-256color
  TMPDIR=$tmpdir
  skip_global_compinit=1
)

# Wait up to $1 seconds for the condition in the remaining arguments, while the
# terminal output is read so that the shell cannot block on it.
function wait_for {
  local -F deadline=$(( EPOCHREALTIME + $1 ))
  shift
  while true; do
    while zpty -r -t $terminal >>$output; do
      :
    done
    ! "$@" || return 0
    (( EPOCHREALTIME < deadline )) || return 1
    zselect -t 5 || true
  done
}

# The hooks that ran, as the line of their Zi call and their kind.
typeset -aU hooks_run

# Start a terminal with TERM_PROGRAM $1, where WARP_COMPAT is to be $2.
function check_deferred_load {
  local term_program=$1 warp=$2
  local label='outside Warp'
  (( ! warp )) || label='in Warp'

  rm -rf -- $fixture_home/.local/share/zi/plugins $loaded_file $started_file
  : >|$output >|$hooks_file >|$hook_errors_file

  # `exec` replaces the copy of this script that zpty forks. That copy would run
  # clean_up when its terminal closes.
  zpty -b $terminal "cd ${(q)fixture_home} && exec ${(@q)fixture_env} TERM_PROGRAM=$term_program \
    sh -c 'echo \$\$ >\"\$SHELL_PID_FILE\"; exec \"\$0\" -i' ${(q)zsh_bin}"

  wait_for $startup_timeout_seconds test -e $loaded_file ||
    fail "$label: the deferred loads did not start within $startup_timeout_seconds seconds"

  # The typed text differs from its answer, so an echo cannot pass for one.
  zpty -w $terminal '[[ $commands[curl] == $FIXTURE_BIN/curl && $commands[wget] == $FIXTURE_BIN/wget ]]; '\
'print -r -- "ANSWER=$(( 40 + 2 )):$(( ! $? )):$(( WARP_COMPAT )):${zi_deferred_done-0}:${+functions[elm-completion-update]}"'
  wait_for $answer_timeout_seconds env LC_ALL=C grep -Fq ANSWER=42: $output ||
    fail "$label: the terminal did not answer a command within $answer_timeout_seconds seconds of the deferred loads"
  wait_for $answer_timeout_seconds env LC_ALL=C grep -Fq ANSWER=42:1:$warp:1:1 $output ||
    fail "$label: expected both stand-ins on PATH, WARP_COMPAT $warp, the deferred loads done, and Elm loaded"

  # Give a downloader that was started in the background time to record itself.
  zselect -t 100 || true
  [[ ! -e $started_file ]] || fail "$label: curl or wget was started"
  [[ ! -s $hook_errors_file ]] || fail "$label: a hook did not run cleanly against the stand-ins"
  hooks_run+=( ${(f)"$(<$hooks_file)"} )
  stop_terminal
  print -r -- "$label: answered a command after the deferred loads"
}

check_deferred_load DeferredLoadTest 0
# With `~/.gnupg` the configuration takes its SSH socket from GnuPG and starts no
# SSH agent, so one terminal cannot reach both.
mkdir -m 700 -- $fixture_home/.gnupg
check_deferred_load WarpTerminal 1

# The hooks that zshrc.zsh writes, named as in hooks_run, so that a Zi call that
# this fixture does not reach cannot go unnoticed.
typeset -aU hooks_written completion_hooks
integer line_number=0 zi_line=0
for line in "${(@f)$(<$repo_root/zshrc.zsh)}"; do
  (( ++line_number ))
  for word in ${(Z+C+)line}; do
    [[ $word != zi ]] || zi_line=$line_number
    # The first pattern is for `atload:...`, quoted whole or in part, and the
    # second for `atload'...'`.
    [[ ${(Q)word} != (\!|)(#b)(at(init|load))(|[:=+]*) &&
      $word != (\!|)(#b)(at(init|load))[\'\"\$]* ]] ||
      hooks_written+=( ".zshrc:$zi_line $match[1]" )
    [[ ${(Q)word} != atload[:=+]##'zicompinit_fast; zicdreplay' ]] ||
      completion_hooks+=( ".zshrc:$zi_line atload" )
  done
done
# All but one run: zshrc.zsh loads system completions by one of two calls,
# depending on where the system keeps them.
typeset -a hooks_missed=( ${hooks_written:|hooks_run} )
(( $#hooks_missed == 1 )) ||
  fail "$#hooks_missed hooks in zshrc.zsh did not run, not one: ${(j:, :)hooks_missed}"
typeset -a other_hooks_missed=( ${hooks_missed:|completion_hooks} )
(( ! $#other_hooks_missed )) ||
  fail "the hook that did not run is not one that loads system completions: $other_hooks_missed"

print -r -- "deferred load checks passed: ran every hook in zshrc.zsh but $hooks_missed"
