// The world's land: mountains. Ranges stacked one behind the other into the haze, flat layers: each
// ridge a crisp edge, each range paler and bluer the farther it stands, the valleys between
// them filled with haze so every ridge cuts across the fog of the one behind. The farthest
// range is tall and snow capped. Cloud towers rise behind it and between its peaks, much taller
// than the mountains. At the foot a near ridge, dark and solid, fringed with firs, is the calm
// ground for the starters and the composer.
//
// Techniques: the crags and the near ridge use ridged noise (1 - |2n - 1|), F. Kenton Musgrave's
// idea. The line between each peak's lit and shaded face is pushed sideways by fBm, a one-step
// domain warp, the technique Inigo Quilez writes about. Both are written here.

#include "WorldKit.h"

/// A peak: its middle, its height above its range's foot, and how steeply it falls to the left
/// and to the right (heights of the frame per height across).
struct PeakTent { float x, h, left, right; };

// The far range: tall, sharp, snow capped.
constant PeakTent kFar[] = {
    { -1.02, 0.12, 1.3, 1.5 }, { -0.74, 0.15, 1.6, 1.2 }, { -0.42, 0.13, 1.4, 1.7 },
    { -0.155, 0.135, 1.5, 1.3 }, { 0.02, 0.085, 1.2, 1.4 }, { 0.115, 0.185, 1.45, 1.25 },
    { 0.36, 0.12, 1.5, 1.4 }, { 0.62, 0.16, 1.3, 1.6 }, { 0.92, 0.13, 1.5, 1.3 },
};
constant int kFarCount = 9;

// The middle ranges: lower, rounder shoulders.
constant PeakTent kMid[] = {
    { -0.95, 0.06, 0.9, 0.8 }, { -0.60, 0.075, 0.8, 1.0 }, { -0.20, 0.07, 1.0, 0.7 },
    { 0.06, 0.045, 0.7, 0.8 }, { 0.26, 0.08, 0.9, 1.0 }, { 0.62, 0.065, 0.8, 0.9 }, { 0.98, 0.07, 1.0, 0.8 },
};
constant int kMidCount = 7;

constant PeakTent kNear[] = {
    { -0.85, 0.05, 0.6, 0.7 }, { -0.40, 0.04, 0.7, 0.5 }, { -0.12, 0.055, 0.6, 0.8 },
    { 0.20, 0.035, 0.5, 0.6 }, { 0.55, 0.05, 0.7, 0.6 }, { 0.90, 0.04, 0.6, 0.6 },
};
constant int kNearCount = 6;

struct PeakTower { float x, base, top, width, lean, depth, seed, frames; };

/// Which frames a tower stands in: 1 full, 2 the new thread's window, 4 the thinking island,
/// added together.
static inline bool pk_in(float frames, float layout) {
    int f = int(frames + 0.5);
    int bit = layout < 0.5 ? 1 : (layout < 1.5 ? 2 : 4);
    return (f & bit) != 0;
}

// Behind the far range (drawn first), then between it and the middle ranges.
constant PeakTower kBehind[] = {
    { -0.88, 0.47, 0.30, 0.26,  0.010, 0.62, 41.0, 1.0 },
    { -0.05, 0.46, 0.235, 0.30,  0.025, 0.48, 42.0, 3.0 },
    {  0.80, 0.47, 0.28, 0.28, -0.015, 0.55, 43.0, 1.0 },
    { -0.80, 0.50, -0.05, 0.40,  0.030, 0.45, 46.0, 4.0 },
};
constant int kBehindCount = 4;
constant PeakTower kBetween[] = {
    { -0.45, 0.50, 0.33, 0.24,  0.010, 0.40, 44.0, 1.0 },
    {  0.30, 0.505, 0.345, 0.22, -0.012, 0.38, 45.0, 3.0 },
};
constant int kBetweenCount = 2;

/// The height of a range above its foot at x, and which peak rules there. Each peak falls
/// steeply from its summit and spreads as it nears the valley, the way real slopes are concave,
/// with a shoulder partway down one side.
static inline float2 pk_ridge(float x, constant PeakTent *t, int n) {
    float h = -1.0;
    float which = 0.0;
    for (int i = 0; i < n; i++) {
        float dx = x - t[i].x;
        float s = dx < 0.0 ? t[i].left : t[i].right;
        float u = saturate(abs(dx) * s / t[i].h);
        float v = t[i].h * (1.0 - pow(u, 0.72));
        // A shoulder on the steeper side, a third of the way down.
        float side = t[i].left > t[i].right ? -1.0 : 1.0;
        float sh = t[i].h * 0.62 - 1.6 * abs(dx - side * t[i].h * 0.42 / s);
        v = max(v, min(sh, t[i].h * 0.66));
        if (u >= 1.0) v = t[i].h * (1.0 - u) * 0.0 - (abs(dx) * s - t[i].h) * 0.3;
        if (v > h) { h = v; which = float(i); }
    }
    return float2(h, which);
}

/// Crags along a ridge: sharp-crested noise, bigger on the far tall range.
static inline float pk_crags(float x, float seed, float amount) {
    float r1 = 1.0 - abs(2.0 * sk_noise(float2(x * 22.0, seed)) - 1.0);
    float r2 = 1.0 - abs(2.0 * sk_noise(float2(x * 61.0, seed + 3.0)) - 1.0);
    return amount * (r1 * r1 * 0.7 + r2 * r2 * 0.3);
}

/// Firs along a ridge: narrow crisp spires, some stretches thick with them, some bare. Returns
/// how far above the ground at x the treeline stands.
static inline float pk_firs(float x, float size, float seed) {
    float w = 0.0105 * size;
    float id = floor(x / w);
    float best = 0.0;
    for (int k = -1; k <= 1; k++) {
        float c = id + float(k);
        float h = sk_hash(float2(c, seed));
        float stretch = sk_noise(float2(c * 0.11, seed + 5.0));
        if (h > mix(0.0, 1.0, smoothstep(0.30, 0.62, stretch))) continue;
        float xc = (c + 0.5 + (sk_hash(float2(c, seed + 1.0)) - 0.5) * 0.6) * w;
        float th = size * (0.010 + 0.020 * sk_hash(float2(c, seed + 2.0)));
        float v = th - abs(x - xc) * 3.4;
        best = max(best, v);
    }
    return best;
}

/// One range: OKLAB in xyz, coverage in w. `foot` is the y its peaks stand on, `depth` 0 near
/// to 1 far, `fog` how deep the haze in its valleys reaches below its ridges.
static inline float4 pk_range(float2 uv, WKView V, WKLook K, WKSky S, WKCloudLight L,
                              constant PeakTent *t, int n, float3 form, float foot, float depth, float fog,
                              float crag, float firs, float seed, float snow, float3 tone) {
    // The table read stretched and shifted (form.xy), and its peaks raised (form.z), so one table
    // serves ranges that never repeat and frames of any shape.
    float x = uv.x * form.x + form.y;
    float hs = form.z;
    float2 r = pk_ridge(x, t, n);
    float h = r.x * hs + pk_crags(uv.x, seed, crag);
    float2 rl = pk_ridge(x - V.px * form.x, t, n);
    float2 rr = pk_ridge(x + V.px * form.x, t, n);
    float slope = abs((rr.x - rl.x) * hs / (2.0 * V.px));
    float ground = foot - h;
    if (firs > 0.0) h += pk_firs(uv.x, firs, seed);
    float top = foot - h;
    float cov = wk_edge((top - uv.y) / sqrt(1.0 + min(slope * slope, 100.0)), V.px);
    if (cov <= 0.0) return float4(0.0);

    // The face toward the light and the face away, split down from each summit along a line
    // that wanders, so each peak is two flat planes of light.
    // Which peak a point of the face belongs to, read along a slanted line, so where two
    // peaks meet the valley between them recedes on a diagonal instead of dropping straight.
    float day0 = smoothstep(-6.0, 4.0, S.elev);
    float side0 = mix(S.moonSide, S.side, day0);
    float2 rw = pk_ridge(x + max(uv.y - ground, 0.0) * 0.9 * side0, t, n);
    PeakTent p = t[int(rw.y)];
    p.h *= hs;
    float peakY = foot - p.h;
    float below = max(uv.y - peakY, 0.0);
    float day = smoothstep(-6.0, 4.0, S.elev);
    float lightSide = mix(S.moonSide, S.side, day);
    float wander = (sk_fbm(float2(uv.y * 30.0, seed + p.x * 7.0), 2) - 0.5) * 0.9 * below;
    float face = (x - p.x - wander) * lightSide;
    float lift = smoothstep(-0.0025, 0.0025, face);
    // Gullies down the faces.
    float gully = sk_noise(float2((x - p.x) * 70.0 + below * 40.0 * lightSide, seed));
    float3 c = wk_land(tone, K, lift, 1.0 - lift);
    c.x += (gully - 0.5) * 0.03 * (1.0 - depth);
    if (snow > 0.0) {
        float line = peakY + p.h * snow * (0.55 + 0.6 * sk_noise(float2(uv.x * 26.0, seed + 9.0)));
        float onSnow = wk_edge(uv.y - line, V.px) * smoothstep(0.35, 0.6, gully + 0.25);
        // Snow takes the light of the clouds: white at noon, rose after sunset, slate by night.
        float reached = smoothstep(L.shadowY + 0.01, L.shadowY - 0.01, uv.y);
        float3 sn = mix(L.shade, L.lit, mix(0.35, 1.0, lift) * reached * L.amount);
        c = mix(c, sn, onSnow * 0.80);
    }
    c = wk_haze(c, K, depth);
    // Far off, the planes of light still show through the haze.
    c.x += (lift - 0.5) * 0.09 * depth * day;
    // By night the moon finds the faces turned to it and rims the ridges on its side, faintly,
    // so the ranges keep their forms in the dark.
    float rimN = wk_moonrim(S) * (1.0 - day);
    if (rimN > 0.0) {
        float edge = exp(-max(uv.y - top, 0.0) / (2.0 * V.px + 0.003));
        float toward = smoothstep(-0.0025, 0.0025, face);
        c.x += rimN * (1.0 - 0.6 * depth) * (0.03 * lift + 0.08 * edge * toward);
    }
    c.yz += float2(-0.004, -0.010) * (1.0 - lift) * depth * day;
    // The valley haze: below its ground line (not its trees) the range sinks into the fog.
    float sink = smoothstep(0.0, fog, uv.y - ground);
    // Thinner by full day, when the valleys are clear and each range stands on its own.
    float clear = smoothstep(8.0, 40.0, S.elev);
    c = mix(c, K.haze, sink * mix(0.55, 0.92, depth) * mix(1.0, 0.55, clear));
    return float4(c, cov);
}

/// The near ridge at the foot: a long calm crest, higher on the left, thick with firs, one
/// solid dark mass with only a breath of light on it. Returns OKLAB and coverage.
static inline float4 pk_foot(float2 uv, WKView V, WKLook K, WKSky S, float foot, float size, float3 tone, float grass) {
    float x = uv.x;
    float ground = foot - size * (0.030 * smoothstep(0.25, -0.30, x) + 0.012 * sk_fbm(float2(x * 4.0, 2.0), 3)
                 + 0.006 * (1.0 - abs(2.0 * sk_noise(float2(x * 14.0, 6.0)) - 1.0)));
    // A grassy foot keeps only a few trees, here and there.
    float trees = pk_firs(x, 1.15 * size, 16.0) * (1.0 - grass * (1.0 - step(0.82, sk_noise(float2(x * 3.0, 9.0)))));
    float top = ground - trees - 0.004 * size * (1.0 - grass) * sk_noise(float2(x * 90.0 / size, 1.0));
    float cov = wk_edge(top - uv.y, V.px);
    if (cov <= 0.0) return float4(0.0);
    float day = smoothstep(-6.0, 4.0, S.elev);
    float lightSide = mix(S.moonSide, S.side, day);
    // A breath of light along the crest on the side the light comes from, and the mass
    // darkening a little toward the foot of the screen.
    float crest = exp(-max(uv.y - ground, 0.0) / 0.03) * smoothstep(-0.4, 0.4, x * lightSide);
    float3 c = wk_land(tone, K, 0.25 * crest + 0.5 * grass, 1.0 - 0.6 * grass);
    c.x -= 0.02 + 0.02 * smoothstep(0.6, 1.0, uv.y) - 0.03 * grass * day;
    // By night a thin moonlit rim along the crest on the moon's side.
    float rimN = wk_moonrim(S) * (1.0 - day);
    c.x += rimN * 0.09 * exp(-max(uv.y - top, 0.0) / (2.0 * V.px + 0.004)) * smoothstep(-0.6, 0.6, x * S.moonSide + 0.3);
    c = wk_haze(c, K, 0.06);
    return float4(c, cov);
}

static inline WKTower pk_tower(PeakTower p, float yo) {
    WKTower T;
    T.x = p.x; T.base = p.base + yo; T.top = p.top + yo; T.width = p.width;
    T.lean = p.lean; T.depth = p.depth; T.seed = p.seed;
    return T;
}

/// The world, for SwiftUI's colorEffect (World.shader in World.swift). `toneRGB` is the land's
/// color, 0 to 1 sRGB; the hour sets its lightness.
[[ stitchable ]] half4 world(float2 position, half4 color, float2 size, float scale, float layout,
                             float4 sun, float4 moon, float3 toneRGB) {
    float3 win = layout < 1.5 ? float3(1.40, 0.63, 0.0) : float3(1.0, 0.70, 0.0);
    WKView V = wk_view(position, size, scale, 0.52, 0.60, layout, win);
    WKSky S = wk_sky_state(sun, moon);
    WKLook K = wk_look(S);
    WKCloudLight L = wk_cloud_light(S, K, V);
    float3 tone = sk_linear_to_oklab(sk_srgb_to_linear(toneRGB));
    // What grows is a little lighter by day, and the foot is grass.
    K.landL += 0.04 * smoothstep(-6.0, 6.0, S.elev);
    const float grass = 1.0;
    float2 uv = V.uv;
    float yo = 0.0;

    float3 c = wk_heavens(uv, V, K, S);
    float layout_ = V.layout;
    for (int i = 0; i < kBehindCount; i++) {
        if (!pk_in(kBehind[i].frames, layout_)) continue;
        float4 t = wk_tower(uv, pk_tower(kBehind[i], yo), L, V);
        c = mix(c, t.xyz, t.w);
    }
    // The thinking island's strip: the same ranges read closer together and taller, its tallest
    // peak to the right of the camera, its firs bigger for the small frame.
    bool strip = layout_ > 1.5;
    // The window has no starters over its foot: its near ridges sit lower, so the land breathes.
    float low = (layout_ > 0.5 && !strip) ? 1.0 : 0.0;
    float3 fFar = strip ? float3(0.45, -0.245, 1.75) : float3(1.0, 0.0, 1.0);
    float3 fMid = strip ? float3(0.55, 0.10, 1.6) : float3(1.0, 0.0, 1.0);
    float3 fNear = strip ? float3(0.60, -0.30, 1.5) : float3(0.85, 0.37, 1.0);
    float3 fNear2 = strip ? float3(0.75, 0.25, 1.4) : float3(1.2, -0.21, 1.0);
    float firs = strip ? 2.6 : 1.0;
    // The far range, snow capped.
    float4 r = pk_range(uv, V, K, S, L, kFar, kFarCount, fFar, 0.52 + yo, 0.50, 0.07, 0.016, 0.0, 11.0, 0.42, tone);
    c = mix(c, r.xyz, r.w);
    for (int i = 0; i < kBetweenCount; i++) {
        if (!pk_in(kBetween[i].frames, layout_)) continue;
        float4 t = wk_tower(uv, pk_tower(kBetween[i], yo), L, V);
        c = mix(c, t.xyz, t.w);
    }
    // Three ranges between, each nearer one darker, richer and lower on the screen.
    r = pk_range(uv, V, K, S, L, kMid, kMidCount, fMid, (strip ? 0.565 : 0.535) + yo, 0.42, 0.045, 0.005, 0.0, 12.0, 0.0, tone);
    c = mix(c, r.xyz, r.w);
    r = pk_range(uv, V, K, S, L, kNear, kNearCount, fNear, (strip ? 0.610 : 0.560 + 0.012 * low) + yo, 0.27, 0.035, 0.004, 0.55 * firs, 13.0, 0.0, tone);
    c = mix(c, r.xyz, r.w);
    r = pk_range(uv, V, K, S, L, kNear, kNearCount, fNear2, (strip ? 0.650 : 0.582 + 0.030 * low) + yo, 0.13, 0.035, 0.003, 0.8 * firs, 14.0, 0.0, tone);
    c = mix(c, r.xyz, r.w);
    // The near ridge at the foot.
    r = pk_foot(uv, V, K, S, (strip ? 0.720 : 0.600 + 0.060 * low) + yo, strip ? 2.4 : 1.0, tone, grass);
    c = mix(c, r.xyz, r.w);

    return wk_finish(c, position, scale);
}
