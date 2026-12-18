/* D3D9 sampler probe: one sampler slot fed different kinds of texture.
 *
 * A D3D9 game binds whatever it likes to s0: a colour texture in one draw, a
 * depth texture sampled with comparison (a hardware shadow map) in the next, a
 * cube or a volume map in the one after. A translation layer that declares
 * those variants on one Vulkan binding works on a PC driver and can draw wrong
 * on Metal, which cannot alias them. Shader models 1-3, fixed function, vertex
 * texture fetch, texldl/texldd, INTZ depth reads, sampling a bound render
 * target or depth buffer, 15 texture formats and every mip level of a DXT1
 * chain are covered too. Every draw fills one 8x8 cell of an offscreen
 * target and the centre pixel is read back and compared with a colour fixed
 * in this file, so the verdict does not depend on the layer under test.
 *
 * Shaders are hand-encoded D3D9 bytecode tokens, so nothing is compiled at run
 * time and no d3dcompiler is involved. d3d9.dll is resolved by name, so the
 * same exe measures a native layer beside it or Wine's builtin.
 *
 * Prints one line per cell and a final "d3d9samplers: pass N/M" or
 * "d3d9samplers: FAIL ..." line. Exit 0 all cells pass, 1 a cell is wrong,
 * 2 the probe could not run.
 */
#define COBJMACROS
#include <windows.h>
#include <d3d9.h>
#include <stdio.h>
#include <string.h>

typedef IDirect3D9 *(WINAPI *create9_function)(UINT);

#define SIZE 64
#define CELL 8
#define TOLERANCE 16

/* shader token encoding (d3d9types.h, D3DSHADER_INSTRUCTION_OPCODE_TYPE) */
#define OP_MOV 1
#define OP_MUL 5
#define OP_DCL 31
#define OP_DEF 81
#define OP_TEXLDD 93
#define OP_TEXLDL 95
#define OP_TEX 66
#define SM2(op, length) ((DWORD)(op) | ((DWORD)(length) << 24))
#define REGISTER(type, number) (0x80000000u | (((DWORD)(type) & 7) << 28) | (((DWORD)(type) & 0x18) << 8) | (DWORD)(number))
#define DST(type, number) (REGISTER(type, number) | 0x000f0000u)
#define SRC(type, number) (REGISTER(type, number) | 0x00e40000u)
#define TEMP 0
#define INPUT 1
#define CONSTANT 2
#define TEXCOORD 3
#define COLOR_OUT 8
#define SAMPLER 10
#define OUTPUT 6
#define USAGE_POSITION 0x80000000u
#define USAGE_TEXCOORD(n) (0x80000000u | 5u | ((DWORD)(n) << 16))
#define SAMPLER_2D (0x80000000u | (2u << 27))
#define SAMPLER_CUBE (0x80000000u | (3u << 27))
#define SAMPLER_VOLUME (0x80000000u | (4u << 27))
#define DCL_TEXCOORD(n) SM2(OP_DCL, 2), 0x80000000u, DST(TEXCOORD, n)
#define DCL_SAMPLER(kind, n) SM2(OP_DCL, 2), kind, DST(SAMPLER, n)

#define PS20_ONE(kind) { \
  0xffff0200u, DCL_TEXCOORD(0), DCL_SAMPLER(kind, 0), \
  SM2(OP_TEX, 3), DST(TEMP, 0), SRC(TEXCOORD, 0), SRC(SAMPLER, 0), \
  SM2(OP_MOV, 2), DST(COLOR_OUT, 0), SRC(TEMP, 0), 0x0000ffffu }

static const DWORD ps20_2d[] = PS20_ONE(SAMPLER_2D);
static const DWORD ps20_cube[] = PS20_ONE(SAMPLER_CUBE);
static const DWORD ps20_volume[] = PS20_ONE(SAMPLER_VOLUME);
/* s0 colour times s1, which the shadow cells feed a depth texture */
/* sixteen samplers declared, one sampled: a descriptor set as large as Direct3D 9 makes them */
static const DWORD ps20_sixteen[] = {
  0xffff0200u, DCL_TEXCOORD(0),
  DCL_SAMPLER(SAMPLER_2D, 0), DCL_SAMPLER(SAMPLER_2D, 1), DCL_SAMPLER(SAMPLER_2D, 2), DCL_SAMPLER(SAMPLER_2D, 3),
  DCL_SAMPLER(SAMPLER_2D, 4), DCL_SAMPLER(SAMPLER_2D, 5), DCL_SAMPLER(SAMPLER_2D, 6), DCL_SAMPLER(SAMPLER_2D, 7),
  DCL_SAMPLER(SAMPLER_2D, 8), DCL_SAMPLER(SAMPLER_2D, 9), DCL_SAMPLER(SAMPLER_2D, 10), DCL_SAMPLER(SAMPLER_2D, 11),
  DCL_SAMPLER(SAMPLER_2D, 12), DCL_SAMPLER(SAMPLER_2D, 13), DCL_SAMPLER(SAMPLER_2D, 14), DCL_SAMPLER(SAMPLER_2D, 15),
  SM2(OP_TEX, 3), DST(TEMP, 0), SRC(TEXCOORD, 0), SRC(SAMPLER, 0),
  SM2(OP_MOV, 2), DST(COLOR_OUT, 0), SRC(TEMP, 0), 0x0000ffffu };
static const DWORD ps20_two[] = {
  0xffff0200u, DCL_TEXCOORD(0), DCL_TEXCOORD(1), DCL_SAMPLER(SAMPLER_2D, 0), DCL_SAMPLER(SAMPLER_2D, 1),
  SM2(OP_TEX, 3), DST(TEMP, 0), SRC(TEXCOORD, 0), SRC(SAMPLER, 0),
  SM2(OP_TEX, 3), DST(TEMP, 1), SRC(TEXCOORD, 1), SRC(SAMPLER, 1),
  SM2(OP_MUL, 3), DST(TEMP, 0), SRC(TEMP, 0), SRC(TEMP, 1),
  SM2(OP_MOV, 2), DST(COLOR_OUT, 0), SRC(TEMP, 0), 0x0000ffffu };
/* ps_1_1 declares no sampler type: the layer learns it from what is bound */
static const DWORD ps11_tex[] = {
  0xffff0101u, OP_TEX, DST(TEXCOORD, 0), OP_MOV, DST(TEMP, 0), SRC(TEXCOORD, 0), 0x0000ffffu };

/* shader model 3: a vertex shader passes clip-space position and both texture
 * coordinates through; texldl and texldd take an explicit level and gradients */
#define DCL_INPUT(usage, n) SM2(OP_DCL, 2), usage, DST(INPUT, n)
#define DCL_OUTPUT(usage, n) SM2(OP_DCL, 2), usage, DST(OUTPUT, n)
#define VS30_HEAD 0xfffe0300u, DCL_INPUT(USAGE_POSITION, 0), DCL_INPUT(USAGE_TEXCOORD(0), 1), \
  DCL_INPUT(USAGE_TEXCOORD(1), 2), DCL_OUTPUT(USAGE_POSITION, 0), DCL_OUTPUT(USAGE_TEXCOORD(0), 1), \
  DCL_OUTPUT(USAGE_TEXCOORD(1), 2), SM2(OP_MOV, 2), DST(OUTPUT, 0), SRC(INPUT, 0), \
  SM2(OP_MOV, 2), DST(OUTPUT, 1), SRC(INPUT, 1)
static const DWORD vs30_pass[] = { VS30_HEAD, SM2(OP_MOV, 2), DST(OUTPUT, 2), SRC(INPUT, 2), 0x0000ffffu };
/* vertex texture fetch: the colour comes from s0 of the vertex shader */
static const DWORD vs30_fetch[] = { VS30_HEAD, DCL_SAMPLER(SAMPLER_2D, 0),
  SM2(OP_TEXLDL, 3), DST(TEMP, 0), SRC(INPUT, 1), SRC(SAMPLER, 0),
  SM2(OP_MOV, 2), DST(OUTPUT, 2), SRC(TEMP, 0), 0x0000ffffu };
#define PS30_HEAD 0xffff0300u, DCL_INPUT(USAGE_TEXCOORD(0), 0), DCL_SAMPLER(SAMPLER_2D, 0)
#define PS30_TAIL SM2(OP_MOV, 2), DST(COLOR_OUT, 0), SRC(TEMP, 0), 0x0000ffffu
static const DWORD ps30_tex[] = { PS30_HEAD,
  SM2(OP_TEX, 3), DST(TEMP, 0), SRC(INPUT, 0), SRC(SAMPLER, 0), PS30_TAIL };
static const DWORD ps30_texldl[] = { PS30_HEAD,
  SM2(OP_TEXLDL, 3), DST(TEMP, 0), SRC(INPUT, 0), SRC(SAMPLER, 0), PS30_TAIL };
static const DWORD ps30_texldd[] = { PS30_HEAD, SM2(OP_DEF, 5), DST(CONSTANT, 0), 0, 0, 0, 0,
  SM2(OP_TEXLDD, 5), DST(TEMP, 0), SRC(INPUT, 0), SRC(SAMPLER, 0), SRC(CONSTANT, 0), SRC(CONSTANT, 0), PS30_TAIL };
/* texldl at the level texcoord1.x names: r1 = (v0.xyz, v1.x) */
static const DWORD ps30_level[] = { 0xffff0300u, DCL_INPUT(USAGE_TEXCOORD(0), 0), DCL_INPUT(USAGE_TEXCOORD(1), 1),
  DCL_SAMPLER(SAMPLER_2D, 0),
  SM2(OP_MOV, 2), REGISTER(TEMP, 1) | 0x00070000u, SRC(INPUT, 0),
  SM2(OP_MOV, 2), REGISTER(TEMP, 1) | 0x00080000u, REGISTER(INPUT, 1),
  SM2(OP_TEXLDL, 3), DST(TEMP, 0), SRC(TEMP, 1), SRC(SAMPLER, 0), PS30_TAIL };
static const DWORD ps30_color[] = { 0xffff0300u, DCL_INPUT(USAGE_TEXCOORD(1), 1),
  SM2(OP_MOV, 2), DST(COLOR_OUT, 0), SRC(INPUT, 1), 0x0000ffffu };

typedef struct { float x, y, z, rhw, u0, v0, w0, u1, v1, w1; } vertex;
#define FVF (D3DFVF_XYZRHW | D3DFVF_TEX2 | D3DFVF_TEXCOORDSIZE3(0) | D3DFVF_TEXCOORDSIZE3(1))
static const D3DVERTEXELEMENT9 vs30_elements[] = {
  { 0, 0, D3DDECLTYPE_FLOAT4, D3DDECLMETHOD_DEFAULT, D3DDECLUSAGE_POSITION, 0 },
  { 0, 16, D3DDECLTYPE_FLOAT3, D3DDECLMETHOD_DEFAULT, D3DDECLUSAGE_TEXCOORD, 0 },
  { 0, 28, D3DDECLTYPE_FLOAT3, D3DDECLMETHOD_DEFAULT, D3DDECLUSAGE_TEXCOORD, 1 },
  D3DDECL_END()
};

enum shader_kind { FIXED_FUNCTION, PS20_2D, PS20_CUBE, PS20_VOLUME, PS20_TWO, PS11,
                   PS30_TEX, PS30_TEXLDL, PS30_TEXLDD, VS30_FETCH, PS30_LEVEL, SHADER_KINDS };
enum texture_kind { NONE, COLOR_2D, CUBE, VOLUME, DEPTH, INTZ, TARGET, FORMAT };

typedef struct {
  const char *name;
  enum shader_kind shader;
  enum texture_kind s0, s1;
  float coordinate[3];  /* for a depth texture, z is the reference depth */
  DWORD expected;       /* xrgb */
  int depth_bound;      /* s0's depth texture is also the depth buffer of the draw */
  int format, level;    /* for FORMAT: which of formats[], at which mip level */
} cell;

#define RED 0xc82828u
#define GREEN 0x28c828u
#define BLUE 0x2828c8u
#define WHITE 0xffffffu
#define GREY 0x808080u
#define BLACK 0x000000u
#define CLEAR 0x800080u
#define DEPTH_CLEARED 0.5f

/* one texel or 4x4 block per mip level, little-endian, with the RGB that
 * Direct3D 9 defines for it: L8 replicates, A8 reads black, a float format's
 * missing channels read 1 */
typedef struct {
  const char *name;
  D3DFORMAT format;
  int block, unit_size, levels;
  BYTE units[5][16];
} texture_format;

#define DXT1_BLOCK(low, high) low, high, low, high, 0, 0, 0, 0
#define DXT1_565(color) DXT1_BLOCK(color)
#define RED565 0x45, 0xc9
#define GREEN565 0x45, 0x2e
#define BLUE565 0x59, 0x29
#define GREY565 0x10, 0x84
#define WHITE565 0xff, 0xff
#define OPAQUE_DXT3 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff
#define OPAQUE_DXT5 0xff, 0xff, 0, 0, 0, 0, 0, 0

enum { A8R8G8B8_MIPS, DXT1_MIPS, DXT3, DXT5, R5G6B5, A1R5G5B5, A4R4G4B4, L8, A8L8, A8, A8B8G8R8,
       R16F, G16R16F, A16B16G16R16F, R32F, FORMAT_COUNT };
static const texture_format formats[FORMAT_COUNT] = {
  { "A8R8G8B8 mips", D3DFMT_A8R8G8B8, 0, 4, 5, { { 0x28, 0x28, 0xc8, 0xff }, { 0x28, 0xc8, 0x28, 0xff },
      { 0xc8, 0x28, 0x28, 0xff }, { 0x80, 0x80, 0x80, 0xff }, { 0xff, 0xff, 0xff, 0xff } } },
  { "DXT1 mips", D3DFMT_DXT1, 1, 8, 5, { { DXT1_565(RED565) }, { DXT1_565(GREEN565) }, { DXT1_565(BLUE565) },
      { DXT1_565(GREY565) }, { DXT1_565(WHITE565) } } },
  { "DXT3", D3DFMT_DXT3, 1, 16, 1, { { OPAQUE_DXT3, DXT1_565(RED565) } } },
  { "DXT5", D3DFMT_DXT5, 1, 16, 1, { { OPAQUE_DXT5, DXT1_565(RED565) } } },
  { "R5G6B5", D3DFMT_R5G6B5, 0, 2, 1, { { RED565 } } },
  { "A1R5G5B5", D3DFMT_A1R5G5B5, 0, 2, 1, { { 0xa5, 0xe4 } } },
  { "A4R4G4B4", D3DFMT_A4R4G4B4, 0, 2, 1, { { 0x22, 0xfc } } },
  { "L8", D3DFMT_L8, 0, 1, 1, { { 0x80 } } },
  { "A8L8", D3DFMT_A8L8, 0, 2, 1, { { 0x80, 0xff } } },
  { "A8", D3DFMT_A8, 0, 1, 1, { { 0xff } } },
  { "A8B8G8R8", D3DFMT_A8B8G8R8, 0, 4, 1, { { 0xc8, 0x28, 0x28, 0xff } } },
  { "R16F", D3DFMT_R16F, 0, 2, 1, { { 0x00, 0x34 } } },
  { "G16R16F", D3DFMT_G16R16F, 0, 4, 1, { { 0x00, 0x34, 0x00, 0x38 } } },
  { "A16B16G16R16F", D3DFMT_A16B16G16R16F, 0, 8, 1, { { 0x00, 0x34, 0x00, 0x38, 0x00, 0x3a, 0x00, 0x3c } } },
  { "R32F", D3DFMT_R32F, 0, 4, 1, { { 0x00, 0x00, 0x80, 0x3e } } },
};
#define FORMAT_SIZE 16

static const cell cells[] = {
  { "ps2 2d",                 PS20_2D,     COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "ps2 2d shadow pass",     PS20_2D,     DEPTH,    NONE,  { 0.5f, 0.5f, 0.25f }, WHITE },
  { "ps2 2d shadow fail",     PS20_2D,     DEPTH,    NONE,  { 0.5f, 0.5f, 0.75f }, BLACK },
  { "ps2 cube",               PS20_CUBE,   CUBE,     NONE,  { 1.0f, 0.1f, 0.1f }, GREEN },
  { "ps2 2d after cube",      PS20_2D,     COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "ps2 volume",             PS20_VOLUME, VOLUME,   NONE,  { 0.5f, 0.5f, 0.5f }, BLUE },
  { "ps2 colour x shadow s1 pass", PS20_TWO, COLOR_2D, DEPTH, { 0.5f, 0.5f, 0.25f }, RED },
  { "ps2 colour x shadow s1 fail", PS20_TWO, COLOR_2D, DEPTH, { 0.5f, 0.5f, 0.75f }, BLACK },
  { "ps2 2d after shadow",    PS20_2D,     COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "ps1 2d",                 PS11,        COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "ps1 cube",               PS11,        CUBE,     NONE,  { 1.0f, 0.1f, 0.1f }, GREEN },
  { "ps1 volume",             PS11,        VOLUME,   NONE,  { 0.5f, 0.5f, 0.5f }, BLUE },
  { "ps1 shadow pass",        PS11,        DEPTH,    NONE,  { 0.5f, 0.5f, 0.25f }, WHITE },
  { "ps1 2d after shadow",    PS11,        COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "fixed 2d",               FIXED_FUNCTION,     COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "fixed cube",             FIXED_FUNCTION,     CUBE,     NONE,  { 1.0f, 0.1f, 0.1f }, GREEN },
  { "fixed 2d after cube",    FIXED_FUNCTION,     COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "ps3 2d",                 PS30_TEX,    COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "ps3 shadow pass",        PS30_TEX,    DEPTH,    NONE,  { 0.5f, 0.5f, 0.25f }, WHITE },
  { "ps3 texldl 2d",          PS30_TEXLDL, COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "ps3 texldl shadow pass", PS30_TEXLDL, DEPTH,    NONE,  { 0.5f, 0.5f, 0.25f }, WHITE },
  { "ps3 texldl shadow fail", PS30_TEXLDL, DEPTH,    NONE,  { 0.5f, 0.5f, 0.75f }, BLACK },
  { "ps3 texldd 2d",          PS30_TEXLDD, COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "vs3 texture fetch",      VS30_FETCH,  COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  { "ps2 2d after ps3",       PS20_2D,     COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  /* depth read as a value (INTZ), and sampling what the draw also renders to:
   * Direct3D 9 games do both, and a tile-based GPU is where they break */
  { "intz depth read",        PS20_2D,     INTZ,     NONE,  { 0.5f, 0.5f, 0.0f }, GREY },
  { "intz read depth-bound",  PS20_2D,     INTZ,     NONE,  { 0.5f, 0.5f, 0.0f }, GREY, 1 },
  { "shadow depth-bound",     PS20_2D,     DEPTH,    NONE,  { 0.5f, 0.5f, 0.25f }, WHITE, 1 },
  { "target read while bound", PS20_2D,    TARGET,   NONE,  { 4.5f / SIZE, 4.5f / SIZE, 0.0f }, RED },
  { "ps2 2d after hazards",   PS20_2D,     COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
  /* texture formats, and every mip level down to 1x1: streamed textures
   * show their small levels at a distance */
#define LEVEL(format, level, expected) \
  { #format " level " #level, PS30_LEVEL, FORMAT, NONE, { 0.5f, 0.5f, 0.0f }, expected, 0, format, level }
  LEVEL(A8R8G8B8_MIPS, 0, RED), LEVEL(A8R8G8B8_MIPS, 1, GREEN), LEVEL(A8R8G8B8_MIPS, 2, BLUE),
  LEVEL(A8R8G8B8_MIPS, 3, GREY), LEVEL(A8R8G8B8_MIPS, 4, WHITE),
  LEVEL(DXT1_MIPS, 0, RED), LEVEL(DXT1_MIPS, 1, GREEN), LEVEL(DXT1_MIPS, 2, BLUE),
  LEVEL(DXT1_MIPS, 3, GREY), LEVEL(DXT1_MIPS, 4, WHITE),
  LEVEL(DXT3, 0, RED), LEVEL(DXT5, 0, RED), LEVEL(R5G6B5, 0, RED), LEVEL(A1R5G5B5, 0, RED),
  LEVEL(A4R4G4B4, 0, RED), LEVEL(L8, 0, GREY), LEVEL(A8L8, 0, GREY), LEVEL(A8, 0, BLACK),
  LEVEL(A8B8G8R8, 0, RED), LEVEL(R16F, 0, 0x40ffffu), LEVEL(G16R16F, 0, 0x4080ffu),
  LEVEL(A16B16G16R16F, 0, 0x4080bfu), LEVEL(R32F, 0, 0x40ffffu),
  { "ps2 2d after formats",   PS20_2D,     COLOR_2D, NONE,  { 0.5f, 0.5f, 0.0f }, RED },
};
#define CELL_COUNT ((int)(sizeof(cells) / sizeof(cells[0])))

static void give_up(const char *stage, HRESULT result) {
  printf("d3d9samplers: FAIL could not run: %s hr=0x%08lx\n", stage, (unsigned long)result);
  fflush(stdout);
  ExitProcess(2);
}

static void fill(D3DLOCKED_RECT *locked, int width, int height, DWORD color) {
  int x, y;
  for (y = 0; y < height; y++)
    for (x = 0; x < width; x++)
      ((DWORD *)((BYTE *)locked->pBits + y * locked->Pitch))[x] = 0xff000000u | color;
}

static IDirect3DTexture9 *make_format_texture(IDirect3DDevice9 *device, const texture_format *format) {
  IDirect3DTexture9 *texture;
  D3DLOCKED_RECT locked;
  int level, row, column;
  if (FAILED(IDirect3DDevice9_CreateTexture(device, FORMAT_SIZE, FORMAT_SIZE, format->levels, 0, format->format,
                                            D3DPOOL_MANAGED, &texture, NULL)))
    return NULL;
  for (level = 0; level < format->levels; level++) {
    int size = FORMAT_SIZE >> level, units = format->block ? (size + 3) / 4 : size;
    if (FAILED(IDirect3DTexture9_LockRect(texture, level, &locked, NULL, 0))) {
      IDirect3DTexture9_Release(texture);
      return NULL;
    }
    for (row = 0; row < units; row++)
      for (column = 0; column < units; column++)
        memcpy((BYTE *)locked.pBits + row * locked.Pitch + column * format->unit_size, format->units[level],
               format->unit_size);
    IDirect3DTexture9_UnlockRect(texture, level);
  }
  return texture;
}

/* Thousands of draws a frame, each with its own texture; frames alternate a
 * 16-sampler and a 1-sampler shader. DXVK's descriptor pools then run out of
 * samplers part way through a set in one frame and are reused for small sets
 * in the next, where MoltenVK 1.2.10 gives two live sets the same Metal
 * argument buffer memory and a draw samples another draw's texture. Returns
 * the number of wrong pixels. */
#define STRESS_TEXTURES 64
#define STRESS_FRAMES 8
static DWORD stress_color(int index) {
  return ((DWORD)((index * 4) & 0xff) << 16) | ((DWORD)((255 - index * 4) & 0xff) << 8) | (DWORD)((index * 37) & 0xff);
}

static int descriptor_stress(IDirect3DDevice9 *device, IDirect3DSurface9 *target, IDirect3DSurface9 *readback,
                             IDirect3DPixelShader9 *small, IDirect3DPixelShader9 *large,
                             IDirect3DBaseTexture9 *filler) {
  IDirect3DTexture9 *textures[STRESS_TEXTURES];
  D3DLOCKED_RECT locked;
  HRESULT result;
  int index, frame, x, y, wrong = 0;
  DWORD stage;
  for (index = 0; index < STRESS_TEXTURES; index++) {
    if (FAILED(result = IDirect3DDevice9_CreateTexture(device, 1, 1, 1, 0, D3DFMT_X8R8G8B8, D3DPOOL_MANAGED,
                                                       &textures[index], NULL)))
      give_up("CreateTexture stress", result);
    IDirect3DTexture9_LockRect(textures[index], 0, &locked, NULL, 0);
    *(DWORD *)locked.pBits = 0xff000000u | stress_color(index);
    IDirect3DTexture9_UnlockRect(textures[index], 0);
  }
  IDirect3DDevice9_SetRenderTarget(device, 0, target);
  IDirect3DDevice9_SetVertexShader(device, NULL);
  IDirect3DDevice9_SetFVF(device, FVF);
  for (stage = 1; stage < 16; stage++) IDirect3DDevice9_SetTexture(device, stage, filler);
  for (frame = 0; frame < STRESS_FRAMES; frame++) {
    IDirect3DDevice9_Clear(device, 0, NULL, D3DCLEAR_TARGET, 0xff000000u | CLEAR, 1.0f, 0);
    IDirect3DDevice9_BeginScene(device);
    for (index = 0; index < SIZE * SIZE; index++) {
      vertex quad[4];
      int corner;
      x = index % SIZE;
      y = index / SIZE;
      for (corner = 0; corner < 4; corner++) {
        quad[corner].x = (float)x + ((corner & 1) ? 0.5f : -0.5f);
        quad[corner].y = (float)y + ((corner & 2) ? 0.5f : -0.5f);
        quad[corner].z = 0.5f;
        quad[corner].rhw = 1.0f;
        quad[corner].u0 = quad[corner].v0 = quad[corner].u1 = quad[corner].v1 = 0.5f;
        quad[corner].w0 = quad[corner].w1 = 0.0f;
      }
      IDirect3DDevice9_SetTexture(device, 0, (IDirect3DBaseTexture9 *)textures[(index * 13 + frame) % STRESS_TEXTURES]);
      IDirect3DDevice9_SetPixelShader(device, frame % 2 ? small : large);
      IDirect3DDevice9_DrawPrimitiveUP(device, D3DPT_TRIANGLESTRIP, 2, quad, sizeof(vertex));
    }
    IDirect3DDevice9_EndScene(device);
    if (FAILED(result = IDirect3DDevice9_GetRenderTargetData(device, target, readback))) give_up("GetRenderTargetData stress", result);
    if (FAILED(result = IDirect3DSurface9_LockRect(readback, &locked, NULL, D3DLOCK_READONLY))) give_up("LockRect stress", result);
    for (index = 0; index < SIZE * SIZE; index++) {
      DWORD got = ((DWORD *)((BYTE *)locked.pBits + (index / SIZE) * locked.Pitch))[index % SIZE] & 0xffffffu;
      if (got != stress_color((index * 13 + frame) % STRESS_TEXTURES)) wrong++;
    }
    IDirect3DSurface9_UnlockRect(readback);
  }
  return wrong;
}

static int near_color(DWORD got, DWORD want) {
  int shift;
  for (shift = 0; shift <= 16; shift += 8) {
    int difference = (int)((got >> shift) & 0xff) - (int)((want >> shift) & 0xff);
    if (difference > TOLERANCE || difference < -TOLERANCE) return 0;
  }
  return 1;
}

int main(void) {
  static const DWORD sampler_slots[3] = { 0, 1, D3DVERTEXTEXTURESAMPLER0 };
  static const DWORD cube_faces[6] = { GREEN, 0x808000u, 0x008080u, 0x404040u, 0xc0c0c0u, 0x804000u };
  HMODULE library;
  create9_function create;
  IDirect3D9 *d3d;
  IDirect3DDevice9 *device = NULL;
  IDirect3DTexture9 *color_texture, *depth_texture, *intz_texture = NULL, *target_texture;
  IDirect3DCubeTexture9 *cube_texture;
  IDirect3DVolumeTexture9 *volume_texture;
  IDirect3DSurface9 *target, *readback, *depth_level, *intz_level = NULL;
  IDirect3DPixelShader9 *shaders[SHADER_KINDS] = { NULL };
  IDirect3DVertexShader9 *vertex_pass, *vertex_fetch;
  IDirect3DVertexDeclaration9 *declaration;
  IDirect3DTexture9 *format_textures[FORMAT_COUNT];
  IDirect3DPixelShader9 *large_shader;
  int stress_wrong;
  D3DPRESENT_PARAMETERS present;
  D3DADAPTER_IDENTIFIER9 identifier;
  D3DLOCKED_RECT locked;
  D3DLOCKED_BOX box;
  WNDCLASSA window_class;
  HWND window;
  HRESULT result;
  int index, face, passed = 0;
  DWORD stage;

  library = LoadLibraryA("d3d9.dll");
  if (!library) give_up("LoadLibrary d3d9.dll", 0);
  create = (create9_function)(void *)GetProcAddress(library, "Direct3DCreate9");
  if (!create) give_up("Direct3DCreate9 missing", 0);
  d3d = create(D3D_SDK_VERSION);
  if (!d3d) give_up("Direct3DCreate9", 0);
  memset(&identifier, 0, sizeof(identifier));
  IDirect3D9_GetAdapterIdentifier(d3d, D3DADAPTER_DEFAULT, 0, &identifier);
  printf("d3d9samplers: adapter %s (%s)\n", identifier.Description, identifier.Driver);

  memset(&window_class, 0, sizeof(window_class));
  window_class.lpfnWndProc = DefWindowProcA;
  window_class.hInstance = GetModuleHandleA(NULL);
  window_class.lpszClassName = "GbeD3d9Samplers";
  RegisterClassA(&window_class);
  /* never shown: everything is drawn offscreen */
  window = CreateWindowA("GbeD3d9Samplers", "d3d9 samplers", WS_OVERLAPPEDWINDOW, 0, 0, SIZE, SIZE,
                         NULL, NULL, window_class.hInstance, NULL);
  if (!window) give_up("CreateWindow", 0);

  memset(&present, 0, sizeof(present));
  present.Windowed = TRUE;
  present.SwapEffect = D3DSWAPEFFECT_DISCARD;
  present.BackBufferFormat = D3DFMT_UNKNOWN;
  present.BackBufferWidth = SIZE;
  present.BackBufferHeight = SIZE;
  present.hDeviceWindow = window;
  result = IDirect3D9_CreateDevice(d3d, D3DADAPTER_DEFAULT, D3DDEVTYPE_HAL, window,
                                   D3DCREATE_HARDWARE_VERTEXPROCESSING, &present, &device);
  if (FAILED(result))
    result = IDirect3D9_CreateDevice(d3d, D3DADAPTER_DEFAULT, D3DDEVTYPE_HAL, window,
                                     D3DCREATE_SOFTWARE_VERTEXPROCESSING, &present, &device);
  if (FAILED(result)) give_up("CreateDevice", result);

  if (FAILED(result = IDirect3DDevice9_CreateTexture(device, 4, 4, 1, 0, D3DFMT_X8R8G8B8, D3DPOOL_MANAGED, &color_texture, NULL)))
    give_up("CreateTexture 2d", result);
  if (FAILED(result = IDirect3DTexture9_LockRect(color_texture, 0, &locked, NULL, 0))) give_up("LockRect 2d", result);
  fill(&locked, 4, 4, RED);
  IDirect3DTexture9_UnlockRect(color_texture, 0);

  if (FAILED(result = IDirect3DDevice9_CreateCubeTexture(device, 4, 1, 0, D3DFMT_X8R8G8B8, D3DPOOL_MANAGED, &cube_texture, NULL)))
    give_up("CreateCubeTexture", result);
  for (face = 0; face < 6; face++) {
    if (FAILED(result = IDirect3DCubeTexture9_LockRect(cube_texture, (D3DCUBEMAP_FACES)face, 0, &locked, NULL, 0)))
      give_up("LockRect cube", result);
    fill(&locked, 4, 4, cube_faces[face]);
    IDirect3DCubeTexture9_UnlockRect(cube_texture, (D3DCUBEMAP_FACES)face, 0);
  }

  if (FAILED(result = IDirect3DDevice9_CreateVolumeTexture(device, 4, 4, 4, 1, 0, D3DFMT_X8R8G8B8, D3DPOOL_MANAGED, &volume_texture, NULL)))
    give_up("CreateVolumeTexture", result);
  if (FAILED(result = IDirect3DVolumeTexture9_LockBox(volume_texture, 0, &box, NULL, 0))) give_up("LockBox", result);
  for (index = 0; index < 4; index++) {
    locked.pBits = (BYTE *)box.pBits + index * box.SlicePitch;
    locked.Pitch = box.RowPitch;
    fill(&locked, 4, 4, BLUE);
  }
  IDirect3DVolumeTexture9_UnlockBox(volume_texture, 0);

  /* a hardware shadow map: a depth texture, sampled with comparison */
  if (FAILED(result = IDirect3DDevice9_CreateTexture(device, SIZE, SIZE, 1, D3DUSAGE_DEPTHSTENCIL, D3DFMT_D24S8,
                                                     D3DPOOL_DEFAULT, &depth_texture, NULL)))
    give_up("CreateTexture D24S8 depth", result);
  IDirect3DTexture9_GetSurfaceLevel(depth_texture, 0, &depth_level);

  /* INTZ: a depth buffer the shader reads as a value; optional in Direct3D 9 */
  if (SUCCEEDED(IDirect3DDevice9_CreateTexture(device, SIZE, SIZE, 1, D3DUSAGE_DEPTHSTENCIL,
                                               (D3DFORMAT)MAKEFOURCC('I', 'N', 'T', 'Z'), D3DPOOL_DEFAULT,
                                               &intz_texture, NULL)))
    IDirect3DTexture9_GetSurfaceLevel(intz_texture, 0, &intz_level);

  if (FAILED(result = IDirect3DDevice9_CreateTexture(device, SIZE, SIZE, 1, D3DUSAGE_RENDERTARGET, D3DFMT_A8R8G8B8,
                                                     D3DPOOL_DEFAULT, &target_texture, NULL)))
    give_up("CreateTexture render target", result);
  IDirect3DTexture9_GetSurfaceLevel(target_texture, 0, &target);
  if (FAILED(result = IDirect3DDevice9_CreateOffscreenPlainSurface(device, SIZE, SIZE, D3DFMT_A8R8G8B8,
                                                                   D3DPOOL_SYSTEMMEM, &readback, NULL)))
    give_up("CreateOffscreenPlainSurface", result);
  IDirect3DDevice9_SetRenderTarget(device, 0, target);

  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps20_2d, &shaders[PS20_2D]))) give_up("CreatePixelShader ps20 2d", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps20_cube, &shaders[PS20_CUBE]))) give_up("CreatePixelShader ps20 cube", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps20_volume, &shaders[PS20_VOLUME]))) give_up("CreatePixelShader ps20 volume", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps20_two, &shaders[PS20_TWO]))) give_up("CreatePixelShader ps20 two", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps11_tex, &shaders[PS11]))) give_up("CreatePixelShader ps11", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps30_tex, &shaders[PS30_TEX]))) give_up("CreatePixelShader ps30", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps30_texldl, &shaders[PS30_TEXLDL]))) give_up("CreatePixelShader ps30 texldl", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps30_texldd, &shaders[PS30_TEXLDD]))) give_up("CreatePixelShader ps30 texldd", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps30_color, &shaders[VS30_FETCH]))) give_up("CreatePixelShader ps30 colour", result);
  if (FAILED(result = IDirect3DDevice9_CreateVertexShader(device, vs30_pass, &vertex_pass))) give_up("CreateVertexShader vs30", result);
  if (FAILED(result = IDirect3DDevice9_CreateVertexShader(device, vs30_fetch, &vertex_fetch))) give_up("CreateVertexShader vs30 fetch", result);
  if (FAILED(result = IDirect3DDevice9_CreateVertexDeclaration(device, vs30_elements, &declaration))) give_up("CreateVertexDeclaration", result);
  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps30_level, &shaders[PS30_LEVEL]))) give_up("CreatePixelShader ps30 level", result);
  for (index = 0; index < FORMAT_COUNT; index++) format_textures[index] = make_format_texture(device, &formats[index]);

  IDirect3DDevice9_BeginScene(device);
  IDirect3DDevice9_SetDepthStencilSurface(device, depth_level);
  IDirect3DDevice9_Clear(device, 0, NULL, D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER | D3DCLEAR_STENCIL,
                         0xff000000u | CLEAR, DEPTH_CLEARED, 0);
  if (intz_level) {
    IDirect3DDevice9_SetDepthStencilSurface(device, intz_level);
    IDirect3DDevice9_Clear(device, 0, NULL, D3DCLEAR_ZBUFFER | D3DCLEAR_STENCIL, 0, DEPTH_CLEARED, 0);
  }
  IDirect3DDevice9_SetDepthStencilSurface(device, NULL);

  IDirect3DDevice9_SetRenderState(device, D3DRS_ZENABLE, D3DZB_FALSE);
  IDirect3DDevice9_SetRenderState(device, D3DRS_ZWRITEENABLE, FALSE);
  IDirect3DDevice9_SetRenderState(device, D3DRS_CULLMODE, D3DCULL_NONE);
  IDirect3DDevice9_SetRenderState(device, D3DRS_LIGHTING, FALSE);
  IDirect3DDevice9_SetFVF(device, FVF);
  for (index = 0; index < 3; index++) {
    stage = sampler_slots[index];
    IDirect3DDevice9_SetSamplerState(device, stage, D3DSAMP_MINFILTER, D3DTEXF_POINT);
    IDirect3DDevice9_SetSamplerState(device, stage, D3DSAMP_MAGFILTER, D3DTEXF_POINT);
    IDirect3DDevice9_SetSamplerState(device, stage, D3DSAMP_MIPFILTER, D3DTEXF_POINT);
    IDirect3DDevice9_SetSamplerState(device, stage, D3DSAMP_ADDRESSU, D3DTADDRESS_CLAMP);
    IDirect3DDevice9_SetSamplerState(device, stage, D3DSAMP_ADDRESSV, D3DTADDRESS_CLAMP);
    IDirect3DDevice9_SetSamplerState(device, stage, D3DSAMP_ADDRESSW, D3DTADDRESS_CLAMP);
  }
  IDirect3DDevice9_SetTextureStageState(device, 0, D3DTSS_COLOROP, D3DTOP_SELECTARG1);
  IDirect3DDevice9_SetTextureStageState(device, 0, D3DTSS_COLORARG1, D3DTA_TEXTURE);
  IDirect3DDevice9_SetTextureStageState(device, 0, D3DTSS_ALPHAOP, D3DTOP_SELECTARG1);
  IDirect3DDevice9_SetTextureStageState(device, 0, D3DTSS_ALPHAARG1, D3DTA_TEXTURE);
  IDirect3DDevice9_SetTextureStageState(device, 1, D3DTSS_COLOROP, D3DTOP_DISABLE);
  IDirect3DDevice9_SetTextureStageState(device, 1, D3DTSS_ALPHAOP, D3DTOP_DISABLE);

  for (index = 0; index < CELL_COUNT; index++) {
    const cell *current = &cells[index];
    float left = (float)((index % (SIZE / CELL)) * CELL), top = (float)((index / (SIZE / CELL)) * CELL);
    vertex quad[4];
    int corner, model3 = current->shader >= PS30_TEX;
    enum texture_kind kinds[2];
    for (corner = 0; corner < 4; corner++) {
      float x = left + ((corner & 1) ? CELL : 0), y = top + ((corner & 2) ? CELL : 0);
      /* pretransformed pixels for shader models 1 and 2, clip space for 3 */
      quad[corner].x = model3 ? x / SIZE * 2.0f - 1.0f : x - 0.5f;
      quad[corner].y = model3 ? 1.0f - y / SIZE * 2.0f : y - 0.5f;
      quad[corner].z = 0.5f;
      quad[corner].rhw = 1.0f;
      quad[corner].u0 = quad[corner].u1 = current->coordinate[0];
      if (current->s0 == FORMAT) quad[corner].u1 = (float)current->level;
      quad[corner].v0 = quad[corner].v1 = current->coordinate[1];
      quad[corner].w0 = quad[corner].w1 = current->coordinate[2];
    }
    kinds[0] = current->s0;
    kinds[1] = current->s1;
    for (stage = 0; stage < 2; stage++) {
      IDirect3DBaseTexture9 *texture = NULL;
      DWORD slot = stage;
      if (current->shader == VS30_FETCH) slot = stage ? 1 : D3DVERTEXTEXTURESAMPLER0;
      switch (kinds[stage]) {
        case COLOR_2D: texture = (IDirect3DBaseTexture9 *)color_texture; break;
        case CUBE: texture = (IDirect3DBaseTexture9 *)cube_texture; break;
        case VOLUME: texture = (IDirect3DBaseTexture9 *)volume_texture; break;
        case DEPTH: texture = (IDirect3DBaseTexture9 *)depth_texture; break;
        case INTZ: texture = (IDirect3DBaseTexture9 *)intz_texture; break;
        case TARGET: texture = (IDirect3DBaseTexture9 *)target_texture; break;
        case FORMAT: texture = (IDirect3DBaseTexture9 *)format_textures[current->format]; break;
        case NONE: break;
      }
      IDirect3DDevice9_SetTexture(device, slot, texture);
    }
    if (current->shader != VS30_FETCH) IDirect3DDevice9_SetTexture(device, D3DVERTEXTEXTURESAMPLER0, NULL);
    else IDirect3DDevice9_SetTexture(device, 0, NULL);
    if (model3) IDirect3DDevice9_SetVertexDeclaration(device, declaration);
    else IDirect3DDevice9_SetFVF(device, FVF);
    IDirect3DDevice9_SetVertexShader(device, !model3 ? NULL : current->shader == VS30_FETCH ? vertex_fetch : vertex_pass);
    IDirect3DDevice9_SetPixelShader(device, current->shader == FIXED_FUNCTION ? NULL : shaders[current->shader]);
    if ((current->s0 == INTZ && !intz_texture) || (current->s0 == FORMAT && !format_textures[current->format])) continue;
    if (current->depth_bound)
      IDirect3DDevice9_SetDepthStencilSurface(device, current->s0 == INTZ ? intz_level : depth_level);
    result = IDirect3DDevice9_DrawPrimitiveUP(device, D3DPT_TRIANGLESTRIP, 2, quad, sizeof(vertex));
    if (FAILED(result)) printf("d3d9samplers: %s: DrawPrimitiveUP hr=0x%08lx\n", current->name, (unsigned long)result);
    if (current->depth_bound) IDirect3DDevice9_SetDepthStencilSurface(device, NULL);
  }
  IDirect3DDevice9_EndScene(device);

  if (FAILED(result = IDirect3DDevice9_GetRenderTargetData(device, target, readback))) give_up("GetRenderTargetData", result);
  if (FAILED(result = IDirect3DSurface9_LockRect(readback, &locked, NULL, D3DLOCK_READONLY))) give_up("LockRect readback", result);
  for (index = 0; index < CELL_COUNT; index++) {
    int x = (index % (SIZE / CELL)) * CELL + CELL / 2, y = (index / (SIZE / CELL)) * CELL + CELL / 2;
    DWORD got = ((DWORD *)((BYTE *)locked.pBits + y * locked.Pitch))[x] & 0xffffffu;
    int good;
    if ((cells[index].s0 == INTZ && !intz_texture) || (cells[index].s0 == FORMAT && !format_textures[cells[index].format])) {
      printf("d3d9samplers: skip %-28s format not offered\n", cells[index].name);
      passed++;
      continue;
    }
    good = near_color(got, cells[index].expected);
    passed += good;
    printf("d3d9samplers: %-4s %-28s got %06lx want %06lx%s\n", good ? "ok" : "FAIL", cells[index].name,
           (unsigned long)got, (unsigned long)cells[index].expected, got == CLEAR ? " (not drawn)" : "");
  }
  IDirect3DSurface9_UnlockRect(readback);

  if (FAILED(result = IDirect3DDevice9_CreatePixelShader(device, ps20_sixteen, &large_shader)))
    give_up("CreatePixelShader ps20 sixteen", result);
  stress_wrong = descriptor_stress(device, target, readback, shaders[PS20_2D], large_shader,
                                   (IDirect3DBaseTexture9 *)color_texture);
  passed += !stress_wrong;
  printf("d3d9samplers: %-4s %-28s %d of %d pixels wrong\n", stress_wrong ? "FAIL" : "ok", "descriptor pool stress",
         stress_wrong, SIZE * SIZE * STRESS_FRAMES);

  if (passed == CELL_COUNT + 1) printf("d3d9samplers: pass %d/%d\n", passed, CELL_COUNT + 1);
  else printf("d3d9samplers: FAIL %d of %d cells wrong\n", CELL_COUNT + 1 - passed, CELL_COUNT + 1);
  fflush(stdout);
  /* a crash in the layer's teardown must not change the verdict */
  TerminateProcess(GetCurrentProcess(), passed == CELL_COUNT + 1 ? 0 : 1);
  return 0;
}
