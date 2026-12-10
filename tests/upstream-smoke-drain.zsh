#!/usr/bin/env -S zsh -f

# Offline regression test for the upstream smoke's PTY drain.
#
# Zsh 5.9's `zpty -t` reads one byte ahead, and the next `zpty -r` returned
# that byte without zsh's internal escaping. When the byte was the last byte
# of a progress glyph split across reads (0x88 from U+2588, 0x91 from U+2591),
# printing the chunk through a shell variable failed with a fatal
# "bad pattern". Each case below drains the first part of a glyph, then calls
# `zpty -t` while the rest is pending so the read-ahead lands on that byte,
# and requires the transcript to hold exactly the bytes the child wrote.
#
# Zsh 5.9.1 fixed the read-ahead in zpty, so on 5.9.1 or newer this test
# passes with or without the harness repair. On a Zsh 5.9 without that fix,
# such as macOS /bin/zsh, the unrepaired drain is expected to fail it.

emulate -L zsh
setopt errexit nounset pipefail

readonly repo_root=${0:A:h:h}
readonly harness=$repo_root/tests/upstream-smoke.zsh
readonly zsh_bin=${commands[zsh]:A}
for utility in cat cmp cp mkdir mktemp rm sleep wc; do
  (( ${+commands[$utility]} )) ||
    { print -ru2 -- "upstream smoke drain test requires $utility"; exit 1 }
done
zmodload zsh/zpty ||
  { print -ru2 -- 'upstream smoke drain test requires zsh/zpty'; exit 1 }
zmodload zsh/zselect ||
  { print -ru2 -- 'upstream smoke drain test requires zsh/zselect'; exit 1 }
zmodload zsh/datetime ||
  { print -ru2 -- 'upstream smoke drain test requires zsh/datetime'; exit 1 }

tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/upstream-smoke-drain.XXXXXX")
readonly tmpdir
integer case_pid=0
trap 'if (( case_pid > 0 )); then
  kill -KILL -- $case_pid 2>/dev/null || true
  wait $case_pid 2>/dev/null || true
fi
rm -rf -- "$tmpdir"' EXIT
trap 'exit 1' HUP INT TERM

function fail {
  print -ru2 -- "upstream smoke drain test failed: $1"
  exit 1
}

# Load the production function from the harness text. Sourcing the harness
# would run the smoke itself (traps, fixture, and real Zi), so take only the
# function's own lines and fail if they cannot be found.
function load_harness_function {
  emulate -L zsh
  setopt nounset err_return pipefail
  local name=$1 line
  local -a body
  for line in "${(@f)$(<"$harness")}"; do
    if (( ${#body} )); then
      body+=( "$line" )
      [[ $line == '}' ]] && break
    elif [[ $line == "function $name {" ]]; then
      body=( "$line" )
    fi
  done
  (( ${#body} > 1 )) && [[ $body[-1] == '}' ]] ||
    fail "could not find function $name in tests/upstream-smoke.zsh"
  eval "${(F)body}"
  (( $+functions[$name] )) || fail "could not load function $name"
}

# Drain until the transcript holds `target` bytes. Each `zpty -t` runs only
# after zselect reports output pending, so its read-ahead takes the first
# pending byte; the deadline bounds the wait instead of a fixed sleep.
function drain_until {
  emulate -L zsh
  setopt nounset err_return pipefail
  local name=$1 transcript=$2 master_fd=$3
  integer target=$4 size=0
  local -F deadline=$(( EPOCHREALTIME + 10 ))
  while true; do
    if zselect -t 5 -r $master_fd; then
      zpty -t "$name" || fail 'the PTY child exited early'
      drain_startup_output "$name" "$transcript"
    fi
    [[ -f $transcript ]] && size=$(wc -c <"$transcript")
    (( size < target )) || break
    (( EPOCHREALTIME < deadline )) ||
      fail "waited ten seconds for $target transcript bytes; found $size"
  done
  (( size == target )) || fail "expected $target transcript bytes; found $size"
}

function run_case {
  emulate -L zsh
  setopt nounset err_return pipefail
  local work=$1 name=upstream-smoke-drain
  zpty -b "$name" "${(q)zsh_bin} -f ${(q)work}/child.zsh ${(q)work}"
  integer master_fd=$REPLY
  drain_until "$name" "$work/transcript" $master_fd $(wc -c <"$work/prefix.bin")
  # The first glyph bytes are drained; release the rest of the glyph.
  zpty -w "$name" go
  drain_until "$name" "$work/transcript" $master_fd $(wc -c <"$work/expected.bin")
  zpty -d "$name"
}

load_harness_function drain_startup_output
cat >"$tmpdir/child.zsh" <<'ZSH'
emulate -L zsh
setopt errexit nounset
local line
print -rn -- "$(<"$1/prefix.bin")"
IFS= read -r line
print -rn -- "$(<"$1/suffix.bin")"
IFS= read -r line
ZSH

# Each Zi progress glyph is E2 96 xx; the cut falls before its last byte.
typeset -A glyph_tails=(
  full-block $'\x88'
  light-shade $'\x91'
  medium-shade $'\x92'
  dark-shade $'\x93'
)
typeset glyph work
integer ticks=0 case_status=0
for glyph in full-block light-shade medium-shade dark-shade; do
  work=$tmpdir/$glyph
  mkdir -- "$work"
  cp -- "$tmpdir/child.zsh" "$work/child.zsh"
  print -rn -- $'Receiving objects: \xe2\x96\x88\xe2\x96' >"$work/prefix.bin"
  print -rn -- "$glyph_tails[$glyph]"$'\xe2\x96\x91\xe2\x96\x92 42%' >"$work/suffix.bin"
  cat -- "$work/prefix.bin" "$work/suffix.bin" >"$work/expected.bin"

  ( run_case "$work" ) >"$work/case.stdout" 2>"$work/case.stderr" &
  case_pid=$!
  ticks=0
  while kill -0 -- $case_pid 2>/dev/null; do
    sleep 0.05
    (( ++ticks < 300 )) || fail "$glyph case exceeded fifteen seconds"
  done
  case_status=0
  wait $case_pid || case_status=$?
  case_pid=0

  if [[ -s $work/case.stderr ]]; then
    print -ru2 -- "$glyph case stderr:"
    cat -- "$work/case.stderr" >&2
  fi
  (( case_status == 0 )) || fail "$glyph case exited with status $case_status"
  [[ ! -s $work/case.stderr ]] || fail "$glyph case wrote to stderr"
  cmp -s -- "$work/expected.bin" "$work/transcript" ||
    fail "$glyph case transcript differs from the bytes the PTY child wrote"
done

print -r -- "upstream smoke drain checks passed (zsh $ZSH_VERSION)"
