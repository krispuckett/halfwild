// Where each animal lives: the picture in a new thread, behind the animal the person picked
// (AnimalHome.swift). Pixel art on one grid with the animal, every color flat inside its pixel,
// lit by the same hour as the world (WorldKit.h).
//
// A place is painted from the back to the front: the sky, what stands far off, the ground the
// animal is on. Everything is measured from the animal: x from the column it's drawn round and y
// from the row it stands on, up being less than 0, so a place keeps its shape whatever the size of
// the window. `step` counts eighths of a second, and whatever drifts moves by whole pixels.
//
// Colors are written as they look at noon, and `hm_hour` gives them the hour's light and the air
// between.

#include "WorldKit.h"
#include <SwiftUI/SwiftUI_Metal.h>

struct HMPlace {
    /// The pixel, from the animal.
    int2 p;
    /// The window: its left and right columns, its top and bottom rows.
    int left, right, top, bottom;
    int step;
    WKSky S;
    WKLook K;
    /// 1 in full daylight, 1 in full night, 1 with the sun on the horizon.
    float day, night, low;
};

// MARK: Light

/// A noon color in the hour's light, `depth` away (0 near, 1 at the horizon).
static float3 hm_hour(thread const HMPlace &H, float3 rgb, float depth) {
    float3 c = wk_lab(rgb);
    float moonlit = wk_moonlight(H.S);
    float bright = smoothstep(0.35, 0.85, c.x);
    c.x *= mix(mix(0.66 + 0.10 * bright, 0.40 + 0.08 * moonlit, H.night), 1.0, H.day);
    // The colors go as the light does. A low sun turns what it reaches to peach and leaves the rest
    // violet; at night it all goes blue.
    c.yz *= mix(mix(0.72, 0.42, H.night), 1.0, H.day);
    c.yz += mix(float2(0.022, -0.022), float2(0.040, 0.014), bright) * H.low * (1.0 - H.night) + float2(0.004, -0.050) * H.night;
    float air = saturate(1.0 - exp(-2.6 * depth * depth - 0.35 * depth));
    return mix(c, H.K.haze, air);
}

/// The ordered pattern that turns one flat color into the next, 0 to 1.
static float hm_weave(int2 p) {
    const int b[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
    return (float(b[(p.y & 3) * 4 + (p.x & 3)]) + 0.5) / 16.0;
}

static float hm_hash(int a, int b) { return sk_hash(float2(float(a) + 0.5, float(b) + 0.5)); }

/// A line of hills: a height for each column, in whole pixels.
static int hm_ridge(int x, float wide, float tall, float seed) {
    float v = sk_noise(float2(float(x) / wide + seed, seed)) * 0.72 + sk_noise(float2(float(x) / wide * 2.7 + seed, seed + 9.0)) * 0.28;
    return int(round(v * tall));
}

/// Something round and heaped: a cloud, a crown of leaves. `at` is the middle of its foot. Nothing is
/// 0; 1 is its shaded side, 2 between and 3 the side toward the light. `flat` cuts it at its foot.
static int hm_heap(thread const HMPlace &H, int2 p, int2 at, int wide, int tall, int seed, bool flat) {
    int2 q = p - at;
    if (abs(q.x) > wide / 2 + 4 || q.y < -tall - 3 || q.y > (flat ? 0 : tall / 3)) return 0;
    float side = H.S.side;
    float best = -1.0;
    const int n = 9;
    for (int i = 0; i < n; i++) {
        float u = (float(i) + 0.5) / float(n) * 2.0 - 1.0;
        float h1 = hm_hash(seed, i), h2 = hm_hash(seed + 31, i);
        float r = (0.20 + 0.16 * h1) * float(tall) * (1.0 - 0.35 * u * u) + 1.5;
        float2 m = float2(u * (float(wide) * 0.5 - r * 0.7), -(1.0 - u * u) * (float(tall) - r) * (0.45 + 0.55 * h2));
        float2 d = float2(q) + 0.5 - m;
        float k = length(d) / r;
        // Under its lobes a heap is whole.
        if (k < 1.0) {
            float2 nrm = d / r;
            float lit = dot(nrm, normalize(float2(side * 0.55, -0.9))) * 0.5 + 0.5;
            lit = lit * 0.62 + saturate(-float(q.y) / float(tall)) * 0.46;
            best = max(best, lit);
        } else if (d.y > 0.0 && abs(d.x) < r * 0.92 && flat && (abs(u) < 0.7 || d.y < r * 0.7)) {
            best = max(best, 0.18 + 0.3 * saturate(-float(q.y) / float(tall)));
        }
    }
    if (best < 0.0) return 0;
    float v = best + (hm_weave(p) - 0.5) * 0.07;
    return v > 0.66 ? 3 : v > 0.44 ? 2 : 1;
}

// MARK: Sky

static float3 hm_cloudcolor(thread const HMPlace &H, int tone, float far) {
    float3 c = tone == 3 ? H.K.lit : tone == 2 ? mix(H.K.shade, H.K.lit, 0.62) : mix(H.K.shade, H.K.lit, 0.24);
    return mix(c, H.K.hor, far);
}

/// The sky in flat bands, woven where they meet, with its sun or its moon and its stars. `horizon`
/// is the row the sky ends at. `disc`: 0 for the sky alone, 1 with its sun, 2 with its moon too.
static float3 hm_sky(thread const HMPlace &H, int horizon, int disc) {
    int2 p = H.p;
    float high = max(float(horizon - min(H.top, -78)), 1.0);
    float t = saturate(float(horizon - p.y) / high);
    float bands = 15.0;
    t *= bands;
    // Flat, with a narrow weave where one band meets the next.
    t = (floor(t) + step(hm_weave(p), saturate((fract(t) - 0.72) / 0.28) * 0.9)) / bands;
    float3 c = mix(H.K.hor, H.K.band, smoothstep(0.0, 0.16, t));
    c = mix(c, H.K.mid, smoothstep(0.10, 0.48, t));
    c = mix(c, H.K.zen, smoothstep(0.34, 1.0, t));
    float sunX = H.S.side > 0.0 ? float(H.right) - 26.0 : float(H.left) + 26.0;
    float toward = exp(-pow((float(p.x) - sunX) / 44.0, 2.0));
    toward = floor(toward * 6.0 + 0.5) / 6.0;
    c = mix(c, H.K.glow, H.K.glowAmt * toward * exp(-t / 0.24));
    if (H.K.stars > 0.02) {
        int2 g = int2(floor(float2(p) / 7.0));
        float h = hm_hash(g.x + 40, g.y + 90);
        int2 at = g * 7 + int2(int(hm_hash(g.x, g.y + 300) * 7.0), int(hm_hash(g.x + 300, g.y) * 7.0));
        if (h < 0.42 && all(p == at) && p.y < horizon - 8) {
            float big = pow(hm_hash(g.x + 7, g.y + 5), 3.0);
            float wink = (H.step / 6 + int(h * 900.0)) % 23 == 0 ? 0.5 : 1.0;
            c = mix(c, float3(0.90, 0.0, -0.01), H.K.stars * (0.22 + 0.70 * big) * wink);
        }
    }
    if (disc < 1) return c;
    if (disc > 1 && H.S.moonAlt > -1.0 && H.S.elev < 4.0) {
        float up = saturate(H.S.moonAlt / 60.0);
        float2 m = float2(H.S.moonSide > 0.0 ? float(H.right) - 27.0 : float(H.left) + 27.0,
                          mix(float(horizon) - 12.0, float(H.top) + 17.0, pow(up, 0.6)));
        float2 d = float2(p) + 0.5 - floor(m);
        const float R = 6.5;
        float r = length(d);
        float ml = wk_moonlight(H.S);
        c.x += 0.045 * ml * floor(saturate(1.0 - (r - R) / 15.0) * 3.0 + hm_weave(p)) / 3.0;
        if (r < R) {
            float x = (H.S.south > 0.5 ? -d.x : d.x) / R, s = sqrt(saturate(1.0 - d.y * d.y / (R * R)));
            float k = cos(6.2831853 * H.S.moonCycle);
            bool lit = H.S.moonCycle < 0.5 ? x > k * s : x < -k * s;
            float3 face = wk_lab(float3(244, 238, 220));
            if (hm_hash(int(floor(d.x / 2.0)) + 5, int(floor(d.y / 2.0)) + 61) > 0.68) face.x -= 0.09;
            c = lit ? face : c + float3(0.045, 0.0, -0.008);
        }
    }
    if (H.S.elev > -2.0) {
        float up = saturate(H.S.elev / 62.0);
        float2 m = float2(sunX, mix(float(horizon) - 4.0, float(H.top) + 12.0, pow(up, 0.62)));
        float2 d = float2(p) + 0.5 - floor(m);
        float r = length(d), R = mix(6.5, 9.5, H.low);
        float3 core = mix(wk_lab(float3(255, 252, 236)), wk_lab(float3(255, 226, 168)), H.low);
        if (r < R) c = core;
        else if (r < R + 2.6) c = mix(c, core, 0.42);
        else if (r < R + 6.0 && hm_weave(p) > 0.5) c = mix(c, core, 0.20);
    }
    return c;
}

/// Clouds going by, slowly: one in about every `apart` columns, their feet near `foot`.
static float3 hm_clouds(thread const HMPlace &H, float3 c, int foot, int apart, int wide, int tall, int seed, int slow, float far) {
    int2 p = H.p;
    p.x += H.step / slow;
    int id = int(floor(float(p.x) / float(apart)));
    for (int k = -1; k <= 1; k++) {
        int i = id + k;
        float h = hm_hash(i, seed);
        int2 at = int2(i * apart + int(h * float(apart) * 0.7), foot + int((hm_hash(i, seed + 3) - 0.5) * 12.0));
        float big = 0.6 + 0.6 * hm_hash(i, seed + 7);
        // In a low window one that would show only its foot stays out.
        if (float(at.y - H.top) < float(tall) * big * 0.7) continue;
        int tone = hm_heap(H, p, at, int(float(wide) * big), int(float(tall) * big), seed + i * 17, true);
        if (tone > 0) c = hm_cloudcolor(H, tone, far);
    }
    return c;
}

// MARK: The corgi's meadow

static float3 hm_meadow(thread const HMPlace &H) {
    int2 p = H.p;
    int side = H.S.side > 0.0 ? 1 : -1;
    float3 c = hm_sky(H, -22, 2);
    c = hm_clouds(H, c, -44, 74, 50, 24, 11, 40, 0.10);
    c = hm_clouds(H, c, -29, 46, 24, 7, 23, 64, 0.42);
    // Hills one behind another, their hedges and their trees.
    for (int L = 0; L < 3; L++) {
        const float3 grass[3] = { float3(126, 170, 128), float3(112, 168, 84), float3(98, 164, 62) };
        const float wide[3] = { 34.0, 42.0, 58.0 }, tall[3] = { 13.0, 15.0, 13.0 }, far[3] = { 0.62, 0.36, 0.14 };
        const int foot[3] = { -19, -10, 0 };
        float seed = 2.7 + float(L) * 5.3;
        int top = foot[L] - hm_ridge(p.x, wide[L], tall[L], seed);
        // Trees along the ridge.
        int sp = 13 - L * 2 + (L == 2 ? 14 : 0);
        int id = int(floor(float(p.x) / float(sp)));
        for (int k = -1; k <= 1; k++) {
            int i = id + k;
            if (hm_hash(i, 70 + L) > (L == 2 ? 0.34 : 0.55)) continue;
            int x = i * sp + int(hm_hash(i, 80 + L) * float(sp - 2));
            int size = 5 + L * 3 + int(hm_hash(i, 90 + L) * 3.0);
            int base = foot[L] - hm_ridge(x, wide[L], tall[L], seed) + 1;
            if (L == 2 && abs(x) < 26) continue;
            int tone = hm_heap(H, p, int2(x, base - size / 3), size + 2, size + 1, i * 7 + L, false);
            const float3 leaf[4] = { float3(0), float3(38, 92, 56), float3(62, 126, 58), float3(112, 168, 72) };
            if (tone > 0) c = hm_hour(H, leaf[tone], far[L]);
            else if (p.x == x && p.y > base - size / 3 && p.y <= base) c = hm_hour(H, float3(84, 62, 48), far[L]);
        }
        if (p.y < top) continue;
        int slope = hm_ridge(p.x + side * 3, wide[L], tall[L], seed) - hm_ridge(p.x - side * 3, wide[L], tall[L], seed);
        float3 g = grass[L];
        // The side toward the sun, a mown stripe, and the shade at its foot.
        float lift = float(slope) * -0.10 - float(p.y - top) * 0.035 + (hm_weave(p) - 0.5) * 0.30;
        g *= lift > 0.06 ? 1.13 : lift < -0.42 ? 0.87 : 1.0;
        if (p.y == top) g = g * 1.22 + 10.0;
        // A hedge line between fields.
        int hedge = top + 5 + int(float(p.x + 200) * 0.12) % 9;
        if (L < 2 && p.y == hedge && hm_hash(p.x, L) > 0.12) g *= 0.74;
        c = hm_hour(H, min(g, 255.0), far[L]);
    }
    // The cottage: thatch, warm walls, a round door, and smoke when the day is low.
    {
        int hx = H.left + 27, hy = -10 - hm_ridge(hx, 42.0, 15.0, 8.0) + 4;
        int2 q = p - int2(hx, hy);
        if (q.y <= 0 && q.y > -6 && abs(q.x) <= 7) {
            float3 w = float3(236, 220, 188);
            if (q.x * side < -3) w *= 0.84;
            if (abs(q.x - 1) <= 1 && q.y > -5) w = float3(74, 122, 92);
            bool pane = (q.x == -5 || q.x == -4 || q.x == 5 || q.x == 4) && (q.y == -3 || q.y == -2);
            c = hm_hour(H, w, 0.22);
            if (pane) c = mix(hm_hour(H, float3(108, 132, 150), 0.2), wk_lab(float3(255, 206, 112)), 1.0 - H.day);
        }
        if (q.y <= -6 && q.y >= -12 && abs(q.x) <= 9 - (-6 - q.y)) {
            float3 r = (q.x + q.y * 3) % 4 == 0 ? float3(168, 122, 70) : float3(194, 146, 84);
            if (q.y == -12 || q.y == -11) r *= 1.12;
            if (q.y == -6) r *= 0.76;
            c = hm_hour(H, r, 0.20);
        }
        if (q.x >= 3 && q.x <= 5 && q.y < -9 && q.y >= -15) c = hm_hour(H, q.x == 3 ? float3(150, 104, 88) : float3(176, 126, 104), 0.2);
        // Smoke.
        int up = -16 - q.y;
        if (up >= 0 && up < 24) {
            float s = float(up) * 0.34 - float(H.step) * 0.11;
            int sx = 4 + int(round(sin(s) * (0.6 + float(up) * 0.09) + float(up) * 0.22));
            int w = up / 8;
            if (abs(q.x - sx) <= w && hm_weave(p + int2(0, H.step / 3)) > float(up) / 26.0) c = mix(c, H.K.lit, 0.62);
        }
    }
    // The meadow he lies in.
    int turf = -3 - hm_ridge(p.x, 24.0, 4.0, 31.0);
    if (p.y >= turf) {
        float3 g = float3(92, 160, 54);
        float near = float(p.y - turf) / max(float(H.bottom - turf), 1.0);
        float patch = sk_noise(float2(p.x, p.y * 2.6) / 9.0 + 3.0) + (hm_weave(p) - 0.5) * 0.35;
        g = patch > 0.62 ? float3(112, 178, 62) : patch < 0.36 ? float3(72, 140, 52) : g;
        g *= 1.0 - 0.22 * near;
        // Blades catching the light.
        if (hm_hash(p.x, p.y) > 0.92) g = g * 1.2 + 8.0;
        if (p.y == turf) g = hm_hash(p.x, 7) > 0.4 ? float3(138, 196, 76) : g;
        c = hm_hour(H, min(g, 255.0), 0.0);
    } else if (p.y >= turf - 2 && hm_hash(p.x, 19) > (p.y == turf - 1 ? 0.45 : 0.78)) {
        c = hm_hour(H, float3(116, 178, 66), 0.0);
    }
    return c;
}

/// Dandelions, yellow ones and clocks, standing in the meadow: behind the corgi, and in front.
static float3 hm_dandelions(thread const HMPlace &H, float3 c, int row0, int row1, int apart, int seed) {
    int2 p = H.p;
    int id = int(floor(float(p.x) / float(apart)));
    for (int k = -1; k <= 1; k++) {
        int i = id + k;
        float h = hm_hash(i, seed);
        if (h > 0.72) continue;
        int x = i * apart + int(hm_hash(i, seed + 1) * float(apart));
        int foot = row0 + int(hm_hash(i, seed + 2) * float(row1 - row0 + 1));
        int tall = 6 + int(hm_hash(i, seed + 3) * 8.0);
        int lean = ((H.step / 9 + i * 3) % 14) < 2 ? 1 : 0;
        int2 q = p - int2(x, foot);
        if (q.y <= 0 && q.y > -tall && q.x == (q.y < -tall / 2 ? lean : 0)) c = hm_hour(H, float3(70, 128, 48), 0.0);
        // A leaf or two at its foot.
        if (q.y <= 0 && q.y >= -2 && (q.x == 2 - q.y || q.x == -2 + q.y)) c = hm_hour(H, float3(78, 144, 50), 0.0);
        int2 e = q - int2(lean, -tall);
        if (h < 0.34) {
            // Yellow.
            if (abs(e.x) <= 2 && abs(e.y) <= 1 && abs(e.x) + abs(e.y) < 3) c = hm_hour(H, e.y < 0 || (e.x == 0 && e.y == 0) ? float3(255, 218, 64) : float3(238, 166, 36), 0.0);
        } else {
            // A clock: a ball of seeds, thin at its edge.
            float r = length(float2(e));
            if (r < 1.2) c = hm_hour(H, float3(196, 190, 170), 0.0);
            else if (r < 3.7 && ((e.x + e.y) & 1) == 0) c = mix(c, H.K.lit, 0.92);
            else if (r < 3.2) c = mix(c, H.K.lit, 0.42);
        }
    }
    return c;
}

// MARK: The whale's sea

/// Water from `horizon` down: bands that widen as they come, the sky in them, and the light's path.
static float3 hm_sea(thread const HMPlace &H, int horizon, float3 deep, float3 shallow) {
    int2 p = H.p;
    float d = float(p.y - horizon) / 40.0;
    float3 c = hm_hour(H, mix(shallow, deep, saturate(d * 1.5 + (hm_weave(p) - 0.5) * 0.24)), 0.0);
    c = mix(c, H.K.hor, 0.55 * exp(-d * 7.0));
    c = mix(c, H.K.mid, 0.16);
    // Swell: short flat runs, longer and further apart the nearer they are.
    int gap = 2 + (p.y - horizon) / 9;
    int row = p.y - horizon;
    int run = 5 + row / 3;
    int slide = (H.step / (5 + (row * 7) % 5)) * ((row & 1) == 0 ? 1 : -1);
    int cell = int(floor(float(p.x + slide + row * 13) / float(run)));
    float h = hm_hash(cell, row);
    if (row % gap == 0) {
        if (h > 0.72) c = mix(c, H.K.hor, 0.34);
        else if (h < 0.22) c.x *= 0.88;
    }
    // The sun's path, or the moon's.
    bool moon = H.night > 0.5;
    float lightSide = moon ? H.S.moonSide : H.S.side;
    float amount = moon ? wk_moonlight(H.S) : saturate(1.0 - H.S.elev / 34.0) * step(-2.0, H.S.elev);
    float x = lightSide > 0.0 ? float(H.right) - 26.0 : float(H.left) + 26.0;
    float wide = 4.0 + float(row) * 0.34;
    if (amount > 0.05 && abs(float(p.x) - x) < wide && hm_hash(cell + 90, row + H.step / 7) > 0.46) {
        c = mix(c, moon ? wk_lab(float3(206, 214, 236)) : H.K.glow, 0.72 * amount);
    }
    return c;
}

static float3 hm_ocean(thread const HMPlace &H) {
    int2 p = H.p;
    const int horizon = -13;
    float3 c = hm_sky(H, horizon, 2);
    c = hm_clouds(H, c, -32, 88, 66, 34, 41, 44, 0.06);
    c = hm_clouds(H, c, -17, 50, 32, 9, 57, 70, 0.40);
    // Islands far off.
    int isle = hm_ridge(p.x, 17.0, 17.0, 4.4) - 9;
    if (p.y < horizon && isle > 0 && p.y >= horizon - isle) c = hm_hour(H, float3(96, 138, 142), 0.62);
    if (p.y < horizon) return c;
    return hm_sea(H, horizon, float3(18, 78, 138), float3(58, 146, 190));
}

/// Foam where an animal lifts out of the water: `half` columns either side of it.
static float3 hm_foam(thread const HMPlace &H, float3 c, int middle, int reach) {
    int2 q = H.p - int2(middle, 0);
    float u = float(q.x) / float(reach);
    if (abs(u) > 1.25 || q.y < -1 || q.y > 5) return c;
    int beat = H.step / 5;
    float h = hm_hash(q.x / 2 + 60 + beat % 7, q.y + 9);
    int line = int(round(1.6 * sqrt(saturate(1.0 - u * u))));
    if (q.y == line && h > 0.20) return mix(c, H.K.lit, 0.85);
    if (q.y == line + 1 && h > 0.55) return mix(c, H.K.lit, 0.55);
    if (q.y == line + 3 && h > 0.62 && abs(u) < 1.0) return mix(c, H.K.hor, 0.45);
    if (q.y > line && q.y < line + 5) c.x *= 0.90;
    return c;
}

// MARK: The wren's wood

/// Leaves massed overhead: rows from the top down to a ragged edge at `foot`. 0 for none, then 1 to 3
/// from shade to light.
static int hm_canopy(thread const HMPlace &H, int2 p, int foot, float ragged, float seed) {
    int edge = foot + int((sk_noise(float2(float(p.x) / 11.0 + seed, seed)) - 0.5) * ragged * 2.0
                        + (sk_noise(float2(float(p.x) / 3.1 + seed, seed + 4.0)) - 0.5) * 7.0);
    if (p.y > edge) return 0;
    // Clumps that hang over one another, each lit on its top: the lowest that covers a pixel is in front.
    float2 u = float2(p) / float2(7.5, 5.5);
    float lit = -0.4, front = -1e4;
    for (int j = -1; j <= 2; j++) for (int i = -1; i <= 1; i++) {
        float2 id = floor(u) + float2(float(i), float(j));
        float2 m = id + 0.5 + (float2(sk_hash(id + seed), sk_hash(id + seed + 19.0)) - 0.5) * 0.9;
        float2 d = (u - m) / (0.72 + 0.30 * sk_hash(id + seed + 7.0));
        d.x += (hm_hash(p.y, int(id.x)) - 0.5) * 0.30;
        float k = length(d);
        if (k > 1.0 || m.y < front) continue;
        front = m.y;
        lit = -d.y * 0.62 + d.x * H.S.side * 0.34 + (sk_hash(id + seed + 3.0) - 0.5) * 0.50;
    }
    if (edge - p.y < 2) lit += 0.12;
    lit += (hm_hash(p.x, p.y) - 0.5) * 0.36;
    return lit > 0.36 ? 3 : lit > -0.10 ? 2 : 1;
}

static float3 hm_wood(thread const HMPlace &H) {
    int2 p = H.p;
    int side = H.S.side > 0.0 ? 1 : -1;
    const int floorAt = 15;
    // The light between the trees.
    float up = saturate(float(floorAt - p.y) / 75.0);
    float glade = exp(-pow(float(p.x + 4) / 40.0, 2.0));
    float3 c = mix(H.K.hor, H.K.mid, floor(up * 7.0 + hm_weave(p) * 0.4) / 9.0);
    c = mix(c, hm_hour(H, float3(196, 220, 150), 0.0), 0.55);
    c = mix(c, H.K.glow, 0.30 * floor(glade * 4.0 + 0.5) / 4.0);
    if (H.night > 0.5) c.x *= 0.72 + 0.35 * floor(glade * 4.0 + 0.5) / 4.0;
    const float3 bark[4] = { float3(120, 142, 116), float3(94, 108, 84), float3(92, 78, 60), float3(82, 62, 48) };
    const float3 shade[4] = { float3(108, 146, 98), float3(66, 118, 66), float3(44, 96, 48), float3(30, 74, 40) };
    const float3 leaf[4] = { float3(140, 178, 112), float3(98, 156, 74), float3(74, 136, 54), float3(58, 116, 46) };
    const float3 light[4] = { float3(176, 206, 132), float3(146, 194, 92), float3(126, 182, 70), float3(108, 164, 60) };
    for (int L = 0; L < 3; L++) {
        const int apart[3] = { 11, 19, 37 }, thick[3] = { 2, 4, 8 };
        const float far[3] = { 0.60, 0.36, 0.14 };
        int id = int(floor(float(p.x) / float(apart[L])));
        for (int k = -1; k <= 1; k++) {
            int i = id + k;
            if (hm_hash(i, 300 + L) > 0.82) continue;
            int x = i * apart[L] + int(hm_hash(i, 310 + L) * float(apart[L] - thick[L]));
            // The clearing is behind the bird.
            if (L == 2 && x > -22 && x < 52) continue;
            int lean = int(float(p.y) * (hm_hash(i, 320 + L) - 0.5) * 0.10);
            int w = thick[L] + int(hm_hash(i, 330 + L) * 2.0);
            int root = p.y > floorAt - 4 + L * 3 ? (p.y - (floorAt - 4 + L * 3)) / 2 : 0;
            int q = p.x - x - lean;
            if (q < -root || q >= w + root || p.y > floorAt + 3 + L * 5) continue;
            float3 b = bark[L];
            bool litEdge = side > 0 ? q >= w - max(1, w / 4) : q < max(1, w / 4);
            bool darkEdge = side > 0 ? q < max(1, w / 4) : q >= w - max(1, w / 4);
            b *= litEdge ? 1.26 : darkEdge ? 0.80 : 1.0;
            if (L > 0 && hm_hash(q + i * 9, p.y / 4 + (q & 1) * 7) > 0.74) b *= 0.84;
            c = hm_hour(H, b, far[L]);
        }
        // The leaves of these trees, and what grows at their feet.
        int tone = hm_canopy(H, p, -48 + (L == 0 ? 10 : L == 1 ? 1 : -9), 9.0, 3.0 + float(L) * 7.7);
        if (tone > 0) c = hm_hour(H, tone == 3 ? light[L] : tone == 2 ? leaf[L] : shade[L], far[L] * 0.9);
        int grow = floorAt - 2 + L * 5 - hm_ridge(p.x, 9.0 + float(L) * 3.0, 8.0 + float(L) * 2.0, 50.0 + float(L));
        if (p.y >= grow) {
            float d = float(p.y - grow);
            float v = d * -0.09 + (hm_hash(p.x, p.y + L * 50) - 0.5) * 0.9 + 0.32;
            c = hm_hour(H, v > 0.30 ? light[L] : v > -0.25 ? leaf[L] : shade[L], far[L] * 0.8);
        }
    }
    // Sunlight coming down through a gap, in a day that has any.
    if (H.day > 0.3 || H.low > 0.4) {
        float s = float(p.x) - float(side) * float(-p.y) * 0.62;
        float ray = sk_noise(float2(s / 7.0 + 2.0, 1.0));
        if (ray > 0.62 && p.y < floorAt + 6) c = mix(c, H.K.lit, 0.16 * (1.0 - 0.4 * H.low));
    }
    // The floor.
    int turf = floorAt + 11 - hm_ridge(p.x, 15.0, 4.0, 77.0);
    if (p.y >= turf) {
        float v = hm_hash(p.x, p.y);
        float3 g = v > 0.86 ? float3(128, 172, 72) : v > 0.3 ? float3(70, 122, 50) : float3(54, 102, 46);
        if (p.y == turf && hm_hash(p.x, 3) > 0.5) g = float3(118, 166, 68);
        c = hm_hour(H, g, 0.0);
    }
    // The tree its twig grows from.
    {
        int x = 38 + int(sin(float(p.y) * 0.07) * 1.6), root = p.y > 14 ? (p.y - 14) * (p.y - 14) / 30 : 0;
        int q = p.x - x, w = 19;
        if (q >= -root && q < w + root) {
            float u = float(q) / float(w);
            float3 b = float3(116, 88, 66);
            float turn = side > 0 ? u : 1.0 - u;
            b *= turn > 0.78 ? 1.26 : turn > 0.52 ? 1.08 : turn > 0.20 ? 0.90 : 0.70;
            int groove = (q + int(sk_noise(float2(float(p.y) / 9.0, float(q / 4))) * 4.0)) % 4;
            if (groove == 0 && hm_hash(q, p.y / 5) > 0.24) b *= 0.76;
            // Moss, on the side away from the sun and at its foot.
            if (hm_hash(p.x / 2, p.y / 2) + (1.0 - turn) * 0.55 + saturate(float(p.y) / 34.0) * 0.5 > 1.18) b = hm_hash(p.x, p.y) > 0.5 ? float3(110, 150, 62) : float3(82, 124, 52);
            // A dark collar where the twig comes out.
            if (q >= 0 && q < 4 && p.y >= 1 && p.y <= 6) b *= 0.72;
            c = hm_hour(H, b, 0.0);
        }
    }
    // Leaves close by, over the top of the window.
    int near = hm_canopy(H, p, H.top + 13 + abs(p.x - 6) / 6, 7.0, 41.0);
    if (near > 0) c = hm_hour(H, near == 3 ? float3(98, 156, 58) : near == 2 ? float3(62, 118, 48) : float3(36, 82, 42), 0.0);
    // Fireflies.
    if (H.night > 0.5) {
        for (int i = 0; i < 9; i++) {
            float t = float(H.step) / 8.0 * (0.16 + 0.1 * hm_hash(i, 1)) + float(i) * 2.4;
            int2 at = int2(int(-34.0 + hm_hash(i, 2) * 78.0 + sin(t) * 7.0), int(-22.0 + hm_hash(i, 3) * 40.0 + sin(t * 1.7) * 4.0));
            float on = sin(t * 3.1 + float(i));
            if (all(p == at) && on > -0.2) c = wk_lab(on > 0.4 ? float3(255, 236, 140) : float3(190, 180, 90));
        }
    }
    return c;
}

// MARK: The crow's sky

static float3 hm_above(thread const HMPlace &H) {
    int2 p = H.p;
    float3 c = hm_sky(H, 6, 1);
    // The Milky Way.
    if (H.K.stars > 0.1) {
        float s = float(p.x) * 0.55 + float(p.y) + 34.0;
        float band = exp(-pow((s + (sk_noise(float2(p) / 13.0) - 0.5) * 22.0) / 15.0, 2.0)) * sk_noise(float2(p) / 6.0 + 20.0);
        float k = floor(band * 6.0 + hm_weave(p) * 0.8) / 6.0;
        c = mix(c, wk_lab(float3(120, 112, 190)), 0.40 * k * H.K.stars);
        if (hm_hash(p.x + 9, p.y + 77) > 1.0 - 0.075 * band) c = mix(c, float3(0.86, 0.0, -0.02), 0.55 * H.K.stars);
        // A star falls now and then.
        int turn = H.step / 120, now = H.step % 120;
        if (now < 9) {
            int2 q = p - int2(-40 + int(hm_hash(turn, 4) * 60.0) + now * 4, H.top + 8 + int(hm_hash(turn, 5) * 20.0) + now * 2);
            if (q.x <= 0 && q.x > -9 && q.y == q.x / 2) c = mix(c, float3(0.95, 0.0, 0.0), 1.0 + float(q.x) / 9.0);
        }
    }
    // A floor of cloud, one bank behind another.
    for (int L = 0; L < 4; L++) {
        const int foot[4] = { 10, 17, 26, 40 }, apart[4] = { 17, 25, 36, 48 }, wide[4] = { 30, 44, 60, 80 }, tall[4] = { 12, 16, 21, 28 }, slow[4] = { 90, 60, 36, 22 };
        const float far[4] = { 0.62, 0.40, 0.16, 0.0 };
        int2 q = p;
        q.x += H.step / slow[L] + L * 11;
        if (q.y >= foot[L] - 1) c = hm_cloudcolor(H, 1, far[L]);
        int id = int(floor(float(q.x) / float(apart[L])));
        int best = 0;
        for (int k = -2; k <= 2; k++) {
            int i = id + k;
            float h = hm_hash(i, 400 + L);
            int2 at = int2(i * apart[L] + int(h * 9.0), foot[L]);
            float big = 0.62 + 0.55 * hm_hash(i, 410 + L);
            int tone = hm_heap(H, q, at, wide[L], int(float(tall[L]) * big), 500 + i * 13 + L * 91, true);
            if (tone > 0) best = tone;
        }
        if (best > 0) c = hm_cloudcolor(H, best, far[L]);
    }
    return c;
}

// MARK: The dolphin's lagoon

/// A tall rock standing in the sea, green on top.
static float3 hm_rock(thread const HMPlace &H, float3 c, int middle, int half_, int tall, int foot, int seed, float far) {
    int2 q = H.p - int2(middle, foot);
    if (abs(q.x) > half_ * 2 + 9 || q.y > 0 || q.y < -tall - 14) return c;
    float up = float(-q.y) / float(tall);
    if (up <= 1.0) {
        // Undercut where the water meets it, bulging above.
        float w = float(half_) * (1.12 - 0.34 * up + 0.10 * sin(up * 5.0 + float(seed))) + (sk_noise(float2(float(q.y) / 3.0, float(seed) + (q.x > 0 ? 5.0 : 0.0))) - 0.5) * 4.0;
        if (up < 0.10) w -= 1.5;
        if (abs(float(q.x)) <= w) {
            float turn = float(q.x) / max(w, 1.0) * H.S.side;
            float3 r = turn > 0.45 ? float3(232, 214, 180) : turn > -0.15 ? float3(196, 178, 152) : float3(140, 130, 132);
            float streak = sk_noise(float2(float(q.x) / 1.6 + float(seed), float(q.y) / 11.0));
            if (streak > 0.66) r *= 0.80; else if (streak < 0.26) r *= 1.08;
            if (up < 0.10) r *= 0.66;
            // Green hanging in its cracks.
            if (sk_noise(float2(float(q.x) / 3.0, float(q.y) / 5.0) + float(seed)) + up * 0.32 > 0.90) r = turn > 0.1 ? float3(104, 156, 66) : float3(56, 112, 62);
            c = hm_hour(H, min(r, 255.0), far);
        }
    }
    // Its top is a thin, uneven cover of trees that runs down one shoulder.
    for (int k = -2; k <= 2; k++) {
        int size = max(half_ * 2 / 3, 4) + int(hm_hash(seed, k + 8) * 3.0);
        int drop = int(abs(float(k)) * 1.4) + (k == (seed % 2 == 0 ? 2 : -2) ? tall / 5 : 0);
        int tone = hm_heap(H, H.p, int2(middle + k * half_ * 2 / 5, foot - tall + 1 + drop), size + 2, size * 2 / 3 + 1, seed * 7 + k, false);
        if (tone > 0) c = hm_hour(H, tone == 3 ? float3(136, 188, 74) : tone == 2 ? float3(80, 146, 64) : float3(42, 102, 62), far);
    }
    return c;
}

static float3 hm_lagoon(thread const HMPlace &H) {
    int2 p = H.p;
    const int horizon = -10;
    float3 c = hm_sky(H, horizon, 2);
    c = hm_clouds(H, c, -38, 80, 44, 20, 71, 46, 0.10);
    c = hm_clouds(H, c, -15, 44, 26, 7, 83, 70, 0.42);
    if (p.y >= horizon) {
        c = hm_sea(H, horizon, float3(10, 128, 158), float3(92, 208, 204));
        // The sand shows through where it's shallow, and the reef.
        float near = float(p.y - horizon);
        float bed = sk_noise(float2(float(p.x) / 15.0, near / 4.5) + 5.0);
        if (near > 5.0 && bed > 0.66) c = mix(c, hm_hour(H, float3(168, 236, 208), 0.0), 0.55);
        else if (near > 9.0 && bed < 0.24) c = mix(c, hm_hour(H, float3(18, 92, 118), 0.0), 0.60);
    }
    c = hm_rock(H, c, -33, 6, 17, horizon + 1, 3, 0.52);
    c = hm_rock(H, c, 27, 8, 11, horizon + 1, 5, 0.58);
    c = hm_rock(H, c, H.right - 9, 13, 43, horizon + 5, 8, 0.12);
    c = hm_rock(H, c, H.left + 5, 9, 29, horizon + 3, 12, 0.26);
    // Their feet in the water.
    if (p.y >= horizon + 5 && p.y < horizon + 13 && abs(p.x - (H.right - 9)) < 14 - (p.y - horizon - 5) / 2 && hm_hash(p.x / 4, p.y) > 0.3) c.x *= 0.86;
    if (p.y == horizon + 6 && abs(p.x - (H.right - 9)) < 13 && hm_hash(p.x / 2, H.step / 8) > 0.35) c = mix(c, H.K.lit, 0.7);
    if (p.y == horizon + 4 && abs(p.x - (H.left + 5)) < 9 && hm_hash(p.x / 2, H.step / 8 + 3) > 0.35) c = mix(c, H.K.lit, 0.6);
    return hm_foam(H, c, 0, 15);
}

// MARK: The wolf's valley

/// A fir, `tall` rows from its foot at `at`. 0 for none, 1 in shade, 2 its boughs, 3 their light side, 4 snow, 5 its trunk.
static int hm_fir(thread const HMPlace &H, int2 p, int2 at, int tall, int seed) {
    int2 q = p - at;
    if (q.y > 0 || q.y < -tall) return 0;
    if (q.y > -max(tall / 9, 1)) return q.x == 0 || (tall > 16 && q.x == 1) ? 5 : 0;
    int down = tall + q.y;
    int tier = max(tall / 5, 3), in_ = down % tier;
    float w = float(down) * 0.27 + float(in_) * 0.42 - 0.6;
    float drop = (hm_hash(q.x + seed, down / tier) - 0.5) * 1.6;
    if (abs(float(q.x)) > w + drop) return 0;
    if (in_ <= (tall > 22 ? 1 : 0) && down > 1 && hm_hash(q.x + seed * 3, down) > (tall > 14 ? 0.35 : 0.62)) return 4;
    float turn = float(q.x) * H.S.side / max(w, 1.0);
    return turn > 0.30 ? 3 : turn > -0.35 ? 2 : 1;
}

static float3 hm_firs(thread const HMPlace &H, float3 c, int foot, int apart, int tall, int seed, float far, int clear) {
    int2 p = H.p;
    int id = int(floor(float(p.x) / float(apart)));
    const float3 tones[6] = { float3(0), float3(30, 62, 72), float3(44, 86, 84), float3(74, 122, 104), float3(232, 242, 250), float3(74, 58, 54) };
    for (int k = -2; k <= 2; k++) {
        int i = id + k;
        if (hm_hash(i, seed) > 0.86) continue;
        int x = i * apart + int(hm_hash(i, seed + 1) * float(apart));
        if (abs(x) < clear) continue;
        int size = int(float(tall) * (0.62 + 0.55 * hm_hash(i, seed + 2)));
        int tone = hm_fir(H, p, int2(x, foot + int(hm_hash(i, seed + 3) * 3.0)), size, i * 5 + seed);
        if (tone > 0) c = hm_hour(H, tones[tone], far);
    }
    return c;
}

/// Peaks: how high the rock stands over a column.
static float hm_peak(float x, float seed) {
    float a = 1.0 - abs(fract(x / 46.0 + seed) * 2.0 - 1.0), b = 1.0 - abs(fract(x / 19.0 + seed * 2.3) * 2.0 - 1.0);
    return pow(a, 1.15) * (0.70 + 0.5 * hm_hash(int(floor(x / 46.0 + seed)), 7)) + b * 0.17 + sk_noise(float2(x / 4.0, seed)) * 0.09;
}

static float3 hm_valley(thread const HMPlace &H) {
    int2 p = H.p;
    float3 c = hm_sky(H, -16, 1);
    // The lights in the north.
    if (H.night > 0.3) {
        for (int b = 0; b < 2; b++) {
            float t = float(H.step) / 8.0;
            float x = float(p.x) + sin(float(p.y) * 0.05) * 3.0;
            float foot = -43.0 - float(b) * 13.0 + sin(x * 0.055 + t * 0.05 + float(b) * 2.0) * 7.0 + sin(x * 0.13 - t * 0.07) * 2.6;
            float up = foot - float(p.y);
            float tall = 15.0 + 11.0 * sk_noise(float2(x / 5.0 + t * 0.12, float(b) * 9.0));
            if (up >= 0.0 && up < tall) {
                float k = 1.0 - up / tall;
                float ray = 0.55 + 0.45 * sk_noise(float2(x / 1.7, t * 0.10 + float(b)));
                float a = floor(k * ray * 5.0 + 0.5) / 5.0;
                float3 light = mix(wk_lab(float3(120, 88, 220)), wk_lab(float3(70, 236, 172)), smoothstep(0.15, 0.62, k));
                if (up < 1.0) light = wk_lab(float3(196, 255, 214));
                c = mix(c, light, 0.62 * a * H.night * smoothstep(0.0, 14.0, min(float(p.x - H.left), float(H.right - p.x)) + 6.0));
            }
        }
    } else {
        c = hm_clouds(H, c, -50, 84, 46, 15, 91, 50, 0.16);
    }
    // Mountains: a pale range, then a nearer one.
    for (int L = 0; L < 2; L++) {
        const float tall[2] = { 34.0, 27.0 }, seed[2] = { 0.37, 0.81 }, far[2] = { 0.52, 0.27 };
        int top = -11 - int(hm_peak(float(p.x), seed[L]) * tall[L]);
        if (p.y < top) continue;
        float slope = hm_peak(float(p.x) + 2.0, seed[L]) - hm_peak(float(p.x) - 2.0, seed[L]);
        // The faces turn with the ridge, and their edge wanders as it comes down.
        float down = float(p.y - top);
        float wander = (sk_noise(float2(float(p.x) / 3.0, float(p.y) / 4.0) + seed[L] * 20.0) - 0.5) * 0.12;
        bool lit = (slope + wander * (1.0 + down * 0.05)) * H.S.side < 0.0;
        float snow = 17.0 + (sk_noise(float2(float(p.x) / 2.6, seed[L] * 9.0)) - 0.5) * 17.0 - float(L) * 5.0;
        float3 r = down < snow ? (lit ? float3(250, 252, 255) : float3(164, 190, 224)) : (lit ? float3(136, 146, 164) : float3(92, 108, 138));
        if (down >= snow && sk_noise(float2(float(p.x) / 1.6, float(p.y) / 5.0) + 9.0) > 0.70) r = lit ? float3(232, 240, 250) : float3(150, 176, 210);
        c = hm_hour(H, r, far[L]);
    }
    c = hm_firs(H, c, -8, 5, 11, 601, 0.46, 0);
    if (p.y >= -9) c = hm_hour(H, float3(206, 222, 240), 0.34);
    c = hm_firs(H, c, -4, 8, 19, 621, 0.20, 0);
    // The snow he sits on.
    int drift = -3 - hm_ridge(p.x, 21.0, 5.0, 13.0);
    if (p.y >= drift) {
        float roll = sk_noise(float2(float(p.x) / 19.0, float(p.y) / 4.0) + 7.0) + (hm_weave(p) - 0.5) * 0.10;
        float3 s = roll > 0.64 ? float3(196, 214, 238) : roll < 0.24 ? float3(255, 255, 255) : float3(228, 238, 250);
        if (p.y == drift) s = float3(255, 255, 255);
        // His shadow.
        float2 d = (float2(p) - float2(-float(H.S.side) * 6.0, 1.0)) / float2(23.0, 2.6);
        if (dot(d, d) < 1.0 && p.y >= 0) s = float3(164, 188, 222);
        if (hm_hash(p.x + H.step / 24, p.y) > 0.991) s = float3(255, 255, 255);
        c = hm_hour(H, s, 0.0);
    }
    c = hm_firs(H, c, 4, 30, 52, 643, 0.0, 34);
    // Snow coming down.
    for (int L = 0; L < (H.day > 0.6 ? 1 : 3); L++) {
        int gap = 15 - L * 2, fall = H.step * (L + 1) / 5;
        int2 q = int2(p.x + int(round(sin(float(p.y - fall) * 0.16 + float(L)) * 1.6)) + fall / 4, p.y - fall);
        int2 g = int2(floor(float2(q) / float(gap)));
        int2 at = g * gap + int2(int(hm_hash(g.x, g.y + L * 40) * float(gap)), int(hm_hash(g.x + 50, g.y + L * 40) * float(gap)));
        if (all(q == at) && hm_hash(g.x + 9, g.y + L) > 0.35) c = mix(c, hm_hour(H, float3(255), 0.0), 0.60 + 0.2 * float(L));
    }
    return c;
}

// MARK: The lion's plain

/// An acacia: a flat crown on a leaning, forked trunk. `s` is how big, 1 about twenty rows.
static float3 hm_acacia(thread const HMPlace &H, float3 c, int2 at, float s, int seed, float far) {
    float2 q = (float2(H.p - at)) / s;
    if (abs(q.x) > 21.0 || q.y > 0.5 || q.y < -26.0) return c;
    // The trunk goes up, then forks to hold the crown.
    float w = 1.1 + max(q.y + 4.0, 0.0) * 0.22;
    float stem = -q.y * 0.10;
    bool wood = q.y > -10.0 ? abs(q.x - stem) < w : (abs(q.x - (stem + (-q.y - 10.0) * 0.95)) < 0.85 || abs(q.x - (stem - (-q.y - 10.0) * 0.85)) < 0.85 || abs(q.x - stem) < 0.6);
    if (wood && q.y > -18.0) c = hm_hour(H, (q.x - stem) * H.S.side > 0.2 ? float3(138, 100, 72) : float3(92, 66, 56), far);
    const float3 crown[4] = { float3(0), float3(70, 88, 46), float3(108, 124, 54), float3(162, 166, 74) };
    for (int k = 0; k < 3; k++) {
        const int dx[3] = { -8, 9, 0 }, dy[3] = { -15, -14, -18 }, wide[3] = { 21, 20, 30 };
        int tone = hm_heap(H, H.p, at + int2(float2(float(dx[k]), float(dy[k])) * s), int(float(wide[k]) * s), max(int(6.0 * s), 3), seed + k, true);
        if (tone > 0) c = hm_hour(H, crown[tone], far);
    }
    return c;
}

static float3 hm_blades(thread const HMPlace &H, float3 c, int foot, int apart, int tall, int seed, int clear) {
    int2 p = H.p;
    int id = int(floor(float(p.x) / float(apart)));
    for (int k = -2; k <= 2; k++) {
        int i = id + k;
        int x = i * apart + int(hm_hash(i, seed) * float(apart));
        if (abs(x) < clear) continue;
        int high = int(float(tall) * (0.45 + 0.75 * hm_hash(i, seed + 1)));
        int up = foot - p.y;
        if (up < 0 || up > high) continue;
        float u = float(up) / float(max(high, 1));
        float wind = sin(float(H.step) / 8.0 * 0.9 + float(x) * 0.09);
        int bend = int(round(u * u * ((hm_hash(i, seed + 2) - 0.5) * 7.0 + wind * 1.3)));
        if (p.x != x + bend) continue;
        bool head = up > high - 3 && hm_hash(i, seed + 3) > 0.5;
        c = hm_hour(H, head ? float3(250, 222, 150) : u > 0.55 ? float3(228, 190, 100) : u > 0.2 ? float3(196, 150, 72) : float3(152, 112, 58), 0.0);
    }
    return c;
}

static float3 hm_plain(thread const HMPlace &H) {
    int2 p = H.p;
    const int horizon = -15;
    float3 c = hm_sky(H, horizon, 2);
    c = hm_clouds(H, c, -46, 96, 52, 13, 101, 56, 0.12);
    c = hm_clouds(H, c, -25, 58, 34, 6, 113, 80, 0.40);
    // One flat-topped mountain, a long way off.
    {
        float x = float(p.x + 40);
        float h = 17.0 * smoothstep(38.0, 15.0, abs(x)) + sk_noise(float2(x / 6.0, 2.0)) * 2.6 - 1.0;
        int top = horizon - int(h);
        if (h > 0.5 && p.y >= top && p.y < horizon) {
            bool cap = p.y < top + 3 + int(sk_noise(float2(x / 2.0, 8.0)) * 4.0) && h > 12.0;
            c = hm_hour(H, cap ? float3(236, 236, 240) : sk_noise(float2(x / 3.0, float(p.y) / 6.0)) > 0.58 ? float3(116, 120, 146) : float3(136, 138, 158), 0.56);
        }
        int hills = horizon - hm_ridge(p.x, 26.0, 8.0, 6.0) + 2;
        if (p.y >= hills) c = hm_hour(H, float3(150, 152, 118), 0.50);
    }
    if (p.y >= horizon) {
        float d = float(p.y - horizon) / 32.0;
        float v = sk_noise(float2(float(p.x) / (7.0 + d * 12.0), float(p.y) / 1.7)) + (hm_weave(p) - 0.5) * 0.16;
        float3 g = v > 0.64 ? float3(240, 206, 122) : v < 0.30 ? float3(186, 146, 78) : float3(218, 178, 96);
        g *= 1.0 - 0.10 * saturate(d);
        c = hm_hour(H, g, 0.46 * saturate(1.0 - d * 2.4));
    }
    c = hm_acacia(H, c, int2(H.left + 48, -12), 0.42, 71, 0.40);
    c = hm_acacia(H, c, int2(H.right - 38, -13), 0.34, 75, 0.44);
    c = hm_acacia(H, c, int2(H.right - 17, -7), 1.25, 83, 0.12);
    // His shadow.
    float2 d = (float2(p) - float2(-float(H.S.side) * 7.0, 1.0)) / float2(25.0, 2.6);
    if (dot(d, d) < 1.0 && p.y >= 0) c = hm_hour(H, float3(150, 112, 64), 0.0);
    c = hm_blades(H, c, -3, 3, 8, 701, 0);
    c = hm_blades(H, c, 3, 3, 13, 711, 21);
    return c;
}

// MARK: The bat's canopy

/// A long leaf hung from `at`, bent by its weight: 0 for none, 1 its dark half, 2 its light half, 3 its rib.
static int hm_leaf(int2 p, float2 at, float2 way, float reach, float broad) {
    float2 d = float2(p) + 0.5 - at;
    float2 n = normalize(way);
    float along = dot(d, n) / reach;
    if (along < 0.0 || along > 1.0) return 0;
    float across = dot(d, float2(-n.y, n.x)) - along * along * reach * 0.16;
    float w = broad * sin(3.14159 * pow(along, 0.72)) * 0.5;
    // Torn between its veins.
    if (abs(across) > w || (abs(across) > w * 0.45 && fract(along * reach / 6.0) < 0.14)) return 0;
    return abs(across) < 0.6 ? 3 : across > 0.0 ? 2 : 1;
}

static float3 hm_jungle(thread const HMPlace &H) {
    int2 p = H.p;
    float3 c = hm_sky(H, 26, 2);
    c = hm_clouds(H, c, -2, 78, 40, 14, 121, 60, 0.30);
    // Crowns of trees, one hill of them behind another, and mist lying between.
    for (int L = 0; L < 3; L++) {
        const int foot[3] = { 19, 31, 46 }, apart[3] = { 7, 11, 17 }, big[3] = { 11, 16, 23 };
        const float far[3] = { 0.62, 0.38, 0.16 }, roll[3] = { 13.0, 13.0, 9.0 };
        const float3 dark[3] = { float3(66, 116, 96), float3(40, 98, 72), float3(24, 74, 54) };
        const float3 leaf[3] = { float3(92, 146, 104), float3(66, 134, 78), float3(44, 110, 62) };
        const float3 light[3] = { float3(134, 184, 122), float3(116, 178, 92), float3(92, 160, 76) };
        int id = int(floor(float(p.x) / float(apart[L])));
        int best = 0;
        for (int k = -2; k <= 2; k++) {
            int i = id + k, x = i * apart[L] + int(hm_hash(i, 800 + L) * 5.0);
            int y = foot[L] - hm_ridge(x, 34.0, roll[L], 60.0 + float(L) * 3.0) + int(hm_hash(i, 810 + L) * 4.0);
            int tone = hm_heap(H, p, int2(x, y), big[L], big[L] * 2 / 3, 820 + i * 3 + L * 57, false);
            if (tone > 0) best = tone; else if (p.y > y) best = max(best, 1);
        }
        if (best > 0) {
            c = hm_hour(H, best == 3 ? light[L] : best == 2 ? leaf[L] : dark[L], far[L]);
            float mist = saturate(float(p.y - foot[L] + 7) / 9.0);
            c = mix(c, H.K.haze, 0.55 * floor(mist * 4.0 + hm_weave(p) * 0.7) / 4.0 * (L == 2 ? 0.3 : 1.0));
        }
    }
    const float3 leaf[4] = { float3(0), float3(28, 84, 48), float3(60, 132, 58), float3(136, 188, 84) };
    // The roof of leaves over the branch.
    int roof = hm_canopy(H, p, -21, 9.0, 91.0);
    if (roof > 0) c = hm_hour(H, roof == 3 ? float3(74, 138, 62) : roof == 2 ? float3(44, 104, 52) : float3(26, 74, 46), 0.10);
    // Vines.
    for (int i = 0; i < 6; i++) {
        int x = H.left + 6 + int((float(i) + hm_hash(i, 901) * 0.8) / 6.0 * float(H.right - H.left));
        int end = -12 + int(hm_hash(i, 902) * 28.0);
        if (abs(x) < 9 || p.y > end) continue;
        int sway = int(round(sin(float(p.y) * 0.11 + float(i)) * 1.4 + sin(float(H.step) / 8.0 * 0.5 + float(i)) * 0.6 * saturate(float(p.y + 20) / 30.0)));
        int q = p.x - x - sway;
        if (q == 0) c = hm_hour(H, float3(58, 108, 52), 0.0);
        else if (abs(q) <= 2 && (p.y + i * 3) % 5 == (q > 0 ? 0 : 2)) c = hm_hour(H, float3(98, 160, 68), 0.0);
    }
    int near = hm_canopy(H, p, H.top + 8 + abs(p.x - 8) / 6, 6.0, 17.0);
    if (near > 0) c = hm_hour(H, near == 3 ? float3(64, 126, 54) : near == 2 ? float3(34, 88, 46) : float3(20, 60, 40), 0.0);
    // Great leaves close by, in the corners.
    for (int i = 0; i < 7; i++) {
        const float2 at[7] = { float2(0, 58), float2(0, 60), float2(4, 62), float2(0, 58), float2(-3, 61), float2(1, 63), float2(-8, 64) };
        const float2 way[7] = { float2(0.55, -0.9), float2(1.0, -0.45), float2(1.0, -0.12), float2(-0.5, -0.9), float2(-1.0, -0.55), float2(-0.95, -0.2), float2(-0.2, -1.0) };
        const float reach[7] = { 36, 34, 30, 40, 36, 30, 26 };
        float2 o = at[i] + float2(i < 3 ? float(H.left) - 3.0 : float(H.right) + 3.0, 0.0);
        o.y = min(o.y, float(H.bottom) + 7.0);
        int k = hm_leaf(p, o, way[i], reach[i], 11.0);
        if (k > 0) c = hm_hour(H, leaf[k], 0.0);
    }
    if (H.night > 0.5) {
        for (int i = 0; i < 8; i++) {
            float t = float(H.step) / 8.0 * 0.2 + float(i) * 1.9;
            int2 at = int2(int(-44.0 + hm_hash(i, 12) * 96.0 + sin(t) * 6.0), int(4.0 + hm_hash(i, 13) * 38.0 + sin(t * 1.6) * 4.0));
            if (all(p == at) && sin(t * 3.0 + float(i)) > -0.3) c = wk_lab(float3(196, 255, 170));
        }
    }
    return c;
}

// MARK: The picture

/// The place, by its number in AnimalPlace.
static float3 hm_place(int place, thread const HMPlace &H) {
    switch (place) {
    case 0: return hm_wood(H);
    case 1: return hm_above(H);
    case 2: return hm_foam(H, hm_ocean(H), 0, 32);
    case 3: return hm_lagoon(H);
    case 4: return hm_valley(H);
    case 5: return hm_plain(H);
    case 6: return hm_jungle(H);
    default: return hm_dandelions(H, hm_meadow(H), -2, 1, 17, 201);
    }
}

/// `size`: the window in art pixels. `art`: how big one is drawn, points. `step`: eighths of a second.
/// `sun` and `moon` are the hour's sky. `from`: the column and the row the animal is at, and in w the
/// place.
[[ stitchable ]] half4 animalHome(float2 position, half4 color, float2 size, float art, float step, float4 sun, float4 moon,
                                  float4 from) {
    (void)color;
    HMPlace H;
    int2 at = int2(from.xy);
    H.p = int2(floor(position / art)) - at;
    H.left = -at.x;
    H.top = -at.y;
    H.right = int(size.x) - 1 - at.x;
    H.bottom = int(size.y) - 1 - at.y;
    H.step = int(step);
    H.S = wk_sky_state(sun, moon);
    H.K = wk_look(H.S);
    H.day = smoothstep(-3.0, 16.0, H.S.elev);
    H.night = 1.0 - smoothstep(-13.0, -4.0, H.S.elev);
    H.low = (1.0 - smoothstep(2.0, 16.0, H.S.elev)) * smoothstep(-9.0, -3.0, H.S.elev);
    float3 c = hm_place(int(from.w), H);
    c.x = clamp(c.x, 0.0, 0.99);
    return half4(half3(saturate(sk_linear_to_srgb(sk_oklab_to_linear(c)))), 1.0h);
}

/// Draws the picture up to size: it was painted in the layer's corner, one screen pixel for each art
/// pixel, and each becomes a square `art` points wide.
[[ stitchable ]] half4 animalHomeUp(float2 position, SwiftUI::Layer layer, float art, float scale) {
    return layer.sample((floor(position / art) + 0.5) / scale);
}
