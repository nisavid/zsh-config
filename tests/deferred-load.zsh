#!/usr/bin/env -S zsh -f
# Zi runs deferred loads in the foreground after the first prompt, so a download
# there leaves a prompt that does not answer. Start the real configuration in a
# terminal while `curl` hangs, let the deferred load of the Elm plugin run, and
# require the next typed command to answer promptly without `curl` starting.

emulate -L zsh
setopt errexit nounset pipefail

readonly repo_root=${0:A:h:h}
readonly zsh_bin=${commands[zsh]:A}
readonly terminal=deferred-load
# A startup may take a while on a slow runner; an answer may not.
readonly startup_timeout_seconds=30
readonly answer_timeout_seconds=5

zmodload zsh/datetime zsh/zpty zsh/zselect
tmpdir=$(mktemp -d)
readonly tmpdir
readonly loaded_file=$tmpdir/loaded
readonly output=$tmpdir/output
readonly started_file=$tmpdir/started

function clean_up {
  local pid command_line
  zpty -d $terminal 2>/dev/null || true
  if [[ -e $started_file ]]; then
    while read -r pid command_line; do
      kill -KILL $pid 2>/dev/null || true
    done <$started_file
  fi
  rm -rf -- $tmpdir
}
trap clean_up EXIT
# When a signal arrives inside nested functions, zsh skips the EXIT trap.
trap 'clean_up; exit 1' HUP INT TERM

function fail {
  [[ ! -e $started_file ]] ||
    print -ru2 -- "a deferred load started: ${$(<$started_file)#* }"
  if [[ -s $output ]]; then
    print -ru2 -- 'last terminal output:'
    LC_ALL=C tr -d '\000-\010\013-\037' <$output >&2
    print -ru2
  fi
  print -ru2 -- "deferred load test failed: $1"
  exit 1
}

readonly fixture_home=$tmpdir/home
readonly fixture_zdotdir=$fixture_home/.config/zsh
readonly fixture_zi=$fixture_home/.local/share/zi/bin
# The PATH policy keeps this directory first.
readonly fixture_bin=$fixture_home/.local/lib/secret-exec/bin
mkdir -p -- $fixture_zdotdir $fixture_zi $fixture_bin
mkdir -m 700 -- $fixture_home/run

ln -s -- $repo_root/zshenv.zsh $fixture_zdotdir/.zshenv
ln -s -- $repo_root/zshrc.zsh $fixture_zdotdir/.zshrc
for source_file in \
  environment.zsh profiles.zsh startup.zsh p10k-fancy.zsh p10k-plain.zsh profile.d
do
  ln -s -- $repo_root/$source_file $fixture_zdotdir/$source_file
done

# This stand-in for Zi loads only the Elm plugin, and defers it as `zi wait` does.
# The plugin's own update function runs the same download.
print -r -- '
  zmodload zsh/sched
  function zi {
    [[ " $* " == *" wait "*" for kraklin/elm.plugin.zsh " ]] || return 0
    typeset -g elm_atload=${${(M)@:#atload:*}#atload:}
    sched +1 load_elm
  }
  function load_elm {
    function elm-completion-update { curl https://package.elm-lang.org/search.json }
    : >"$LOADED_FILE"
    eval "$elm_atload"
  }
' >$fixture_zi/zi.zsh

print -rl -- \
  '#!/bin/sh' \
  'printf "%s %s %s\n" "$$" "${0##*/}" "$*" >>"$STARTED_FILE"' \
  'exec sleep 300' \
  >$fixture_bin/curl
chmod +x $fixture_bin/curl

# The SSH connection keeps the configuration from starting an SSH agent. Ubuntu's
# global zshrc runs compinit unless told not to, and its question about insecure
# directories would swallow the typed command.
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
  LC_ALL=C.UTF-8
  LOADED_FILE=$loaded_file
  PATH=$fixture_bin:/usr/bin:/bin
  SSH_CONNECTION=fixture
  STARTED_FILE=$started_file
  TERM=xterm-256color
  TERM_PROGRAM=DeferredLoadTest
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

: >$output
# `exec` replaces the copy of this script that zpty forks. That copy would run
# clean_up when its terminal closes.
zpty -b $terminal "cd ${(q)fixture_home} && exec ${(@q)fixture_env} ${(q)zsh_bin} -i"

wait_for $startup_timeout_seconds test -e $loaded_file ||
  fail "the Elm plugin's deferred load did not run within $startup_timeout_seconds seconds"

# The typed text differs from its answer, so an echo cannot pass for one.
zpty -w $terminal 'print -r -- "ANSWER=$(( 40 + 2 )):${+functions[elm-completion-update]}"'
wait_for $answer_timeout_seconds env LC_ALL=C grep -Fq ANSWER=42:1 $output ||
  fail "the terminal did not answer a command within $answer_timeout_seconds seconds of the deferred load"
[[ ! -e $started_file ]] || fail 'a deferred load started curl'

print -r -- 'deferred load checks passed'
