// DLSS (MetalFX upscaling on D3DMetal): NGX set up as a game does it, one
// feature, several evaluated frames, and the upscaled picture read back
#include "ngx.h"

enum { OUTPUT_WIDTH = 512, OUTPUT_HEIGHT = 512, FRAMES = 8 };
#define SENTINEL 0xffff00ffu
static unsigned int color_pixels[OUTPUT_WIDTH * OUTPUT_HEIGHT], output_pixels[OUTPUT_WIDTH * OUTPUT_HEIGHT];
static float depth_pixels[OUTPUT_WIDTH * OUTPUT_HEIGHT], motion_pixels[OUTPUT_WIDTH * OUTPUT_HEIGHT * 2];

// what a game asks before it offers DLSS at all
static void report_nvapi(void) {
  typedef void *(*Query)(unsigned int);
  HMODULE module = LoadLibraryA("nvapi64.dll");
  Query query = module ? (Query)(void *)GetProcAddress(module, "nvapi_QueryInterface") : NULL;
  int (*initialize)(void), (*enumerate)(void **, unsigned int *), (*full_name)(void *, char *), (*driver)(unsigned int *, char *);
  void *gpus[64] = {0};
  unsigned int count = 0, version = 0;
  char text[64] = "";
  int status;

  if (!query) {
    json_string("nvapi", "not present");
    return;
  }
  initialize = (void *)query(0x0150e828);
  enumerate = (void *)query(0xe5ac921f);
  full_name = (void *)query(0xceee8e9f);
  driver = (void *)query(0x2926aaad);
  status = initialize ? initialize() : -1;
  json_integer("nvapi_initialize", status);
  if (status) return;
  if (enumerate && !enumerate(gpus, &count)) json_integer("nvapi_gpus", count);
  if (count && full_name && !full_name(gpus[0], text)) json_string("nvapi_gpu", text);
  text[0] = 0;
  if (driver && !driver(&version, text)) {
    json_integer("nvapi_driver", version);
    json_string("nvapi_branch", text);
  }
}

static int near_color(unsigned int pixel, unsigned int expected) {
  int shift;
  for (shift = 0; shift < 24; shift += 8) {
    int difference = (int)(pixel >> shift & 255) - (int)(expected >> shift & 255);
    if (difference < -32 || difference > 32) return 0;
  }
  return 1;
}

int main(void) {
  static const unsigned int left = 0xff4080bfu, right = 0xff14c832u;
  unsigned int render_width = OUTPUT_WIDTH / 2, render_height = OUTPUT_HEIGHT / 2, untouched = 0, left_ok = 0, right_ok = 0;
  NgxResult (*optimal)(NgxParameters *) = NULL;
  NgxHandle *handle = NULL;
  ID3D12Resource *color, *depth, *motion, *output, *readback;
  UINT x, y, frame;
  char *rows;

  begin("dlss");
  open_device();
  report_nvapi();
  ngx_open();
  json_integer("super_sampling_available", ngx_int("SuperSampling.Available"));
  json_integer("needs_updated_driver", ngx_int("SuperSampling.NeedsUpdatedDriver"));
  json_integer("feature_init_result", ngx_int("SuperSampling.FeatureInitResult"));
  if (ngx_int("SuperSampling.Available") != 1) unsupported("SuperSampling.Available is not 1");

  if (ngx->methods->GetPointer(ngx, "DLSSOptimalSettingsCallback", (void **)&optimal) == NGX_SUCCESS && optimal) {
    unsigned int width = 0, height = 0;
    ngx->methods->SetUInt(ngx, "Width", OUTPUT_WIDTH);
    ngx->methods->SetUInt(ngx, "Height", OUTPUT_HEIGHT);
    ngx->methods->SetInt(ngx, "PerfQualityValue", 0);
    ngx->methods->SetInt(ngx, "RTXValue", 0);
    ngx_check(optimal(ngx), "DLSSOptimalSettingsCallback");
    ngx->methods->GetUInt(ngx, "OutWidth", &width);
    ngx->methods->GetUInt(ngx, "OutHeight", &height);
    json_integer("optimal_width", width);
    json_integer("optimal_height", height);
    if (width && height && width <= OUTPUT_WIDTH && height <= OUTPUT_HEIGHT) {
      render_width = width;
      render_height = height;
    }
  } else json_string("optimal_settings", "no callback");

  for (y = 0; y < render_height; y++)
    for (x = 0; x < render_width; x++) {
      color_pixels[y * render_width + x] = x < render_width / 2 ? left : right;
      depth_pixels[y * render_width + x] = 0.5f;
    }
  for (x = 0; x < OUTPUT_WIDTH * OUTPUT_HEIGHT; x++) output_pixels[x] = SENTINEL;
  color = filled_texture(render_width, render_height, DXGI_FORMAT_R8G8B8A8_UNORM, 4, color_pixels, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
  depth = filled_texture(render_width, render_height, DXGI_FORMAT_R32_FLOAT, 4, depth_pixels, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
  motion = filled_texture(render_width, render_height, DXGI_FORMAT_R16G16_FLOAT, 4, motion_pixels, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
  output = filled_texture(OUTPUT_WIDTH, OUTPUT_HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, output_pixels, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  submit("upload");

  ngx->methods->SetUInt(ngx, "CreationNodeMask", 1);
  ngx->methods->SetUInt(ngx, "VisibilityNodeMask", 1);
  ngx->methods->SetUInt(ngx, "Width", render_width);
  ngx->methods->SetUInt(ngx, "Height", render_height);
  ngx->methods->SetUInt(ngx, "OutWidth", OUTPUT_WIDTH);
  ngx->methods->SetUInt(ngx, "OutHeight", OUTPUT_HEIGHT);
  ngx->methods->SetInt(ngx, "PerfQualityValue", 0);
  // motion vectors at render resolution, automatic exposure
  ngx->methods->SetInt(ngx, "DLSS.Feature.Create.Flags", 1 << 1 | 1 << 6);
  ngx->methods->SetInt(ngx, "DLSS.Enable.Output.Subrects", 0);
  ngx_check(ngx_create(list, NGX_SUPER_SAMPLING, ngx, &handle), "CreateFeature SuperSampling");
  submit("create feature");

  for (frame = 0; frame < FRAMES; frame++) {
    ngx->methods->SetD3D12(ngx, "Color", color);
    ngx->methods->SetD3D12(ngx, "Depth", depth);
    ngx->methods->SetD3D12(ngx, "MotionVectors", motion);
    ngx->methods->SetD3D12(ngx, "Output", output);
    ngx->methods->SetFloat(ngx, "Jitter.Offset.X", 0);
    ngx->methods->SetFloat(ngx, "Jitter.Offset.Y", 0);
    ngx->methods->SetFloat(ngx, "MV.Scale.X", 1);
    ngx->methods->SetFloat(ngx, "MV.Scale.Y", 1);
    ngx->methods->SetFloat(ngx, "Sharpness", 0);
    ngx->methods->SetInt(ngx, "Reset", frame == 0);
    ngx->methods->SetUInt(ngx, "DLSS.Render.Subrect.Dimensions.Width", render_width);
    ngx->methods->SetUInt(ngx, "DLSS.Render.Subrect.Dimensions.Height", render_height);
    ngx->methods->SetFloat(ngx, "DLSS.Pre.Exposure", 1);
    ngx->methods->SetFloat(ngx, "DLSS.Exposure.Scale", 1);
    ngx_check(ngx_evaluate(list, handle, ngx, NULL), "EvaluateFeature SuperSampling");
    submit("evaluate");
  }

  readback = make_buffer(ROW_PITCH(OUTPUT_WIDTH, 4) * OUTPUT_HEIGHT, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_COPY_DEST);
  transition(output, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE);
  copy_texture(output, readback, OUTPUT_WIDTH, OUTPUT_HEIGHT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, 1);
  submit("readback");
  rows = map(readback);
  for (y = 0; y < OUTPUT_HEIGHT; y++)
    for (x = 0; x < OUTPUT_WIDTH; x++) {
      unsigned int pixel = *(unsigned int *)(rows + y * ROW_PITCH(OUTPUT_WIDTH, 4) + x * 4);
      untouched += pixel == SENTINEL;
      if (x < OUTPUT_WIDTH / 2) left_ok += near_color(pixel, left);
      else right_ok += near_color(pixel, right);
    }
  json_integer("render_width", render_width);
  json_integer("render_height", render_height);
  json_integer("output_width", OUTPUT_WIDTH);
  json_integer("output_height", OUTPUT_HEIGHT);
  json_hex("pixel_left", *(unsigned int *)(rows + 256 * ROW_PITCH(OUTPUT_WIDTH, 4) + 128 * 4));
  json_hex("pixel_right", *(unsigned int *)(rows + 256 * ROW_PITCH(OUTPUT_WIDTH, 4) + 384 * 4));
  json_integer("pixels_untouched", untouched);
  json_number("picture_matches", (left_ok + right_ok) / (double)(OUTPUT_WIDTH * OUTPUT_HEIGHT));
  if (untouched) failed("part of the output was never written");
  // the seam between the two halves may blur
  if (left_ok + right_ok < OUTPUT_WIDTH * OUTPUT_HEIGHT * 95 / 100) failed("the output is not the upscaled input");
  works();
  return 0;
}
