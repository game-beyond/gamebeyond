# Graphics probes

Small Windows programs that check, without any game, what the graphics features GameBeyond names really do on this Mac.

```sh
tests/graphics-probes/run.sh [--engine ARTIFACT] [--d3dmetal FOLDER] [--probes 'NAME ...']
                             [--winedebug CHANNELS] [--keep-logs FOLDER] [--open-only]
```

## Verdicts

Each probe prints one JSON line ending in one of these verdicts:

- **works**: the feature was used and its output matched an expectation computed independently of the layer under test.
- **accepted**: the calls succeeded and produced output of the right shape. Whether that output is correct was not checked, or did not match.
- **reported**: a capability flag says yes. Nothing was exercised.
- **not supported**: absent on this path.
- **failed**: something that should have worked did not.

A probe exits 0 for the first three, 2 for not supported and 1 for failed.

## What the runner does

`run.sh` builds the probes with `x86_64-w64-mingw32-gcc`. It makes a throwaway GameBeyond in a `mktemp -d` folder, with both `GAMEBEYOND_ROOT` and `GAMEBEYOND_DATA` pointing there:

1. It stages the engine with `engine-stage` (or `engine-fetch`).
2. It imports the D3DMetal copy with `d3dmetal-import`.
3. It creates a game-of-your-own environment and turns on `d3dmetal on` and `dlss on`.

Every probe runs through the runtime's own `run_gamebeyond_wine`, which is what `launch` uses.

Each probe is told which implementation the runner meant to start, and it checks which one answered:

- Wine's vkd3d presents the Mac's GPU (vendor `0x106b`).
- D3DMetal poses as a PC card.

So a silently inert `d3dmetal on` fails the run; it cannot pass under the D3DMetal label.

Order of runs:

1. All probes on D3DMetal.
2. Two controls:
   - DLSS again with `dlss off`, which must be not supported.
   - Frame generation again without the `nvngx_dlssg.dll` marker, which must be not supported.
3. All probes again with `d3dmetal off`, on the open path (Wine's vkd3d).

The runner prints a table with each row's verdict, the verdict it was expected to reach, and whether it did, followed by every JSON line. It exits 1 when any row falls short:

- A line that is not valid JSON counts as failed.
- A missing row counts as failed.
- Without a D3DMetal copy, its rows read "not run", unless `--open-only` says that was intended.

It exits 3 when it would not run, for example while another Wine server is running. At the end it stops the environment, kills anything still running code from the folder, and deletes it.

Metal and D3DMetal keep compiled shaders in the user's cache folder (`getconf DARWIN_USER_CACHE_DIR`: `d3dm/<program>.exe/` and `com.codeweavers.CrossOver.wineloader/com.apple.metal/`). No variable moves them, so the runner lists what it wrote there.

A full run takes a bit over two minutes. A 64x64 borderless black square shows in the bottom-right corner for under a second, once per path. Everything else is offscreen.

## Features

| Feature | D3DMetal | Open path |
|---|---|---|
| DirectX 12 | works | works |
| Ray tracing | works | not supported |
| DLSS (MetalFX upscaling) | works | not supported |
| Frame generation (MetalFX interpolation) | accepted | not supported |
| HDR | accepted | not supported |

**DirectX 12** (`d3d12`). Creates a device and checks which implementation answered. Draws one lopsided triangle that does not cover the target, from a vertex buffer, sampling a 2x2 texture with a point sampler. Every pixel is compared with a CPU rasterisation of the same triangle: inside and outside, and which texel. Only pixels within a pixel of an edge or a texel boundary are skipped.
- Not proven: the feature level, shader model, binding and mesh tiers are only *reported*.
- Public sentence: *GameBeyond runs DirectX 12 programs; on this Mac a test program drew a textured triangle exactly as expected, both through Apple's D3DMetal and through the open-source path.*

**Ray tracing** (`raytracing`). Builds a bottom- and a top-level acceleration structure for one lopsided triangle, then traces 64 inline rays (`RayQuery`, DXR 1.1). Each hit and miss must match the same test done on the CPU, and every hit must be at distance 1. A mirrored or flipped result fails.
- Not proven: `DispatchRays` pipelines (DXR 1.0) and performance.
- Public sentence: *With D3DMetal, DirectX ray tracing works: a test program built an acceleration structure and traced rays that hit and missed exactly where expected.*

**DLSS** (`dlss`). Finds `nvngx.dll` where `dlss on` points the registry (`NGXCore\FullPath`), then initialises NGX and reads `SuperSampling.Available` and the optimal render size. The render size must be smaller than the output. It feeds 16 frames of a column pattern finer than the render resolution can hold, each sampled with a different sub-pixel jitter. The output must recover the pattern:
- The output's correlation with the full-resolution scene must exceed 0.33, and 0.25 above a bilinear stretch of one frame (about 0.1). Only accumulation across frames can do that.
- With the jitter read the wrong way, the result must differ.

From 4.0 beta 4, D3DMetal offers DLSS only to a program with `nvngx_dlss.dll` in its folder, as games with DLSS ship. The runner puts an empty marker of that name beside the probes.

Controls:
- With `dlss off` the program must not find NGX.
- What `nvapi64.dll` says is reported.

Not proven:
- The probe calls `nvngx.dll`'s exports directly. A game goes through NVIDIA's SDK loader, which is not tested.
- Motion with moving objects is not tested.
- Picture quality against real DLSS is not tested.

Public sentence: *With D3DMetal, a game's DLSS runs as Apple's MetalFX temporal upscaling: a test program saw detail recovered across frames that a single low-resolution frame cannot hold.*

**Frame generation** (`framegen`). D3DMetal offers it only to a program with `nvngx_dlssg.dll` in its folder, as every DLSS-G game ships. The runner puts an empty marker of that name beside the probes, never NVIDIA's file.

The probe reads `FrameGeneration.Available`, creates the feature and feeds 8 frames: a textured bar moving 32 pixels a frame over a background moving 8. It compares the generated frame with the scene drawn half way between the last two real frames, with a blend of the two, and with each of them.

The result is **accepted**, not works:
- An interpolated frame of the right size comes out.
- The bar's leading edge sits exactly half way, but its trailing part is a blend of both frames.
- So it does not match the half-way scene within the error budget (10 levels), though in the recorded run it was nearer to it than to the blend or to either frame.
- Wrong motion vectors change the frame by under a tenth of a level on average, so the layer interpolates from the images and largely ignores the motion vectors it is given.

Control: without the marker it must be not supported.

Not proven:
- NVIDIA Streamline, which is how games reach frame generation, is not exercised.
- Presentation pacing of generated frames is not exercised.

Public sentence: *With D3DMetal 4 on macOS 26, a game's DLSS frame generation is handed to Apple's MetalFX frame interpolation, which produces in-between frames; how they look and pace in a real game is not yet verified.*

**HDR** (`hdr`). Creates a flip-model swap chain on the tiny window in HDR10 (`G2084_P2020`, 10-bit) and in scRGB (`G10_P709`, fp16). Each colour space must be supported (`CheckColorSpaceSupport`) and set (`SetColorSpace1`), with one frame presented. `IDXGIOutput6::GetDesc1` must report an HDR display with its luminance.
- Accepted at best: what reaches the screen cannot be read back.
- On an SDR display the verdict drops to reported.
- Public sentence: *With D3DMetal, games can output HDR10 and scRGB to an HDR display; the system accepts and presents HDR frames.*

## Shaders and interfaces

`d3d12` compiles its SM 5.0 shaders at run time with the engine's `d3dcompiler_47`.

Ray queries need DXIL (SM 6.5), which Wine's compiler cannot produce. `rayquery_dxil.h` is therefore compiled ahead of time from `shaders/rayquery.hlsl` by `gen-dxil.sh`. It uses the DXC library inside the D3DMetal copy (`libdxcompiler.dylib`, x86_64, under Rosetta). Only the compiled shader is checked in. Regenerate it with `gen-dxil.sh ~/Library/Application\ Support/GameBeyond/D3DMetal/<version>`.

The probes use mingw-w64's own Direct3D 12 and DXGI headers. The NGX and NvAPI pieces are declared in `ngx.h` and `dlss.c` as interface facts. They come from NVIDIA's public DLSS SDK headers and from the exports of a copy of `nvngx-on-metalfx.dll`. The parameter object's method order is MSVC's, where overloads come last-declared-first, and the DLL's own table confirms it. No Apple or NVIDIA file, header or binary is included.

Written fresh for this repository, under its MIT licence. The engine's LGPL probes were only read for the approach.
