#include <metal_stdlib>
using namespace metal;

struct SnowVertex {
    float2 position;
    float2 uv;
    float4 color;
    float2 style;
};
struct Raster {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float2 style;
};
vertex Raster snowVertex(uint id [[vertex_id]],
                         const device SnowVertex *vertices [[buffer(0)]],
                         constant float2 &viewport [[buffer(1)]]) {
    SnowVertex v = vertices[id];
    Raster out;
    out.position = float4(v.position.x / viewport.x * 2 - 1,
                         1 - v.position.y / viewport.y * 2, 0, 1);
    out.uv = v.uv;
    out.color = v.color;
    out.style = v.style;
    return out;
}
fragment float4 snowFragment(Raster in [[stage_in]]) {
    float alpha = in.color.a;
    float3 color = in.color.rgb;
    float r = length(in.uv);
    if (in.style.x < 0.5) {
        alpha *= 1 - smoothstep(0.35, 1.0, r);
    } else if (in.style.x < 1.5) {
        float edge = max(fwidth(r), 0.008);
        alpha *= 1 - smoothstep(1 - edge, 1.0, r);
        float light = clamp(0.91 - in.uv.y * 0.07 - in.uv.x * 0.035, 0.78, 1.0);
        color *= light;
    } else if (in.style.x > 2.5) {
        float angle = atan2(in.uv.y, in.uv.x) + in.style.y;
        float arms = pow(abs(cos(angle * 3)), 14.0);
        float shape = max((1 - smoothstep(0.07, 0.27, r)), arms * (1 - smoothstep(0.2, 0.95, r)));
        alpha *= shape;
    }
    return float4(color * alpha, alpha);
}
