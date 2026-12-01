# Graphics probes

Small Windows programs that prove, without any game, that the graphics features GameBeyond names work on this Mac. Each probe uses the feature for real and checks what comes out. A capability flag alone never counts as "works".

```sh
tests/graphics-probes/run.sh [--engine ARTIFACT] [--d3dmetal FOLDER] [--winedebug CHANNELS]
```

`run.sh` builds the probes with `x86_64-w64-mingw32-gcc`. It then makes a throwaway GameBeyond in a `mktemp -d` folder, with both `GAMEBEYOND_ROOT` and `GAMEBEYOND_DATA` pointing there. It stages the engine (`engine-stage ARTIFACT`, or `engine-fetch`), imports the D3DMetal copy with `d3dmetal-import`, and creates a game-of-your-own environment with `d3dmetal on` and `dlss on`. Every probe runs through the runtime's own `run_gamebeyond_wine`, which is what `launch` uses, so it gets the same environment a game gets. The whole set then runs again with `d3dmetal off`, on the open path (Wine's vkd3d), for comparison.

At the end it stops the environment, kills anything still running code from the folder, deletes the folder, and prints a table followed by each probe's JSON line. It exits 1 when any probe failed, and 3 when it would not run, for example because another Wine server is running.

A full run takes about two minutes. One 64x64 borderless black square appears in the bottom-right corner of the screen for under a second, twice: once per path, from the HDR probe. Nothing else is drawn on screen.

| Probe | What it proves |
|---|---|
| `d3d12` | A device at the highest feature level. Reports the adapter, feature level, shader model, binding and mesh tiers. Draws a triangle offscreen through a scissor and reads back one drawn and one cleared pixel. |
| `raytracing` | Ray tracing tier from `D3D12_OPTIONS5`. Builds a bottom- and a top-level acceleration structure for one triangle, then traces 64 inline rays (`RayQuery`, DXR 1.1). Each hit and miss is compared with the same test done on the CPU, and the hit distance must be 1. |
| `dlss` | Finds `nvngx.dll` the way a game's NGX does (registry `NGXCore\FullPath`). Initialises NGX, reads `SuperSampling.Available`, asks the optimal-settings callback, then creates DLSS and evaluates 8 frames at render size. The full-size output is read back: every pixel must be written and match the upscaled two-colour input. Also reports what `nvapi64.dll` says. |
| `framegen` | `FrameGeneration.Available` (DLSS-G). Creates it and feeds frames in which a bar moves 32 pixels each. The generated frame must hold the bar half way between the last two real ones. |
| `hdr` | A flip-model swap chain on the tiny window: HDR10 (`G2084_P2020`, 10-bit) and scRGB (`G10_P709`, fp16). Covers `CheckColorSpaceSupport`, `SetColorSpace1`, one presented frame each, and `IDXGIOutput6::GetDesc1`. It proves the system accepts and presents HDR. Whether the picture looks right is for the eye. |

Each probe prints one JSON line and exits 0 (works), 1 (failed, or available but not exercised), or 2 (not supported here).

## Shaders

`d3d12` compiles its two SM 5.0 shaders at run time with the engine's `d3dcompiler_47`. Ray queries need DXIL (SM 6.5), which Wine's compiler cannot produce. `rayquery_dxil.h` is therefore compiled ahead of time from `shaders/rayquery.hlsl` by `gen-dxil.sh`, using the DXC library inside the D3DMetal copy (`D3DMetal.framework/Resources/libdxcompiler.dylib`, x86_64, run under Rosetta). Only the compiled shader is checked in. No Apple or NVIDIA file, header or binary is. Regenerate it after editing the shader:

```sh
tests/graphics-probes/gen-dxil.sh ~/Library/Application\ Support/GameBeyond/D3DMetal/<version>
```

## Interfaces

The probes use mingw-w64's own Direct3D 12 and DXGI headers. The NGX and NvAPI pieces are declared in `ngx.h` and `dlss.c` as interface facts: export names and shapes, parameter names, and the NvAPI query ids. They come from NVIDIA's public DLSS SDK documentation and from the exports of a copy of `nvngx-on-metalfx.dll`. The parameter object's method order is MSVC's, where overloads come out last-declared-first; the DLL's own table confirms that order.

Written fresh for this repository, under its MIT licence. The engine's LGPL probes (`GameBeyondEngine/tests/pe`) were only read for the approach.
