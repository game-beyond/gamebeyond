// DLSS frame generation (MetalFX frame interpolation on D3DMetal 4, macOS 26),
// through direct NGX calls: a textured bar moves 32 pixels a frame over a
// background moving 8, and the generated frame is compared with the scene drawn
// half way between the last two real frames. Run again with wrong motion
// vectors to see whether the layer uses them.
//
// D3DMetal offers it only to a program with nvngx_dlssg.dll in its folder, as
// every DLSS-G game ships; run.sh puts an empty marker of that name there.
#include "ngx.h"

enum { WIDTH = 512, HEIGHT = 512, BAR = 64, BAR_STEP = 32, BACKGROUND_STEP = 8, FRAMES = 8, TOP = 128, BOTTOM = 384 };
#define SENTINEL 0xffff00ffu
static unsigned int frame_pixels[WIDTH * HEIGHT], blank[WIDTH * HEIGHT];
static float depth_pixels[WIDTH * HEIGHT];
static unsigned short motion_pixels[WIDTH * HEIGHT * 2];
static float generated[2][WIDTH * HEIGHT];

static int bar_left(int half_frames) { return 64 + half_frames * BAR_STEP / 2; }

// the scene at a time counted in half frames; bar and background textured so
// every pixel has something to match
static unsigned int scene(int x, int y, int half_frames) {
  int left = bar_left(half_frames), shift = half_frames * BACKGROUND_STEP / 2;
  if (x >= left && x < left + BAR && y >= TOP && y < BOTTOM)
    return 200 + ((x - left) / 8 + y / 8) % 2 * 50;
  return 30 + (((x - shift + 1024) / 16 + y / 16) % 2) * 60;
}

// half floats of the motion back to where each pixel was, or deliberately wrong
static void draw(int half_frames, int wrong_motion) {
  int x, y, left = bar_left(half_frames);
  for (y = 0; y < HEIGHT; y++)
    for (x = 0; x < WIDTH; x++) {
      int inside = x >= left && x < left + BAR && y >= TOP && y < BOTTOM;
      frame_pixels[y * WIDTH + x] = 0xff000000u | scene(x, y, half_frames) * 0x010101u;
      depth_pixels[y * WIDTH + x] = inside ? 0.2f : 0.8f;
      // -32 is 0xd000, -8 is 0xc800, +32 is 0x5000
      motion_pixels[(y * WIDTH + x) * 2] = wrong_motion ? (inside ? 0x5000 : 0) : (inside ? 0xd000 : 0xc800);
      motion_pixels[(y * WIDTH + x) * 2 + 1] = 0;
    }
}

// mean difference from the scene at a time, over the rows and columns the bar crossed
static double error_against(const float *image, int half_frames, int blend_with) {
  int x, y, from = bar_left(2 * FRAMES - 4) - 16, to = bar_left(2 * FRAMES - 2) + BAR + 16;
  double sum = 0;
  for (y = TOP; y < BOTTOM; y++)
    for (x = from; x < to; x++) {
      double expected = scene(x, y, half_frames);
      if (blend_with >= 0) expected = (expected + scene(x, y, blend_with)) / 2;
      sum += fabs(image[y * WIDTH + x] - expected);
    }
  return sum / ((BOTTOM - TOP) * (to - from));
}

static int run(int wrong_motion, int *untouched) {
  // a 60 degree projection, row vectors
  static const float view_to_clip[16] = {1.732f, 0, 0, 0, 0, 1.732f, 0, 0, 0, 0, 1.0001f, 1, 0, 0, -0.10001f, 0};
  static const float clip_to_view[16] = {0.5774f, 0, 0, 0, 0, 0.5774f, 0, 0, 0, 0, 0, -9.999f, 0, 0, 1, 10};
  static const float identity[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
  NgxHandle *handle = NULL;
  ID3D12Resource *interpolated, *real, *backbuffer, *depth, *motion;
  const char *rows;
  int frame, x, y;

  for (x = 0; x < WIDTH * HEIGHT; x++) blank[x] = SENTINEL;
  interpolated = filled_texture(WIDTH, HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, blank, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS | D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  real = filled_texture(WIDTH, HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, blank, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS | D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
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
  ngx_check(ngx_create(list, NGX_FRAME_GENERATION, ngx, &handle), "CreateFeature FrameGeneration");
  submit("create feature");

  for (frame = 0; frame < FRAMES; frame++) {
    draw(2 * frame, wrong_motion);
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

  rows = read_texture(interpolated, WIDTH, HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  *untouched = 0;
  for (y = 0; y < HEIGHT; y++)
    for (x = 0; x < WIDTH; x++) {
      unsigned int pixel = ((const unsigned int *)(rows + y * ROW_PITCH(WIDTH, 4)))[x];
      *untouched += pixel == SENTINEL;
      generated[wrong_motion][y * WIDTH + x] = (float)(pixel & 255);
    }
  return 0;
}

// where the solid bar starts and ends on the middle row, and how many pixels are half-tones
static void report_row(const float *image, const char *prefix) {
  const float *row = image + 256 * WIDTH;
  int x, left = -1, right = -1, blended = 0;
  char key[64];
  for (x = 0; x < WIDTH; x++) {
    if (row[x] >= 190) {
      if (left < 0) left = x;
      right = x + 1;
    } else if (row[x] > 100) blended++;
  }
  snprintf(key, sizeof(key), "%s_bar_left", prefix);
  json_integer(key, left);
  snprintf(key, sizeof(key), "%s_bar_right", prefix);
  json_integer(key, right);
  snprintf(key, sizeof(key), "%s_blended_pixels", prefix);
  json_integer(key, blended);
  {
    // the row across both bar positions, every fourth pixel, for a reader to see
    char tones[256] = "";
    size_t length = 0;
    for (x = bar_left(2 * FRAMES - 4) - 8; x < bar_left(2 * FRAMES - 2) + BAR + 8 && length < sizeof(tones) - 8; x += 4)
      length += (size_t)snprintf(tones + length, sizeof(tones) - length, "%s%d", length ? " " : "", (int)row[x]);
    snprintf(key, sizeof(key), "%s_row_from_%d_step_4", prefix, bar_left(2 * FRAMES - 4) - 8);
    json_string(key, tones);
  }
}

int main(int argc, char **argv) {
  int untouched, untouched_wrong, current = 2 * (FRAMES - 1), previous = current - 2, half_way = current - 1, x;
  double half_error, blend_error, previous_error, current_error, wrong_error, motion_effect = 0;

  begin("framegen", argc, argv);
  open_device();
  ngx_open();
  json_integer("reported_frame_generation_available", ngx_int("FrameGeneration.Available"));
  json_integer("multi_frame_count_max", ngx_int("DLSSG.MultiFrameCountMax"));
  if (ngx_int("FrameGeneration.Available") != 1) unsupported("FrameGeneration.Available is not 1");

  run(0, &untouched);
  run(1, &untouched_wrong);
  json_integer("pixels_untouched", untouched + untouched_wrong);
  if (untouched || untouched_wrong) failed("the generated frame was not written");
  half_error = error_against(generated[0], half_way, -1);
  blend_error = error_against(generated[0], previous, current);
  previous_error = error_against(generated[0], previous, -1);
  current_error = error_against(generated[0], current, -1);
  wrong_error = error_against(generated[1], half_way, -1);
  for (x = 0; x < WIDTH * HEIGHT; x++) motion_effect += fabs(generated[0][x] - generated[1][x]);
  json_integer("expected_bar_left", bar_left(half_way));
  json_integer("expected_bar_right", bar_left(half_way) + BAR);
  report_row(generated[0], "generated");
  json_number("error_to_half_way", half_error);
  json_number("error_to_blend", blend_error);
  json_number("error_to_previous", previous_error);
  json_number("error_to_current", current_error);
  json_number("wrong_motion_error_to_half_way", wrong_error);
  json_number("wrong_motion_changes_pixels", motion_effect / (WIDTH * HEIGHT));
  json_bool("uses_motion_vectors", motion_effect / (WIDTH * HEIGHT) > 0.5);
  // within ten levels of the half-way scene, and nearer it than to anything simpler
  if (half_error < 10 && half_error < blend_error / 2 && half_error < previous_error / 2 && half_error < current_error / 2) works();
  accepted("an interpolated frame of the right size came out of direct NGX calls, but it is not the half-way scene within the error budget; see the errors and the row");
  return 0;
}
