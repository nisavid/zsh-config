#!/usr/bin/env -S zsh -f

emulate -L zsh
setopt errexit nounset pipefail

readonly repo_root=${0:A:h:h}
readonly zsh_bin=${commands[zsh]:A}
tmpdir=$(mktemp -d)
readonly tmpdir
trap 'rm -rf -- $tmpdir' EXIT

function fail {
  print -ru2 -- "path-order test failed: $1"
  return 1
}

fixture_home=$tmpdir/home
homebrew_prefix=$tmpdir/homebrew
late_prefix=$tmpdir/late
shim_dir=$fixture_home/.local/lib/secret-exec/bin
vite_bin=$fixture_home/.vite-plus/bin
mise_shims=$fixture_home/.local/share/mise/shims
bun_bin=$fixture_home/.bun/bin
mkdir -p -- $homebrew_prefix/bin $late_prefix/bin $shim_dir $vite_bin $bun_bin

print -rl -- '#!/usr/bin/env zsh' 'exit 0' >$shim_dir/k9s
print -rl -- '#!/usr/bin/env zsh' 'exit 0' >$homebrew_prefix/bin/k9s
chmod +x $shim_dir/k9s $homebrew_prefix/bin/k9s

HOME=$fixture_home
PATH=$shim_dir:/usr/bin:/bin
unset BIN_HOME APPIMAGE_HOME KREW_ROOT KDE_SRC VP_HOME PNPM_HOME MISE_DATA_DIR MISE_SHIMS_DIR
XDG_DATA_HOME=$fixture_home/.local/share
HOMEBREW_PREFIX=$homebrew_prefix
source $repo_root/startup.zsh zshenv "$OSTYPE"
rehash

[[ $path[1] == $shim_dir ]] ||
  fail 'the managed secret-exec shim directory must remain first on PATH'
[[ ${commands[k9s]:A} == ${shim_dir:A}/k9s ]] ||
  fail 'command lookup must prefer the managed k9s shim over Homebrew'

path=( $homebrew_prefix/bin $late_prefix/bin $path $homebrew_prefix/bin )
source $repo_root/startup.zsh zshrc-final "$OSTYPE"

[[ $path[1] == $shim_dir ]] ||
  fail 'the final startup phase must restore the managed shim directory first on PATH'
[[ ${commands[k9s]:A} == ${shim_dir:A}/k9s ]] ||
  fail 'the final startup phase must restore the managed k9s shim after later PATH changes'
integer homebrew_count=0 late_count=0
for path_entry in $path; do
  [[ $path_entry == $homebrew_prefix/bin ]] && (( ++homebrew_count ))
  [[ $path_entry == $late_prefix/bin ]] && (( ++late_count ))
done
(( homebrew_count == 1 )) ||
  fail 'the final startup phase must remove duplicate integration PATH entries'
(( late_count == 1 )) ||
  fail 'the final startup phase must preserve unique integration PATH entries'

(( ! ${path[(I)$mise_shims]} )) ||
  fail 'the mise shims directory must stay off PATH when it does not exist'

mkdir -p -- $mise_shims
for tool in $vite_bin/node $mise_shims/{node,corepack} $homebrew_prefix/bin/corepack; do
  print -rl -- '#!/usr/bin/env zsh' 'exit 0' >$tool
  chmod +x $tool
done

function expect_mise_order {
  local label=$1 expected_shims=$2
  integer vite_index=${path[(I)$vite_bin]}
  (( vite_index )) || fail "$label must keep the Vite+ directory on PATH"
  [[ $path[vite_index+1] == $expected_shims && $path[vite_index+2] == $bun_bin ]] ||
    fail "$label must put the mise shims directory right after Vite+ and before the other toolchains"
  [[ ${#${(M)path:#$expected_shims}} == 1 ]] ||
    fail "$label must keep exactly one mise shims PATH entry"
}

source $repo_root/startup.zsh zshenv "$OSTYPE"
expect_mise_order 'the all-process phase' $mise_shims
[[ ${commands[node]} == $vite_bin/node ]] ||
  fail 'command lookup must prefer the Vite+ node over the mise shim'
[[ ${commands[corepack]} == $mise_shims/corepack ]] ||
  fail 'command lookup must find corepack through the mise shim'

path=( $mise_shims $late_prefix/bin ${path:#$mise_shims} )
source $repo_root/startup.zsh zshrc-final "$OSTYPE"
expect_mise_order 'the final startup phase' $mise_shims

launcher_path=$(
  PATH=/usr/bin:/bin
  source $repo_root/startup.zsh launcher "$OSTYPE"
  print -r -- $PATH
)
[[ :$launcher_path: != *:$mise_shims:* ]] ||
  fail 'the launcher phase must leave out the mise shims directory'

mkdir -p -- $tmpdir/xdg-data/mise/shims
XDG_DATA_HOME=$tmpdir/xdg-data
path=( /usr/bin /bin )
source $repo_root/startup.zsh zshenv "$OSTYPE"
expect_mise_order 'XDG_DATA_HOME' $tmpdir/xdg-data/mise/shims

# mise reads MISE_SHIMS_DIR first, then MISE_DATA_DIR.
mkdir -p -- $tmpdir/mise-data/shims $tmpdir/mise-shims
MISE_DATA_DIR=$tmpdir/mise-data
path=( /usr/bin /bin )
source $repo_root/startup.zsh zshenv "$OSTYPE"
expect_mise_order 'MISE_DATA_DIR' $tmpdir/mise-data/shims
MISE_SHIMS_DIR=$tmpdir/mise-shims
path=( /usr/bin /bin )
source $repo_root/startup.zsh zshenv "$OSTYPE"
expect_mise_order 'MISE_SHIMS_DIR' $tmpdir/mise-shims

# mise can share ~/.local/bin, which keeps its own place after the toolchains.
local_bin=$fixture_home/.local/bin
mkdir -p -- $local_bin
for shared_shims in $local_bin $local_bin/; do
  shared_log=$tmpdir/shared.stderr
  shared_path=( ${(f)"$(
    env -i HOME=$fixture_home PATH=/usr/bin:/bin TERM=dumb \
      HOMEBREW_PREFIX=$homebrew_prefix MISE_SHIMS_DIR=$shared_shims \
      $zsh_bin -fic 'source "$1" zshrc-final "$OSTYPE"; print -rl -- $path' \
      -- $repo_root/startup.zsh 2>$shared_log
  )"} )
  if grep -Fq 'duplicate managed PATH entry' $shared_log; then
    fail "the final startup phase must not warn when MISE_SHIMS_DIR is $shared_shims"
  fi
  [[ ${#${(M)shared_path:#$local_bin(/|)}} == 1 ]] ||
    fail "the final startup phase must keep the shared $shared_shims on PATH exactly once"
  integer bun_index=${shared_path[(I)$bun_bin]}
  (( bun_index && bun_index < ${shared_path[(I)$local_bin]} )) ||
    fail "the final startup phase must keep the shared $shared_shims after the toolchains"
done

# PATH never gains an empty entry.
MISE_SHIMS_DIR=$local_bin
path=( /usr/bin /bin )
source $repo_root/startup.zsh zshenv "$OSTYPE"
[[ :$PATH: != *::* ]] ||
  fail 'PATH must not gain an empty entry'

# PATH takes only absolute folders, even when a relative one exists.
mkdir -p -- $tmpdir/krew/bin
cd -q -- $tmpdir
MISE_SHIMS_DIR=mise-shims
KREW_ROOT=krew
BIN_HOME=relative-bin
path=( /usr/bin /bin )
source $repo_root/startup.zsh zshenv "$OSTYPE"
(( ! ${path[(I)mise-shims]} )) ||
  fail 'a relative MISE_SHIMS_DIR must stay off PATH'
(( ! ${path[(I)krew/bin]} )) ||
  fail 'a relative KREW_ROOT must stay off PATH'
(( ! ${path[(I)relative-bin]} )) ||
  fail 'a relative BIN_HOME must stay off PATH'

# mise keeps its own place when it shares a BIN_HOME that stays off PATH.
cd -q -- $fixture_home
BIN_HOME=.local/bin
MISE_SHIMS_DIR=$local_bin
path=( /usr/bin /bin )
source $repo_root/startup.zsh zshenv "$OSTYPE"
expect_mise_order 'a relative BIN_HOME' $local_bin

# A relative entry does not replace the absolute entry for the same folder.
cd -q -- $tmpdir
path=( late/bin $late_prefix/bin /usr/bin /bin )
INFOPATH=late/bin:$late_prefix/bin
fpath=( late/bin $late_prefix/bin $fpath )
source $repo_root/startup.zsh zshrc-final "$OSTYPE"
(( ${path[(I)late/bin]} )) ||
  fail 'PATH must keep an inherited relative entry'
(( ${path[(I)$late_prefix/bin]} )) ||
  fail 'PATH must keep the absolute entry after a relative one for the same folder'
[[ :$INFOPATH: == *:$late_prefix/bin:* ]] ||
  fail 'INFOPATH must keep the absolute entry after a relative one for the same folder'
(( ${fpath[(I)$late_prefix/bin]} )) ||
  fail 'fpath must keep the absolute entry after a relative one for the same folder'

print -r -- 'path-order checks passed'
