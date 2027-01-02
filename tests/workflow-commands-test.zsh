#!/usr/bin/env -S zsh -f
# Check the two functions in tests/workflow-commands.zsh. GitHub Actions would
# read what they print as commands to the runner, so each case runs in a shell of
# its own with all its output captured, and no failure message here quotes it.

emulate -L zsh
setopt errexit extendedglob nounset pipefail

readonly repo_root=${0:A:h:h}
readonly zsh_bin=${commands[zsh]:A}
readonly shown='shown output'
# The case exits with this status if it was told not to show its output.
readonly withheld_status=3

function fail {
  print -ru2 -- "workflow-commands test failed: $1"
  exit 1
}

# Show a line between the two functions, as the tests that source them do. Run
# the code in $1 first. The other arguments are environment assignments. Leave
# what was printed in $output, and the exit status in $exit_status.
function show_output {
  local setup=$1
  shift
  exit_status=0
  output=$(env -i "$@" $zsh_bin -f -c '
    setopt errexit nounset pipefail
    source $1
    eval $2
    stop_workflow_commands || exit $3
    print -ru2 -- $4
    resume_workflow_commands
  ' -- $repo_root/tests/workflow-commands.zsh "$setup" $withheld_status $shown 2>&1) || exit_status=$?
}

# Require the stop line, the shown line, and the resume line, in that order and
# with one word. Leave the word in $word.
function check_workflow_commands_off {
  show_output '' GITHUB_ACTIONS=true
  (( exit_status == 0 )) || fail "on GitHub Actions, showing a line exited with status $exit_status"
  local -a lines=("${(@f)output}")
  word=${lines[1]#::stop-commands::}
  [[ $lines[1] == ::stop-commands::* && $word == [0-9A-F](#c32) ]] ||
    fail 'the first line does not turn workflow commands off with a word of 32 hexadecimal digits'
  [[ ${lines[2]-} == $shown ]] || fail 'the shown line does not come right after the stop line'
  [[ ${lines[3]-} == ::$word:: ]] ||
    fail 'the line after the shown line does not turn workflow commands on again with the same word'
  (( $#lines == 3 )) || fail "expected 3 lines on GitHub Actions, not $#lines"
}

typeset output word
integer exit_status

check_workflow_commands_off
first_word=$word
check_workflow_commands_off
[[ $word != $first_word ]] || fail 'two runs used the same word'

show_output ''
(( exit_status == 0 )) || fail "outside GitHub Actions, showing a line exited with status $exit_status"
[[ $output == $shown ]] || fail 'outside GitHub Actions, something besides the shown line was printed'

# A function stands in for the builtin that reads /dev/urandom.
show_output 'function sysread { return 1 }' GITHUB_ACTIONS=true
(( exit_status == withheld_status )) ||
  fail "without random bytes, showing a line exited with status $exit_status, not $withheld_status"
[[ $output != *$shown* ]] || fail 'without random bytes, the line was shown'
[[ $output != *::* ]] || fail 'without random bytes, a workflow command was printed'

print -r -- 'workflow-commands checks passed'
