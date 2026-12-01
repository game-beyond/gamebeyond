// DLSS (MetalFX upscaling on D3DMetal): NGX reached the way GameBeyond's `dlss
// on` arranges, one feature, 16 jittered frames of a pattern finer than the
// render resolution can hold, and a check that the output recovered it, which
// only accumulation across frames can do
#include "ngx.h"

enum { OUTPUT = 512, FRAMES = 16, PERIOD = 3, MARGIN = 32 };
static unsigned int output_pixels[OUTPUT * OUTPUT];
static float depth_pixels[OUTPUT * OUTPUT], motion_pixels[OUTPUT * OUTPUT * 2], baseline[OUTPUT * OUTPUT];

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

// the scene at full resolution: one bright column in every three, finer than
// a half-resolution frame can show
static float truth(float x) {
  return ((int)floorf(x) % PERIOD + PERIOD) % PERIOD == 0 ? 200.0f : 50.0f;
}

static float halton(int index, int base) {
  float result = 0, fraction = 1;
  for (; index > 0; index /= base) {
    fraction /= base;
    result += fraction * (index % base);
  }
  return result;
}

// how closely an image follows the scene's columns inside the margin, -1..1
static double correlation(const float *image) {
  double sum_image = 0, sum_truth = 0, sum_product = 0, sum_image2 = 0, sum_truth2 = 0, count = 0;
  int x, y;
  for (y = MARGIN; y < OUTPUT - MARGIN; y++)
    for (x = MARGIN; x < OUTPUT - MARGIN; x++) {
      double value = image[y * OUTPUT + x], expected = truth(x + 0.5f);
      sum_image += value; sum_truth += expected; sum_product += value * expected;
      sum_image2 += value * value; sum_truth2 += expected * expected; count++;
    }
  {
    double covariance = sum_product / count - sum_image / count * sum_truth / count;
    double spread = sqrt((sum_image2 / count - pow(sum_image / count, 2)) * (sum_truth2 / count - pow(sum_truth / count, 2)));
    return spread > 0 ? covariance / spread : 0;
  }
}

// one upscaling run; jitter_sign picks which way the offsets are read
static double upscale(unsigned int render_width, unsigned int render_height, float jitter_sign, int *untouched) {
  NgxHandle *handle = NULL;
  ID3D12Resource *color, *depth, *motion, *output;
  const char *rows;
  float scale = (float)OUTPUT / render_width, *image = baseline;
  unsigned int x, y;
  int frame;

  for (x = 0; x < OUTPUT * OUTPUT; x++) output_pixels[x] = 0xffff00ffu;
  color = make_texture(render_width, render_height, DXGI_FORMAT_R8G8B8A8_UNORM, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
  depth = filled_texture(render_width, render_height, DXGI_FORMAT_R32_FLOAT, 4, depth_pixels, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
  motion = filled_texture(render_width, render_height, DXGI_FORMAT_R16G16_FLOAT, 4, motion_pixels, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
  output = filled_texture(OUTPUT, OUTPUT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, output_pixels, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  submit("upload");

  ngx->methods->SetUInt(ngx, "CreationNodeMask", 1);
  ngx->methods->SetUInt(ngx, "VisibilityNodeMask", 1);
  ngx->methods->SetUInt(ngx, "Width", render_width);
  ngx->methods->SetUInt(ngx, "Height", render_height);
  ngx->methods->SetUInt(ngx, "OutWidth", OUTPUT);
  ngx->methods->SetUInt(ngx, "OutHeight", OUTPUT);
  ngx->methods->SetInt(ngx, "PerfQualityValue", 0);
  // motion vectors at render resolution
  ngx->methods->SetInt(ngx, "DLSS.Feature.Create.Flags", 1 << 1);
  ngx->methods->SetInt(ngx, "DLSS.Enable.Output.Subrects", 0);
  ngx_check(ngx_create(list, NGX_SUPER_SAMPLING, ngx, &handle), "CreateFeature SuperSampling");
  submit("create feature");

  for (frame = 0; frame < FRAMES; frame++) {
    float jitter_x = halton(frame + 1, 2) - 0.5f, jitter_y = halton(frame + 1, 3) - 0.5f;
    ID3D12Resource *upload = make_buffer(ROW_PITCH(render_width, 4) * render_height, D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_FLAG_NONE, D3D12_RESOURCE_STATE_GENERIC_READ);
    char *data = map(upload);
    // each frame samples the scene at its pixel centres moved by the jitter
    for (y = 0; y < render_height; y++)
      for (x = 0; x < render_width; x++) {
        unsigned int tone = (unsigned int)truth((x + 0.5f + jitter_sign * jitter_x) * scale);
        ((unsigned int *)(data + y * ROW_PITCH(render_width, 4)))[x] = 0xff000000u | tone * 0x010101u;
      }
    if (frame == 0)
      // the best one frame can do: its pixels stretched bilinearly
      for (y = 0; y < OUTPUT; y++)
        for (x = 0; x < OUTPUT; x++) {
          float source = (x + 0.5f) / scale - 0.5f;
          int left = (int)floorf(source), right = left + 1;
          float weight = source - left;
          if (left < 0) left = 0;
          if (right >= (int)render_width) right = render_width - 1;
          image[y * OUTPUT + x] = truth((left + 0.5f + jitter_sign * jitter_x) * scale) * (1 - weight) +
                                  truth((right + 0.5f + jitter_sign * jitter_x) * scale) * weight;
        }
    transition(color, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE, D3D12_RESOURCE_STATE_COPY_DEST);
    copy_texture(color, upload, render_width, render_height, DXGI_FORMAT_R8G8B8A8_UNORM, 4, 0);
    transition(color, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    ngx->methods->SetD3D12(ngx, "Color", color);
    ngx->methods->SetD3D12(ngx, "Depth", depth);
    ngx->methods->SetD3D12(ngx, "MotionVectors", motion);
    ngx->methods->SetD3D12(ngx, "Output", output);
    ngx->methods->SetFloat(ngx, "Jitter.Offset.X", jitter_x);
    ngx->methods->SetFloat(ngx, "Jitter.Offset.Y", jitter_y);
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

  rows = read_texture(output, OUTPUT, OUTPUT, DXGI_FORMAT_R8G8B8A8_UNORM, 4, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  *untouched = 0;
  {
    static float result[OUTPUT * OUTPUT];
    for (y = 0; y < OUTPUT; y++)
      for (x = 0; x < OUTPUT; x++) {
        unsigned int pixel = ((const unsigned int *)(rows + y * ROW_PITCH(OUTPUT, 4)))[x];
        *untouched += pixel == 0xffff00ffu;
        result[y * OUTPUT + x] = (float)(pixel & 255);
      }
    return correlation(result);
  }
}

int main(int argc, char **argv) {
  unsigned int render_width = 0, render_height = 0;
  NgxResult (*optimal)(NgxParameters *) = NULL;
  double single_frame, matched, opposite;
  int untouched, untouched_opposite;

  begin("dlss", argc, argv);
  open_device();
  report_nvapi();
  ngx_open();
  json_integer("reported_super_sampling_available", ngx_int("SuperSampling.Available"));
  json_integer("needs_updated_driver", ngx_int("SuperSampling.NeedsUpdatedDriver"));
  if (ngx_int("SuperSampling.Available") != 1) unsupported("SuperSampling.Available is not 1");

  if (ngx->methods->GetPointer(ngx, "DLSSOptimalSettingsCallback", (void **)&optimal) != NGX_SUCCESS || !optimal)
    failed("no DLSSOptimalSettingsCallback");
  ngx->methods->SetUInt(ngx, "Width", OUTPUT);
  ngx->methods->SetUInt(ngx, "Height", OUTPUT);
  ngx->methods->SetInt(ngx, "PerfQualityValue", 0);
  ngx->methods->SetInt(ngx, "RTXValue", 0);
  ngx_check(optimal(ngx), "DLSSOptimalSettingsCallback");
  ngx->methods->GetUInt(ngx, "OutWidth", &render_width);
  ngx->methods->GetUInt(ngx, "OutHeight", &render_height);
  json_integer("render_width", render_width);
  json_integer("render_height", render_height);
  json_integer("output_width", OUTPUT);
  json_integer("output_height", OUTPUT);
  if (!render_width || !render_height || render_width >= OUTPUT || render_height >= OUTPUT)
    failed("the optimal render size is not smaller than the output");

  // DLSS's jitter is the offset the projection was moved by, so a frame's
  // sample sits at the pixel centre minus it; the control reads it the other way
  matched = upscale(render_width, render_height, -1, &untouched);
  single_frame = correlation(baseline);
  opposite = upscale(render_width, render_height, 1, &untouched_opposite);
  json_number("detail_recovered", matched);
  json_number("detail_single_frame_bilinear", single_frame);
  json_number("detail_recovered_with_wrong_jitter", opposite);
  json_integer("pixels_untouched", untouched + untouched_opposite);
  if (untouched || untouched_opposite) failed("part of the output was never written");
  // a third of the way to the scene, clearly above what one frame holds, and
  // dependent on the jitter being read right
  if (matched > 0.33 && matched > single_frame + 0.25 && matched > opposite + 0.25) works();
  accepted("the output is written at full size from smaller frames, but no detail beyond one frame's was recovered");
  return 0;
}
