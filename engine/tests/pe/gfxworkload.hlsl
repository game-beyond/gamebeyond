// Shared workload shader for the M5 D3D9/D3D10/D3D11/D3D12 benchmark probes.
//
// One source, compiled by scripts/gen-probe-shaders.sh to vs_3_0/ps_3_0 for
// D3D9, vs_4_0/ps_4_0 for D3D10 and D3D11, and vs_5_0/ps_5_0 for D3D12, which
// accepts nothing below shader model 5.0. Every API therefore runs an
// equivalent ALU chain over identical geometry. Results remain comparable only
// within one API across stacks; timings from different APIs are never compared
// against each other.
//
// The pixel loop is [unroll]ed against GBE_ITERS rather than driven by a
// uniform because vkd3d-shader cannot emit a dynamic loop for ps_3_0
// (E5017, HLSL_IR_LOOP). Unrolling keeps SM3 and SM4 identical in shape, at
// the cost of one compiled variant per supported iteration count.
//
// gbe_params.x feeds the chain so no amount of unrolling lets the optimiser
// constant-fold it away; .y varies per draw so consecutive draws are not
// trivially identical work.

float4 gbe_params : register(c0);

struct VSIn  { float4 pos : POSITION;    float2 uv : TEXCOORD0; };
#ifdef GBE_SM3
struct VSOut { float4 pos : POSITION;    float2 uv : TEXCOORD0; };
#define GBE_PS_TARGET COLOR
#else
struct VSOut { float4 pos : SV_POSITION; float2 uv : TEXCOORD0; };
#define GBE_PS_TARGET SV_TARGET
#endif

VSOut vs_main(VSIn i)
{
    VSOut o;
    o.pos = i.pos;
    o.uv  = i.uv;
    return o;
}

float4 ps_main(VSOut i) : GBE_PS_TARGET
{
    float3 acc = float3(i.uv, gbe_params.y);
    [unroll] for (int k = 0; k < GBE_ITERS; k++)
        acc = frac(acc * 1.3 + acc.gbr * 0.7 + gbe_params.x);
    return float4(acc, 1.0);
}
