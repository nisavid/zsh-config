# The profiles that the repository tracks, and a function that links them into a
# test's own configuration folder. The tests that start the configuration source
# this file; tests/run.zsh does not run it.
#
# The profiles are named here, not found in `profile.d`, so that a profile added
# on one computer never runs in a test. tests/deferred-load.zsh fails if this list
# and the files that Git tracks differ.

readonly -a tracked_profiles=(
  cachyos.zshrc
  no-tracking.zshenv
  node-lowmem.zshenv
  openclaw.zshenv
  openclaw.zshrc
  podman.zshenv
  ubuntu.zshrc
  warpify.zshrc
)

# Link the tracked profiles of the checkout $1 into $2/profile.d, which must not
# exist yet. If $3 is `with-markers`, link their `.disabled` markers too, so that
# the profiles that are off by default stay off. Without it, every one is on.
function link_tracked_profiles {
  emulate -L zsh
  local source_dir=$1/profile.d target_dir=$2/profile.d markers=${3-}
  local profile marker

  mkdir -- $target_dir || return
  for profile in $tracked_profiles; do
    [[ -f $source_dir/$profile ]] || {
      print -ru2 -- "profile.d/$profile is in tracked_profiles but not in the checkout"
      return 1
    }
    ln -s -- $source_dir/$profile $target_dir/$profile || return
    [[ $markers == with-markers ]] || continue
    # The two files of a split profile share one marker.
    marker=${profile:r}.disabled
    [[ ! -e $source_dir/$marker || -e $target_dir/$marker ]] ||
      ln -s -- $source_dir/$marker $target_dir/$marker || return
  done
}
