# How the last session ran, from the frame lines Metal's performance HUD
# writes to the environment's log. Metal logs only while the HUD is enabled, so
# it is enabled fully transparent at its smallest size.
# Each line is one second of one process: a frame counter, two memory figures,
# then a frame interval and a GPU time, in milliseconds, per frame.
performance_environment() {
  export MTL_HUD_ENABLED=1 MTL_HUD_LOG_ENABLED=1 MTL_HUD_OPACITY=0 MTL_HUD_SCALE=0.15
}

performance_log() {
  printf '%s\n' "$WRAPPER/Contents/SharedSupport/Logs/GameBeyondEngine.log"
}

# The graphics card is the limit when it is busy for most of each frame. Slow
# with an idle card is the processor's side, which no renderer changes.
performance_json() {
  local since="$1" log
  require_wrapper
  [[ "$since" =~ ^[0-9]+$ ]] || die 'performance --since requires a time in seconds'
  log="$(performance_log)"
  if [[ ! -r "$log" ]]; then
    printf '{"seconds": 0}\n'
    return 0
  fi
  # awk has no mktime: the log's local timestamps compare as text to the cutoff
  LC_ALL=C /usr/bin/awk -v since="$(/bin/date -r "$since" '+%Y-%m-%d %H:%M:%S')" '
    function sort(values, count,    gap, i, j, held) {
      for (gap = int(count / 2); gap > 0; gap = int(gap / 2))
        for (i = gap + 1; i <= count; i++) {
          held = values[i]
          for (j = i; j > gap && values[j - gap] > held; j -= gap) values[j] = values[j - gap]
          values[j] = held
        }
    }
    function median(values, count,    middle) {
      sort(values, count)
      middle = int((count + 1) / 2)
      return count % 2 ? values[middle] : (values[middle] + values[middle + 1]) / 2
    }
    BEGIN { pattern = "^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\\.[0-9]+ [^ \t]+\\[[0-9]+:[A-Za-z0-9_]+\\] metal-HUD: " }
    $0 ~ pattern {
      stamp = substr($0, 1, 19)
      if (stamp < since) next
      line = $0
      sub(/^[^ ]+ [^ ]+ [^ ]+\[/, "", line)
      process = line
      sub(/:.*/, "", process)
      sub(/^.*\] metal-HUD: /, "", line)
      gsub(/^[, ]+|[, ]+$/, "", line)
      fields = split(line, parts, ",")
      valid = 1; kept = 0
      for (field = 1; field <= fields; field++) {
        if (parts[field] == "") continue
        # finite numbers only: one nan or inf would poison the medians, and JSON cannot carry either
        if (parts[field] !~ /^[ \t\r]*[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][-+]?[0-9]+)?[ \t\r]*$/) { valid = 0; break }
        values[++kept] = parts[field] + 0
      }
      if (!valid) next
      intervals = 0; gpus = 0; frame_sum = 0; gpu_sum = 0
      for (index_ = 4; index_ <= kept; index_ += 2) { intervals++; frame_sum += values[index_] }
      for (index_ = 5; index_ <= kept; index_ += 2) { gpus++; gpu_sum += values[index_] }
      if (intervals == 0 || intervals != gpus) next
      if (!(process in seen)) { seen[process] = 1; order[++processes] = process }
      count[process]++
      frame_mean[process, count[process]] = frame_sum / intervals
      gpu_mean[process, count[process]] = gpu_sum / gpus
    }
    END {
      # the game, not a launcher window that also happens to draw through Metal
      best = ""; best_count = 0
      for (number = 1; number <= processes; number++)
        if (count[order[number]] > best_count) { best = order[number]; best_count = count[best] }
      if (best_count == 0) { print "{\"seconds\": 0}"; exit }
      for (number = 1; number <= best_count; number++) {
        frames[number] = frame_mean[best, number]
        gpu_times[number] = gpu_mean[best, number]
      }
      frame = median(frames, best_count)
      gpu = median(gpu_times, best_count)
      fps = frame ? 1000 / frame : 0
      limit = gpu >= 0.8 * frame ? "gpu" : fps < 40 ? "cpu" : "none"
      printf "{\"seconds\": %d, \"fps\": %s, \"gpuMs\": %.1f, \"frameMs\": %.1f, \"limit\": \"%s\"}\n",
        best_count, frame ? sprintf("%.1f", fps) : "0", gpu, frame, limit
    }' "$log"
}
