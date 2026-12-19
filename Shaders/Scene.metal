#include <metal_stdlib>
using namespace metal;

// Must match SceneUniforms in SceneRenderer.swift byte for byte (five float4s, 80 bytes).
struct SceneUniforms {
    float4 viewportTime;    // xy = pixel size, z = scene time (s), w = horizon (0...1 from top)
    float4 view;            // x = viewStart, y = viewEnd, z = litUntil (minutes), w = crossfade (0 = previous, 1 = current)
    float4 isolationHover;  // x = isolated slot, y = isolation weight, z = hover minute, w = hover weight
    float4 selection;       // xy = selected minute range, z = selection weight, w = EDR headroom
    float4 pointer;         // xy = parallax offset in pixels
};

struct VertexOut {
    float4 position [[position]];
};

using DataTexture = texture2d<float, access::read>;

vertex VertexOut sceneVertex(uint vertexID [[vertex_id]]) {
    float2 p = float2(vertexID == 1 ? 3.0 : -1.0, vertexID == 2 ? 3.0 : -1.0);
    VertexOut out;
    out.position = float4(p, 0.0, 1.0);
    return out;
}

// MARK: - Noise

static inline float hash11(float p) {
    p = fract(p * 0.1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

static inline float hash21(float2 p) {
    float3 p3 = fract(float3(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float noise1(float x) {
    float i = floor(x);
    float f = x - i;
    return mix(hash11(i), hash11(i + 1.0), f * f * (3.0 - 2.0 * f));
}

static inline float noise2(float2 p) {
    float2 i = floor(p);
    float2 f = p - i;
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), u.x),
               mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), u.x), u.y);
}

// MARK: - Palette and time of day

// Linear Display P3 light per slot; index 11 is everything else. Mirrors Palette.light.
constant float3 kPalette[12] = {
    float3(0.10, 0.95, 0.55), float3(0.42, 0.30, 1.00), float3(1.00, 0.22, 0.42), float3(0.08, 0.72, 0.95),
    float3(1.00, 0.55, 0.12), float3(0.85, 0.22, 0.90), float3(0.62, 0.95, 0.18), float3(0.14, 0.42, 1.00),
    float3(1.00, 0.38, 0.22), float3(0.10, 0.88, 0.80), float3(0.98, 0.78, 0.25), float3(0.36, 0.44, 0.58)
};

// Horizon glow for a minute of the day: indigo night, rose dawn, cool day, amber then magenta dusk.
static inline float3 hourColor(float minute) {
    float3 c = float3(0.020, 0.022, 0.090);
    c = mix(c, float3(0.420, 0.110, 0.130), smoothstep(300.0, 400.0, minute));
    c = mix(c, float3(0.045, 0.150, 0.230), smoothstep(420.0, 580.0, minute));
    c = mix(c, float3(0.620, 0.210, 0.040), smoothstep(930.0, 1060.0, minute));
    c = mix(c, float3(0.330, 0.045, 0.170), smoothstep(1060.0, 1150.0, minute));
    c = mix(c, float3(0.020, 0.022, 0.090), smoothstep(1150.0, 1290.0, minute));
    return c;
}

static inline float3 skyGlow(float minute, float alt) {
    float glow = exp(-alt / 0.030) * 0.55 + exp(-alt / 0.085) * 0.26 + exp(-alt / 0.26) * 0.020;
    return float3(0.0022, 0.0042, 0.0125) + float3(0.0, 0.0012, 0.0045) * (1.0 - alt) + hourColor(minute) * glow;
}

// MARK: - Data (linear in x only, never across rows)

static inline float2 sampleRow(DataTexture tex, uint slot, float minute) {
    float px = clamp(minute - 0.5, 0.0, 1439.0);
    uint i0 = uint(px);
    uint i1 = min(i0 + 1, 1439u);
    return mix(tex.read(uint2(i0, slot)).xy, tex.read(uint2(i1, slot)).xy, px - float(i0));
}

static inline float2 sampleMixed(DataTexture cur, DataTexture prev, uint slot, float minute, float crossfade) {
    if (minute < 0.0 || minute > 1440.0) return float2(0.0);
    float2 c = sampleRow(cur, slot, minute);
    return crossfade >= 0.999 ? c : mix(sampleRow(prev, slot, minute), c, crossfade);
}

// MARK: - Aurora

// Each app is one hanging sheet that folds in depth. `fold` is how far the sheet swings toward us:
// it lifts the hem, and where the sheet turns edge-on we look through more of it, so light piles up.
static inline float3 aurora(DataTexture cur, DataTexture prev, float x, float alt, float litUntil, bool detailed,
                            constant SceneUniforms &u) {
    float3 total = float3(0.0);
    float time = u.viewportTime.z;
    float span = max(u.view.y - u.view.x, 1e-3);

    // Rays lean very slightly toward a common point overhead, as they do in the sky.
    float lean = x - (x - 0.5) * max(alt - 0.1, 0.0) * 0.07;
    float leanMinute = u.view.x + lean * span;

    // The last row holds, per minute, a bit for every app with light close enough to matter here.
    uint column = uint(clamp(leanMinute, 0.0, 1439.0));
    uint active = uint(cur.read(uint2(column, 12)).x);
    if (u.view.w < 0.999) active |= uint(prev.read(uint2(column, 12)).x);

    while (active != 0) {
        uint s = ctz(active);
        active &= active - 1;
        float fs = float(s);
        float seed = hash11(fs * 13.7 + 4.1);
        float phase = seed * 40.0;

        float a1 = lean * 13.0 + phase + time * 0.050;
        float a2 = lean * 29.0 - phase * 1.7 - time * 0.082;
        float a3 = lean * 67.0 + phase * 2.3 + time * 0.130;
        float fold = 0.55 * sin(a1) + 0.34 * sin(a2 + 0.8 * sin(a1)) + 0.15 * sin(a3);
        float turn = 0.55 * 13.0 * cos(a1) + 0.34 * 29.0 * cos(a2 + 0.8 * sin(a1)) + 0.15 * 67.0 * cos(a3);

        // Folds sway the light sideways a little, never more than 5 minutes from its true time.
        float minute = leanMinute + fold * min(5.0, span * 0.006);
        float2 v = sampleMixed(cur, prev, s, minute, u.view.w);
        if (v.x <= 0.002) continue;

        float lit = 1.0 - smoothstep(litUntil - 4.0, litUntil + 2.0, minute);
        if (lit <= 0.0) continue;
        float edge = (minute - litUntil + 2.0) / 2.5;
        lit *= 1.0 + 1.6 * exp(-edge * edge);

        float base = 0.088 + 0.052 * hash11(fs * 3.71 + 9.2) + 0.031 * fold;
        float d = alt - base;
        float3 tint = kPalette[s];
        float presence = v.x * v.x * (3.0 - 2.0 * v.x);

        // Rays: coarse pillars set how far each one climbs, fine ones give the silk.
        float pillar = noise1(lean * 46.0 + phase + time * 0.11 * (seed - 0.4));
        float fine = noise1(lean * 210.0 + phase * 3.0 + fold * 3.0 + time * 0.22);
        float silk = detailed ? noise1(lean * 640.0 + phase * 5.0 + fold * 9.0 - time * 0.30) : 0.5;
        float height = (0.018 + v.y * v.y * 0.36 + v.y * 0.13) * (0.40 + 0.85 * pillar) * (0.55 + 0.45 * presence);

        float t = max(d, 0.0) / height;
        float rise = smoothstep(-0.010, 0.006, d);
        float veil = exp(-t * 2.4) * (1.0 - smoothstep(0.75, 1.5, t));
        float hem = exp(-max(d, 0.0) / (0.006 + 0.010 * v.y));
        float rays = 0.16 + 1.15 * pillar * fine + 1.25 * silk * fine * fine;
        rays = mix(rays, 0.75, smoothstep(0.5, 1.6, t) * 0.6);
        float depth = sqrt(0.10 + 0.0065 * turn * turn);

        float3 top = mix(tint, float3(0.40, 0.08, 0.95), 0.50) * 0.75;
        float3 body = mix(tint, top, smoothstep(0.10, 0.95, t));
        float3 color = body * (veil * rays * depth * 1.05)
                     + mix(tint, float3(0.75, 1.0, 0.85), 0.30) * (hem * depth * (0.25 + 1.0 * fine) * (0.45 + 0.75 * v.y));
        color *= rise;
        color += tint * (d > 0.0 ? exp(-d / 0.055) : exp(d / 0.010)) * 0.035;

        float iso = mix(1.0, abs(fs - u.isolationHover.x) < 0.5 ? 1.15 : 0.05, u.isolationHover.y);
        total += color * (presence * lit * iso);
    }
    return total;
}

// MARK: - Stars

static inline float3 starLayer(float2 px, float cell, float keep, float radius, float gain, float time) {
    float2 g = px / cell;
    float2 id = floor(g);
    float h = hash21(id + cell);
    if (h < keep) return float3(0.0);
    float rank = (h - keep) / (1.0 - keep);
    float2 center = 0.2 + 0.6 * float2(hash21(id + 3.1), hash21(id + 7.9));
    float2 delta = (g - id - center) * cell;
    float magnitude = 0.10 + 0.90 * pow(rank, 5.0);
    float r = radius * (0.75 + 0.5 * magnitude);
    float twinkle = 0.82 + 0.18 * sin(time * (0.6 + 1.7 * rank) + h * 91.0);
    float3 tint = mix(float3(0.68, 0.80, 1.0), float3(1.0, 0.86, 0.70), hash21(id + 12.9));
    return tint * (exp(-dot(delta, delta) / (r * r)) * magnitude * twinkle * gain);
}

static inline float3 stars(float2 pixel, float alt, constant SceneUniforms &u, float3 behind) {
    float fade = smoothstep(0.03, 0.30, alt);
    if (fade <= 0.0) return float3(0.0);
    float scale = u.viewportTime.y / 1117.0;
    float2 px = pixel / scale + u.pointer.xy * 0.5;
    float t = u.viewportTime.z;
    float3 sum = starLayer(px, 9.0, 0.80, 0.62, 0.34, t)
               + starLayer(px + 400.0, 31.0, 0.72, 0.80, 1.10, t)
               + starLayer(px + 900.0, 120.0, 0.60, 1.15, 2.60, t);
    return sum * fade / (1.0 + dot(behind, float3(9.0)));
}

// MARK: - Ridges

static inline float ridge(float x, float seed, float scale) {
    float sum = 0.0, amp = 0.5, f = scale;
    for (int i = 0; i < 6; ++i) {
        float n = 1.0 - abs(noise1(x * f + seed) * 2.0 - 1.0);
        sum += n * n * amp;
        f *= 2.07;
        amp *= 0.47;
        seed += 11.3;
    }
    return sum;
}

static inline float farRidge(float x) { return 0.006 + 0.082 * ridge(x, 3.7, 3.4); }
static inline float nearRidge(float x) { return 0.000 + 0.030 * ridge(x, 41.0, 6.1); }

// MARK: - Sky above the horizon

static inline float3 skyScene(float2 pixel, float x, float alt, constant SceneUniforms &u, DataTexture cur, DataTexture prev) {
    float minute = u.view.x + x * (u.view.y - u.view.x);
    float2 par = u.pointer.xy / u.viewportTime.xy;

    float px = 1.0 / u.viewportTime.y;
    float nearH = 0.0;
    float mountain = 0.0;
    if (alt < 0.095) {  // above the tallest possible peak
        float farH = farRidge(x + par.x * 0.6);
        nearH = nearRidge(x + par.x);
        mountain = 1.0 - smoothstep(farH - px, farH + px, alt);
    }

    float3 col = float3(0.0);
    if (mountain < 1.0) {
        float3 light = aurora(cur, prev, x, alt, u.view.z, true, u);
        float3 sky = skyGlow(minute, alt);
        // A faint river of dust keeps the high sky from being empty.
        float2 q = float2(x * u.viewportTime.x / u.viewportTime.y, alt) * 2.2;
        float band = exp(-pow((q.y - 1.05 - 0.28 * (q.x - 1.7)) * 1.9, 2.0));
        if (band > 0.02) {
            float dust = noise2(q * 3.0) * 0.55 + noise2(q * 8.0 + 4.0) * 0.30 + noise2(q * 19.0 + 9.0) * 0.15;
            sky += float3(0.0040, 0.0050, 0.0115) * band * smoothstep(0.30, 0.85, dust);
        }
        col = sky + light + stars(pixel, alt, u, light + sky * 0.4);
    }
    if (mountain > 0.0) {
        // The hour's light settles as mist in the valley between the two ranges.
        float3 far = float3(0.0016, 0.0026, 0.0060) + hourColor(minute) * 0.020;
        float mist = exp(-max(alt - nearH, 0.0) / 0.011);
        float3 rock = far + hourColor(minute) * 0.13 * mist;
        rock = mix(rock, float3(0.0005, 0.0008, 0.0018), 1.0 - smoothstep(nearH - px, nearH + px, alt));
        col = mix(col, rock, mountain);
    }
    return col;
}

// MARK: - Lake

static inline float3 lakeScene(float x, float d, constant SceneUniforms &u, DataTexture cur, DataTexture prev) {
    float time = u.viewportTime.z;
    float aspect = u.viewportTime.x / u.viewportTime.y;
    float depth = saturate(d / (1.0 - u.viewportTime.w));

    // Ripples live on the water plane, so they tighten toward the far shore.
    float z = 1.0 / (d + 0.035);
    float2 plane = float2((x - 0.5) * aspect * z, z * 2.6);
    float w1 = noise2(plane * float2(1.1, 2.1) + float2(time * 0.10, time * 0.34)) - 0.5;
    float w2 = noise2(plane * float2(3.1, 5.3) + float2(-time * 0.17, time * 0.52)) - 0.5;
    float wave = w1 * 0.68 + w2 * 0.32;
    float reach = 0.004 + 0.10 * depth;

    float3 acc = float3(0.0);
    const int taps = 3;
    float jitter = fract(52.9829189 * fract(dot(float2(x * u.viewportTime.x, d * u.viewportTime.y), float2(0.06711056, 0.00583715))));
    for (int i = 0; i < taps; ++i) {
        float smear = ((float(i) + jitter) / float(taps) - 0.5) * reach * 0.9;
        float alt = max(d * 1.55 + wave * reach + smear, 0.0);
        float rx = x + (w2 * 0.010 + w1 * 0.006) * (0.15 + depth);
        float minute = u.view.x + rx * (u.view.y - u.view.x);
        if (alt < 0.095 && alt < farRidge(rx)) {
            acc += float3(0.0010, 0.0016, 0.0036) + hourColor(minute) * 0.012;
        } else {
            acc += skyGlow(minute, alt) + aurora(cur, prev, rx, alt, 1e6, false, u) * 0.85;
        }
    }
    float3 reflected = acc / float(taps);
    float fresnel = mix(0.80, 0.20, smoothstep(0.0, 1.0, depth));
    float glint = 1.0 + 0.9 * wave * smoothstep(0.0, 0.25, depth);
    return float3(0.0012, 0.0024, 0.0052) * (1.0 - 0.5 * depth) + reflected * (fresnel * max(glint, 0.0));
}

// MARK: - Scene

fragment float4 sceneFragment(
    VertexOut in [[stage_in]],
    constant SceneUniforms &u [[buffer(0)]],
    DataTexture todayCur [[texture(0)]],
    DataTexture todayPrev [[texture(1)]],
    DataTexture yestCur [[texture(2)]],
    DataTexture yestPrev [[texture(3)]])
{
    float2 size = u.viewportTime.xy;
    float2 uv = in.position.xy / size;
    float alt = u.viewportTime.w - uv.y;

    float3 color = alt >= 0.0
        ? skyScene(in.position.xy, uv.x, alt, u, todayCur, todayPrev)
        : lakeScene(uv.x, -alt, u, yestCur, yestPrev);

    float span = max(u.view.y - u.view.x, 1e-3);
    float minuteAtX = u.view.x + uv.x * span;
    float pxPerMinute = size.x / span;
    float scale = size.y / 1117.0;

    float selW = u.selection.z;
    if (selW > 0.001) {
        float dStart = (minuteAtX - u.selection.x) * pxPerMinute;
        float dEnd = (u.selection.y - minuteAtX) * pxPerMinute;
        float inside = smoothstep(-0.75, 0.75, min(dStart, dEnd));
        color *= mix(1.0, mix(0.16, 1.0, inside), selW);
        float e = min(abs(dStart), abs(dEnd)) / scale;
        float fall = alt >= 0.0 ? exp(-alt / 0.40) : exp(alt / 0.05);
        color += float3(0.70, 0.84, 1.0) * (exp(-e * e / 0.35) * selW * fall * 0.75);
    }

    float hoverW = u.isolationHover.w;
    if (hoverW > 0.001) {
        float e = (minuteAtX - u.isolationHover.z) * pxPerMinute / scale;
        float fall = alt >= 0.0 ? exp(-alt / 0.30) : exp(alt / 0.05);
        color += float3(0.75, 0.88, 1.0) * ((exp(-e * e / 0.30) * 0.85 + exp(-e * e / 60.0) * 0.035) * fall * hoverW);
    }
    return float4(max(color, 0.0), 1.0);
}

// MARK: - Bloom: the light is scattered across six octaves, then folded back in

constexpr sampler bilinear(address::clamp_to_edge, filter::linear);

fragment float4 bloomDownFragment(VertexOut in [[stage_in]], constant float4 &params [[buffer(0)]],
                                  texture2d<float> src [[texture(0)]]) {
    float2 uv = in.position.xy * params.xy;
    float2 o = params.zw;
    float3 c = src.sample(bilinear, uv).rgb * 0.25;
    c += (src.sample(bilinear, uv + o).rgb + src.sample(bilinear, uv - o).rgb
        + src.sample(bilinear, uv + float2(o.x, -o.y)).rgb + src.sample(bilinear, uv + float2(-o.x, o.y)).rgb) * 0.1875;
    return float4(c, 1.0);
}

fragment float4 bloomUpFragment(VertexOut in [[stage_in]], constant float4 &params [[buffer(0)]],
                                texture2d<float> src [[texture(0)]]) {
    float2 uv = in.position.xy * params.xy;
    float2 o = params.zw;
    float3 c = src.sample(bilinear, uv).rgb * 4.0;
    c += (src.sample(bilinear, uv + float2(o.x, 0)).rgb + src.sample(bilinear, uv - float2(o.x, 0)).rgb
        + src.sample(bilinear, uv + float2(0, o.y)).rgb + src.sample(bilinear, uv - float2(0, o.y)).rgb) * 2.0;
    c += src.sample(bilinear, uv + o).rgb + src.sample(bilinear, uv - o).rgb
       + src.sample(bilinear, uv + float2(o.x, -o.y)).rgb + src.sample(bilinear, uv + float2(-o.x, o.y)).rgb;
    return float4(c / 16.0, 1.0);
}

fragment float4 compositeFragment(VertexOut in [[stage_in]], constant float4 &params [[buffer(0)]],
                                  texture2d<float> hdr [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
    float2 uv = in.position.xy * params.xy;
    float3 c = hdr.sample(bilinear, uv).rgb + bloom.sample(bilinear, uv).rgb * params.z;

    // Compress the brightest channel and keep hue; only the hottest cores drift toward white.
    float headroom = max(params.w, 1.0);
    c *= 1.25;
    float peak = max(max(c.r, max(c.g, c.b)), 1e-5);
    float mapped = headroom * (1.0 - exp(-peak / headroom));
    float3 hue = c / peak;
    float heat = smoothstep(0.9, 4.0, peak);
    float3 result = mix(hue, float3(1.0), heat * 0.55) * mapped;

    float2 px = in.position.xy;
    float n1 = fract(52.9829189 * fract(dot(px, float2(0.06711056, 0.00583715))));
    float n2 = fract(52.9829189 * fract(dot(px + float2(17.0, 31.0), float2(0.06711056, 0.00583715))));
    float3 enc = max(sqrt(max(result, 0.0)) + (n1 + n2 - 1.0) / 420.0, 0.0);
    return float4(enc * enc, 1.0);
}
