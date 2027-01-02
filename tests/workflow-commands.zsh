# Two functions for a test that shows another program's output on standard error.
# GitHub Actions reads some printed lines as commands to the runner. That output
# is only text, so these turn the commands off before it and on again after it.
# Elsewhere they do nothing. tests/upstream-prompt.zsh and
# tests/upstream-smoke.zsh source this file; tests/run.zsh does not run it.

typeset -g workflow_commands_token=

# Call this only after the program has ended. The word that turns the commands on
# again is random, and is made here. If this fails, do not show the output.
function stop_workflow_commands {
  emulate -L zsh
  setopt nomultibyte
  (( ${+GITHUB_ACTIONS} )) || return 0
  local random_bytes= byte token=
  zmodload zsh/system && sysread -s 16 random_bytes </dev/urandom || true
  for byte in ${(s::)random_bytes}; do
    token+=${(l:2::0:)$(( [##16] #byte ))}
  done
  (( $#token == 32 )) || {
    print -ru2 -- 'The output is not shown, because /dev/urandom could not be read.'
    return 1
  }
  workflow_commands_token=$token
  print -ru2 -- "::stop-commands::$token"
}

# What was printed since must end with a newline.
function resume_workflow_commands {
  emulate -L zsh
  [[ -n $workflow_commands_token ]] || return 0
  print -ru2 -- "::$workflow_commands_token::"
  workflow_commands_token=
}
