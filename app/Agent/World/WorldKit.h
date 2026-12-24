// The world's sky and light: the sky, its sun and moon and stars, the cloud towers, the haze,
// and the light that falls on the land. WorldPeaks.metal includes this and draws the land. It
// builds on ShapeKit.h: its noise and its OKLAB.
//
// The space every function here works in: x from the middle of the frame and y from its top,
// both in heights of the frame, so y runs 0 at the top to 1 at the foot whatever the shape of
// the screen. A tall phone sees a narrow slice of the world, a wide frame a wide one.
//
// The sky is keyed by one number, the sun's height in degrees, and the side of the sky it is on
// (left in the morning, right in the evening). Everything else (the colors of the sky, of the
// clouds' lit and shaded sides, of the haze and of the land) is read from seven moments of a
// day and mixed between them in OKLAB, so the light never jumps.
//
// Speed, for when it moves: the costly part is the cloud towers (eighteen lobes each, two
// noise lookups a lobe, only inside each tower's box). The seven moments are converted to OKLAB per pixel here; for
// 60 fps they should be worked out once a frame on the CPU and passed in.

#pragma once
#include "ShapeKit.h"

// MARK: Color

/// An sRGB color in 0 to 255, as OKLAB.
static inline float3 wk_lab(float3 rgb) {
    return sk_linear_to_oklab(sk_srgb_to_linear(rgb / 255.0));
}

/// Lightness, chroma and hue, as OKLAB.
static inline float3 wk_lch(float L, float C, float h) { return float3(L, C * cos(h), C * sin(h)); }

static inline float wk_hue(float3 lab) { return atan2(lab.z, lab.y); }

/// From hue `a` toward hue `b` by `t`, the short way round.
static inline float wk_turn(float a, float b, float t) {
    float d = b - a;
    d -= 6.2831853 * floor((d + 3.14159265) / 6.2831853);
    return a + d * t;
}
static inline float wk_chroma(float3 lab) { return length(lab.yz); }

// MARK: Drawings

/// A drawing's code at `q`, art pixels from the point it hangs on (x right, y down); 0 outside it.
/// `frame` is the drawing's first row, its left and top, and its width | height << 8. `rows` says
/// where each row's runs start, two rows a word. A run is a byte, code | length << 4, and a 0 ends
/// the row.
static inline int wk_drawn(constant uint *rows, constant uint *runs, int4 frame, int2 q) {
    int2 p = q - frame.yz;
    if (p.x < 0 || p.y < 0 || p.x >= (frame.w & 255) || p.y >= frame.w >> 8) return 0;
    int row = frame.x + p.y;
    uint at = (rows[row >> 1] >> ((row & 1) * 16)) & 0xffffu;
    for (int x = 0; ; at++) {
        uint run = (runs[at >> 2] >> ((at & 3u) * 8u)) & 255u;
        if (run == 0u) return 0;
        x += int(run >> 4);
        if (x > p.x) return int(run & 15u);
    }
}

/// Every pixel ends here: OKLAB to sRGB, static grain, and one code value of triangular dither
/// (two hashes summed), the usual way to hide banding in an 8-bit gradient.
static inline half4 wk_finish(float3 lab, float2 position, float scale) {
    float3 c = sk_linear_to_srgb(sk_oklab_to_linear(lab));
    float2 pixel = floor(position * scale);
    c += (sk_hash(pixel + 71.3) - 0.5) * 0.014;
    c += (sk_hash(pixel) + sk_hash(pixel + 19.19) - 1.0) * (1.0 / 255.0);
    return half4(half3(saturate(c)), 1.0h);
}

// MARK: The frame

struct WKView {
    /// x from the middle, y from the top, in heights of the world (see wk_view).
    float2 uv;
    /// Half the frame's width, in the world's heights.
    float halfW;
    /// One point, and one pixel, in the world's heights.
    float px;
    float pix;
    /// Where the world's horizon sits.
    float yh;
    /// 0 for a phone held upright, 1 for a wide frame (the windows).
    float wide;
    /// How close the frame looks, the world's x at its middle, and where on the frame the
    /// horizon falls.
    float zoom, cx, sh;
    /// Where the sun and the moon stand across the frame: a share of its half width.
    float sunFrac, moonFrac;
    /// The highest the moon may stand, in the world's heights, so it stays inside the frame.
    float moonTop;
    /// The starters and the composer sit over the foot of the frame (the full upright phone).
    float chips;
    /// 0 full, 1 the new thread's window, 2 the thinking island.
    float layout;
};

/// The frame's view of the world.
///
/// Full (`layout` 0): a phone held upright sees the world at one height to the frame; a wide
/// frame looks closer, its horizon at `yhWide`, so the towers fill it as they fill a tall one. A window (1, 2) is told how to look: `win` is its zoom, where on the frame its
/// horizon falls, and the world's x at its middle. Either way the world keeps its horizon at
/// `yhTall`, and everything after this works in the world's own heights.
static inline WKView wk_view(float2 position, float2 size, float scale, float yhTall, float yhWide,
                             float layout, float3 win) {
    WKView v;
    float h = max(size.y, 1.0);
    float2 raw = float2((position.x - size.x * 0.5) / h, position.y / h);
    v.layout = layout;
    if (layout < 0.5) {
        v.wide = smoothstep(0.9, 1.6, size.x / h);
        v.zoom = mix(1.0, 1.6, v.wide);
        v.sh = mix(yhTall, yhWide, v.wide);
        v.cx = 0.0;
        v.sunFrac = mix(0.40, 0.118, v.wide);
        v.moonFrac = mix(0.38, 0.52, v.wide);
        v.chips = 1.0 - v.wide;
    } else {
        v.wide = 1.0;
        v.zoom = win.x;
        v.sh = win.y;
        v.cx = win.z;
        v.sunFrac = layout < 1.5 ? 0.20 : 0.05;
        v.moonFrac = layout < 1.5 ? 0.42 : 0.92;
        v.chips = 0.0;
    }
    v.uv = float2(v.cx + raw.x / v.zoom, yhTall + (raw.y - v.sh) / v.zoom);
    v.halfW = 0.5 * size.x / h / v.zoom;
    v.px = 1.0 / h / v.zoom;
    v.pix = v.px / max(scale, 1.0);
    v.yh = yhTall;
    // Full frames keep the moon below 0.13; windows keep it a sixth of the frame down.
    v.moonTop = layout < 0.5 ? 0.13 : yhTall - (v.sh - (layout < 1.5 ? 0.16 : 0.24)) / v.zoom;
    return v;
}

/// Coverage of a crisp edge: 0 outside, 1 inside, antialiased over about a point and a half.
/// `d` is the signed distance in heights, negative inside.
static inline float wk_edge(float d, float px) {
    return saturate(0.5 - d / (1.4 * px));
}

// MARK: The sky's state, from the sun's height

/// What the shader is told about the real sky.
struct WKSky {
    /// The sun's height above the horizon, degrees.
    float elev;
    /// -1 the sun is on the left (morning), +1 on the right (evening).
    float side;
    /// 1 before noon, 0 after.
    float morning;
    /// How far round its month the moon is: 0 new, 0.5 full.
    float moonCycle;
    /// The moon's height, degrees.
    float moonAlt;
    /// -1 rising on the left, +1 setting on the right.
    float moonSide;
    /// 1 south of the equator, where the moon is lit from the other side.
    float south;
};

static inline WKSky wk_sky_state(float4 sun, float4 moon) {
    WKSky s;
    s.elev = sun.x;
    s.side = sun.y < 0.0 ? -1.0 : 1.0;
    s.morning = sun.z;
    s.moonCycle = fract(moon.x);
    s.moonAlt = moon.y;
    s.moonSide = moon.z < 0.0 ? -1.0 : 1.0;
    s.south = moon.w;
    return s;
}

/// The look of one moment: every color in OKLAB.
struct WKLook {
    float3 zen, mid, band, hor, glow;
    float glowAmt;
    /// Clouds: the side the light reaches, the side it doesn't, the rim when lit from behind.
    float3 lit, shade, rim;
    /// The air between you and anything far.
    float3 haze;
    /// The nearest land: its lightness and chroma, and how far its hue turns from the land tone's.
    float landL, landC, landTurn;
    /// How much a face toward the light lifts.
    float landLift;
    float stars;
};

static inline WKLook wk_key(int k, float morning) {
    WKLook K;
    K.band = float3(-1.0);
    switch (k) {
    case 0: // Deep night: blue violet.
        K.zen = wk_lab(float3(6, 9, 26)); K.mid = wk_lab(float3(11, 17, 46)); K.hor = wk_lab(float3(26, 34, 74));
        K.glow = K.hor; K.glowAmt = 0.0;
        K.lit = wk_lab(float3(112, 124, 164)); K.shade = wk_lab(float3(24, 30, 58)); K.rim = wk_lab(float3(176, 188, 220));
        K.haze = wk_lab(float3(16, 22, 50));
        K.landL = 0.150; K.landC = 0.026; K.landTurn = 1.15; K.landLift = 0.050; K.stars = 1.0;
        break;
    case 1: // Blue hour.
        K.zen = wk_lab(float3(14, 26, 66)); K.mid = wk_lab(float3(40, 54, 112)); K.hor = wk_lab(float3(98, 96, 150));
        K.glow = wk_lab(mix(float3(132, 104, 150), float3(150, 126, 160), morning)); K.glowAmt = 0.65;
        K.lit = wk_lab(float3(118, 116, 164)); K.shade = wk_lab(float3(40, 46, 88)); K.rim = wk_lab(float3(170, 150, 190));
        K.haze = wk_lab(float3(62, 64, 116));
        K.landL = 0.185; K.landC = 0.030; K.landTurn = 0.95; K.landLift = 0.040; K.stars = 0.55;
        break;
    case 2: // Dusk and dawn: the bands, before the sun is up or after it has gone.
        K.zen = wk_lab(mix(float3(22, 38, 98), float3(26, 46, 112), morning));
        K.mid = wk_lab(mix(float3(92, 82, 160), float3(104, 102, 178), morning));
        K.band = wk_lab(mix(float3(226, 128, 150), float3(238, 150, 156), morning));
        K.hor = wk_lab(mix(float3(252, 168, 118), float3(255, 196, 138), morning));
        K.glow = wk_lab(mix(float3(255, 186, 112), float3(255, 214, 150), morning)); K.glowAmt = 0.75;
        K.lit = wk_lab(mix(float3(255, 156, 150), float3(255, 184, 160), morning));
        K.shade = wk_lab(mix(float3(84, 82, 150), float3(96, 100, 166), morning));
        K.rim = wk_lab(float3(255, 204, 170));
        K.haze = wk_lab(mix(float3(206, 136, 160), float3(220, 162, 166), morning));
        K.landL = 0.165; K.landC = 0.034; K.landTurn = 1.55; K.landLift = 0.045; K.stars = 0.12;
        break;
    case 3: // The sun on the horizon.
        K.zen = wk_lab(float3(36, 64, 140)); K.mid = wk_lab(mix(float3(128, 120, 186), float3(140, 138, 196), morning));
        K.band = wk_lab(mix(float3(240, 156, 140), float3(246, 176, 150), morning));
        K.hor = wk_lab(mix(float3(255, 184, 112), float3(255, 204, 140), morning));
        K.glow = wk_lab(mix(float3(255, 200, 110), float3(255, 220, 140), morning)); K.glowAmt = 0.85;
        K.lit = wk_lab(mix(float3(255, 184, 128), float3(255, 204, 156), morning));
        K.shade = wk_lab(float3(116, 106, 172)); K.rim = wk_lab(float3(255, 226, 170));
        K.haze = wk_lab(float3(232, 168, 146));
        K.landL = 0.190; K.landC = 0.036; K.landTurn = 1.35; K.landLift = 0.075; K.stars = 0.0;
        break;
    case 4: // The golden hour.
        K.zen = wk_lab(float3(48, 98, 178)); K.mid = wk_lab(float3(124, 164, 216)); K.hor = wk_lab(float3(240, 218, 184));
        K.glow = wk_lab(float3(255, 226, 168)); K.glowAmt = 0.7;
        K.lit = wk_lab(float3(255, 232, 198)); K.shade = wk_lab(float3(150, 154, 196)); K.rim = wk_lab(float3(255, 240, 210));
        K.haze = wk_lab(float3(214, 210, 204));
        K.landL = 0.305; K.landC = 0.055; K.landTurn = -0.22; K.landLift = 0.085; K.stars = 0.0;
        break;
    case 5: // Afternoon.
        K.zen = wk_lab(float3(36, 100, 194)); K.mid = wk_lab(float3(98, 160, 224)); K.hor = wk_lab(float3(206, 226, 240));
        K.glow = wk_lab(float3(236, 240, 236)); K.glowAmt = 0.3;
        K.lit = wk_lab(float3(255, 250, 238)); K.shade = wk_lab(float3(118, 142, 198)); K.rim = wk_lab(float3(255, 255, 250));
        K.haze = wk_lab(float3(184, 208, 230));
        K.landL = 0.355; K.landC = 0.060; K.landTurn = -0.05; K.landLift = 0.075; K.stars = 0.0;
        break;
    default: // Full day: deep clean blue overhead, pale at the horizon.
        K.zen = wk_lab(float3(26, 90, 196)); K.mid = wk_lab(float3(86, 154, 228)); K.hor = wk_lab(float3(196, 222, 243));
        K.glow = wk_lab(float3(230, 240, 246)); K.glowAmt = 0.2;
        K.lit = wk_lab(float3(255, 252, 244)); K.shade = wk_lab(float3(104, 132, 196)); K.rim = wk_lab(float3(255, 255, 252));
        K.haze = wk_lab(float3(178, 206, 232));
        K.landL = 0.365; K.landC = 0.064; K.landTurn = 0.0; K.landLift = 0.07; K.stars = 0.0;
        break;
    }
    if (K.band.x < 0.0) K.band = mix(K.hor, K.mid, 0.35);
    return K;
}

static inline WKLook wk_mix(WKLook a, WKLook b, float t) {
    WKLook K;
    K.zen = mix(a.zen, b.zen, t); K.mid = mix(a.mid, b.mid, t); K.band = mix(a.band, b.band, t); K.hor = mix(a.hor, b.hor, t);
    K.glow = mix(a.glow, b.glow, t); K.glowAmt = mix(a.glowAmt, b.glowAmt, t);
    K.lit = mix(a.lit, b.lit, t); K.shade = mix(a.shade, b.shade, t); K.rim = mix(a.rim, b.rim, t);
    K.haze = mix(a.haze, b.haze, t);
    K.landL = mix(a.landL, b.landL, t); K.landC = mix(a.landC, b.landC, t);
    K.landTurn = mix(a.landTurn, b.landTurn, t); K.landLift = mix(a.landLift, b.landLift, t);
    K.stars = mix(a.stars, b.stars, t);
    return K;
}

/// The look at a sun's height: the two moments either side of it, mixed.
static inline WKLook wk_look(WKSky S) {
    const float E[7] = { -18.0, -9.0, -4.0, 0.5, 6.0, 20.0, 45.0 };
    float e = clamp(S.elev, -18.0, 45.0);
    int k = 0;
    for (int i = 0; i < 6; i++) { if (e >= E[i]) k = i; }
    float t = smoothstep(0.0, 1.0, saturate((e - E[k]) / (E[k + 1] - E[k])));
    return wk_mix(wk_key(k, S.morning), wk_key(k + 1, S.morning), t);
}

// MARK: Where the sun and the moon stand on the screen

/// A height in degrees as a height on the screen: the horizon at yh, straight up near the top.
/// The sky is a dome pressed flat, so low things spread out and high ones crowd together.
static inline float wk_alt_y(float alt, float yh) {
    if (alt < 0.0) return yh + (-alt) * 0.004;
    return yh - (yh - 0.08) * pow(saturate(alt / 90.0), 0.62);
}

static inline float2 wk_sun_at(WKSky S, WKView V) {
    return float2(V.cx + S.side * V.halfW * V.sunFrac, wk_alt_y(S.elev, V.yh));
}

static inline float2 wk_moon_at(WKSky S, WKView V) {
    float y = max(wk_alt_y(S.moonAlt, V.yh), V.moonTop);
    return float2(V.cx + S.moonSide * V.halfW * V.moonFrac, y);
}

/// How much the night is lit by the moon: none when it is down, most when it is full and high.
static inline float wk_moonlight(WKSky S) {
    float lit = 0.5 - 0.5 * cos(6.2831853 * S.moonCycle);
    return lit * smoothstep(-1.0, 6.0, S.moonAlt) * smoothstep(-4.0, -12.0, S.elev);
}

// MARK: The sky itself

/// The sky's color at a point, without its sun, moon or stars.
static inline float3 wk_sky(float2 uv, WKView V, WKLook K, WKSky S) {
    float t = saturate((V.yh - uv.y) / max(V.yh - 0.0, 1e-3));
    float3 c = mix(K.hor, K.band, smoothstep(0.0, 0.16, t));
    c = mix(c, K.mid, smoothstep(0.10, 0.48, t));
    c = mix(c, K.zen, smoothstep(0.34, 1.0, t));
    // Toward the sun the low sky warms; the far side keeps the cool bands.
    float2 sun = wk_sun_at(S, V);
    float toward = exp(-pow((uv.x - sun.x) / mix(0.32, 0.9, V.wide), 2.0));
    float low = exp(-t / 0.22);
    c = mix(c, K.glow, K.glowAmt * toward * low);
    // A thin pale band right at the horizon, the air seen edge on.
    c = mix(c, mix(K.hor, K.glow, 0.5 * toward), 0.35 * exp(-t / 0.035));
    // Moonlight pales the night a little around the moon.
    float ml = wk_moonlight(S);
    if (ml > 0.0) {
        float2 m = wk_moon_at(S, V);
        float d = length(uv - m);
        c.x += 0.05 * ml * exp(-d / 0.22);
    }
    return c;
}

/// Stars: tiny crisp points, one at most in each cell of about nine points, a few bright.
static inline float wk_stars(float2 uv, WKView V) {
    float cell = 9.0 * V.px;
    float2 g = uv / cell;
    float2 id = floor(g);
    float h = sk_hash(id * 1.37 + 3.1);
    if (h > 0.40) return 0.0;
    float2 off = float2(sk_hash(id + 11.7), sk_hash(id + 23.1)) * 0.8 + 0.1;
    float2 d = (g - id - off) * cell / V.pix;
    float mag = pow(sk_hash(id + 5.5), 6.0);
    float r = 0.50 + 0.85 * mag;
    return exp(-dot(d, d) / (r * r)) * (0.30 + 0.9 * mag);
}

/// The moon's disc: x is how much of it covers the pixel, y how lit that part of it is, z the
/// dark seas on its face.
static inline float3 wk_moon_disc(float2 uv, float2 c, float R, WKSky S, WKView V) {
    float2 u = (uv - c) / R;
    float d = length(u);
    float cov = saturate(0.5 - (d - 1.0) * R / (1.2 * V.pix));
    if (cov <= 0.0) return float3(0.0);
    float x = S.south > 0.5 ? -u.x : u.x;
    float s = sqrt(saturate(1.0 - u.y * u.y));
    float k = cos(6.2831853 * S.moonCycle);
    float w = 1.4 * V.pix / R;
    float lit = S.moonCycle < 0.5 ? smoothstep(k * s - w, k * s + w, x)
                                  : smoothstep(-k * s + w, -k * s - w, x);
    float seas = smoothstep(0.52, 0.70, sk_fbm(u * 2.2 + 7.0, 3)) * 0.16;
    return float3(cov, lit, seas);
}

/// The sky with its sun, moon and stars.
static inline float3 wk_heavens(float2 uv, WKView V, WKLook K, WKSky S) {
    float3 c = wk_sky(uv, V, K, S);
    float above = smoothstep(0.0, 0.08, V.yh - uv.y);
    // Stars, fading out low in the thick air.
    if (K.stars > 0.0) {
        float st = wk_stars(uv, V) * K.stars * above;
        c.x += st * (0.82 - c.x);
        c.yz *= 1.0 - 0.5 * st;
    }
    // The moon, at its real phase.
    if (S.moonAlt > -1.0 && S.elev < 8.0) {
        float2 m = wk_moon_at(S, V);
        float R = max(0.019, 4.2 * V.px);
        float3 disc = wk_moon_disc(uv, m, R, S, V);
        float glowd = max(length(uv - m) - R, 0.0);
        float lit = 0.5 - 0.5 * cos(6.2831853 * S.moonCycle);
        c.x += 0.10 * lit * exp(-glowd / 0.012) * smoothstep(-4.0, -10.0, S.elev);
        if (disc.x > 0.0) {
            float3 face = wk_lab(float3(244, 238, 220));
            face.x -= disc.z;
            float3 dark = c + float3(0.035, -0.004, -0.01);
            c = mix(c, mix(dark, face, disc.y), disc.x);
        }
    }
    // The sun, when it is low enough to be in the frame: a small crisp disc, the air around it
    // warmed, and no halo to speak of.
    if (S.elev > -1.5 && S.elev < 28.0) {
        float2 p = wk_sun_at(S, V);
        float R = max(0.0115, 3.4 * V.px);
        float d = length(uv - p);
        float low = 1.0 - smoothstep(0.0, 12.0, S.elev);
        float3 core = mix(wk_lab(float3(255, 252, 240)), wk_lab(float3(255, 236, 196)), low);
        c = mix(c, K.glow, 0.45 * exp(-max(d - R, 0.0) / 0.045));
        c = mix(c, core, wk_edge(d - R, V.px * 0.6));
    }
    return c;
}

// MARK: Cloud towers

/// How the clouds are lit at this moment.
struct WKCloudLight {
    /// Toward the light: x right, y up, z toward you.
    float3 dir;
    float3 lit, shade, rim, haze;
    /// Above this height on the screen the light still reaches after the sun has set.
    float shadowY;
    /// How much light there is at all (the moon's share at night).
    float amount;
    float rimAmt;
    /// How thick the air looks between you and a far tower: less by night, so moonlit towers
    /// keep their form.
    float airy;
};

static inline WKCloudLight wk_cloud_light(WKSky S, WKLook K, WKView V) {
    WKCloudLight L;
    float e = S.elev;
    float day = smoothstep(-10.0, -3.0, e);
    float hi = saturate(e / 50.0);
    float3 sunDir = float3(S.side * mix(0.92, 0.38, hi), mix(0.18, 0.86, hi) + 0.08, mix(-0.12, 0.42, saturate(e / 30.0)));
    float3 moonDir = float3(S.moonSide * 0.62, 0.62, 0.36);
    L.dir = normalize(mix(moonDir, sunDir, day));
    L.lit = K.lit;
    L.shade = K.shade;
    L.rim = K.rim;
    L.haze = K.haze;
    // After sunset the earth's shadow climbs the towers: only their tops keep the light.
    // By night the moon lights them whole: the earth's shadow is the sun's alone.
    L.shadowY = mix(4.0, V.yh - 0.02 - 0.50 * saturate(-e / 8.0), smoothstep(-12.0, -7.0, e));
    float ml = wk_moonlight(S);
    L.amount = mix(0.28 + 0.72 * ml, 1.0, day);
    L.rimAmt = mix(0.35, 0.7, 1.0 - hi) * L.amount + (1.0 - day) * 0.35 * ml;
    L.airy = mix(0.35, 1.0, day);
    return L;
}

struct WKTower {
    /// The middle of its base, its base and its highest head (y), and its width, in heights.
    float x, base, top, width;
    /// How far the head leans from the base, in heights.
    float lean;
    /// 0 near, 1 far: how much haze stands in front of it.
    float depth;
    float seed;
};

/// The tower's half width at a height (0 top, 1 base), as a share of half its width: it
/// broadens to its base.
static inline float wk_girth(float t) {
    return mix(0.5, 1.0, smoothstep(0.0, 0.85, t));
}

/// One cumulus tower. Its outline is a stack of round lobes, heads first and the base last,
/// each with a crisp edge broken into smaller billows. Its light is the tower's: one mass, a
/// column with a domed head and a flat base, so it has a few broad sunlit faces and deep shadow
/// planes, the way a tower kilometres tall is lit. Each lobe tilts that light only a little,
/// and shades its own underside, so the billows read as forms in the mass and not as puffs
/// stacked up. Returns OKLAB in xyz and coverage in w.
static inline float4 wk_tower(float2 uv, WKTower T, WKCloudLight L, WKView V) {
    float H = T.base - T.top;
    float reach = T.width * 0.66 + abs(T.lean);
    if (uv.y < T.top - 0.02 || uv.y > T.base + 0.02 || abs(uv.x - T.x - T.lean * 0.5) > reach) return float4(0.0);

    // The mass's own form at this point: across its column, and up its height.
    float ty = saturate((uv.y - T.top) / H);
    float axis = T.x + T.lean * (1.0 - ty);
    float girth = T.width * mix(0.34, 0.54, smoothstep(0.05, 0.85, ty));
    float u = clamp((uv.x - axis) / girth, -1.0, 1.0);
    // Planes, not a smooth ball: the column turns its light in three broad steps.
    float uq = mix(u, sign(u) * smoothstep(0.15, 0.85, abs(u)) * 0.9, 0.30);
    float up = mix(0.85, 0.05, smoothstep(0.0, 0.32, ty)) - 0.75 * smoothstep(0.80, 1.0, ty);
    float3 mass = normalize(float3(uq, up, sqrt(saturate(1.0 - uq * uq)) * 0.9));
    // The earth's shadow, after sunset; and how much light there is at all.
    float reached = smoothstep(L.shadowY + 0.015, L.shadowY - 0.015, uv.y);
    // Deeper in the tower, deeper in its own shade; the flat base darkest.
    float inner = mix(1.0, 0.80, smoothstep(0.2, 1.0, ty)) * (1.0 - 0.55 * smoothstep(T.base - 0.30 * H, T.base, uv.y));

    float3 col = L.shade;
    float a = 0.0;
    const int N = 18;
    for (int i = 0; i < N; i++) {
        float fi = float(i);
        float t = fi / float(N - 1);
        float h1 = sk_hash(float2(fi * 1.7 + 0.3, T.seed));
        float h2 = sk_hash(float2(fi * 2.3 + 17.0, T.seed));
        float h3 = sk_hash(float2(fi * 0.9 + 31.0, T.seed));
        // Heads round and big, the body wider, the base broad and low.
        float r = T.width * mix(0.17, 0.25, t) * (0.78 + 0.44 * h1);
        float half_ = T.width * 0.5 * wk_girth(t) - r * 0.55;
        float xc = T.x + T.lean * (1.0 - t) + (h2 * 2.0 - 1.0) * max(half_, 0.0);
        float yc = T.top + r + t * (H - r * 1.2) + (h3 - 0.5) * 0.06 * H;
        float2 d = uv - float2(xc, yc);
        float dist = length(d);
        if (dist > r * 1.2) continue;
        float2 dir = d / max(dist, 1e-5);
        float bump = (sk_noise(dir * 2.4 + float2(T.seed * 3.1, fi * 1.9)) - 0.5) * 0.20
                   + (sk_noise(dir * 6.5 + float2(fi * 4.3, T.seed)) - 0.5) * 0.07;
        float rr = r * (1.0 + bump);
        float cov = wk_edge(dist - rr, V.px);
        if (cov <= 0.0) continue;
        float3 n = float3(d.x / rr, -d.y / rr, 0.0);
        n.z = sqrt(saturate(1.0 - dot(n.xy, n.xy)));
        // The mass's light, tilted a little by the lobe.
        float3 nm = normalize(mix(mass, n, 0.48));
        float ndl = dot(nm, L.dir);
        float lit = smoothstep(0.0, 0.24, ndl);
        // Each billow's underside, a little shade where it turns away and down.
        float under = smoothstep(0.30, 0.95, -n.y) * 0.30;
        float light = lit * inner * (1.0 - under) * reached * L.amount;
        float3 c = mix(L.shade, L.lit, light);
        // In the shadow plane, the billows' edges catch a little light back from the sky.
        c.x += 0.035 * smoothstep(0.55, 1.0, length(n.xy)) * (1.0 - lit) * L.amount;
        // Lit from behind, the rim toward the light glows.
        float rim = pow(1.0 - n.z, 3.0) * saturate(dot(normalize(n.xy + 1e-5), normalize(L.dir.xy + 1e-5)));
        c = mix(c, L.rim, saturate(rim * L.rimAmt * reached));
        col = mix(col, c, cov);
        a = a + (1.0 - a) * cov;
    }
    if (a <= 0.0) return float4(0.0);
    // A little texture, so it is cloud and not paper.
    col.x += (sk_noise(uv * 90.0 + T.seed) - 0.5) * 0.014;
    // The base melts into the haze; far towers stand behind more air.
    float melt = smoothstep(T.base - 0.38 * H, T.base + 0.01, uv.y);
    col = mix(col, L.haze, saturate(0.82 * melt + 0.55 * T.depth * L.airy));
    a *= 1.0 - smoothstep(T.base - 0.14 * H, T.base + 0.02, uv.y);
    return float4(col, a);
}

// MARK: Land

/// The land's own color at this moment, from its tone (OKLAB, World.land in World.swift).
/// `lift` is how much a face turns toward the light, `shade` how much it turns away.
static inline float3 wk_land(float3 tone, WKLook K, float lift, float shade) {
    // The hour pulls the land's hue, toward blue violet as the light goes and toward gold in the
    // golden hour. A pull toward a hue, so any tone cools the same way: green goes to blue.
    float h0 = wk_hue(tone);
    float h = K.landTurn >= 0.0 ? wk_turn(h0, 4.45, saturate(K.landTurn / 1.6))
                                : wk_turn(h0, 1.40, saturate(-K.landTurn / 1.6));
    // A richer tone makes a richer land (a bright green against a muted sage).
    float rich = clamp(sqrt(wk_chroma(tone) / 0.055), 0.6, 1.5);
    float C = K.landC * rich * (1.0 + 0.15 * lift);
    float L = K.landL + K.landLift * lift - 0.035 * shade;
    // A face toward a low sun turns toward gold; one away turns toward the sky.
    h += -0.08 * lift + 0.22 * shade;
    return wk_lch(L, C, h);
}

/// By night, how much the moon rims the land: none by day, most under a full high moon.
static inline float wk_moonrim(WKSky S) {
    return (1.0 - smoothstep(-8.0, -2.0, S.elev)) * (0.35 + 0.65 * wk_moonlight(S));
}

/// Haze between you and something `depth` away (0 near, 1 at the horizon).
static inline float3 wk_haze(float3 c, WKLook K, float depth) {
    return mix(c, K.haze, saturate(1.0 - exp(-3.2 * depth * depth - 0.4 * depth)));
}
