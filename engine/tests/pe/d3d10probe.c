/* D3D10 probe (the D3D10 rows of the renderer matrix).
 *
 * Every layer in the matrix ships d3d10core.dll rather than d3d10.dll, so the
 * probe deliberately goes through d3d10.dll's public entry point: that is the
 * path a real D3D10 title takes, and it is the one that proves the layer's
 * core is actually reachable through whatever forwards to it.
 *
 * Two workloads, selected by --draws; see tests/pe/gfxprobe.h. The shaded one
 * runs the same vs_4_0/ps_4_0 bytecode from tests/pe/gfxshaders.h that the
 * D3D11 probe runs -- vs_4_0/ps_4_0 is D3D10's own shader model, so this is
 * the identical blob, not a re-target -- over the same clip-space quad, with
 * the same per-draw constants and the same additive blend. Nothing is compiled
 * at run time and no d3dcompiler is loaded.
 *
 * Frame time is anchored on a D3D10_QUERY_EVENT. D3D10 has no separate
 * immediate context: End() and GetData() live on the query itself and Flush()
 * on the device, but the ordering requirement is the D3D11 one -- flush before
 * waiting, or GetData spins against a command list the GPU has not been given.
 */
#define COBJMACROS
#include <d3d10.h>
#include <dxgi.h>
#include "gfxshaders.h"
#include "gfxprobe.h"

typedef HRESULT (WINAPI *pfn_create10)(IDXGIAdapter *, D3D10_DRIVER_TYPE, HMODULE, UINT,
                                       UINT, DXGI_SWAP_CHAIN_DESC *, IDXGISwapChain **,
                                       ID3D10Device **);

static const D3D10_INPUT_ELEMENT_DESC d3d10_layout[] = {
  { "POSITION", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0,  0, D3D10_INPUT_PER_VERTEX_DATA, 0 },
  { "TEXCOORD", 0, DXGI_FORMAT_R32G32_FLOAT,       0, 16, D3D10_INPUT_PER_VERTEX_DATA, 0 },
};

int main(int argc, char **argv) {
  gfx_opts o;
  HMODULE lib;
  pfn_create10 create;
  DXGI_SWAP_CHAIN_DESC sd;
  IDXGISwapChain *swap = NULL;
  ID3D10Device *dev = NULL;
  ID3D10Texture2D *back = NULL, *offscreen = NULL;
  ID3D10RenderTargetView *rtv = NULL;
  ID3D10VertexShader *vs = NULL;
  ID3D10PixelShader *ps = NULL;
  ID3D10InputLayout *layout = NULL;
  ID3D10Buffer *vb = NULL, *cb = NULL;
  ID3D10Query *fence = NULL;
  ID3D10BlendState *blend = NULL;
  const gbe_ps_variant *variant = NULL;
  const char *anchor = "submit-only";
  HWND hwnd;
  HRESULT hr;
  char buf[512];
  UINT stride = (UINT)sizeof(gfx_vertex), offset = 0;
  double t0, t1, tsub, shown;
  int i, d, iters_used = 0;

  gfx_parse(argc, argv, &o);
  gfx_begin("d3d10", &o);

  lib = LoadLibraryA("d3d10.dll");
  if (!lib) gfx_fail("d3d10.dll did not load");
  create = (pfn_create10)(void *)GetProcAddress(lib, "D3D10CreateDeviceAndSwapChain");
  if (!create) gfx_fail("D3D10CreateDeviceAndSwapChain missing");

  hwnd = gfx_window("gbe d3d10 probe", o.width, o.height);
  shown = gfx_now_ms();

  memset(&sd, 0, sizeof(sd));
  sd.BufferCount = 2;
  sd.BufferDesc.Width = o.width;
  sd.BufferDesc.Height = o.height;
  sd.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  sd.OutputWindow = hwnd;
  sd.SampleDesc.Count = 1;
  sd.Windowed = TRUE;
  sd.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;

  hr = create(NULL, D3D10_DRIVER_TYPE_HARDWARE, NULL, 0, D3D10_SDK_VERSION,
              &sd, &swap, &dev);
  if (FAILED(hr) || !dev || !swap) {
    snprintf(buf, sizeof(buf), "D3D10CreateDeviceAndSwapChain hr=0x%08lx", (unsigned long)hr);
    gfx_fail(buf);
  }
  gfx_info("device-created", "ok");

  /* Only the shaded workload is anchored. --draws 0 stays exactly the
   * submit-timed clear loop schema 1 measured, so the older clear-only D3D10
   * results remain comparable; a stack that cannot create the query is
   * recorded as unanchored rather than compared against stacks that can. */
  if (o.draws > 0) {
    D3D10_QUERY_DESC qd;
    memset(&qd, 0, sizeof(qd));
    qd.Query = D3D10_QUERY_EVENT;
    if (SUCCEEDED(ID3D10Device_CreateQuery(dev, &qd, &fence)) && fence)
      anchor = "event-query";
    else
      anchor = "none";
  }

  if (o.offscreen) {
    D3D10_TEXTURE2D_DESC td;
    memset(&td, 0, sizeof(td));
    td.Width = (UINT)o.width; td.Height = (UINT)o.height;
    td.MipLevels = 1; td.ArraySize = 1;
    td.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    td.SampleDesc.Count = 1;
    td.Usage = D3D10_USAGE_DEFAULT;
    td.BindFlags = D3D10_BIND_RENDER_TARGET;
    if (o.draws == 0) gfx_fail("--offscreen needs a shaded workload; pass --draws N");
    hr = ID3D10Device_CreateTexture2D(dev, &td, NULL, &offscreen);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateTexture2D(offscreen) hr=0x%08lx", (unsigned long)hr);
      gfx_fail(buf);
    }
    hr = ID3D10Device_CreateRenderTargetView(dev, (ID3D10Resource *)offscreen, NULL, &rtv);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateRenderTargetView(offscreen) hr=0x%08lx", (unsigned long)hr);
      gfx_fail(buf);
    }
  } else {
    hr = IDXGISwapChain_GetBuffer(swap, 0, &IID_ID3D10Texture2D, (void **)&back);
    if (FAILED(hr)) gfx_fail("GetBuffer");
    hr = ID3D10Device_CreateRenderTargetView(dev, (ID3D10Resource *)back, NULL, &rtv);
    if (FAILED(hr)) gfx_fail("CreateRenderTargetView");
  }

  if (o.draws > 0) {
    D3D10_BUFFER_DESC bd;
    D3D10_SUBRESOURCE_DATA init;
    D3D10_VIEWPORT vp;

    variant = gbe_ps_pick(gbe_ps_sm4, o.pixel_iters);
    iters_used = variant->iters;

    hr = ID3D10Device_CreateVertexShader(dev, gbe_vs_sm4, sizeof(gbe_vs_sm4), &vs);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateVertexShader(vs_4_0) hr=0x%08lx", (unsigned long)hr);
      gfx_fail(buf);
    }
    hr = ID3D10Device_CreatePixelShader(dev, variant->code, variant->size, &ps);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreatePixelShader(ps_4_0, %d iterations) hr=0x%08lx",
               variant->iters, (unsigned long)hr);
      gfx_fail(buf);
    }
    gfx_info("shader-ps-sha256", variant->sha256);

    hr = ID3D10Device_CreateInputLayout(dev, d3d10_layout, 2, gbe_vs_sm4,
                                        sizeof(gbe_vs_sm4), &layout);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateInputLayout hr=0x%08lx", (unsigned long)hr);
      gfx_fail(buf);
    }

    memset(&bd, 0, sizeof(bd));
    bd.ByteWidth = (UINT)sizeof(gfx_quad);
    bd.Usage = D3D10_USAGE_IMMUTABLE;
    bd.BindFlags = D3D10_BIND_VERTEX_BUFFER;
    memset(&init, 0, sizeof(init));
    init.pSysMem = gfx_quad;
    if (FAILED(ID3D10Device_CreateBuffer(dev, &bd, &init, &vb))) gfx_fail("CreateBuffer(vertex)");

    memset(&bd, 0, sizeof(bd));
    bd.ByteWidth = 16;                       /* one float4, cbuffer minimum */
    bd.Usage = D3D10_USAGE_DEFAULT;
    bd.BindFlags = D3D10_BIND_CONSTANT_BUFFER;
    if (FAILED(ID3D10Device_CreateBuffer(dev, &bd, NULL, &cb))) gfx_fail("CreateBuffer(constant)");

    {
      /* Additive blending, for the reason spelled out in d3d9probe.c: opaque
       * overdraw is discarded by this host's tile-based GPU, so an unblended
       * draw loop does not shade the pixels it claims to. D3D10's blend
       * description carries per-target enables in one struct rather than
       * D3D11's array of per-target structs; the state is the same. */
      D3D10_BLEND_DESC bs;
      memset(&bs, 0, sizeof(bs));
      bs.BlendEnable[0] = TRUE;
      bs.SrcBlend = D3D10_BLEND_ONE;
      bs.DestBlend = D3D10_BLEND_ONE;
      bs.BlendOp = D3D10_BLEND_OP_ADD;
      bs.SrcBlendAlpha = D3D10_BLEND_ONE;
      bs.DestBlendAlpha = D3D10_BLEND_ONE;
      bs.BlendOpAlpha = D3D10_BLEND_OP_ADD;
      bs.RenderTargetWriteMask[0] = D3D10_COLOR_WRITE_ENABLE_ALL;
      if (FAILED(ID3D10Device_CreateBlendState(dev, &bs, &blend)))
        gfx_fail("CreateBlendState");
      ID3D10Device_OMSetBlendState(dev, blend, NULL, 0xffffffff);
    }

    memset(&vp, 0, sizeof(vp));
    vp.Width = (UINT)o.width; vp.Height = (UINT)o.height; vp.MaxDepth = 1.0f;
    ID3D10Device_RSSetViewports(dev, 1, &vp);
    ID3D10Device_IASetInputLayout(dev, layout);
    ID3D10Device_IASetVertexBuffers(dev, 0, 1, &vb, &stride, &offset);
    ID3D10Device_IASetPrimitiveTopology(dev, D3D10_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
    ID3D10Device_VSSetShader(dev, vs);
    ID3D10Device_PSSetShader(dev, ps);
    ID3D10Device_PSSetConstantBuffers(dev, 0, 1, &cb);
    /* No depth-stencil view is bound and the default state has no depth test;
     * with the blend state above every draw shades every pixel -- the same
     * contract as the D3D9 and D3D11 sides. */
    ID3D10Device_OMSetRenderTargets(dev, 1, &rtv, NULL);
  }

  gfx_report_workload(&o, iters_used, anchor);

  for (i = 0; i < o.frames; i++) {
    float c[4];
    c[0] = (float)((i * 7) & 0xff) / 255.0f;
    c[1] = (float)((i * 3) & 0xff) / 255.0f;
    c[2] = (float)((i * 11) & 0xff) / 255.0f;
    c[3] = 1.0f;
    gfx_pump();
    t0 = gfx_now_ms();
    ID3D10Device_ClearRenderTargetView(dev, rtv, c);
    for (d = 0; d < o.draws; d++) {
      float params[4];
      params[0] = 0.01f + (float)(i & 15) * 0.001f;
      params[1] = (float)d / (float)o.draws;
      params[2] = 0.0f; params[3] = 0.0f;
      ID3D10Device_UpdateSubresource(dev, (ID3D10Resource *)cb, 0, NULL, params, 0, 0);
      ID3D10Device_Draw(dev, 4, 0);
    }
    if (!o.offscreen) {
      hr = IDXGISwapChain_Present(swap, 0, 0);   /* 0 = no vsync; see d3d9probe.c */
      if (FAILED(hr)) {
        snprintf(buf, sizeof(buf), "Present hr=0x%08lx at frame %d", (unsigned long)hr, i);
        gfx_fail(buf);
      }
    }
    tsub = gfx_now_ms();
    if (fence) {
      HRESULT query_hr;
      ID3D10Asynchronous_End((ID3D10Asynchronous *)fence);
      ID3D10Device_Flush(dev);
      do {
        query_hr = ID3D10Asynchronous_GetData((ID3D10Asynchronous *)fence, NULL, 0, 0);
      } while (query_hr == S_FALSE);
      if (query_hr != S_OK) {
        snprintf(buf, sizeof(buf), "event-query GetData hr=0x%08lx at frame %d",
                 (unsigned long)query_hr, i);
        gfx_fail(buf);
      }
    }
    t1 = gfx_now_ms();
    gfx_times[i]  = t1 - t0;
    gfx_submit[i] = tsub - t0;
    gfx_wait[i]   = t1 - tsub;
    gfx_stamp[i]  = t1;
    if (i == 0) printf("probe: first-frame-ms=%.4f\n", t1 - shown);
  }

  gfx_report(o.frames, o.warmup);
  if (fence) ID3D10Query_Release(fence);
  if (blend) ID3D10BlendState_Release(blend);
  if (cb) ID3D10Buffer_Release(cb);
  if (vb) ID3D10Buffer_Release(vb);
  if (layout) ID3D10InputLayout_Release(layout);
  if (ps) ID3D10PixelShader_Release(ps);
  if (vs) ID3D10VertexShader_Release(vs);
  ID3D10RenderTargetView_Release(rtv);
  if (offscreen) ID3D10Texture2D_Release(offscreen);
  if (back) ID3D10Texture2D_Release(back);
  IDXGISwapChain_Release(swap);
  ID3D10Device_Release(dev);
  DestroyWindow(hwnd);
  gfx_end();
  return PROBE_DONE;
}
