/* Compiles tests/pe/gfxworkload.hlsl into the bytecode blobs that
 * tests/pe/gfxshaders.h carries. Run by scripts/gen-probe-shaders.sh; never
 * run by a probe and never present in a timed section.
 *
 * The SM5 pair exists because D3D12 requires shader model 5.0 or newer; it is
 * the same source and the same non-SM3 semantic set as the SM4 pair, so the
 * D3D12 cell runs the same work rather than a re-targeted approximation.
 *
 * D3DCompile is resolved from d3dcompiler_47.dll by name and comes from the
 * engine under test, which is Wine's own d3dcompiler over vkd3d-shader from
 * the audited source drop. That is the whole provenance chain: pinned drop ->
 * pinned engine -> in-repo HLSL -> the blobs. Nothing prebuilt or downloaded
 * takes part, and re-running the generator reproduces the bytes (asserted by
 * gen-probe-shaders.sh --check).
 *
 * Prints one `blob <name> <bytes>` line per output and exits 0, or prints
 * `gen: FAIL <reason>` and exits 1.
 */
#include <windows.h>
#include <stdio.h>
#include <string.h>

typedef struct IBlobVtbl IBlobVtbl;
typedef struct IBlob { const IBlobVtbl *vtbl; } IBlob;
struct IBlobVtbl {
  HRESULT (WINAPI *QueryInterface)(IBlob *, const void *, void **);
  ULONG   (WINAPI *AddRef)(IBlob *);
  ULONG   (WINAPI *Release)(IBlob *);
  void *  (WINAPI *GetBufferPointer)(IBlob *);
  SIZE_T  (WINAPI *GetBufferSize)(IBlob *);
};

typedef struct { const char *name, *definition; } gen_macro;
typedef HRESULT (WINAPI *pfn_compile)(const void *, SIZE_T, const char *, const gen_macro *,
                                      void *, const char *, const char *, UINT, UINT,
                                      IBlob **, IBlob **);

/* ps_3_0 has a 512 instruction-slot ceiling, so the table stops at 64: three
 * ALU ops per iteration plus prologue still fits, 256 would not. */
static const int gen_iters[] = { 1, 4, 16, 64 };
#define GEN_ITERS_N ((int)(sizeof(gen_iters) / sizeof(gen_iters[0])))

static pfn_compile gen_compile;
static char gen_src[65536];
static SIZE_T gen_src_len;
static const char *gen_outdir;

static void gen_fail(const char *why) {
  printf("gen: FAIL %s\n", why);
  fflush(stdout);
  ExitProcess(1);
}

static void gen_one(const char *entry, const char *profile, int sm3, int iters,
                    const char *name) {
  gen_macro macros[3];
  char iter_text[16], path[MAX_PATH], why[512];
  IBlob *code = NULL, *errors = NULL;
  HRESULT hr;
  FILE *f;
  int n = 0;

  snprintf(iter_text, sizeof(iter_text), "%d", iters);
  if (sm3) { macros[n].name = "GBE_SM3"; macros[n].definition = "1"; n++; }
  macros[n].name = "GBE_ITERS"; macros[n].definition = iter_text; n++;
  macros[n].name = NULL; macros[n].definition = NULL;

  hr = gen_compile(gen_src, gen_src_len, "gfxworkload.hlsl", macros, NULL,
                   entry, profile, 0, 0, &code, &errors);
  if (FAILED(hr) || !code) {
    snprintf(why, sizeof(why), "%s hr=0x%08lx %s", profile, (unsigned long)hr,
             errors ? (const char *)errors->vtbl->GetBufferPointer(errors) : "(no message)");
    gen_fail(why);
  }

  snprintf(path, sizeof(path), "%s\\%s.bin", gen_outdir, name);
  f = fopen(path, "wb");
  if (!f) { snprintf(why, sizeof(why), "cannot write %s", path); gen_fail(why); }
  if (fwrite(code->vtbl->GetBufferPointer(code), 1,
             code->vtbl->GetBufferSize(code), f) != code->vtbl->GetBufferSize(code))
    gen_fail("short write");
  fclose(f);
  printf("blob %s %lu\n", name, (unsigned long)code->vtbl->GetBufferSize(code));
  code->vtbl->Release(code);
  if (errors) errors->vtbl->Release(errors);
}

int main(int argc, char **argv) {
  HMODULE lib;
  FILE *f;
  char modpath[MAX_PATH], name[64];
  int i;

  setvbuf(stdout, NULL, _IONBF, 0);
  if (argc < 3) gen_fail("usage: shadergen <gfxworkload.hlsl> <outdir>");
  gen_outdir = argv[2];

  f = fopen(argv[1], "rb");
  if (!f) gen_fail("cannot read the HLSL source");
  gen_src_len = fread(gen_src, 1, sizeof(gen_src) - 1, f);
  fclose(f);
  if (gen_src_len == 0) gen_fail("HLSL source is empty");
  gen_src[gen_src_len] = 0;

  lib = LoadLibraryA("d3dcompiler_47.dll");
  if (!lib) gen_fail("d3dcompiler_47.dll did not load");
  gen_compile = (pfn_compile)(void *)GetProcAddress(lib, "D3DCompile");
  if (!gen_compile) gen_fail("D3DCompile missing");
  if (GetModuleFileNameA(lib, modpath, sizeof(modpath)))
    printf("compiler %s\n", modpath);

  gen_one("vs_main", "vs_3_0", 1, 1, "vs_sm3");
  gen_one("vs_main", "vs_4_0", 0, 1, "vs_sm4");
  gen_one("vs_main", "vs_5_0", 0, 1, "vs_sm5");
  for (i = 0; i < GEN_ITERS_N; i++) {
    snprintf(name, sizeof(name), "ps_sm3_i%d", gen_iters[i]);
    gen_one("ps_main", "ps_3_0", 1, gen_iters[i], name);
    snprintf(name, sizeof(name), "ps_sm4_i%d", gen_iters[i]);
    gen_one("ps_main", "ps_4_0", 0, gen_iters[i], name);
    snprintf(name, sizeof(name), "ps_sm5_i%d", gen_iters[i]);
    gen_one("ps_main", "ps_5_0", 0, gen_iters[i], name);
  }
  printf("gen: done\n");
  return 0;
}
