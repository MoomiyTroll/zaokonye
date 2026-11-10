#include <metal_stdlib>
using namespace metal;

// Styles (style.x), see SnowStyle in SnowMesh.swift:
// 0 flake, 1 snowball, 2 flat, 3 crystal, 4 drift/chunk, 5 contact shadow, 6 coal, 7 carrot, 8 scarf.
// Output is premultiplied alpha.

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

constant float3 kSnowLit    = float3(0.925, 0.945, 0.975);
constant float3 kSnowDeep   = float3(0.66, 0.74, 0.85);
constant float3 kSnowShadow = float3(0.60, 0.69, 0.82);
constant float3 kShadowInk  = float3(0.02, 0.045, 0.08);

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

static float hash1(float n) { return fract(sin(n * 12.9898 + 4.1414) * 43758.5453); }
static float hash2(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

static float4 premul(float3 c, float a) { return float4(c * a, a); }

// Antialiased coverage of a unit disc in uv space.
static float discCoverage(float r) {
    float aa = max(fwidth(r), 0.01);
    return 1 - smoothstep(1 - aa * 1.3, 1.0, r);
}

static float4 flake(Raster in) {
    float r = length(in.uv);
    float depth = in.style.y;
    float sharp = 1 - smoothstep(0.45, 1.0, r);
    float soft = exp(-r * r * 2.4) * (1 - smoothstep(0.82, 1.0, r)) * 1.15;
    float profile = mix(sharp, soft, depth);
    float3 color = mix(float3(0.80, 0.87, 0.97), float3(1.0), smoothstep(0.15, 0.85, profile));
    return premul(color, in.color.a * profile);
}

static float4 crystal(Raster in) {
    float r = length(in.uv);
    float angle = atan2(in.uv.y, in.uv.x) + in.style.y;
    float arms = pow(abs(cos(angle * 3)), 18.0) * (1 - smoothstep(0.18, 0.92, r));
    float core = 1 - smoothstep(0.08, 0.3, r);
    float glow = exp(-r * r * 4.0) * 0.6;
    float shape = max(max(core, arms * 0.75), glow);
    float3 color = mix(float3(0.82, 0.89, 0.98), float3(1.0), saturate(core + glow));
    return premul(color, in.color.a * shape * 0.9);
}

static float4 snowball(Raster in) {
    float r = length(in.uv);
    float coverage = discCoverage(r);
    float z = sqrt(saturate(1 - r * r));
    float3 n = float3(in.uv.x, in.uv.y, z);           // screen y points down
    float3 L = normalize(float3(-0.55, -0.75, 0.62)); // key light from the upper left
    float ndl = dot(n, L);
    float diffuse = saturate((ndl + 0.35) / 1.35);
    float3 color = mix(kSnowShadow, kSnowLit, smoothstep(0.0, 1.0, diffuse));
    // Cool subsurface glow on the terminator / shadow rim.
    float rim = pow(1 - z, 2.0) * saturate(0.25 - ndl);
    color += float3(0.04, 0.09, 0.15) * rim;
    // Bounce light from the snow below.
    color += float3(0.03, 0.04, 0.05) * smoothstep(0.55, 1.0, in.uv.y) * z;
    // Tiny soft specular.
    float3 H = normalize(L + float3(0, 0, 1));
    color += pow(saturate(dot(n, H)), 70.0) * 0.16;
    // Packed-snow grain, scaled to points.
    float2 g = floor(in.uv * max(in.style.y, 1.0) * 0.9);
    color *= 1 + (hash2(g) - 0.5) * 0.03;
    return premul(min(color, float3(1.0)), in.color.a * coverage);
}

static float4 driftBody(Raster in, float time) {
    float d = in.uv.x;          // points below the crest (negative above it)
    float w = in.uv.y;          // points below the window edge (negative above it)
    float thickness = max(d - w, 0.0);
    float aa = max(fwidth(d), 0.35);
    float top = smoothstep(-0.55 * aa - 0.35, 0.55 * aa + 0.45, d);
    float bottom = 1 - smoothstep(-0.35, 0.65, w);
    float body = top * bottom * smoothstep(0.0, 0.6, thickness);
    if (in.color.b < 0) {
        // Falling chunk: feather its broken ends too.
        float sideAA = max(fwidth(in.style.y), 0.35);
        body *= smoothstep(-0.6 * sideAA, 0.6 * sideAA + 0.3, in.style.y);
    }

    float depthShade = smoothstep(0.0, 18.0, d);
    float occlusion = 1 - smoothstep(0.0, 4.0, -w);
    float3 color = mix(kSnowLit, kSnowDeep, saturate(depthShade * 0.8 + occlusion * 0.45 * saturate(thickness / 5.0)));
    color *= in.color.r;
    // Rim light along the crest.
    float rim = exp(-max(d, 0.0) / 1.2);
    color = mix(color, float3(1.0), rim * 0.9);

    // Sparse glints that twinkle on the crest.
    float sparkle = 0;
    if (in.color.b > 0) {
        float cell = 7.0;
        float id = floor(in.style.y / cell);
        float h = hash1(id);
        if (h > 0.68) {
            float px = (id + 0.25 + 0.5 * hash1(id + 17.3)) * cell;
            float py = 0.9 + 2.4 * hash1(id + 3.1);
            float2 delta = float2(in.style.y - px, d - py);
            float phase = time * (0.9 + 1.8 * hash1(id + 9.7)) + 6.2831 * hash1(id + 5.5);
            float twinkle = pow(max(sin(phase), 0.0), 12.0);
            float core = exp(-dot(delta, delta) / 0.32);
            float cross = exp(-abs(delta.y) * 3.2 - abs(delta.x) * 1.5) + exp(-abs(delta.x) * 3.2 - abs(delta.y) * 1.5);
            sparkle = twinkle * (core + cross * 0.35) * in.color.b * top;
        }
    }
    color = min(color + sparkle * 0.6, float3(1.0));
    float snowAlpha = saturate(body + sparkle * 0.4);

    // Contact shadow on the window just below the bank.
    float contact = in.color.g * 0.26 * smoothstep(-0.3, 0.6, w) * (1 - smoothstep(0.0, 4.5, w))
                  * smoothstep(0.5, 3.0, thickness);
    float alpha = snowAlpha + contact * (1 - snowAlpha);
    float3 rgb = color * snowAlpha + kShadowInk * contact * (1 - snowAlpha);
    float opacity = in.color.a;
    return float4(rgb * opacity, alpha * opacity);
}

static float4 contactShadow(Raster in) {
    float r = length(in.uv);
    float a = exp(-r * r * 2.6) * (1 - smoothstep(0.75, 1.0, r));
    return premul(kShadowInk, in.color.a * a);
}

static float4 coal(Raster in) {
    float r = length(in.uv);
    float coverage = discCoverage(r);
    float z = sqrt(saturate(1 - r * r));
    float3 n = float3(in.uv, z);
    float diffuse = saturate(dot(n, normalize(float3(-0.5, -0.7, 0.6))));
    float3 color = float3(0.055, 0.06, 0.07) + float3(0.07, 0.075, 0.085) * diffuse;
    float2 hp = in.uv - float2(-0.33, -0.38);
    float highlight = exp(-dot(hp, hp) / 0.035);
    color = mix(color, float3(0.92, 0.95, 1.0), highlight * 0.8);
    return premul(color, in.color.a * coverage);
}

static float4 carrot(Raster in) {
    float t = saturate(in.uv.x);
    float v = in.uv.y / max(1 - t, 0.04);
    float fw = max(fwidth(v), 0.02);
    float coverage = 1 - smoothstep(1 - fw * 1.4, 1.0, abs(v));
    float nz = sqrt(saturate(1 - v * v));
    float diffuse = saturate(dot(float3(0, v, nz), normalize(float3(0.15, -0.7, 0.7))));
    float3 color = mix(float3(0.46, 0.15, 0.05), float3(0.95, 0.50, 0.19), diffuse);
    color += pow(saturate(1 - abs(v + 0.45) * 2.2), 3.0) * 0.12;               // soft highlight streak
    color *= 1 - 0.09 * smoothstep(0.55, 1.0, sin(t * 30.0));                 // growth rings
    color *= mix(0.72, 1.0, smoothstep(0.0, 0.18, t));                        // occlusion at the face
    return premul(min(color, float3(1.0)), in.color.a * coverage);
}

static float4 scarf(Raster in) {
    float along = in.uv.x;
    float across = in.uv.y;
    float length = max(in.style.y, 1.0);
    float fwA = max(fwidth(across), 0.02);
    float edge = (1 - smoothstep(1 - fwA * 1.4, 1.0, abs(across)));
    float ends = smoothstep(0.0, 0.8, along) * smoothstep(0.0, 0.8, length - along);
    // Two-tone stripes.
    float stripe = smoothstep(0.68, 0.74, fract(along / 6.5)) * (1 - smoothstep(0.94, 1.0, fract(along / 6.5)));
    float3 base = in.color.rgb;
    float3 cream = float3(0.84, 0.78, 0.70);
    float3 color = mix(base, cream, stripe);
    // Knit: small chevrons along the length, ribbed across.
    float chevron = abs(fract(along / 1.6 + abs(across) * 0.45) - 0.5) * 2;
    color *= 0.86 + 0.14 * smoothstep(0.2, 0.8, chevron);
    // Rounded fabric.
    float nz = sqrt(saturate(1 - across * across));
    color *= 0.72 + 0.28 * saturate(nz * 0.8 + (-across) * 0.35);
    return premul(color, in.color.a * edge * ends);
}

fragment float4 snowFragment(Raster in [[stage_in]], constant float &time [[buffer(0)]]) {
    float style = in.style.x;
    if (style < 0.5) return flake(in);
    if (style < 1.5) return snowball(in);
    if (style < 2.5) return premul(in.color.rgb, in.color.a);
    if (style < 3.5) return crystal(in);
    if (style < 4.5) return driftBody(in, time);
    if (style < 5.5) return contactShadow(in);
    if (style < 6.5) return coal(in);
    if (style < 7.5) return carrot(in);
    return scarf(in);
}
