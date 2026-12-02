/* D3D9 probe (the D3D9 row of the renderer matrix).
 *
 * d3d9.dll is resolved by name, not by import library, so the probe reports a
 * missing or broken renderer instead of failing to start -- which matters when
 * the point of the run is to find out whether a layer is there at all.
 *
 * Two workloads, selected by --draws; see tests/pe/gfxprobe.h. The shaded one
 * runs vs_3_0/ps_3_0 bytecode from tests/pe/gfxshaders.h, compiled from the
 * same tests/pe/gfxworkload.hlsl that the D3D11 probe's SM4 variants come
 * from, over the same clip-space quad. Nothing is compiled at run time.
 *
 * Frame time is anchored on an event query, not on Present returning:
 * D3DQUERYTYPE_EVENT signals when the GPU has retired everything issued before
 * it, so a driver that queues the frame and returns cannot report a fast one.
 *
 * Built for i386 and x86_64. Backing API is not asserted here: it is sampled
 * from the live process by scripts/gpu-bench.sh, because the module actually
 * mapped is the only honest answer.
 */
#include <d3d9.h>
#include "gfxshaders.h"
#include "gfxprobe.h"

typedef IDirect3D9 *(WINAPI *pfn_create9)(UINT);

static const D3DVERTEXELEMENT9 d3d9_decl[] = {
  { 0,  0, D3DDECLTYPE_FLOAT4, D3DDECLMETHOD_DEFAULT, D3DDECLUSAGE_POSITION, 0 },
  { 0, 16, D3DDECLTYPE_FLOAT2, D3DDECLMETHOD_DEFAULT, D3DDECLUSAGE_TEXCOORD, 0 },
  D3DDECL_END()
};

int main(int argc, char **argv) {
  gfx_opts o;
  HMODULE lib;
  pfn_create9 create;
  IDirect3D9 *d3d;
  IDirect3DDevice9 *dev = NULL;
  IDirect3DVertexDeclaration9 *decl = NULL;
  IDirect3DVertexBuffer9 *vb = NULL;
  IDirect3DVertexShader9 *vs = NULL;
  IDirect3DPixelShader9 *ps = NULL;
  IDirect3DSurface9 *rt = NULL;
  IDirect3DQuery9 *fence = NULL;
  const gbe_ps_variant *variant = NULL;
  D3DPRESENT_PARAMETERS pp;
  D3DADAPTER_IDENTIFIER9 id;
  HWND hwnd;
  HRESULT hr;
  char buf[512];
  const char *anchor = "submit-only";
  void *mapped;
  double t0, t1, tsub, shown;
  int i, d, iters_used = 0;

  gfx_parse(argc, argv, &o);
  gfx_begin("d3d9", &o);

  lib = LoadLibraryA("d3d9.dll");
  if (!lib) gfx_fail("d3d9.dll did not load");
  create = (pfn_create9)(void *)GetProcAddress(lib, "Direct3DCreate9");
  if (!create) gfx_fail("Direct3DCreate9 missing");
  d3d = create(D3D_SDK_VERSION);
  if (!d3d) gfx_fail("Direct3DCreate9 returned NULL");

  memset(&id, 0, sizeof(id));
  if (SUCCEEDED(IDirect3D9_GetAdapterIdentifier(d3d, D3DADAPTER_DEFAULT, 0, &id))) {
    gfx_info("adapter", id.Description);
    gfx_info("adapter-driver", id.Driver);
    snprintf(buf, sizeof(buf), "%04lx", (unsigned long)id.VendorId); gfx_info("adapter-vendor", buf);
  }

  hwnd = gfx_window("gbe d3d9 probe", o.width, o.height);
  shown = gfx_now_ms();

  memset(&pp, 0, sizeof(pp));
  pp.Windowed = TRUE;
  pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
  pp.BackBufferFormat = D3DFMT_UNKNOWN;
  pp.BackBufferWidth = o.width;
  pp.BackBufferHeight = o.height;
  pp.hDeviceWindow = hwnd;
  /* IMMEDIATE, not ONE: a vsync-locked present measures the display, not the
   * translation layer, and every stack would then report the same 60 Hz. */
  pp.PresentationInterval = D3DPRESENT_INTERVAL_IMMEDIATE;

  hr = IDirect3D9_CreateDevice(d3d, D3DADAPTER_DEFAULT, D3DDEVTYPE_HAL, hwnd,
                               D3DCREATE_HARDWARE_VERTEXPROCESSING, &pp, &dev);
  if (FAILED(hr) || !dev) {
    hr = IDirect3D9_CreateDevice(d3d, D3DADAPTER_DEFAULT, D3DDEVTYPE_HAL, hwnd,
                                 D3DCREATE_SOFTWARE_VERTEXPROCESSING, &pp, &dev);
    if (FAILED(hr) || !dev) {
      snprintf(buf, sizeof(buf), "CreateDevice hr=0x%08lx", (unsigned long)hr);
      gfx_fail(buf);
    }
    gfx_info("vertex-processing", "software");
  } else {
    gfx_info("vertex-processing", "hardware");
  }
  gfx_info("device-created", "ok");

  /* Only the shaded workload is anchored. --draws 0 stays exactly the
   * submit-timed clear loop schema 1 measured, so the older clear-only results
   * remain comparable; a stack that cannot create the query is recorded as
   * unanchored rather than quietly compared against stacks that can. */
  if (o.draws > 0) {
    if (SUCCEEDED(IDirect3DDevice9_CreateQuery(dev, D3DQUERYTYPE_EVENT, &fence)) && fence)
      anchor = "event-query";
    else
      anchor = "none";
  }

  if (o.draws > 0) {
    variant = gbe_ps_pick(gbe_ps_sm3, o.pixel_iters);
    iters_used = variant->iters;

    if (FAILED(IDirect3DDevice9_CreateVertexDeclaration(dev, d3d9_decl, &decl)))
      gfx_fail("CreateVertexDeclaration");
    hr = IDirect3DDevice9_CreateVertexBuffer(dev, (UINT)sizeof(gfx_quad), D3DUSAGE_WRITEONLY,
                                             0, D3DPOOL_DEFAULT, &vb, NULL);
    if (FAILED(hr)) gfx_fail("CreateVertexBuffer");
    if (FAILED(IDirect3DVertexBuffer9_Lock(vb, 0, sizeof(gfx_quad), &mapped, 0)))
      gfx_fail("VertexBuffer Lock");
    memcpy(mapped, gfx_quad, sizeof(gfx_quad));
    IDirect3DVertexBuffer9_Unlock(vb);

    hr = IDirect3DDevice9_CreateVertexShader(dev, (const DWORD *)gbe_vs_sm3, &vs);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreateVertexShader(vs_3_0) hr=0x%08lx", (unsigned long)hr);
      gfx_fail(buf);
    }
    hr = IDirect3DDevice9_CreatePixelShader(dev, (const DWORD *)variant->code, &ps);
    if (FAILED(hr)) {
      snprintf(buf, sizeof(buf), "CreatePixelShader(ps_3_0, %d iterations) hr=0x%08lx",
               variant->iters, (unsigned long)hr);
      gfx_fail(buf);
    }
    gfx_info("shader-ps-sha256", variant->sha256);

    if (o.offscreen) {
      hr = IDirect3DDevice9_CreateRenderTarget(dev, (UINT)o.width, (UINT)o.height,
                                               D3DFMT_A8R8G8B8, D3DMULTISAMPLE_NONE, 0,
                                               FALSE, &rt, NULL);
      if (FAILED(hr)) gfx_fail("CreateRenderTarget");
      if (FAILED(IDirect3DDevice9_SetRenderTarget(dev, 0, rt))) gfx_fail("SetRenderTarget");
      IDirect3DDevice9_SetDepthStencilSurface(dev, NULL);
    }

    /* No depth test and no culling, and additive blending on.
     *
     * Blending is not decoration: with opaque overdraw this host's tile-based
     * GPU discards the covered fragments, and 32 draws of the same full-target
     * quad measured the same as 1 (verified).
     * A blended draw contributes to the result and cannot be dropped, which is
     * what makes draws x width x height the pixel count it claims to be. */
    IDirect3DDevice9_SetRenderState(dev, D3DRS_ZENABLE, D3DZB_FALSE);
    IDirect3DDevice9_SetRenderState(dev, D3DRS_ZWRITEENABLE, FALSE);
    IDirect3DDevice9_SetRenderState(dev, D3DRS_CULLMODE, D3DCULL_NONE);
    IDirect3DDevice9_SetRenderState(dev, D3DRS_ALPHABLENDENABLE, TRUE);
    IDirect3DDevice9_SetRenderState(dev, D3DRS_SRCBLEND, D3DBLEND_ONE);
    IDirect3DDevice9_SetRenderState(dev, D3DRS_DESTBLEND, D3DBLEND_ONE);
    IDirect3DDevice9_SetRenderState(dev, D3DRS_BLENDOP, D3DBLENDOP_ADD);
    IDirect3DDevice9_SetVertexDeclaration(dev, decl);
    IDirect3DDevice9_SetStreamSource(dev, 0, vb, 0, (UINT)sizeof(gfx_vertex));
    IDirect3DDevice9_SetVertexShader(dev, vs);
    IDirect3DDevice9_SetPixelShader(dev, ps);
  } else if (o.offscreen) {
    gfx_fail("--offscreen needs a shaded workload; pass --draws N");
  }

  gfx_report_workload(&o, iters_used, anchor);

  for (i = 0; i < o.frames; i++) {
    D3DCOLOR c = D3DCOLOR_XRGB((i * 7) & 0xff, (i * 3) & 0xff, (i * 11) & 0xff);
    gfx_pump();
    t0 = gfx_now_ms();
    IDirect3DDevice9_Clear(dev, 0, NULL, D3DCLEAR_TARGET, c, 1.0f, 0);
    IDirect3DDevice9_BeginScene(dev);
    for (d = 0; d < o.draws; d++) {
      float params[4];
      params[0] = 0.01f + (float)(i & 15) * 0.001f;
      params[1] = (float)d / (float)o.draws;
      params[2] = 0.0f; params[3] = 0.0f;
      IDirect3DDevice9_SetPixelShaderConstantF(dev, 0, params, 1);
      hr = IDirect3DDevice9_DrawPrimitive(dev, D3DPT_TRIANGLESTRIP, 0, 2);
      if (FAILED(hr)) {
        snprintf(buf, sizeof(buf), "DrawPrimitive hr=0x%08lx at frame %d draw %d",
                 (unsigned long)hr, i, d);
        gfx_fail(buf);
      }
    }
    IDirect3DDevice9_EndScene(dev);
    if (!o.offscreen) {
      hr = IDirect3DDevice9_Present(dev, NULL, NULL, NULL, NULL);
      if (FAILED(hr)) {
        snprintf(buf, sizeof(buf), "Present hr=0x%08lx at frame %d", (unsigned long)hr, i);
        gfx_fail(buf);
      }
    }
    tsub = gfx_now_ms();
    if (fence) {
      HRESULT query_hr;
      IDirect3DQuery9_Issue(fence, D3DISSUE_END);
      /* D3DGETDATA_FLUSH so the wait cannot deadlock behind an unsubmitted
       * command buffer. S_FALSE means "not retired yet"; anything else ends
       * the wait, including a lost device, which the next Present reports. */
      do {
        query_hr = IDirect3DQuery9_GetData(fence, NULL, 0, D3DGETDATA_FLUSH);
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
  if (fence) IDirect3DQuery9_Release(fence);
  if (rt) { IDirect3DDevice9_SetRenderTarget(dev, 0, NULL); IDirect3DSurface9_Release(rt); }
  if (ps) { IDirect3DDevice9_SetPixelShader(dev, NULL); IDirect3DPixelShader9_Release(ps); }
  if (vs) { IDirect3DDevice9_SetVertexShader(dev, NULL); IDirect3DVertexShader9_Release(vs); }
  if (vb) IDirect3DVertexBuffer9_Release(vb);
  if (decl) IDirect3DVertexDeclaration9_Release(decl);
  IDirect3DDevice9_Release(dev);
  IDirect3D9_Release(d3d);
  DestroyWindow(hwnd);
  gfx_end();
  return PROBE_DONE;
}
