#include <metal_stdlib>
using namespace metal;

// Styles (style.x), see SnowStyle in SnowMesh.swift:
// 0 flake, 1 snowball, 2 flat, 3 crystal, 4 drift/chunk, 5 contact shadow, 6 coal, 7 carrot, 8 scarf,
// 9 icicle, 10 ice shard, 11 water drop, 12 snowball splat, 13 frost fern stroke, 14 frost haze,
// 15 twig (snowman arm), 16 knitted beanie / pompom, 17 glowing bulb / spark (garlands, salute),
// seasons: 18 sakura petal, 19 autumn leaf, 20 rain streak, 21 splash droplet, 22 firefly, 23 petal bed.
// Output is premultiplied alpha. Fragment buffers: 0 time (float), 1 wallpaper tint (float4, rgb used;
// 1,1,1 = none), 2 FrameUniforms (frost reveal).
//
// Three vertex stages share the fragment stage `snowFragment`:
//   snowVertex     — triangle lists from SnowMesh (drifts, icicles, snowman …), vertex buffer 0, viewport at 1.
//   particleVertex — instanced quads for simulated particles (GPUParticle at buffer 0, viewport at 1).
//   fieldVertex    — instanced, stateless procedural snowfall (FieldUniforms at buffer 0, no per-flake data).
// New particle kinds (seasons): add a case to ParticleKind (SnowField.swift) and map it in `particleStyle`;
// new materials get a style id in SnowStyle (SnowMesh.swift) and a branch in `shade`.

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

// Simulated particle instance (SnowPipeline.swift GPUParticle, 32 bytes).
struct ParticleInstance {
    float2 position;
    float2 axis;      // unit direction of the quad's u axis times stretch (1,0 = upright, round)
    float radius;     // half size of the quad in points
    float opacity;
    float style;      // SnowStyle id
    float param;      // style parameter (depth, rotation …)
};

// One procedural field (SnowPipeline.swift FieldUniforms, 80 bytes). Mirrors SnowField.flake in SnowCore.
struct FieldUniforms {
    float2 viewport;
    float2 pointer;
    float fall;
    float drift;
    float time;
    float fallRate;
    float windSpeed;
    float turbulence;
    float pointerPush;
    float opacity;
    float depthLow;
    float depthHigh;
    float depthBias;
    float sizeScale;
    uint firstIndex;
    uint seed;
    uint kind;
    uint pad;
};

struct FrameUniforms {
    float frostGrown;     // frost level × 1.06: strokes born before this are visible
    float frostStrength;  // haze opacity at the corners
    float2 pad;
};

constant float3 kSnowLit    = float3(0.925, 0.945, 0.975);
constant float3 kSnowDeep   = float3(0.66, 0.74, 0.85);
constant float3 kSnowShadow = float3(0.60, 0.69, 0.82);
constant float3 kShadowInk  = float3(0.02, 0.045, 0.08);

static float4 clipPosition(float2 p, float2 viewport) {
    return float4(p.x / viewport.x * 2 - 1, 1 - p.y / viewport.y * 2, 0, 1);
}

vertex Raster snowVertex(uint id [[vertex_id]],
                         const device SnowVertex *vertices [[buffer(0)]],
                         constant float2 &viewport [[buffer(1)]]) {
    SnowVertex v = vertices[id];
    Raster out;
    out.position = clipPosition(v.position, viewport);
    out.uv = v.uv;
    out.color = v.color;
    out.style = v.style;
    return out;
}

// Corner of a triangle-strip quad: (-1,-1) (1,-1) (-1,1) (1,1).
static float2 stripCorner(uint vid) {
    return float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
}

vertex Raster particleVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                             const device ParticleInstance *particles [[buffer(0)]],
                             constant float2 &viewport [[buffer(1)]]) {
    ParticleInstance p = particles[iid];
    float2 uv = stripCorner(vid);
    float2 axis = p.axis;
    float2 normal = normalize(float2(-axis.y, axis.x));
    float2 position = p.position + (axis * uv.x + normal * uv.y) * p.radius;
    Raster out;
    out.position = clipPosition(position, viewport);
    out.uv = uv;
    out.color = float4(1, 1, 1, p.opacity);
    out.style = float2(p.style, p.param);
    return out;
}

// Integer hash shared with SnowField.hash in SnowCore.
static uint fieldHash(uint x) {
    x ^= x >> 16; x *= 0x7FEB352Du;
    x ^= x >> 15; x *= 0x846CA68Bu;
    x ^= x >> 16;
    return x;
}
static float fieldUnit(uint index, uint slot, uint seed) {
    return float(fieldHash(index * 8u + slot + seed * 0x9E3779B9u) >> 8) * (1.0 / 16777216.0);
}

// Autumn leaf shape by seed: maple or oak. Mirrors SnowMesh.leafAspect.
static bool leafIsMaple(float seed) { return fract(seed * 7.3) < 0.62; }

// Sway of a field kind relative to snow. Mirrors ParticleKind.fieldSway in SnowCore.
static float kindSway(uint kind) {
    return kind == 2u ? 2.4 : (kind == 3u ? 0.06 : (kind == 5u ? 3.0 : 1.0));
}

// Material for an airborne particle kind. 0 snow (flake, or crystal for some mid-sized ones), 1 debris,
// 2 petal, 3 raindrop, 5 leaf (4 firefly is simulated on the CPU and falls back to snow here).
// Returns (style, param) and scales the quad's half size.
static float2 particleStyle(uint kind, float radius, float depth, float pick, float rotation, thread float &halfSize) {
    switch (kind) {
    case 1u:
        halfSize = radius;
        return float2(0, 0);
    case 2u:
        halfSize = min(radius * 2.5, 10.0);
        return float2(18, 0);
    case 3u:
        halfSize = radius;
        return float2(20, depth);
    case 5u:
        halfSize = min(radius * 3.1, 17.0);
        return float2(19, 0);
    default:
        if (radius > 2.4 && radius < 4.2 && pick < 0.45) {
            halfSize = radius * 1.3 * 1.35;
            return float2(3, rotation);
        }
        halfSize = radius * (1 + depth * 0.9) * 1.35;
        return float2(0, depth);
    }
}

// Stateless snowfall: flake `iid` of the field is placed from its hash and the integrated clocks.
vertex Raster fieldVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                          constant FieldUniforms &f [[buffer(0)]]) {
    uint index = f.firstIndex + iid;
    uint seed = f.seed;
    const float P = 512.0, M = 24.0, TP = 2048.0;
    float spanX = f.viewport.x + 2 * M, spanY = f.viewport.y + 2 * M;
    float depth = f.depthLow + (f.depthHigh - f.depthLow) * pow(fieldUnit(index, 0, seed), f.depthBias);
    float radius = 0.5 + 2.3 * pow(depth, 1.3);
    if (depth > 0.92) radius += (depth - 0.92) / 0.08 * 3.0;
    float parallax = 0.55 + 0.7 * depth;
    float speed = (22 + 30 * fieldUnit(index, 1, seed) + radius * 8) * parallax;
    float fallSpeed = max(1.0, rint(speed * P / spanY)) * spanY / P;
    float response = rint((0.4 + 0.8 * depth) * 64) / 64;
    float amplitude = (6 + radius * 4) * (0.6 + 0.8 * fieldUnit(index, 2, seed)) * kindSway(f.kind);
    float step = 6.2831853 / TP;
    float frequency = max(1.0, rint((0.5 + 0.6 * fieldUnit(index, 3, seed)) / step)) * step;
    float phase = fieldUnit(index, 4, seed) * 6.2831853;
    float t = f.time, turbulence = f.turbulence;
    float sway = sin(t * frequency + phase);
    float flutter = sin(t * frequency * 3 + phase * 1.7);
    float x = fieldUnit(index, 5, seed) * spanX + f.drift * response
            + sway * amplitude * (1 + turbulence) + flutter * amplitude * 0.6 * turbulence;
    float y = fieldUnit(index, 6, seed) * spanY + f.fall * fallSpeed + cos(t * frequency * 2 + phase) * amplitude * 0.3 * turbulence;
    x = x - spanX * floor(x / spanX) - M;
    y = y - spanY * floor(y / spanY) - M;
    float u7 = fieldUnit(index, 7, seed);
    float opacity = (0.28 + 0.62 * depth) * (0.75 + 0.25 * u7);
    if (depth > 0.92) opacity *= 0.45;
    // Petals and leaves are solid things: far ones only a little dimmer, near ones half out of focus.
    if (f.kind == 2u || f.kind == 5u) opacity = (0.55 + 0.45 * depth) * (0.85 + 0.15 * u7) * (depth > 0.92 ? 0.7 : 1.0);

    // The mitten parts the snow around the cursor; nearer flakes give way more.
    float2 position = float2(x, y);
    if (f.pointerPush > 0) {
        float2 d = position - f.pointer;
        float dist = length(d);
        float R = 70 + 40 * depth;
        if (dist < R && dist > 0.001) {
            float k = 1 - dist / R;
            position += d / dist * k * k * R * 0.55 * f.pointerPush * (0.4 + 0.6 * depth);
        }
    }

    // Fast near flakes (blizzard gusts) stretch along their motion: a hint of motion blur.
    float2 velocity = float2(f.windSpeed * response + cos(t * frequency + phase) * frequency * amplitude * (1 + turbulence),
                             f.fallRate * fallSpeed);
    float v = length(velocity);
    float stretch = 1 + clamp(v * 0.0035 - 0.25, 0.0, 1.4) * depth;
    float2 axis = v > 0.001 ? velocity / v : float2(0, 1);
    // uv.x runs along the motion: swap so the stretched axis is the travel direction.
    float2 along = axis * stretch, across = float2(-axis.y, axis.x);

    float halfSize;
    float2 style = particleStyle(f.kind, radius * f.sizeScale, depth, fract(u7 * 7.0), phase + t * (0.2 + u7 * 0.5), halfSize);
    float2 uAxis = across * halfSize, vAxis = along * halfSize;
    if (style.x > 2.5 && style.x < 3.5) { uAxis = float2(halfSize, 0); vAxis = float2(0, halfSize); }
    if (f.kind == 2u || f.kind == 5u) {
        // Petals and leaves spin slowly and tumble: the box narrows across as they turn edge-on and shows
        // the back past 90°. Rates are quantised to the clock period like the sway.
        bool leaf = f.kind == 5u;
        float k1 = fract(u7 * 31.7), k2 = fract(u7 * 57.3), pick = fract(u7 * 13.7);
        float spin = rint((leaf ? 0.2 + 0.7 * k1 : 0.3 + 1.1 * k1) / step) * step * (k2 < 0.5 ? -1.0 : 1.0);
        float flipRate = rint((leaf ? 0.7 + 1.4 * k2 : 1.2 + 2.6 * k2) / step) * step;
        float angle = phase * 3.0 + t * spin + sway * (leaf ? 0.6 : 0.35);
        float c = cos(t * flipRate + phase * 2.0);
        float aspect = leaf ? (leafIsMaple(pick) ? 0.92 : 0.56) : 0.62;
        float2 dir = float2(cos(angle), sin(angle));
        uAxis = dir * halfSize;
        vAxis = float2(-dir.y, dir.x) * halfSize * aspect * max(0.13, abs(c));
        style.y = pick + (c < 0 ? 2.0 : 0.0);
    } else if (f.kind == 3u) {
        // Rain: a thin streak along the motion, longer for near, fast drops.
        uAxis = across * (0.45 + 0.55 * depth);
        vAxis = axis * (3.0 + v * 0.03 * (0.5 + 0.5 * depth));
    }
    float2 uv = stripCorner(vid);
    float2 p = position + uAxis * uv.x + vAxis * uv.y;
    Raster out;
    out.position = clipPosition(p, f.viewport);
    out.uv = uv;
    out.color = float4(1, 1, 1, opacity * f.opacity);
    out.style = style;
    return out;
}

static float hash1(float n) { return fract(sin(n * 12.9898 + 4.1414) * 43758.5453); }
static float hash2(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

static float4 premul(float3 c, float a) { return float4(c * a, a); }

// Integer lattice hash: stable at large pixel coordinates, unlike the sin() hash.
static float latticeHash(float2 p) {
    uint2 q = uint2(int2(p) + int2(65536));
    uint h = (q.x * 1597334677u) ^ (q.y * 3812015801u);
    h = (h ^ (h >> 15)) * 2246822519u;
    return float(h >> 8) * (1.0 / 16777216.0);
}

static float valueNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3 - 2 * f);
    float a = latticeHash(i), b = latticeHash(i + float2(1, 0)), c = latticeHash(i + float2(0, 1)), d = latticeHash(i + float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// "Over" for premultiplied colours.
static float4 over(float4 top, float4 bottom) { return top + bottom * (1 - top.a); }

// Faint cool rim so white snow reads on white wallpapers without greying it on dark ones.
constant float3 kRimInk = float3(0.40, 0.47, 0.56);

// Antialiased coverage of a unit disc in uv space.
static float discCoverage(float r) {
    float aa = max(fwidth(r), 0.01);
    return 1 - smoothstep(1 - aa * 1.3, 1.0, r);
}

static float4 flake(Raster in) {
    // The quad is 1.35× the flake (SnowMesh.flakeHalo); r < 1 is the flake itself.
    float r = length(in.uv) * 1.35;
    float depth = in.style.y;
    float sharp = 1 - smoothstep(0.45, 1.0, r);
    float soft = exp(-r * r * 2.4) * (1 - smoothstep(0.82, 1.0, r)) * 1.15;
    float profile = mix(sharp, soft, depth);
    float3 color = mix(float3(0.80, 0.87, 0.97), float3(1.0), smoothstep(0.15, 0.85, profile));
    float4 snow = premul(color, in.color.a * profile);
    // Thin cool rim, only on nearer flakes, offset a hair downwards like a contact shade.
    float2 q = in.uv * 1.35 - float2(0.0, 0.12);
    float ring = exp(-pow((length(q) - 0.92) / 0.2, 2.0)) * (1 - smoothstep(1.3, 1.35, r));
    float rimAlpha = ring * 0.2 * smoothstep(0.15, 0.7, depth) * in.color.a;
    return over(snow, premul(kRimInk, rimAlpha));
}

static float4 crystal(Raster in) {
    float r = length(in.uv) * 1.35;
    float angle = atan2(in.uv.y, in.uv.x) + in.style.y;
    float arms = pow(abs(cos(angle * 3)), 18.0) * (1 - smoothstep(0.18, 0.92, r));
    float core = 1 - smoothstep(0.08, 0.3, r);
    float glow = exp(-r * r * 4.0) * 0.6;
    float shape = max(max(core, arms * 0.75), glow);
    float3 color = mix(float3(0.82, 0.89, 0.98), float3(1.0), saturate(core + glow));
    float4 snow = premul(color, in.color.a * shape * 0.9);
    float shade = exp(-pow((r - 0.55) / 0.35, 2.0)) * (1 - smoothstep(1.2, 1.35, r)) * 0.13 * in.color.a;
    return over(snow, premul(kRimInk, shade));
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
    // Pressed snow (finger groove walls) is denser: a touch cooler, with a crisp, narrow crest line.
    float pressed = in.color.b >= 0 ? saturate(1 - in.color.b) : 0;
    color = mix(color, color * float3(0.93, 0.96, 1.0), pressed * 0.7);
    // Rim light along the crest.
    float rim = exp(-max(d, 0.0) / mix(1.2, 0.6, pressed));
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

static float4 icicle(Raster in, float time) {
    float across = in.uv.x, along = in.uv.y;
    float L = max(in.color.x, 0.5), hw0 = max(in.color.y, 0.6), seed = in.color.z;
    // drip < 0 marks a broken, falling icicle: clean snapped root, no bead.
    float broken = in.color.w < 0 ? 1.0 : 0.0;
    float drip = max(in.color.w, 0.0);
    float opacity = in.style.y;
    float t = saturate(along / L);
    // Tapering profile with irregular freeze ripples and a flared, snow-fused root.
    float ripple = 1 + 0.13 * sin(along * 0.85 + seed * 40.0) + 0.07 * sin(along * 2.3 + seed * 13.0);
    float hw = hw0 * pow(1 - t, 0.8) * ripple + (1 - broken) * hw0 * 0.45 * exp(-max(along, 0.0) / 1.6);
    float aa = max(fwidth(across), 0.25);
    float body = (1 - smoothstep(hw - aa, hw + aa, abs(across))) * step(-1.0, along) * (1 - smoothstep(L - 0.4, L + 0.2, along));
    body *= smoothstep(-1.0, 0.2, along);
    float n = clamp(across / max(hw, 0.35), -1.0, 1.0);
    // Ice reads by refraction at its edges: a thin cool outline, a clear body with a deeper core band,
    // a bright specular streak on the lit (left) side and a glint that slides down now and then.
    float outline = smoothstep(0.62, 0.95, abs(n));
    float core = exp(-pow((n + 0.1) / 0.3, 2.0));
    float spec = exp(-pow((n + 0.48) / 0.14, 2.0)) * (0.7 + 0.3 * sin(along * 0.45 + seed * 9.0));
    float backRim = exp(-pow((n - 0.78) / 0.1, 2.0));
    float glintPos = fract(time * 0.11 + seed) * (L + 12.0) - 6.0;
    float glint = exp(-pow((along - glintPos) / 1.8, 2.0)) * exp(-pow((n + 0.45) / 0.3, 2.0));
    float rings = 1 + 0.07 * sin(along * 1.7 + seed * 20.0);
    float3 clear = float3(0.80, 0.90, 1.0) * rings;
    float3 deep = float3(0.36, 0.52, 0.72);
    float3 edgeInk = float3(0.52, 0.66, 0.84);
    float3 color = mix(clear, deep, core * 0.45);
    color = mix(color, edgeInk, outline * 0.8);
    color = mix(color, float3(1.0), saturate(spec * 0.95 + backRim * 0.55 + glint));
    float frostRoot = (1 - smoothstep(0.5, 3.5, along)) * (1 - broken);
    color = mix(color, float3(0.94, 0.96, 1.0), frostRoot * 0.8);
    float alpha = body * (0.2 + 0.5 * outline + 0.25 * core + 0.65 * spec + 0.35 * backRim + 0.5 * glint + 0.5 * frostRoot);
    // Water bead at the tip: clear sphere with a dark refraction rim and a sharp highlight.
    float dr = 0.55 + drip * 1.35;
    float2 dp = float2(across, along - (L + dr * 0.55));
    float dl = length(dp) / dr;
    float daa = max(fwidth(dl), 0.04);
    float bead = (1 - smoothstep(1 - daa, 1 + daa, dl)) * step(0.02, drip);
    float2 hp = dp / dr - float2(-0.35, -0.35);
    float beadSpec = exp(-dot(hp, hp) / 0.06);
    float3 beadColor = mix(float3(0.55, 0.68, 0.84), float3(1.0), saturate(beadSpec + 0.25));
    float3 beadBody = mix(float3(0.78, 0.88, 0.98), float3(0.36, 0.5, 0.68), smoothstep(0.5, 1.0, dl));
    beadColor = mix(beadBody, float3(1.0), beadSpec);
    float beadAlpha = bead * (0.42 + 0.4 * smoothstep(0.55, 1.0, dl) + 0.6 * beadSpec);
    float4 ice = premul(min(color, float3(1.0)), saturate(alpha));
    return over(premul(beadColor, beadAlpha), ice) * opacity;
}

static float4 shard(Raster in, float time) {
    float seed = in.style.y;
    float2 uv = in.uv * 2.4;
    // Thin splinter, about three times longer than wide.
    float d = abs(uv.x) * 0.9 + abs(uv.y) * 2.4;
    float aa = max(fwidth(d), 0.05);
    float shape = 1 - smoothstep(1 - aa, 1 + aa, d);
    float facet = uv.x + uv.y * 0.4 > 0 ? 1.0 : 0.55;
    float twinkle = pow(max(sin(time * 13.0 + seed * 41.0), 0.0), 10.0);
    float r = length(in.uv);
    float star = (exp(-abs(in.uv.x) * 14.0 - abs(in.uv.y) * 2.2) + exp(-abs(in.uv.y) * 14.0 - abs(in.uv.x) * 2.2))
               * twinkle * (1 - smoothstep(0.7, 1.0, r));
    float3 color = mix(float3(0.70, 0.84, 1.0), float3(1.0), facet * 0.7 + twinkle * 0.3);
    float alpha = shape * (0.22 + 0.4 * facet + 0.4 * twinkle) + star * 0.9;
    return premul(color, saturate(alpha) * in.color.a);
}

static float4 waterDrop(Raster in) {
    float u = in.uv.x, v = in.uv.y;           // in drop radii; v < 0 towards the tail
    float tail = max(in.color.x, 0.0);
    float head = length(float2(u, v));
    float k = saturate(-v / max(tail, 0.01));
    float halfWidth = 0.8 * pow(1 - k, 1.4);
    float streak = (v < 0 && v > -tail) ? abs(u) / max(halfWidth, 0.001) : 2.0;
    float shapeD = min(head, streak);
    float aa = max(fwidth(shapeD), 0.05);
    float shape = 1 - smoothstep(1 - aa, 1 + aa, shapeD);
    // Clear water: dark refracted rim, light core, crisp highlight on the head.
    float rim = smoothstep(0.45, 1.0, shapeD);
    float2 hp = float2(u, v) - float2(-0.32, -0.38);
    float spec = exp(-dot(hp, hp) / 0.05) * step(-0.2, v);
    // Light caustic on the lower side of the head, opposite the highlight.
    float2 cp = float2(u, v) - float2(0.25, 0.45);
    float caustic = exp(-dot(cp, cp) / 0.08) * step(0.0, v);
    float3 color = mix(float3(0.82, 0.90, 0.98), float3(0.24, 0.34, 0.47), rim * 0.6);
    color = mix(color, float3(1.0), saturate(spec + caustic * 0.6));
    float alpha = shape * (0.3 + 0.45 * rim + 0.8 * spec + 0.35 * caustic) * mix(1.0, 0.5, k);
    return premul(color, saturate(alpha) * in.color.a);
}

static float4 splat(Raster in) {
    float seed = in.color.x, smear = in.color.y, angle = in.color.z;
    float2 p = in.uv;
    float r = length(p);
    float a = atan2(p.y, p.x) + angle;
    // Pancake of packed snow: ragged lobed outline, a raised crown near the rim, a few thrown
    // splash tongues and flung clumps.
    float edge = 0.72 + 0.09 * sin(a * 5.0 + seed * 21.0) + 0.06 * sin(a * 8.0 + seed * 7.0)
               + 0.035 * sin(a * 15.0 + seed * 3.0) + 0.025 * sin(a * 23.0 + seed * 11.0);
    float sectors = 9.0;
    float sector = floor((a + 3.1416) / 6.2832 * sectors);
    float tongueOn = step(0.6, hash1(sector + seed * 31.0));
    float sectorCenter = (sector + 0.5 + (hash1(sector * 3.7 + seed) - 0.5) * 0.5) / sectors * 6.2832 - 3.1416;
    float tongueLength = 0.95 + 0.3 * hash1(sector * 1.9 + seed * 2.0);
    float along = saturate((r - edge * 0.8) / max(tongueLength - edge * 0.8, 0.05));
    float tongueWidth = mix(0.16, 0.03, along);
    float lateral = abs(sin(a - sectorCenter)) * r;
    float aa = max(fwidth(r), 0.012);
    // Short, blunt splash tongues: the snow squeezed out sideways on impact.
    float tongue = tongueOn * (1 - smoothstep(tongueWidth * 1.8 - aa, tongueWidth * 1.8 + aa, lateral))
                 * (1 - smoothstep(edge + 0.12, edge + 0.18, r));
    float blob = 1 - smoothstep(edge - aa, edge + aa, r);
    float clumps = 0;
    for (int i = 0; i < 7; i++) {
        float fi = float(i);
        float da = hash1(fi * 7.1 + seed * 13.0) * 6.2832;
        float dd = 0.98 + hash1(fi * 3.3 + seed * 5.0) * 0.45;
        float rr = 0.045 + hash1(fi * 9.7 + seed) * 0.07;
        float dl = length(p - float2(cos(da), sin(da)) * dd);
        clumps = max(clumps, 1 - smoothstep(rr - aa, rr + aa, dl));
    }
    float body = max(max(blob, tongue), clumps);
    // Wet smear left above while it slides.
    float smearShape = 0;
    if (smear > 0.01 && p.y < 0) {
        float k = saturate(-p.y / max(smear, 0.01));
        float w = 0.48 * (1 - k * 0.55);
        smearShape = (1 - smoothstep(w - 0.06, w + 0.06, abs(p.x + 0.05 * sin(p.y * 5.0 + seed * 10.0)))) * (1 - k);
    }
    // Height field: thin centre where the ball flattened, a raised crown, thin tongues.
    float rel = r / max(edge, 0.2);
    float crown = exp(-pow((rel - 0.78) / 0.16, 2.0));
    float h = 0.55 + 0.45 * crown - 0.25 * smoothstep(0.9, 1.0, rel);
    // Light from the upper left: lit inner slope of the crown on the far side, shaded on the near side.
    float2 dir = r > 0.001 ? p / r : float2(0);
    float slope = dot(dir, normalize(float2(-0.6, -0.8))) * (rel < 0.78 ? -1.0 : 1.0) * crown;
    float3 color = mix(float3(0.78, 0.84, 0.92), float3(0.985, 0.99, 1.0), saturate(0.55 + 0.35 * h + 0.35 * slope));
    float grain = valueNoise(p * 9.0 + seed * 40.0) * 0.6 + hash2(floor(p * 26.0 + seed * 50.0)) * 0.4;
    color *= 0.95 + grain * 0.07;
    float alpha = body * mix(0.78, 1.0, saturate(h)) ;
    alpha *= max(blob, 0.85);
    float4 snow = premul(min(color, float3(1.0)), alpha);
    float4 wet = premul(float3(0.82, 0.88, 0.95), smearShape * 0.24);
    // Soft cool shade off the lower right edge so it reads on light windows.
    float2 sp = p - float2(0.05, 0.08);
    float shade = (1 - smoothstep(edge - 0.04, edge + 0.14, length(sp))) * 0.2;
    float4 result = over(snow, over(wet, premul(kRimInk, shade * (1 - body))));
    return result * in.color.a;
}

static float4 frostStroke(Raster in, float4 fragPos, float time, constant FrameUniforms &frame) {
    // color.y = birth: strokes appear as the frost grows past it.
    float visible = smoothstep(in.color.y, in.color.y + 0.06, frame.frostGrown);
    float hw = max(in.color.x, 0.2);
    float d = abs(in.uv.y);
    float aa = max(fwidth(in.uv.y), 0.3);
    float line = 1 - smoothstep(hw - aa * 0.5, hw + aa, d);
    float core = exp(-d * d / max(hw * hw * 0.3, 0.05));
    float2 cell = floor(fragPos.xy / 3.0);
    float h = hash2(cell);
    float glitter = step(0.93, h) * pow(max(sin(time * (1.5 + h * 3.0) + h * 40.0), 0.0), 8.0);
    float3 color = mix(float3(0.80, 0.89, 1.0), float3(1.0), saturate(core * 0.6 + glitter));
    return premul(color, saturate(line * (0.55 + 0.45 * core) + glitter * line * 0.8) * in.color.a * visible);
}

static float4 frostHaze(Raster in, float4 fragPos, constant FrameUniforms &frame) {
    // uv.x = normalised distance from the corner; color.a = opacity × cursor clearance.
    float n = in.uv.x;
    float g = frame.frostGrown;
    float reveal = frame.frostStrength * (1 - smoothstep(0.05, 1.0, n)) * (1 - smoothstep(g - 0.18, g, n));
    float2 p = fragPos.xy / 40.0;
    float grain = valueNoise(p) * 0.6 + valueNoise(p * 2.3 + 13.0) * 0.4;
    float crystals = smoothstep(0.5, 0.95, valueNoise(fragPos.xy / 11.0 + 7.0) * 0.6 + valueNoise(fragPos.xy / 4.3) * 0.4);
    float3 color = mix(float3(0.82, 0.90, 1.0), float3(0.97, 0.99, 1.0), crystals);
    return premul(color, in.color.a * reveal * (0.6 + 0.5 * grain + 0.25 * crystals));
}

static float4 twig(Raster in) {
    float across = in.uv.y, along = in.uv.x, seed = in.style.y;
    float aa = max(fwidth(across), 0.04);
    float coverage = 1 - smoothstep(1 - aa, 1 + aa * 0.5, abs(across));
    // Round stick lit from the upper left, rough bark streaks and a knot here and there.
    float nz = sqrt(saturate(1 - across * across));
    float light = saturate(0.5 + 0.5 * (nz * 0.55 - across * 0.45));
    float3 color = in.color.rgb * (0.5 + 0.75 * light);
    float bark = valueNoise(float2(along * 0.7 + seed * 31.0, across * 1.6 + seed * 7.0));
    color *= 0.82 + 0.3 * bark;
    float knot = smoothstep(0.86, 0.95, valueNoise(float2(along * 0.35 + seed * 13.0, 3.0)));
    color *= 1 - knot * 0.35 * nz;
    color += exp(-pow((across + 0.42) / 0.16, 2.0)) * 0.07;
    return premul(color, in.color.a * coverage);
}

static float4 beanie(Raster in) {
    float2 p = in.uv;
    float3 L = normalize(float3(-0.55, -0.75, 0.62));
    if (in.style.y > 0.5) {
        // Pompom: fluffy edge, soft volume, fibre grain.
        float r = length(p);
        float a = atan2(p.y, p.x);
        float fluff = 0.86 + 0.05 * sin(a * 9.0 + 0.7) + 0.04 * sin(a * 17.0 + 1.3) + 0.03 * sin(a * 29.0);
        float aa = max(fwidth(r), 0.02);
        float coverage = 1 - smoothstep(fluff - aa * 1.5, fluff + aa, r);
        float z = sqrt(saturate(1 - r * r));
        float diffuse = saturate(dot(float3(p, z), L) * 0.55 + 0.5);
        float3 color = in.color.rgb * diffuse;
        color *= 0.9 + 0.12 * valueNoise(p * 9.0 + 5.0);
        return premul(color, in.color.a * coverage);
    }
    // Dome over a folded, ribbed cuff. Rim at v = 1, top at v = −1.
    float aa = max(fwidth(p.x), 0.015) * 1.2;
    float2 dq = float2(p.x / 0.97, (p.y - 0.38) / 1.38);
    float dDome = p.y > 0.38 ? 1e3 : (length(dq) - 1.0) * 0.97;
    float2 q = float2(abs(p.x) - 0.92, abs(p.y - 0.64) - 0.26);
    float dBand = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - 0.08;
    float d = min(dDome, dBand);
    float coverage = 1 - smoothstep(-aa, aa, d);
    float cuff = smoothstep(0.31, 0.36, p.y);
    float3 n = cuff > 0.5 ? normalize(float3(p.x * 0.8, 0.15, sqrt(saturate(1 - p.x * p.x * 0.64))))
                          : normalize(float3(dq.x, dq.y, sqrt(saturate(1 - dot(dq, dq)))));
    float diffuse = saturate(dot(n, L) * 0.6 + 0.45);
    float3 color = in.color.rgb * mix(1.0, 0.86, cuff) * (0.55 + 0.6 * diffuse);
    // Knit: stacked V stitches on the dome, vertical ribs on the cuff.
    float column = p.x * 6.0;
    float vstitch = abs(fract(p.y * 7.0 + abs(fract(column) - 0.5) * 1.2) - 0.5) * 2.0;
    float rib = abs(fract(p.x * 7.5) - 0.5) * 2.0;
    color *= mix(0.88 + 0.12 * smoothstep(0.15, 0.85, vstitch), 0.8 + 0.2 * smoothstep(0.1, 0.7, rib), cuff);
    // The fold of the cuff casts a thin shadow on the dome.
    color *= 1 - 0.3 * exp(-pow((p.y - 0.28) / 0.05, 2.0)) * (1 - cuff);
    // Soft sheen of wool on the lit side.
    color += pow(saturate(dot(n, normalize(L + float3(0, 0, 1)))), 12.0) * 0.06;
    return premul(color, in.color.a * coverage);
}

// Glowing light: a small hot core with a soft halo. uv = −1…1 over the halo quad, color.rgb = light colour,
// color.a = brightness, style.y = core size as a fraction of the halo (e.g. 0.25).
// Output has more colour than coverage, so over premultiplied blending it adds light like a real bulb.
static float4 glowBulb(Raster in) {
    float r = length(in.uv);
    if (r >= 1.0) return float4(0);
    float core = max(in.style.y, 0.05);
    float edge = max(fwidth(r), 0.01);
    float body = 1 - smoothstep(core - edge, core + edge, r);
    float halo = exp(-pow(r / max(core * 2.2, 0.1), 2.0)) * (1 - smoothstep(0.7, 1.0, r));
    float level = saturate(in.color.a);
    float3 hot = mix(in.color.rgb, float3(1.0), 0.55 * body);
    float3 light = hot * (body * 1.1 + halo * 0.85) * level;
    float alpha = (body * 0.85 + halo * 0.08) * level;
    return float4(light, alpha);
}

// ---------------------------------------------------------------------------------------------------------
// Seasons: 18 sakura petal, 19 autumn leaf, 20 rain streak, 21 splash droplet, 22 firefly, 23 petal bed.
// Seasonal sprites keep their own colours (no wallpaper tint). Petals and leaves are drawn in a box:
// uv = −1…1, u along the length, v across; the box narrows across while they tumble edge-on.

static float3 petalColor(float seed) {
    float k = fract(seed * 5.31);
    return k < 0.4 ? float3(1.0, 0.80, 0.86) : (k < 0.75 ? float3(0.99, 0.70, 0.80) : float3(1.0, 0.90, 0.93));
}

// Sakura petal: rounded blade narrowing into a short claw at u = −1, a small V notch at the tip (u = 1),
// fine veins fanning from the claw, translucent body with a deeper rim.
static float4 sakura(float2 uv, float seed, float back, float alpha, bool detail = true) {
    float u = uv.x, v = uv.y;
    float narrow = mix(0.3, 1.0, smoothstep(-0.95, 0.15, u));
    float2 q = float2((u - 0.1) / 0.9, v / narrow);
    float d = length(q);
    float aa = max(fwidth(d), 0.02);
    float body = 1 - smoothstep(1 - aa, 1 + aa, d);
    float notch = (u - 0.8) - abs(v) * 1.2;
    float naa = max(fwidth(notch), 0.02);
    body *= 1 - smoothstep(-naa, naa, notch);
    if (body <= 0.001) return float4(0);
    float3 base = petalColor(seed);
    float3 deep = base * float3(0.93, 0.64, 0.77);
    float3 color = mix(deep, base, smoothstep(-0.95, 0.05, u));
    color = mix(color, float3(1.0, 0.975, 0.98), smoothstep(0.3, 1.0, u) * 0.5);
    if (detail) {
        float fan = atan2(v * narrow, u + 0.98);
        float vein = pow(abs(cos(fan * 11.0 + seed * 6.0)), 26.0) * smoothstep(-0.75, -0.1, u) * (1 - smoothstep(0.5, 0.95, u));
        color *= 1 - 0.1 * vein;
    }
    float rim = smoothstep(0.7, 1.0, d);
    color = mix(color, base * float3(0.88, 0.6, 0.72), rim * 0.4);
    float sheen = exp(-pow((v + 0.35) / 0.3, 2.0)) * smoothstep(-0.6, 0.4, u) * (1 - back);
    color += sheen * 0.08;
    color = mix(color, float3(0.98, 0.9, 0.93), back * 0.3);
    return premul(min(color, float3(1.0)), body * (0.8 + 0.18 * rim) * alpha);
}

static float3 leafColor(float seed) {
    float k = fract(seed * 3.71);
    if (k < 0.3) return float3(0.93, 0.45, 0.14);
    if (k < 0.55) return float3(0.85, 0.22, 0.12);
    if (k < 0.8) return float3(0.95, 0.70, 0.20);
    return float3(0.62, 0.30, 0.12);
}

// Maple (five toothed, pointed lobes) or oak (rounded lobes with deep sinuses), stem at u = −1.
static float4 autumnLeaf(float2 uv, float seed, float back, float alpha) {
    float u = uv.x, v = uv.y;
    float d, vein, stem;
    if (leafIsMaple(seed)) {
        float2 q = float2(u + 0.25, v);
        float r = length(q);
        float th = atan2(q.y, q.x);
        float c5 = abs(cos(th * 2.5));
        float reach = mix(0.62, 1.12, smoothstep(-0.9, 1.0, cos(th)));
        // Broad lobes with sharp sinuses, pointed tips and small teeth.
        float R = 0.46 + (reach - 0.46) * pow(c5, 1.1) * 0.88 + (reach - 0.46) * 0.22 * pow(c5, 14.0);
        R *= 1 + 0.06 * pow(abs(sin(th * 21.0 + seed * 3.0)), 4.0) * smoothstep(0.2, 0.7, c5);
        d = (r - R) * 0.8;
        float nearest = rint(th / 1.2566) * 1.2566;
        float dv = abs(sin(th - nearest)) * r;
        vein = exp(-pow(dv / (0.03 * (1.2 - r)), 2.0)) * (1 - smoothstep(R * 0.7, R, r));
        stem = (u < -0.2 && u > -1.0) ? 1 - smoothstep(0.022, 0.05, abs(v + (u + 0.2) * 0.06)) : 0.0;
    } else {
        float s = saturate((u + 0.8) / 1.78);
        float envelope = sin(3.14159 * pow(s, 0.85));
        float lobes = 0.6 + 0.4 * pow(abs(sin(s * 3.14159 * 3.5 + 0.35)), 0.6);
        float w = 0.98 * envelope * lobes;
        d = (u < -0.8 || u > 0.98) ? 0.3 : (abs(v) - w) * 0.6;
        float rib = exp(-pow(v / 0.04, 2.0)) * step(-0.8, u);
        float lateral = abs(fract(s * 3.5 - abs(v) * 0.85 + 0.15) - 0.5);
        float side = exp(-pow(lateral / 0.045, 2.0)) * step(abs(v), w * 0.85) * step(0.06, abs(v));
        vein = max(rib, side * 0.7);
        stem = (u < -0.7) ? 1 - smoothstep(0.03, 0.06, abs(v)) : 0.0;
    }
    float aa = max(fwidth(d), 0.012);
    float blade = 1 - smoothstep(-aa, aa, d);
    float cover = max(blade, stem);
    if (cover <= 0.001) return float4(0);
    float3 base = leafColor(seed);
    float3 second = leafColor(seed + 0.37);
    float n = valueNoise(uv * 3.0 + seed * 41.0);
    float3 color = mix(base, second, smoothstep(0.5, 0.9, n) * 0.45);
    // Warm, lighter heart; edges dried darker and redder; a few brown spots.
    float edge = smoothstep(-0.3, 0.0, d);
    color = mix(color * float3(1.1, 1.06, 0.9), color * float3(0.72, 0.52, 0.42), edge);
    float spots = smoothstep(0.76, 0.86, valueNoise(uv * 6.5 + seed * 13.0));
    color = mix(color, float3(0.34, 0.19, 0.09), spots * 0.45);
    color = back > 0.5 ? color * (1 - 0.18 * vein) : mix(color, min(color * 1.3 + 0.07, float3(1.0)), vein * 0.6);
    color *= 0.88 + 0.2 * saturate(0.5 - v * 0.3 + u * 0.12);
    color = mix(color, color * 0.5, smoothstep(-aa * 3.0, 0.0, d) * blade * 0.55);
    color = mix(color, dot(color, float3(0.333)) * float3(1.05, 0.95, 0.8), back * 0.35) * mix(1.0, 0.86, back);
    color = mix(color, float3(0.40, 0.25, 0.12), stem * (1 - blade));
    return premul(saturate(color), cover * 0.97 * alpha);
}

// Rain streak: a thin silvery line, bright core towards the head, fading tail.
static float4 rainStreak(Raster in) {
    float across = abs(in.uv.x), along = in.uv.y;
    float aa = max(fwidth(in.uv.x), 0.05);
    float line = 1 - smoothstep(0.6 - aa, 0.6 + aa, across);
    float body = smoothstep(-1.0, 0.25, along) * (1 - smoothstep(0.8, 1.0, along));
    float core = exp(-across * across * 7.0);
    float3 color = mix(float3(0.56, 0.64, 0.75), float3(0.94, 0.97, 1.0), core * smoothstep(-0.3, 0.9, along));
    return premul(color, line * body * (0.45 + 0.55 * core) * in.color.a);
}

static float4 splashDrop(Raster in) {
    float r = length(in.uv);
    float cover = discCoverage(r);
    float rim = smoothstep(0.35, 1.0, r);
    float2 hp = in.uv - float2(-0.3, -0.35);
    float spec = exp(-dot(hp, hp) / 0.08);
    float3 color = mix(float3(0.84, 0.91, 0.99), float3(0.32, 0.42, 0.55), rim * 0.5);
    color = mix(color, float3(1.0), spec);
    return premul(color, cover * (0.5 + 0.3 * rim + 0.4 * spec) * in.color.a);
}

// Firefly: hot pinpoint, warm inner glow and a wide faint halo; adds light like the garland bulbs.
static float4 firefly(Raster in) {
    float r = length(in.uv);
    if (r >= 1.0) return float4(0);
    float3 col = fract(in.style.y * 3.1) < 0.5 ? float3(0.85, 1.0, 0.45) : float3(1.0, 0.9, 0.4);
    float level = saturate(in.color.a);
    float core = exp(-pow(r / 0.08, 2.0));
    float inner = exp(-pow(r / 0.24, 2.0));
    float halo = exp(-pow(r / 0.6, 2.0)) * (1 - smoothstep(0.75, 1.0, r));
    float3 light = (mix(col, float3(1.0), 0.65) * core * 1.4 + col * inner * 0.75 + col * halo * 0.45) * level;
    float alpha = (core * 0.95 + inner * 0.2 + halo * 0.05) * level;
    return float4(light, alpha);
}

// Fallen petals on a window top: overlapping petals lying in the thin layer (uv as for drifts:
// x = points below the crest, y = points below the edge; style.y = position along the edge).
static float4 petalBed(Raster in) {
    float d = in.uv.x, w = in.uv.y;
    float x = in.style.y;
    float thickness = max(d - w, 0.0);
    float4 acc = float4(0);
    const float cell = 4.2;
    float id0 = floor(x / cell);
    // A petal (half length < cell) never reaches past the neighbouring cells.
    for (int k = -1; k <= 1; k++) {
        float id = id0 + float(k);
        for (int j = 0; j < 3; j++) {
            float fj = float(j);
            float h = hash1(id * 3.17 + fj * 19.3);
            float h2 = hash1(id * 7.31 + fj * 5.7 + 2.0);
            float h3 = hash1(id * 1.93 + fj * 11.1 + 7.0);
            float t0 = 0.15 + h3 * 0.6 + fj * 0.75;
            float present = smoothstep(t0, t0 + 0.45, thickness);
            if (present <= 0.0) continue;
            float L = 2.5 + 1.4 * h3;
            float cx = (id + h) * cell;
            float cy = -thickness * (0.3 + 0.6 * h2) - 0.3;
            float angle = (h2 - 0.5) * 1.1 + (h > 0.5 ? 3.14159 : 0.0);
            float2 rel = float2(x - cx, w - cy);
            float ca = cos(angle), sa = sin(angle);
            float2 local = float2(ca * rel.x + sa * rel.y, -sa * rel.x + ca * rel.y);
            float2 box = local / float2(L, L * 0.62 * (0.55 + 0.45 * h2));
            if (max(abs(box.x), abs(box.y)) > 1.05) continue;
            // Petals a few points long: veins would be sub-pixel, so they are skipped here.
            float4 c = sakura(box, h + h2 * 0.5, step(0.62, h3), present, false);
            // Petals underneath sit in the shade of the ones above.
            c.rgb *= 0.86 + 0.14 * fj / 2.0;
            acc = over(c, acc);
        }
    }
    acc *= 1 - smoothstep(0.3, 1.0, w);
    float contact = in.color.g * 0.16 * smoothstep(-0.3, 0.6, w) * (1 - smoothstep(0.0, 3.5, w)) * smoothstep(0.3, 2.0, thickness);
    acc = over(acc, premul(kShadowInk, contact));
    return acc * in.color.a;
}

static float4 seasonal(Raster in) {
    float style = in.style.x;
    float back = in.style.y >= 1.5 ? 1.0 : 0.0;
    float seed = in.style.y - back * 2.0;
    // Veins only where the petal covers enough pixels to show them.
    if (style < 18.5) return sakura(in.uv, seed, back, in.color.a, fwidth(in.uv.x) < 0.12);
    if (style < 19.5) return autumnLeaf(in.uv, seed, back, in.color.a);
    if (style < 20.5) return rainStreak(in);
    if (style < 21.5) return splashDrop(in);
    if (style < 22.5) return firefly(in);
    return petalBed(in);
}

// Wallpaper tint: shadows and mid-tones pick up the colour of the desktop, highlights stay white.
static float4 applyTint(float4 c, float3 tint) {
    if (c.a <= 0.0001) return c;
    float3 rgb = c.rgb / c.a;
    float luma = dot(rgb, float3(0.299, 0.587, 0.114));
    float weight = (1 - smoothstep(0.6, 1.0, luma) * 0.8) * 0.75;
    rgb *= mix(float3(1.0), tint, weight);
    return float4(saturate(rgb) * c.a, c.a);
}

static float4 shade(Raster in, float time, constant FrameUniforms &frame) {
    float style = in.style.x;
    if (style < 0.5) return flake(in);
    if (style < 1.5) return snowball(in);
    if (style < 2.5) return premul(in.color.rgb, in.color.a);
    if (style < 3.5) return crystal(in);
    if (style < 4.5) return driftBody(in, time);
    if (style < 5.5) return contactShadow(in);
    if (style < 6.5) return coal(in);
    if (style < 7.5) return carrot(in);
    if (style < 8.5) return scarf(in);
    if (style < 9.5) return icicle(in, time);
    if (style < 10.5) return shard(in, time);
    if (style < 11.5) return waterDrop(in);
    if (style < 12.5) return splat(in);
    if (style < 13.5) return frostStroke(in, in.position, time, frame);
    if (style < 14.5) return frostHaze(in, in.position, frame);
    if (style < 15.5) return twig(in);
    if (style < 16.5) return beanie(in);
    if (style < 17.5) return glowBulb(in);
    return seasonal(in);
}

fragment float4 snowFragment(Raster in [[stage_in]], constant float &time [[buffer(0)]],
                             constant float4 &tint [[buffer(1)]], constant FrameUniforms &frame [[buffer(2)]]) {
    float4 color = shade(in, time, frame);
    float style = in.style.x;
    // Flat fills and coloured props (coal, carrot, scarf, twigs, hat) keep their own colours.
    bool prop = (style > 1.5 && style < 2.5) || (style > 5.5 && style < 8.5) || style > 14.5;
    return prop ? color : applyTint(color, tint.rgb);
}
