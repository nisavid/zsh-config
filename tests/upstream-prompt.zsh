#!/usr/bin/env -S zsh -f
# Some of Powerlevel10k's built-in segments make the prompt wait for a cloud or
# project CLI. Start the real configuration in a plain terminal with the real
# Powerlevel10k while those CLIs hang, and require typed commands to answer
# promptly without any of those CLIs starting.
#
# This fetches Powerlevel10k, so it is an advisory test like upstream-smoke.zsh.
# tests/prompt-cloud.zsh covers the same rule offline.

emulate -L zsh
setopt errexit nounset pipefail

readonly repo_root=${0:A:h:h}
readonly zsh_bin=${commands[zsh]:A}
readonly terminal=upstream-prompt
# A plain startup may take a while on a slow runner; an answer may not.
readonly startup_timeout_seconds=30
readonly answer_timeout_seconds=5
readonly project_id=fixture-project-id

zmodload zsh/datetime zsh/zpty zsh/zselect
tmpdir=$(mktemp -d)
readonly tmpdir
readonly started_file=$tmpdir/started
readonly shell_pid_file=$tmpdir/shell-pid
output=$tmpdir/output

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
  if [[ -e $started_file ]]; then
    local -a started=(${(f)"$(<$started_file)"})
    print -ru2 -- "the prompt started: ${(j:; :)${(@)started#* }}"
  fi
  if [[ -s $output ]]; then
    print -ru2 -- 'last terminal output:'
    LC_ALL=C tail -n 40 -- $output | LC_ALL=C tr -d '\000-\010\013-\037' >&2
    print -ru2
  fi
  print -ru2 -- "upstream prompt test failed: $1"
  exit 1
}

readonly theme_dir=$tmpdir/powerlevel10k
env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
  git clone --quiet --depth=1 https://github.com/romkatv/powerlevel10k.git $theme_dir ||
  fail 'could not fetch Powerlevel10k'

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
  p10k-fancy.zsh p10k-plain.zsh profile.d
do
  ln -s -- $repo_root/$source_file $fixture_zdotdir/$source_file
done
ln -s -- zprofile.zsh $fixture_zdotdir/.zprofile
ln -s -- zshrc.zsh $fixture_zdotdir/.zshrc

# Load only the theme from the plugins that the configuration asks Zi for.
print -rl -- \
  'function zi { [[ " $* " != *" @romkatv "* ]] || source "$THEME_FILE" }' \
  'function zicompinit_fast { autoload -Uz compinit; compinit -D }' \
  'function zicdreplay { : }' \
  >$fixture_zi/zi.zsh

# Each stand-in records its process ID and command line, then hangs.
readonly -a stand_ins=(az eb gcloud kubectl stack task)
for cli in $stand_ins; do
  print -rl -- \
    '#!/bin/sh' \
    'printf "%s %s %s\n" "$$" "${0##*/}" "$*" >>"$STARTED_FILE"' \
    'exec sleep 300' \
    >$fixture_bin/$cli
  chmod +x $fixture_bin/$cli
done

# In this project directory, each of those built-in segments would start its CLI.
# The one for Azure would because there is no profile to read.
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

# Never let a real CLI run: every name must resolve to its stand-in.
for cli in $stand_ins; do
  resolved=$($fixture_env TERM=dumb $zsh_bin -c 'print -r -- ${commands[$1]-}' -- $cli)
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

function check_prompt {
  local term=$1
  local -F asked
  output=$tmpdir/output-$term
  : >$output

  # A wide terminal leaves room for the segments on the right.
  # `exec` replaces the copy of this script that zpty forks. That copy would run
  # clean_up when its terminal closes.
  zpty -b $terminal "cd ${(q)fixture_project} && exec ${(@q)fixture_env} TERM=$term sh -c \
    'stty cols 200 rows 50; echo \$\$ >\"\$SHELL_PID_FILE\"; exec \"\$0\" -i' ${(q)zsh_bin}"

  # The typed text differs from its answer, so an echo cannot pass for one.
  zpty -w $terminal 'print -r -- "FIRST_ANSWER=$(( 40 + 2 ))"'
  output_has FIRST_ANSWER=42 $startup_timeout_seconds ||
    fail "a plain $term terminal did not answer its first command within $startup_timeout_seconds seconds"

  asked=$EPOCHREALTIME
  zpty -w $terminal 'print -r -- "NEXT_ANSWER=$(( 40 + 3 )):${+functions[p10k]}:$(( WARP_COMPAT ))'\
':${POWERLEVEL9K_CONFIG_FILE:t}"'
  output_has NEXT_ANSWER=43: $answer_timeout_seconds ||
    fail "a plain $term terminal did not answer a command within $answer_timeout_seconds seconds"
  output_has "NEXT_ANSWER=43:1:0:$2" $answer_timeout_seconds ||
    fail "a plain $term terminal did not load Powerlevel10k with $2"
  printf '%s: answered a command in %.2f seconds\n' $2 $(( EPOCHREALTIME - asked ))

  ! output_has $project_id 1 ||
    fail "$2 showed the Google Cloud project before a Google Cloud command was typed"
  zpty -w -n $terminal 'gcloud '
  output_has $project_id $answer_timeout_seconds ||
    fail "$2 did not show the Google Cloud project while a gcloud command was typed"

  [[ ! -e $started_file ]] || fail "$2 started a cloud or project CLI"
  stop_terminal
}

check_prompt xterm-256color p10k-fancy.zsh
check_prompt linux p10k-plain.zsh

print -r -- 'upstream prompt checks passed'
