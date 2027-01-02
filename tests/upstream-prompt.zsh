#!/usr/bin/env -S zsh -f
# Some of Powerlevel10k's built-in segments make the prompt wait for a cloud or
# project CLI. Start the real configuration with the real Powerlevel10k while
# those CLIs and the downloaders hang. Require `zsh -c true` and `zsh -lc true`
# to finish, and typed commands in a plain terminal, with and without `gcloud`,
# to answer promptly, all without any of those programs starting.
#
# UPSTREAM_PROMPT_THEME_DIR names the copy of Powerlevel10k to use. The required
# checks set it to one fixed version. UPSTREAM_PROMPT_THEME=newest fetches the
# newest version instead, as the weekly advisory run does. With neither, the test
# fails. tests/prompt-cloud.zsh checks which segments are enabled, offline.

emulate -L zsh
setopt errexit nounset pipefail

readonly repo_root=${0:A:h:h}
readonly zsh_bin=${commands[zsh]:A}
readonly terminal=upstream-prompt
# A plain startup may take a while on a slow runner; an answer may not.
readonly startup_timeout_seconds=30
readonly answer_timeout_seconds=5
# For a whole `zsh -c` or `zsh -lc` run.
readonly command_timeout_seconds=10
readonly project_id=fixture-project-id

source $repo_root/tests/tracked-profiles.zsh

zmodload zsh/datetime zsh/system zsh/zpty zsh/zselect
zmodload -F zsh/files b:zf_ln
tmpdir=$(mktemp -d)
readonly tmpdir
readonly started_file=$tmpdir/started
readonly shell_pid_file=$tmpdir/shell-pid
output=$tmpdir/output
integer command_pid=0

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

function stop_shells {
  (( command_pid == 0 )) || kill -KILL $command_pid 2>/dev/null || true
  command_pid=0
  stop_terminal
}

function clean_up {
  stop_shells
  rm -rf -- $tmpdir
}
trap clean_up EXIT
# When a signal arrives inside nested functions, zsh skips the EXIT trap.
trap 'clean_up; exit 1' HUP INT TERM

# Explain the failure on standard error. GitHub Actions reads some printed lines
# as commands to the runner. The output shown here is only text, so turn those
# commands off around it. The word that turns them on again is random, and is
# made after the tested shells have ended.
function fail {
  setopt localoptions nomultibyte
  local random_bytes byte token=
  if (( ${+GITHUB_ACTIONS} )); then
    stop_shells
    sysread -s 16 random_bytes </dev/urandom || true
    for byte in ${(s::)random_bytes}; do
      token+=${(l:2::0:)$(( [##16] #byte ))}
    done
    if (( $#token != 32 )); then
      print -ru2 -- 'upstream prompt test failed; its output is not shown, because /dev/urandom could not be read'
      exit 1
    fi
    print -ru2 -- "::stop-commands::$token"
  fi
  if [[ -e $started_file ]]; then
    local -a started=(${(f)"$(<$started_file)"})
    print -ru2 -- "started: ${(j:; :)${(@)started#* }}"
  fi
  if [[ -s $output ]]; then
    print -ru2 -- 'last terminal output:'
    LC_ALL=C tail -n 40 -- $output | LC_ALL=C tr -d '\000-\010\013-\037' >&2
    print -ru2
  fi
  print -ru2 -- "upstream prompt test failed: $1"
  [[ -z $token ]] || print -ru2 -- "::$token::"
  exit 1
}

if (( ${+UPSTREAM_PROMPT_THEME_DIR} )); then
  # A copy that was named and cannot be read fails the test; it is not skipped.
  [[ -r $UPSTREAM_PROMPT_THEME_DIR/powerlevel10k.zsh-theme ]] ||
    fail "UPSTREAM_PROMPT_THEME_DIR has no readable powerlevel10k.zsh-theme: ${(qqq)UPSTREAM_PROMPT_THEME_DIR}"
  readonly theme_dir=${UPSTREAM_PROMPT_THEME_DIR:A}
elif [[ ${UPSTREAM_PROMPT_THEME-} == newest ]]; then
  readonly theme_dir=$tmpdir/powerlevel10k
  env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
    git clone --quiet --depth=1 https://github.com/romkatv/powerlevel10k.git $theme_dir ||
    fail 'could not fetch Powerlevel10k'
else
  fail 'set UPSTREAM_PROMPT_THEME_DIR to a copy of Powerlevel10k, or UPSTREAM_PROMPT_THEME=newest to fetch the newest version'
fi

# Name the repository, so that Git does not report one that contains the copy.
theme_commit=$(env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  git --git-dir=$theme_dir/.git rev-parse --verify HEAD 2>/dev/null) ||
  theme_commit='unknown, because the copy is not a Git checkout'
print -r -- "Powerlevel10k commit: $theme_commit"

readonly fixture_home=$tmpdir/home
readonly fixture_zdotdir=$fixture_home/.config/zsh
readonly fixture_gcloud=$fixture_home/.config/gcloud
readonly fixture_zi=$fixture_home/.local/share/zi/bin
readonly fixture_project=$tmpdir/project
# The PATH policy keeps this directory first.
readonly fixture_bin=$fixture_home/.local/lib/secret-exec/bin
mkdir -p -- $fixture_zdotdir $fixture_gcloud/configurations $fixture_zi $fixture_bin \
  $fixture_project/.elasticbeanstalk
mkdir -m 700 -- $fixture_home/run

ln -s -- $repo_root/zshenv.zsh $fixture_zdotdir/.zshenv
for source_file in \
  zprofile.zsh zshrc.zsh environment.zsh profiles.zsh startup.zsh \
  p10k-fancy.zsh p10k-plain.zsh
do
  ln -s -- $repo_root/$source_file $fixture_zdotdir/$source_file
done
link_tracked_profiles $repo_root $fixture_zdotdir with-markers ||
  fail 'could not link the tracked profiles'
ln -s -- zprofile.zsh $fixture_zdotdir/.zprofile
ln -s -- zshrc.zsh $fixture_zdotdir/.zshrc

# Load only the theme from the plugins that the configuration asks Zi for.
print -rl -- \
  'function zi { [[ " $* " != *" @romkatv "* ]] || source "$THEME_FILE" }' \
  'function zicompinit_fast { autoload -Uz compinit; compinit -D }' \
  'function zicdreplay { : }' \
  >$fixture_zi/zi.zsh

# Each stand-in records its process ID and command line, then hangs. `curl` and
# `wget` are here so that a download at startup fails the test too.
readonly -a stand_ins=(az curl eb gcloud kubectl stack task wget)
for cli in $stand_ins; do
  print -rl -- \
    '#!/bin/sh' \
    'printf "%s %s %s\n" "$$" "${0##*/}" "$*" >>"$STARTED_FILE"' \
    'exec sleep 300' \
    >$fixture_bin/$cli
  chmod +x $fixture_bin/$cli
done

# In this project directory, each built-in segment for one of those CLIs would
# start it. The one for Azure would because there is no profile to read.
print -rn -- fixture >$fixture_gcloud/active_config
print -rl -- '[core]' 'account = fixture@example.com' "project = $project_id" \
  >$fixture_gcloud/configurations/config_fixture
print -r -- 'snapshot: lts-1.0' >$fixture_project/stack.yaml
print -rl -- 'branch-defaults:' '  main:' '    environment: fixture' \
  >$fixture_project/.elasticbeanstalk/config.yml

# Without a usable gitstatusd, Powerlevel10k downloads one before the first
# prompt. That wait is outside this test, so turn the download off. The SSH
# connection keeps the configuration from starting an SSH agent. Ubuntu's global
# zshrc runs compinit unless told not to, and its question about insecure
# directories would swallow the first typed command.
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
  CLOUDSDK_CONFIG=$fixture_gcloud
  AZURE_CONFIG_DIR=$fixture_home/.azure
  GITSTATUS_AUTO_INSTALL=0
  LC_ALL=C.UTF-8
  PATH=$fixture_bin:/usr/bin:/bin
  SHELL_PID_FILE=$shell_pid_file
  SSH_CONNECTION=fixture
  STARTED_FILE=$started_file
  TERM_PROGRAM=UpstreamPromptTest
  THEME_FILE=$theme_dir/powerlevel10k.zsh-theme
  TMPDIR=$tmpdir
  skip_global_compinit=1
)

# Run zsh with these arguments, without a terminal, and fail unless it succeeds
# in time. Leave its standard output in $tmpdir/stdout and its errors in $output.
function run_zsh {
  # Name the run without the tracing option.
  local description="zsh ${${(j: :)${(@q-)@}}#-o sourcetrace }"
  local -F deadline=$(( EPOCHREALTIME + command_timeout_seconds ))
  output=$tmpdir/errors
  $fixture_env TERM=dumb $zsh_bin "$@" </dev/null >$tmpdir/stdout 2>$output &
  command_pid=$!
  while kill -0 $command_pid 2>/dev/null; do
    (( EPOCHREALTIME < deadline )) ||
      fail "$description did not finish within $command_timeout_seconds seconds"
    zselect -t 5 || true
  done
  wait $command_pid || fail "$description exited with status $?"
  command_pid=0
}

# `sourcetrace` lists each file that zsh reads, so that a run that skipped the
# configuration cannot pass.
for flags in -c -lc; do
  run_zsh -o sourcetrace $flags true
  LC_ALL=C grep -Fq -- "+$fixture_zdotdir/.zshenv:" $output ||
    fail "zsh $flags true did not read .zshenv"
  [[ $flags == -c ]] || LC_ALL=C grep -Fq -- "+$fixture_zdotdir/.zprofile:" $output ||
    fail "zsh $flags true did not read .zprofile"
  # Give a stand-in that was started in the background time to record itself.
  zselect -t 50 || true
  [[ ! -e $started_file ]] || fail "zsh $flags true started a stand-in"
  print -r -- "zsh $flags true: finished"
done

# Never let a real CLI run: every name must resolve to its stand-in.
for cli in $stand_ins; do
  run_zsh -c 'print -r -- ${commands[$1]-}' -- $cli
  resolved=$(<$tmpdir/stdout)
  [[ $resolved == $fixture_bin/$cli ]] || fail "$cli resolves to ${resolved:-nothing}, not to its stand-in"
done

# Wait up to $2 seconds for the fixed string $1 in the terminal output.
function output_has {
  local text=$1
  local -F deadline=$(( EPOCHREALTIME + $2 ))
  while true; do
    # Let zpty write the bytes; see drain_startup_output in upstream-smoke.zsh.
    while zpty -r -t $terminal >>$output; do
      :
    done
    ! LC_ALL=C grep -Fq -- $text $output || return 0
    (( EPOCHREALTIME < deadline )) || return 1
    zselect -t 5 || true
  done
}

# Start a plain terminal of type $1, and require it to load the prompt file $2.
# $3 is 1 if the shell is to find `gcloud`, and 0 if not. The other arguments are
# environment assignments for this terminal.
function check_prompt {
  local term=$1 config=$2 has_gcloud=$3
  shift 3
  local label=$config
  (( has_gcloud )) || label+=' without gcloud'
  local -F asked
  output=$tmpdir/output-$term
  : >$output

  # A wide terminal leaves room for the segments on the right.
  # `exec` replaces the copy of this script that zpty forks. That copy would run
  # clean_up when its terminal closes.
  zpty -b $terminal "cd ${(q)fixture_project} && exec ${(@q)fixture_env} ${(@q)@} TERM=$term sh -c \
    'stty cols 200 rows 50; echo \$\$ >\"\$SHELL_PID_FILE\"; exec \"\$0\" -i' ${(q)zsh_bin}"

  # The typed text differs from its answer, so an echo cannot pass for one.
  zpty -w $terminal 'print -r -- "FIRST_ANSWER=$(( 40 + 2 ))"'
  output_has FIRST_ANSWER=42 $startup_timeout_seconds ||
    fail "$label: a plain $term terminal did not answer its first command within $startup_timeout_seconds seconds"

  asked=$EPOCHREALTIME
  zpty -w $terminal 'print -r -- "NEXT_ANSWER=$(( 40 + 3 )):${+functions[p10k]}:$(( WARP_COMPAT ))'\
':${+commands[gcloud]}:${POWERLEVEL9K_CONFIG_FILE:t}"'
  output_has NEXT_ANSWER=43: $answer_timeout_seconds ||
    fail "$label: a plain $term terminal did not answer a command within $answer_timeout_seconds seconds"
  output_has "NEXT_ANSWER=43:1:0:$has_gcloud:$config" $answer_timeout_seconds ||
    fail "$label: expected Powerlevel10k with $config, outside Warp, and \${+commands[gcloud]} to be $has_gcloud"
  printf '%s: answered a command in %.2f seconds\n' $label $(( EPOCHREALTIME - asked ))

  ! output_has $project_id 1 ||
    fail "$label showed the Google Cloud project before a Google Cloud command was typed"
  zpty -w -n $terminal 'gcloud '
  output_has $project_id $answer_timeout_seconds ||
    fail "$label did not show the Google Cloud project while a gcloud command was typed"

  [[ ! -e $started_file ]] || fail "$label started a stand-in"
  stop_terminal
}

check_prompt xterm-256color p10k-fancy.zsh 1
check_prompt linux p10k-plain.zsh 1

# A computer without `gcloud`: no stand-in for it, and a directory that holds
# every system program but it. HOMEBREW_PREFIX keeps Homebrew's off PATH.
rm -- $fixture_bin/gcloud
readonly system_bin=$tmpdir/system-bin
mkdir -- $system_bin
for program in /usr/bin/*(N) /bin/*(N); do
  [[ ${program:t} == gcloud || -h $system_bin/${program:t} ]] ||
    zf_ln -s -- $program $system_bin/${program:t}
done
check_prompt xterm-256color p10k-fancy.zsh 0 \
  PATH=$fixture_bin:$system_bin HOMEBREW_PREFIX=$tmpdir/no-homebrew

print -r -- 'upstream prompt checks passed'
