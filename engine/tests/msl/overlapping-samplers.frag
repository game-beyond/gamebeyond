#version 450
// DXVK's Direct3D 9 sampler layout: a colour and a depth-compare combined
// image sampler on one binding, sampled from a function other than main
layout(set = 0, binding = 0) uniform sampler2D s0_2d;
layout(set = 0, binding = 0) uniform sampler2DShadow s0_2d_shadow;
layout(constant_id = 0) const bool depth_compare = false;
layout(location = 0) in vec3 uv;
layout(location = 0) out vec4 color;

vec4 ps_main()
{
    return depth_compare ? vec4(texture(s0_2d_shadow, uv)) : texture(s0_2d, uv.xy);
}

void main()
{
    color = ps_main();
}
