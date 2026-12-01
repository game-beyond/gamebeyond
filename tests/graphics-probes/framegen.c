// DLSS frame generation (MetalFX frame interpolation on D3DMetal 4, macOS 26):
// a bright bar moves between frames; the generated frame must hold it half way.
// D3DMetal offers it only to a program with nvngx_dlssg.dll in its folder, as
// every DLSS-G game ships; run.sh puts an empty marker of that name there.
#include "ngx.h"

enum { WIDTH = 512, HEIGHT = 512, BAR = 64, STEP = 32, FRAMES = 8 };
#define SENTINEL 0xffff00ffu
static unsigned int frame_pixels[WIDTH * HEIGHT], blank[WIDTH * HEIGHT];
static float depth_pixels[WIDTH * HEIGHT];
static unsigned short motion_pixels[WIDTH * HEIGHT * 2];

// a moving textured bar over a static textured background, so every pixel has
// something to match
static void draw(int left) {
  int x, y;
  for (y = 0; y < HEIGHT; y++)
    for (x = 0; x < WIDTH; x++) {
      int inside = x >= left && x < left + BAR && y >= 128 && y < 384;
      unsigned int tone = inside ? 220 + ((x - left) / 8 + y / 8) % 2 * 35 : 20 + (x / 16 + y / 16) % 2 * 20;
      frame_pixels[y * WIDTH + x] = 0xff000000u | tone * 0x010101u;
      depth_pixels[y * WIDTH + x] = inside ? 0.2f : 0.8f;
      // half floats; pixels to where this was in the previous frame, -32 is 0xd000
      motion_pixels[(y * WIDTH + x) * 2] = inside ? 0xd000 : 0;
      motion_pixels[(y * WIDTH + x) * 2 + 1] = 0;
    }
}

// the bar's left and right edge along the middle row, or -1
static void bar_edges(const char *rows, int *left, int *right) {
  const unsigned int *row = (const unsigned int *)(rows + 256 * ROW_PITCH(WIDTH, 4));
  int x;
  *left = *right = -1;
  for (x = 0; x < WIDTH; x++)
    if ((row[x] & 255) > 130 && row[x] != SENTINEL) {
      if (*left < 0) *left = x;
      *right = x + 1;
    }
}

int main(void) {
  // a 60 degree projection, row vectors
  static const float view_to_clip[16] = {1.732f, 0, 0, 0, 0, 1.732f, 0, 0, 0, 0, 1.0001f, 1, 0, 0, -0.10001f, 0};
  static const float clip_to_view[16] = {0.5774f, 0, 0, 0, 0, 0.5774f, 0, 0, 0, 0, 0, -9.999f, 0, 0, 1, 10};
  static const float identity[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
  NgxHandle *handle = NULL;
  ID3D12Resource *interpolated, *real, *readback, *backbuffer, *depth, *motion;
  NgxResult result;
  int available, frame, x, untouched = 0, left = 0, interpolated_left, interpolated_right, previous_left, expected;
  char *rows;

  begin("framegen");
  open_device();
  ngx_open();
  json_integer("frame_generation_available", ngx_int("FrameGeneration.Available"));
  json_integer("multi_frame_count_max", ngx_int("DLSSG.MultiFrameCountMax"));
  available = ngx_int("FrameGeneration.Available") == 1;

  for (x = 0; x < WIDTH * HEIGHT; x++) blank[x] = SENTINEL;
  interpolated = filled_texture(WIDTH, HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, blank, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS | D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  real = filled_texture(WIDTH, HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, blank, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS | D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  readback = make_buffer(ROW_PITCH(WIDTH, 4) * HEIGHT, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_COPY_DEST);
  submit("upload");

  ngx->methods->SetUInt(ngx, "CreationNodeMask", 1);
  ngx->methods->SetUInt(ngx, "VisibilityNodeMask", 1);
  ngx->methods->SetUInt(ngx, "Width", WIDTH);
  ngx->methods->SetUInt(ngx, "Height", HEIGHT);
  ngx->methods->SetUInt(ngx, "OutWidth", WIDTH);
  ngx->methods->SetUInt(ngx, "OutHeight", HEIGHT);
  ngx->methods->SetUInt(ngx, "DLSSG.BackbufferFormat", DXGI_FORMAT_R8G8B8A8_UNORM);
  ngx->methods->SetUInt(ngx, "DLSSG.InternalWidth", WIDTH);
  ngx->methods->SetUInt(ngx, "DLSSG.InternalHeight", HEIGHT);
  ngx->methods->SetUInt(ngx, "DLSSG.DynamicResolution", 0);
  // a game never asks when the flag says no; tried anyway, to know why
  result = ngx_create(list, NGX_FRAME_GENERATION, ngx, &handle);
  json_hex("create", result);
  if (!available && result != NGX_SUCCESS) unsupported("FrameGeneration.Available is not 1 and creating it fails");
  ngx_check(result, "CreateFeature FrameGeneration");
  submit("create feature");

  for (frame = 0; frame < FRAMES; frame++) {
    left = 64 + frame * STEP;
    draw(left);
    backbuffer = filled_texture(WIDTH, HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, frame_pixels, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    depth = filled_texture(WIDTH, HEIGHT, DXGI_FORMAT_R32_FLOAT, 4, depth_pixels, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    motion = filled_texture(WIDTH, HEIGHT, DXGI_FORMAT_R16G16_FLOAT, 4, motion_pixels, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    ngx->methods->SetD3D12(ngx, "DLSSG.Backbuffer", backbuffer);
    ngx->methods->SetD3D12(ngx, "DLSSG.MVecs", motion);
    ngx->methods->SetD3D12(ngx, "DLSSG.Depth", depth);
    ngx->methods->SetD3D12(ngx, "DLSSG.OutputInterpolated", interpolated);
    ngx->methods->SetD3D12(ngx, "DLSSG.OutputReal", real);
    ngx->methods->SetUInt(ngx, "DLSSG.MultiFrameCount", 1);
    ngx->methods->SetUInt(ngx, "DLSSG.MultiFrameIndex", 1);
    ngx->methods->SetPointer(ngx, "DLSSG.CameraViewToClip", (void *)view_to_clip);
    ngx->methods->SetPointer(ngx, "DLSSG.ClipToCameraView", (void *)clip_to_view);
    ngx->methods->SetPointer(ngx, "DLSSG.ClipToLensClip", (void *)identity);
    ngx->methods->SetPointer(ngx, "DLSSG.ClipToPrevClip", (void *)identity);
    ngx->methods->SetPointer(ngx, "DLSSG.PrevClipToClip", (void *)identity);
    ngx->methods->SetFloat(ngx, "DLSSG.JitterOffsetX", 0);
    ngx->methods->SetFloat(ngx, "DLSSG.JitterOffsetY", 0);
    ngx->methods->SetFloat(ngx, "DLSSG.MvecScaleX", 1.0f / WIDTH);
    ngx->methods->SetFloat(ngx, "DLSSG.MvecScaleY", 1.0f / HEIGHT);
    ngx->methods->SetFloat(ngx, "DLSSG.CameraNear", 0.1f);
    ngx->methods->SetFloat(ngx, "DLSSG.CameraFar", 1000);
    ngx->methods->SetFloat(ngx, "DLSSG.CameraFOV", 1.0472f);
    ngx->methods->SetFloat(ngx, "DLSSG.CameraAspectRatio", 1);
    ngx->methods->SetFloat(ngx, "DLSSG.CameraUpY", 1);
    ngx->methods->SetFloat(ngx, "DLSSG.CameraRightX", 1);
    ngx->methods->SetFloat(ngx, "DLSSG.CameraFwdZ", 1);
    ngx->methods->SetUInt(ngx, "DLSSG.ColorBuffersHDR", 0);
    ngx->methods->SetUInt(ngx, "DLSSG.DepthInverted", 0);
    ngx->methods->SetUInt(ngx, "DLSSG.CameraMotionIncluded", 1);
    ngx->methods->SetUInt(ngx, "DLSSG.Reset", frame == 0);
    ngx->methods->SetUInt(ngx, "DLSSG.BackbufferSubrectWidth", WIDTH);
    ngx->methods->SetUInt(ngx, "DLSSG.BackbufferSubrectHeight", HEIGHT);
    ngx->methods->SetUInt(ngx, "DLSSG.MVecsSubrectWidth", WIDTH);
    ngx->methods->SetUInt(ngx, "DLSSG.MVecsSubrectHeight", HEIGHT);
    ngx->methods->SetUInt(ngx, "DLSSG.DepthSubrectWidth", WIDTH);
    ngx->methods->SetUInt(ngx, "DLSSG.DepthSubrectHeight", HEIGHT);
    ngx_check(ngx_evaluate(list, handle, ngx, NULL), "EvaluateFeature FrameGeneration");
    submit("evaluate");
    ID3D12Resource_Release(backbuffer);
    ID3D12Resource_Release(depth);
    ID3D12Resource_Release(motion);
  }

  transition(interpolated, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE);
  copy_texture(interpolated, readback, WIDTH, HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, 1);
  submit("readback");
  rows = map(readback);
  for (x = 0; x < WIDTH * HEIGHT; x++) untouched += ((unsigned int *)rows)[x] == SENTINEL;
  bar_edges(rows, &interpolated_left, &interpolated_right);
  previous_left = left - STEP;
  expected = left - STEP / 2;
  json_integer("pixels_untouched", untouched);
  json_integer("bar_previous_frame", previous_left);
  json_integer("bar_current_frame", left);
  json_integer("bar_expected", expected);
  json_integer("bar_generated_left", interpolated_left);
  json_integer("bar_generated_right", interpolated_right);
  if (untouched) failed("the generated frame was not written");
  if (interpolated_left < expected - STEP / 4 || interpolated_left > expected + STEP / 4 ||
      interpolated_right < expected + BAR - STEP / 4 || interpolated_right > expected + BAR + STEP / 4)
    failed("the generated frame does not hold the bar half way");
  if (!available) {
    json_string("reason", "it works, but FrameGeneration.Available does not say so, so games will not use it");
    finish("reported unavailable, works when forced", 1);
  }
  works();
  return 0;
}
