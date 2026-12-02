# Wine processes a finished run left behind.
#
# A run's Windows processes (services.exe, the probe) can outlive their
# wineserver, their launcher, and even the deletion of their prefix. Their
# command line is only C:\..., and Wine's preloader hides their environment, so
# the one handle left is where they run: a working directory or mapped code
# under a run-owned path. Such paths end in -<pid> of the run that made them;
# once that pid is gone, anything still inside is an orphan.

# orphan_holders <runtime> <name-prefix>: pids to reap, one per line.
orphan_holders() {
  local runtime=$1 name_prefix=$2 pid owner
  lsof -w -d cwd,txt -Fpn 2>/dev/null | awk -v base="$runtime/$name_prefix" '
    /^p/ { pid = substr($0, 2); next }
    /^n/ {
      path = substr($0, 2)
      if (index(path, base) != 1) next
      name = substr(path, length(base) + 1)
      sub(/\/.*/, "", name)
      count = split(name, part, "-")
      if (part[count] ~ /^[0-9]+$/) print pid, part[count]
    }' | sort -u | while read -r pid owner; do
      [ "$pid" = "$$" ] && continue
      kill -0 "$owner" 2>/dev/null && continue
      printf '%s\n' "$pid"
    done | sort -u
}

# reap_orphans <runtime> <name-prefix>: kill them; prints how many.
reap_orphans() {
  local pids count=0
  pids=$(orphan_holders "$1" "$2")
  if [ -n "$pids" ]; then
    count=$(printf '%s\n' "$pids" | wc -l | tr -d ' ')
    # shellcheck disable=SC2086
    kill -9 $pids 2>/dev/null || true
    sleep 0.5
  fi
  printf '%s\n' "$count"
}
