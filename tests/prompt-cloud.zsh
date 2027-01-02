#!/usr/bin/env -S zsh -f
# Some of Powerlevel10k's built-in segments make the prompt wait for a cloud or
# project CLI. Render this configuration's own segments while those CLIs hang, and
# require that none of them is ever started. Fail too if either prompt file
# enables a segment that is not on the reviewed list below.

emulate -L zsh
setopt errexit nounset pipefail

readonly repo_root=${0:A:h:h}
readonly zsh_bin=${commands[zsh]:A}
readonly real_jq=${commands[jq]-}
tmpdir=$(mktemp -d)
readonly tmpdir
zmodload zsh/datetime zsh/zselect

readonly started_file=$tmpdir/started
integer driver_pid=0

# The segments reviewed for whether they can make the prompt wait for the network.
# Each says why it cannot, or what it takes for it to. Before adding one, read
# what Powerlevel10k runs for it.
readonly -a reviewed_segments=(
  newline                 # no segment: a line break
  os_icon                 # shell state
  dir                     # files; `jq` on a local file only with package names, which are off
  vcs                     # local `gitstatusd`. Exception: with no usable copy, the theme downloads one
                          # and the first prompt waits for it
  prompt_char             # shell state
  status                  # shell state
  command_execution_time  # shell state
  background_jobs         # shell state
  direnv                  # environment
  asdf                    # files; with legacy version files on, it also runs each plugin's
                          # `parse-legacy-file`. The Node plugin's uses the network for `lts`
                          # and `lts/*`
  virtualenv              # environment and files; local `python` only to show its version, which is off
  anaconda                # environment, and the local `python --version`
  pyenv                   # environment and version files
  goenv                   # environment and version files
  nodenv                  # environment and version files
  nvm                     # environment, version files, and the local `node --version`
  nodeenv                 # environment; local `node` only to show its version, which is off
  rbenv                   # environment and version files
  rvm                     # environment
  fvm                     # links in the project
  luaenv                  # environment and version files
  jenv                    # environment and version files
  plenv                   # environment and version files
  perlbrew                # environment
  phpenv                  # environment and version files
  scalaenv                # environment and version files
  terraform               # the workspace file
  aws                     # environment and the AWS configuration file
  azure_profile           # own segment: `jq` on the text of the profile that `az` keeps
  gcloud_config           # own segment: the shell reads the files that `gcloud` keeps
  google_app_cred         # the local `jq` on the credentials file
  toolbox                 # environment and a local file
  context                 # shell state and environment
  nordvpn                 # nothing: Powerlevel10k has this segment turned off at the pinned version
  ranger                  # environment
  yazi                    # environment
  nnn                     # environment
  lf                      # environment
  xplr                    # environment
  vim_shell               # environment
  midnight_commander      # environment
  nix_shell               # environment
  chezmoi_shell           # environment
  vi_mode                 # shell state
  todo                    # the local `todo.sh`
  timewarrior             # local data files
  per_directory_history   # shell state
  time                    # the clock
)

function kill_stand_ins {
  local pid command_line
  [[ -e $started_file ]] || return 0
  while read -r pid command_line; do
    kill -KILL $pid 2>/dev/null || true
  done <$started_file
}

function clean_up {
  (( driver_pid == 0 )) || kill -KILL $driver_pid 2>/dev/null || true
  kill_stand_ins
  rm -rf -- $tmpdir
}
trap clean_up EXIT
# When a signal arrives inside nested functions, zsh skips the EXIT trap.
trap 'clean_up; exit 1' HUP INT TERM

function fail {
  print -ru2 -- "prompt-cloud test failed: $1"
  # Not `return 1`: when errexit ends the script from inside a function, zsh
  # does not run the EXIT trap, and the stand-ins would outlive the test.
  exit 1
}

readonly fixture_home=$tmpdir/home
readonly fixture_bin=$tmpdir/bin
readonly fixture_gcloud=$fixture_home/.config/gcloud
mkdir -p -- $fixture_bin $fixture_gcloud/configurations $fixture_home/.azure
mkdir -m 700 -- $fixture_home/run

readonly -a fixture_env=(
  HOME=$fixture_home
  ZDOTDIR=$fixture_home
  XDG_CONFIG_HOME=$fixture_home/.config
  XDG_CACHE_HOME=$fixture_home/.cache
  XDG_DATA_HOME=$fixture_home/.local/share
  XDG_STATE_HOME=$fixture_home/.local/state
  XDG_RUNTIME_DIR=$fixture_home/run
  GIT_CONFIG_GLOBAL=/dev/null
  CLOUDSDK_CONFIG=$fixture_gcloud
  AZURE_CONFIG_DIR=$fixture_home/.azure
  PATH=$fixture_bin:/usr/bin:/bin
  STARTED_FILE=$started_file
  TERM=dumb
)

# The stand-ins record their process ID and command line, then hang.
for cli in az eb gcloud kubectl stack task; do
  print -rl -- \
    '#!/bin/sh' \
    'printf "%s %s %s\n" "$$" "${0##*/}" "$*" >>"$STARTED_FILE"' \
    'exec sleep 60' \
    >$fixture_bin/$cli
done
# By default `jq` finds no Azure subscription, so there is none to show.
print -rl -- '#!/bin/sh' 'exit 1' >$fixture_bin/jq
chmod +x $fixture_bin/*

print -rn -- work >$fixture_gcloud/active_config
print -rl -- \
  '[compute]' 'project = wrong-section' 'zone = fixture-zone' '' \
  '[core]' 'account = work@example.com' 'project = work-project' '' \
  '[wrong section]' 'account = wrong-section' 'project = wrong-section' \
  >$fixture_gcloud/configurations/config_work
print -rl -- '[core]' 'account=other@example.com' 'project=other-project' \
  >$fixture_gcloud/configurations/config_other
print -rl -- '[core]' 'account = work@example.com' \
  >$fixture_gcloud/configurations/config_no-project
print -rl -- '[core]' 'project = default-project' \
  >$fixture_gcloud/configurations/config_default
print -rn -- $'[core]\nproject = last-line-project' \
  >$fixture_gcloud/configurations/config_no-newline
# `az` starts this file with a byte order mark.
print -r -- $'\xEF\xBB\xBF''{"subscriptions": [
  {"name": "Other", "isDefault": false, "user": {"name": "work@example.com"}},
  {"name": "Fixture", "isDefault": true, "user": {"name": "work@example.com"}}
]}' >$fixture_home/.azure/azureProfile.json

# List the enabled segments, and call the configuration's own prompt_* functions
# as Powerlevel10k does. The theme is not available here;
# tests/upstream-prompt.zsh runs it.
print -r -- '
  source $1
  function p10k {
    local text
    while (( $# )); do
      [[ $1 != -t ]] || text=$2
      shift
    done
    print -r -- "SEGMENT $element $text"
  }
  print -rl -- LEFT\ $^POWERLEVEL9K_LEFT_PROMPT_ELEMENTS \
    RIGHT\ $^POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS
  for element in $POWERLEVEL9K_LEFT_PROMPT_ELEMENTS $POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS; do
    if (( $+functions[prompt_$element] )); then
      show_on_command=POWERLEVEL9K_${(U)element}_SHOW_ON_COMMAND
      print -r -- "CUSTOM $element ${(P)show_on_command-always}"
      prompt_$element
    fi
  done
' >$tmpdir/driver.zsh

# Render the prompt configured by $1, with the environment assignments in the
# other arguments. Leave the segments in $rendered.
rendered=''
function render_prompt {
  local config=$1
  shift
  local pid command_line
  local -F deadline=$(( EPOCHREALTIME + 20 ))
  local -A killed

  rm -f -- $started_file
  env -i $fixture_env "$@" \
    $zsh_bin -f $tmpdir/driver.zsh $repo_root/$config \
    >$tmpdir/stdout 2>$tmpdir/stderr &
  driver_pid=$!

  # Stop each stand-in once it is recorded, so one run lists every call.
  while kill -0 $driver_pid 2>/dev/null; do
    if [[ -e $started_file ]]; then
      while read -r pid command_line; do
        (( ! $+killed[$pid] )) || continue
        killed[$pid]=1
        kill -KILL $pid 2>/dev/null || true
      done <$started_file
    fi
    (( EPOCHREALTIME < deadline )) || fail "$config did not finish rendering within 20 seconds"
    zselect -t 5 || true
  done
  wait $driver_pid 2>/dev/null || fail "$config could not render its segments: $(<$tmpdir/stderr)"
  driver_pid=0

  if [[ -e $started_file ]]; then
    local -a started=(${(f)"$(<$started_file)"})
    fail "$config made the prompt wait for: ${(j:; :)${(@)started#* }}"
  fi
  [[ ! -s $tmpdir/stderr ]] ||
    fail "$config printed errors while rendering: $(<$tmpdir/stderr)"
  rendered=$(<$tmpdir/stdout)
}

function expect_line {
  local config=$1 line=$2
  [[ $'\n'$rendered$'\n' == *$'\n'"$line"$'\n'* ]] ||
    fail "$config did not render ${(qqq)line}: $rendered"
}

function expect_no_segment {
  local config=$1 element=$2
  [[ $'\n'$rendered != *$'\n'"SEGMENT $element "* ]] ||
    fail "$config rendered $element without anything to show: $rendered"
}

# Fail unless every segment that $1 enables is on the reviewed list.
function expect_reviewed_segments {
  local config=$1 side
  local -a enabled unreviewed
  for side in LEFT RIGHT; do
    enabled=( ${${(M)${(f)rendered}:#$side *}#$side } )
    (( $#enabled )) || fail "$config listed no segment for the ${(L)side} prompt"
    unreviewed+=( ${enabled:|reviewed_segments} )
  done
  (( ! $#unreviewed )) ||
    fail "$config enables segments that are not on the reviewed list: ${(j:, :)unreviewed}"
}

for config in p10k-fancy.zsh p10k-plain.zsh; do
  render_prompt $config
  expect_reviewed_segments $config
  expect_line $config 'CUSTOM gcloud_config gcloud|gcs|gsutil'
  expect_line $config 'SEGMENT gcloud_config work-project'
  expect_line $config 'CUSTOM azure_profile az|terraform|pulumi|terragrunt'
  expect_no_segment $config azure_profile

  # An empty CLOUDSDK_CONFIG means the default location in the home directory.
  render_prompt $config CLOUDSDK_CONFIG= CLOUDSDK_ACTIVE_CONFIG_NAME=other
  expect_line $config 'SEGMENT gcloud_config other-project'

  render_prompt $config CLOUDSDK_CORE_PROJECT=100%env
  expect_line $config 'SEGMENT gcloud_config 100%%env'

  # Without an activated configuration, gcloud uses the one named `default`.
  mv -- $fixture_gcloud/active_config $tmpdir/active_config
  render_prompt $config
  mv -- $tmpdir/active_config $fixture_gcloud/active_config
  expect_line $config 'SEGMENT gcloud_config default-project'

  render_prompt $config CLOUDSDK_ACTIVE_CONFIG_NAME=no-newline
  expect_line $config 'SEGMENT gcloud_config last-line-project'

  render_prompt $config CLOUDSDK_ACTIVE_CONFIG_NAME=no-project
  expect_no_segment $config gcloud_config

  render_prompt $config CLOUDSDK_CONFIG=$tmpdir/missing AZURE_CONFIG_DIR=$tmpdir/missing
  expect_no_segment $config gcloud_config
  expect_no_segment $config azure_profile
done

if [[ -n $real_jq ]]; then
  ln -sf -- $real_jq $fixture_bin/jq
  for config in p10k-fancy.zsh p10k-plain.zsh; do
    render_prompt $config
    expect_line $config 'SEGMENT azure_profile Fixture'
  done
else
  print -r -- 'skipped the Azure subscription name check: jq is not installed'
fi

# Draw several prompts in one shell, and count how often they run `jq`. This
# stand-in shows the profile text it reads. A signal stops its first run, and it
# changes the profile while it runs, which must not change the name shown.
# Remove `jq` first: it can be a link to the real one.
rm -f -- $fixture_bin/jq
print -rl -- \
  '#!/bin/sh' \
  'echo run >>"$JQ_RUNS"' \
  '[ "$(wc -l <"$JQ_RUNS")" -gt 1 ] || kill -INT "$$"' \
  'echo changed >"$AZURE_CONFIG_DIR/azureProfile.json"' \
  'read -r text' \
  'case $text in' \
  '  no-default) ;;' \
  '  broken) exit 5 ;;' \
  '  *) echo "$text" ;;' \
  'esac' \
  >$fixture_bin/jq
chmod +x $fixture_bin/jq

print -r -- '
  source $1
  function p10k { shown=$@[-1] }
  for text in one one one two two no-default no-default broken broken; do
    print -r -- $text >$AZURE_CONFIG_DIR/azureProfile.json
    shown=nothing
    prompt_azure_profile
    runs=(${(f)"$(<$JQ_RUNS)"})
    print -r -- "$text: showed $shown, $#runs jq runs so far"
  done
' >$tmpdir/azure-driver.zsh

readonly expected_azure_prompts='one: showed nothing, 1 jq runs so far
one: showed one, 2 jq runs so far
one: showed one, 2 jq runs so far
two: showed two, 3 jq runs so far
two: showed two, 3 jq runs so far
no-default: showed nothing, 4 jq runs so far
no-default: showed nothing, 4 jq runs so far
broken: showed nothing, 5 jq runs so far
broken: showed nothing, 5 jq runs so far'

for config in p10k-fancy.zsh p10k-plain.zsh; do
  rm -f -- $tmpdir/jq-runs
  env -i $fixture_env JQ_RUNS=$tmpdir/jq-runs \
    $zsh_bin -f $tmpdir/azure-driver.zsh $repo_root/$config \
    </dev/null >$tmpdir/stdout 2>&1 || fail "$config stopped early: $(<$tmpdir/stdout)"
  [[ "$(<$tmpdir/stdout)" == "$expected_azure_prompts" ]] ||
    fail "$config did not reuse or renew the Azure name.
Expected:
$expected_azure_prompts
Found:
$(<$tmpdir/stdout)"
done

print -r -- 'prompt cloud checks passed'
