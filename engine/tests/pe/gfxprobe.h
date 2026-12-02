/* Shared scaffolding for the M5 Direct3D probes.
 *
 * Two workloads live behind the same output contract:
 *
 *   clear  (--draws 0, the default)
 *       The original loop: clear the target to a colour that changes every
 *       frame, present, record the wall time of the submission. Cheap, proves
 *       a device and a live swapchain, and is far too small to time a
 *       renderer.
 *
 *   shaded (--draws N)
 *       N draws per frame of a full-target quad through checked-in bytecode
 *       (tests/pe/gfxshaders.h), each pixel running --pixel-iters unrolled ALU
 *       iterations, with no depth test so every draw shades every pixel. The
 *       same HLSL compiles to the SM3 variants D3D9 runs, the SM4 variants
 *       D3D10 and D3D11 both run, and the SM5 variants D3D12 requires, so
 *       those cells run equivalent work rather than merely similarly named
 *       work.
 *
 * For D3D9, D3D10 and D3D11 only shaded frames are anchored on GPU completion;
 * --draws 0 keeps the submit-timed behaviour schema 1 had, so earlier
 * clear-only results stay comparable. D3D12 has no submit-timed path: its
 * clear loop fenced to completion from the start and still does. An anchored
 * frame ends an event query (D3D9/10/11) or signals and waits a fence (D3D12)
 * before stopping the clock, so a layer that returns immediately from Present
 * and finishes later cannot look fast. Each frame therefore reports three
 * numbers -- total, the submit half, and the wait half. A stack whose wait
 * half is ~0 has either finished the work or failed to implement the anchor;
 * `gpu-anchor=` says which was asked for and whether it was available. A
 * failed query or fence fails the run; it never counts as a fast frame.
 *
 * --offscreen renders to an offscreen render target and never presents, which
 * removes swapchain and display pacing from the measurement. It still opens
 * the window, because D3D9 device creation requires one.
 *
 * The output is line-oriented and stable so scripts/gpu-bench.sh can parse it
 * without knowing which API ran:
 *
 *   probe: schema=2
 *   probe: api=<name> bits=<32|64>
 *   probe: workload=<clear|shaded> draws=N pixel-iters=K present=<on|off>
 *   probe: gpu-anchor=<event-query|fence|none> ...
 *   probe: <key>=<value>            adapter/driver/feature-level facts
 *   probe: first-frame-ms=<float>   window shown -> first frame complete
 *   frame,<index>,<total_ms>,<submit_ms>,<wait_ms>,<qpc_end_ms>
 *   probe: frames=... mean=... p50=... p99=... worst1=... min=... max=...
 *   probe: percentile-index=... convention=...
 *   probe: submit-mean=... wait-mean=...
 *   probe: hitch5x frame=... total=... submit=... wait=... qpc-end=...
 *   probe: hitch5x-count=<n> threshold-ms=<5 * p50>
 *   probe: done
 *
 * Field 3 of a frame row is the frame time in both schemas; schema 2 only
 * appends columns, so a schema-1 reader still reads it correctly.
 *
 * `qpc_end_ms` is the absolute QueryPerformanceCounter reading at which the
 * frame finished, not a duration: two frames' stamps say whether a slow frame
 * sat next to its neighbours or whether the loop stalled between them, which a
 * per-frame duration alone cannot answer. One `hitch5x` line is then printed
 * per post-warm-up frame longer than five times the run's own p50, so the tail
 * can be read as discrete spikes or as a raised shoulder without re-parsing
 * every frame row. The threshold is relative to the run, so it means the same
 * thing on a 1 ms cell and on an 8 ms one.
 *
 * Anything that fails prints `probe: FAIL <reason>` and exits 46, so a missing
 * layer is never mistaken for a slow one. A completed run exits 45. A watchdog
 * thread hard-exits at --seconds so no probe can hang a harness.
 *
 * A probe that runs the shaded workload includes tests/pe/gfxshaders.h before
 * this header. All four D3D probes now do; a probe that did not would pay
 * nothing for the bytecode, but would also have to refuse --draws rather than
 * run the clear loop under a shaded cell's label.
 */
#ifndef GFXPROBE_H
#define GFXPROBE_H

#include <windows.h>
#include <psapi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PROBE_DONE 45
#define PROBE_FAIL 46
#define PROBE_SCHEMA 2
#define GFX_MAX_FRAMES 20000

static LARGE_INTEGER gfx_freq;
static double gfx_times[GFX_MAX_FRAMES];    /* total: submit + GPU wait */
static double gfx_submit[GFX_MAX_FRAMES];
static double gfx_wait[GFX_MAX_FRAMES];
static double gfx_stamp[GFX_MAX_FRAMES];    /* absolute QPC at frame completion */

typedef struct {
  int frames;      /* frames to present */
  int width, height;
  int seconds;     /* watchdog */
  int warmup;      /* frames excluded from the summary */
  int draws;       /* 0 = the clear-only workload */
  int pixel_iters; /* ALU iterations per pixel, snapped to a compiled variant */
  int offscreen;   /* render to an offscreen target and never present */
  const char *tag; /* harness correlation string, echoed back */
} gfx_opts;

static void gfx_fail(const char *why) {
  printf("probe: FAIL %s\n", why);
  fflush(stdout);
  ExitProcess(PROBE_FAIL);
}

static void gfx_info(const char *key, const char *value) {
  printf("probe: %s=%s\n", key, value);
}

static DWORD WINAPI gfx_watchdog(LPVOID arg) {
  Sleep((DWORD)(intptr_t)arg * 1000);
  printf("probe: FAIL watchdog expired\n");
  fflush(stdout);
  ExitProcess(PROBE_FAIL);
  return 0;
}

static void gfx_parse(int argc, char **argv, gfx_opts *o) {
  int i;
  o->frames = 600; o->width = 800; o->height = 600;
  o->seconds = 60; o->warmup = 60;
  o->draws = 0; o->pixel_iters = 16; o->offscreen = 0; o->tag = "";
  for (i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "--frames")  && i + 1 < argc) o->frames  = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--width")   && i + 1 < argc) o->width   = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--height")  && i + 1 < argc) o->height  = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--seconds") && i + 1 < argc) o->seconds = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--warmup")  && i + 1 < argc) o->warmup  = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--draws")   && i + 1 < argc) o->draws   = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--pixel-iters") && i + 1 < argc) o->pixel_iters = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--offscreen")) o->offscreen = 1;
    else if (!strcmp(argv[i], "--tag") && i + 1 < argc) o->tag = argv[++i];
  }
  if (o->frames < 1) o->frames = 1;
  if (o->frames > GFX_MAX_FRAMES) o->frames = GFX_MAX_FRAMES;
  if (o->warmup >= o->frames) o->warmup = 0;
  if (o->draws < 0) o->draws = 0;
  if (o->pixel_iters < 1) o->pixel_iters = 1;
  if (o->width < 16) o->width = 16;
  if (o->height < 16) o->height = 16;
}

static LRESULT CALLBACK gfx_wndproc(HWND h, UINT m, WPARAM w, LPARAM l) {
  if (m == WM_CLOSE) return 0;   /* the probe decides when it is finished */
  return DefWindowProcA(h, m, w, l);
}

static HWND gfx_window(const char *title, int width, int height) {
  WNDCLASSA wc;
  HWND hwnd;
  RECT r;
  memset(&wc, 0, sizeof(wc));
  wc.lpfnWndProc = gfx_wndproc;
  wc.hInstance = GetModuleHandleA(NULL);
  wc.hCursor = LoadCursorA(NULL, (LPCSTR)IDC_ARROW);
  wc.lpszClassName = "GbeGfxProbe";
  if (!RegisterClassA(&wc)) gfx_fail("RegisterClass");

  r.left = 0; r.top = 0; r.right = width; r.bottom = height;
  AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
  hwnd = CreateWindowA("GbeGfxProbe", title, WS_OVERLAPPEDWINDOW,
                       CW_USEDEFAULT, CW_USEDEFAULT,
                       r.right - r.left, r.bottom - r.top,
                       NULL, NULL, wc.hInstance, NULL);
  if (!hwnd) gfx_fail("CreateWindow");
  ShowWindow(hwnd, SW_SHOW);
  UpdateWindow(hwnd);
  if (GetSystemMetrics(SM_CXSCREEN) <= 0) gfx_fail("no display: SM_CXSCREEN is 0");
  return hwnd;
}

static void gfx_pump(void) {
  MSG msg;
  while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) {
    TranslateMessage(&msg);
    DispatchMessageA(&msg);
  }
}

static void gfx_begin(const char *api, const gfx_opts *o) {
  setvbuf(stdout, NULL, _IONBF, 0);
  QueryPerformanceFrequency(&gfx_freq);
  printf("probe: schema=%d\n", PROBE_SCHEMA);
  printf("probe: api=%s bits=%d\n", api, (int)(sizeof(void *) * 8));
  printf("probe: frames-requested=%d warmup=%d size=%dx%d\n",
         o->frames, o->warmup, o->width, o->height);
  printf("probe: workload=%s draws=%d pixel-iters=%d present=%s target=%s\n",
         o->draws > 0 ? "shaded" : "clear", o->draws, o->pixel_iters,
         o->offscreen ? "off" : "on", o->offscreen ? "offscreen" : "backbuffer");
  if (o->tag && o->tag[0]) printf("probe: tag=%s\n", o->tag);
  CreateThread(NULL, 0, gfx_watchdog, (LPVOID)(intptr_t)o->seconds, 0, NULL);
}

/* Restates what was actually run after the device has had its say: the
 * requested iteration count may have been snapped to a compiled variant, and
 * the shaded pixel budget is the number a reader needs to compare two cells. */
static void gfx_report_workload(const gfx_opts *o, int iters_used, const char *anchor) {
  printf("probe: gpu-anchor=%s\n", anchor);
  if (o->draws == 0) return;
#ifdef GBE_GFXSHADERS_H
  printf("probe: pixel-iters-used=%d pixel-iters-available=%s\n",
         iters_used, GBE_PS_ITERS_LIST);
  printf("probe: shaded-pixels-per-frame=%.0f alu-iterations-per-frame=%.0f\n",
         (double)o->draws * o->width * o->height,
         (double)o->draws * o->width * o->height * iters_used);
  printf("probe: shader-hlsl-sha256=%s\n", GBE_SHADER_HLSL_SHA256);
  printf("probe: shader-compiler=%s\n", GBE_SHADER_COMPILER);
#else
  (void)iters_used;
#endif
}

static double gfx_now_ms(void) {
  LARGE_INTEGER t;
  QueryPerformanceCounter(&t);
  return (double)t.QuadPart * 1000.0 / (double)gfx_freq.QuadPart;
}

static int gfx_cmp(const void *a, const void *b) {
  double x = *(const double *)a, y = *(const double *)b;
  return x < y ? -1 : (x > y ? 1 : 0);
}

static double gfx_mean(const double *v, int n) {
  double sum = 0; int i;
  for (i = 0; i < n; i++) sum += v[i];
  return n ? sum / n : 0.0;
}

/* Prints the raw series and the summary. `warmup` leading frames are printed
 * but excluded from every statistic, so the caller can see the ramp without it
 * polluting the median. */
static void gfx_report(int count, int warmup) {
  double sorted[GFX_MAX_FRAMES];
  double sum = 0, worst_sum = 0, hitch_threshold;
  int i, n = count - warmup, worst_n, hitch_count = 0;

  for (i = 0; i < count; i++)
    printf("frame,%d,%.4f,%.4f,%.4f,%.4f\n", i, gfx_times[i],
           gfx_submit[i], gfx_wait[i], gfx_stamp[i]);
  if (n <= 0) { printf("probe: FAIL no frames after warm-up\n"); ExitProcess(PROBE_FAIL); }

  memcpy(sorted, gfx_times + warmup, (size_t)n * sizeof(double));
  qsort(sorted, (size_t)n, sizeof(double), gfx_cmp);
  for (i = 0; i < n; i++) sum += sorted[i];

  worst_n = n / 100; if (worst_n < 1) worst_n = 1;
  for (i = n - worst_n; i < n; i++) worst_sum += sorted[i];

  printf("probe: frames=%d mean=%.4f p50=%.4f p99=%.4f worst1=%.4f min=%.4f max=%.4f\n",
         n, sum / n, sorted[n / 2], sorted[(int)((double)(n - 1) * 0.99)],
         worst_sum / worst_n, sorted[0], sorted[n - 1]);
  /* The two percentiles do not share one formula, so the line names both
   * rather than a single expression that is only true of p99: p50 is the
   * upper-middle order statistic, p99 is floor((n-1)*0.99). Neither
   * interpolates, and both indices are printed so a reader can check them. */
  printf("probe: percentile-index=p50:%d,p99:%d "
         "convention=p50:floor(n/2),p99:floor((n-1)*0.99),no-interpolation\n",
         n / 2, (int)((double)(n - 1) * 0.99));
  printf("probe: submit-mean=%.4f wait-mean=%.4f\n",
         gfx_mean(gfx_submit + warmup, n), gfx_mean(gfx_wait + warmup, n));
  hitch_threshold = sorted[n / 2] * 5.0;
  for (i = warmup; i < count; i++) {
    if (gfx_times[i] <= hitch_threshold) continue;
    hitch_count++;
    printf("probe: hitch5x frame=%d total=%.4f submit=%.4f wait=%.4f qpc-end=%.4f\n",
           i, gfx_times[i], gfx_submit[i], gfx_wait[i], gfx_stamp[i]);
  }
  printf("probe: hitch5x-count=%d threshold-ms=%.4f\n", hitch_count, hitch_threshold);
}

static void gfx_end(void) {
  FILETIME created, exited, kernel, user;
  PROCESS_MEMORY_COUNTERS memory;
  ULARGE_INTEGER kernel_ticks, user_ticks;

  memset(&memory, 0, sizeof(memory));
  memory.cb = sizeof(memory);
  if (!GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user))
    gfx_fail("GetProcessTimes");
  if (!GetProcessMemoryInfo(GetCurrentProcess(), &memory, sizeof(memory)))
    gfx_fail("GetProcessMemoryInfo");
  kernel_ticks.LowPart = kernel.dwLowDateTime;
  kernel_ticks.HighPart = kernel.dwHighDateTime;
  user_ticks.LowPart = user.dwLowDateTime;
  user_ticks.HighPart = user.dwHighDateTime;
  printf("probe: resources-schema=1 process-cpu-s=%.6f peak-rss-bytes=%llu\n",
         (double)(kernel_ticks.QuadPart + user_ticks.QuadPart) / 10000000.0,
         (unsigned long long)memory.PeakWorkingSetSize);
  printf("probe: done\n");
  fflush(stdout);
  ExitProcess(PROBE_DONE);
}

/* Clip-space quad covering the whole target, shared by every shaded probe so
 * the geometry is identical byte for byte: float4 position then float2 uv. */
typedef struct { float x, y, z, w, u, v; } gfx_vertex;
static const gfx_vertex gfx_quad[4] = {
  { -1.0f, -1.0f, 0.0f, 1.0f, 0.0f, 1.0f },
  { -1.0f,  1.0f, 0.0f, 1.0f, 0.0f, 0.0f },
  {  1.0f, -1.0f, 0.0f, 1.0f, 1.0f, 1.0f },
  {  1.0f,  1.0f, 0.0f, 1.0f, 1.0f, 0.0f },
};

#endif
