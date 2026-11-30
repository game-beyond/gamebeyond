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
  local since="$1"
  require_wrapper
  [[ "$since" =~ ^[0-9]+$ ]] || die 'performance --since requires a time in seconds'
  LOG="$(performance_log)" SINCE="$since" python3 - <<'PYTHON'
import json, os, re, statistics, time

pattern = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\.\d+ \S+\[(\d+):\w+\] metal-HUD: (.*)$")
since = int(os.environ["SINCE"])
seconds = {}
try:
    with open(os.environ["LOG"], errors="replace") as log:
        for line in log:
            match = pattern.match(line)
            if not match:
                continue
            stamp = time.mktime(time.strptime(match.group(1), "%Y-%m-%d %H:%M:%S"))
            if stamp < since:
                continue
            try:
                values = [float(v) for v in match.group(3).strip(", \n").split(",") if v]
            except ValueError:
                continue
            intervals, gpu = values[3::2], values[4::2]
            if intervals and len(intervals) == len(gpu):
                seconds.setdefault(match.group(2), []).append((intervals, gpu))
except OSError:
    pass

# The game, not a launcher window that also happens to draw through Metal.
process = max(seconds.values(), key=len, default=[])
if not process:
    print(json.dumps({"seconds": 0}))
else:
    frame = statistics.median(sum(i) / len(i) for i, _ in process)
    gpu = statistics.median(sum(g) / len(g) for _, g in process)
    fps = 1000 / frame if frame else 0
    limit = "gpu" if gpu >= 0.8 * frame else "cpu" if fps < 40 else "none"
    print(json.dumps({"seconds": len(process), "fps": round(fps, 1),
                      "gpuMs": round(gpu, 1), "frameMs": round(frame, 1), "limit": limit}))
PYTHON
}
