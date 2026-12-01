// inline ray tracing (DXR 1.1): one ray per thread of an 8x8 grid, straight
// at a triangle in the z = 0 plane. 1 = miss, 0x80000000 | distance*1000 = hit.
RaytracingAccelerationStructure scene : register(t0);
RWStructuredBuffer<uint> results : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 id : SV_DispatchThreadID)
{
    RayDesc ray;
    ray.Origin = float3((id.x + 0.5) / 8.0 * 2 - 1, (id.y + 0.5) / 8.0 * 2 - 1, -1);
    ray.Direction = float3(0, 0, 1);
    ray.TMin = 0;
    ray.TMax = 100;
    RayQuery<RAY_FLAG_FORCE_OPAQUE> query;
    query.TraceRayInline(scene, RAY_FLAG_NONE, 0xff, ray);
    query.Proceed();
    uint index = id.y * 8 + id.x;
    results[index] = query.CommittedStatus() == COMMITTED_TRIANGLE_HIT
        ? 0x80000000u | (uint)round(query.CommittedRayT() * 1000)
        : 1;
}
