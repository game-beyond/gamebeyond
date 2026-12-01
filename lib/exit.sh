# What has to be undone however a command ends, newest first. The one EXIT
# trap runs every cleanup, so adding one never drops another, such as the lock
# finish_command releases. Each is a function name. Sourced by bin/gamebeyond
# and by lib/tools, so both clean up the same way.
#
# The list belongs to the process that made it: a subshell (Bash 3.2 has no
# BASHPID; BASH_SUBSHELL tells them apart) starts its own, rather than running
# its parent's at its exit, which would release the parent's lock.
EXIT_CLEANUPS=""
EXIT_CLEANUPS_SHELL=""
on_exit() {
  if [[ "$EXIT_CLEANUPS_SHELL" != "$BASH_SUBSHELL" ]]; then
    EXIT_CLEANUPS=""
    EXIT_CLEANUPS_SHELL="$BASH_SUBSHELL"
  fi
  [[ " $EXIT_CLEANUPS " == *" $1 "* ]] || EXIT_CLEANUPS="$1 $EXIT_CLEANUPS"
  trap run_exit_cleanups EXIT
}

# Each in a subshell of its own, so one that fails, or dies, skips no other.
run_exit_cleanups() {
  local cleanup
  for cleanup in $EXIT_CLEANUPS; do ( "$cleanup" ) || true; done
}
