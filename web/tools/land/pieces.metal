// The pieces of each animal's place, one at a time and with nothing behind them, painted by the app's own code
// (AnimalHome.metal, which this only reads). Row 0 is the row the animal stands on.
#define stitchable
#include SRC
struct Q { float4 sun, moon; int2 size, at; int place, piece, seed, step; };
constant float3 NONE = float3(-1.0);
/// A cloud's colors with more of its shade than in the app: there's a pale page behind it here, and no blue.
static float3 cloud(thread const HMPlace &H, int tone, float far) {
    return mix(mix(H.K.shade, H.K.lit, tone == 3 ? mix(0.92, 0.72, H.day) : tone == 2 ? mix(0.55, 0.34, H.day) : 0.02), H.K.hor, far);
}

/// Leaves in a heap on a trunk.
static float3 tree(thread const HMPlace &H, float3 c, int2 at, int wide, int tall, int trunk, int thick, int seed, float far) {
    int2 q = H.p - at;
    int lean = q.y * (seed % 3 - 1) / 9;
    if (q.y <= 0 && q.y > -trunk - tall / 2 && q.x - lean >= 0 && q.x - lean < thick) {
        float3 b = float3(104, 82, 62) * (q.x - lean == (H.S.side > 0 ? thick - 1 : 0) ? 1.28 : q.x - lean == (H.S.side > 0 ? 0 : thick - 1) ? 0.78 : 1.0);
        if (hm_hash(q.x + seed, q.y / 3) > 0.76) b = float3(98, 140, 60);
        c = hm_hour(H, b, far);
    }
    const float3 leaf[4] = { float3(0), float3(38, 88, 44), float3(74, 136, 54), float3(134, 188, 78) };
    for (int k = 0; k < 3; k++) {
        const int dx[3] = { -1, 1, 0 };
        int2 m = at + int2(dx[k] * wide / 4 - lean * 0 + (seed % 3 - 1) * -trunk / 9, -trunk - (k == 2 ? tall / 3 : hm_hash(seed, k) > 0.5 ? 0 : 2));
        int tone = hm_heap(H, H.p, m, k == 2 ? wide * 3 / 4 : wide * 2 / 3, k == 2 ? tall * 3 / 4 : tall * 2 / 3, seed * 3 + k, false);
        if (tone > 0) {
            if (hm_hash(H.p.x + seed, H.p.y) > 0.88) tone = max(tone - 1, 1);
            c = hm_hour(H, leaf[tone], far);
        }
    }
    return c;
}

/// Clouds along a line, from side to side.
static float3 bank(thread const HMPlace &H, float3 c, int foot, int apart, int wide, int tall, int seed, float far) {
    int id = int(floor(float(H.p.x) / float(apart))), best = H.p.y >= foot - 1 ? 1 : 0;
    for (int k = -2; k <= 2; k++) {
        int i = id + k;
        int tone = hm_heap(H, H.p, int2(i * apart + int(hm_hash(i, seed) * 9.0), foot), wide, int(float(tall) * (0.55 + 0.6 * hm_hash(i, seed + 1))), seed + i * 13, true);
        if (tone > 0) best = tone;
    }
    return best > 0 ? cloud(H, best, far) : c;
}

static float3 ground(int place, thread HMPlace &H) {
    int2 p = H.p;
    float3 c = NONE;
    if (place == 0) {
        const float3 shade[2] = { float3(44, 96, 48), float3(38, 84, 42) }, leaf[2] = { float3(82, 146, 60), float3(66, 124, 50) }, light[2] = { float3(140, 192, 84), float3(118, 172, 66) };
        for (int L = 0; L < 2; L++) {
            int grow = (L == 0 ? -1 : 3) - hm_ridge(p.x, L == 0 ? 11.0 : 8.0, L == 0 ? 7.0 : 5.0, 52.0 + float(L) * 3.0);
            if (p.y < grow) continue;
            float v = float(p.y - grow) * -0.09 + (hm_hash(p.x, p.y + L * 50) - 0.5) * 0.9 + 0.32;
            c = hm_hour(H, v > 0.30 ? light[L] : v > -0.25 ? leaf[L] : shade[L], L == 0 ? 0.16 : 0.0);
        }
    } else if (place == 1) {
        c = bank(H, c, 7, 25, 44, 14, 500, 0.12);
        c = bank(H, c, 13, 34, 52, 15, 560, 0.0);
    } else if (place == 2 || place == 3) {
        int top = -4;
        if (p.y >= top) {
            c = place == 2 ? hm_sea(H, top, float3(18, 78, 138), float3(58, 146, 190)) : hm_sea(H, top, float3(10, 128, 158), float3(92, 208, 204));
            if (p.y == top) c = mix(c, H.K.lit, hm_hash(p.x / 3, 5) > 0.4 ? 0.75 : 0.35);
        } else if (p.y == top - 1 && hm_hash(p.x / 4, 9) > 0.72) c = hm_hour(H, float3(120, 190, 214), 0.0);
    } else if (place == 4) {
        int drift = -hm_ridge(p.x, 21.0, 5.0, 13.0);
        if (p.y >= drift) {
            float roll = sk_noise(float2(float(p.x) / 19.0, float(p.y) / 4.0) + 7.0) + (hm_weave(p) - 0.5) * 0.10;
            float3 s = roll > 0.56 ? float3(164, 190, 226) : roll < 0.24 ? float3(232, 241, 252) : float3(200, 217, 240);
            if (p.y == drift) s = float3(240, 246, 255);
            c = hm_hour(H, s, 0.0);
        }
    } else if (place == 5) {
        int top = -1 - hm_ridge(p.x, 26.0, 3.0, 6.0);
        if (p.y >= top) {
            float v = sk_noise(float2(float(p.x) / 11.0, float(p.y) / 1.7)) + (hm_weave(p) - 0.5) * 0.16;
            c = hm_hour(H, v > 0.64 ? float3(240, 206, 122) : v < 0.30 ? float3(186, 146, 78) : float3(218, 178, 96), 0.0);
        }
        c = hm_blades(H, c, -1, 3, 9, 701, 0);
    } else if (place == 6) {
        const float3 dark[2] = { float3(40, 98, 72), float3(24, 74, 54) }, leaf[2] = { float3(66, 134, 78), float3(44, 110, 62) }, light[2] = { float3(116, 178, 92), float3(92, 160, 76) };
        for (int L = 0; L < 2; L++) {
            int apart = L == 0 ? 9 : 13, big = L == 0 ? 13 : 17, id = int(floor(float(p.x) / float(apart))), best = 0;
            for (int k = -2; k <= 2; k++) {
                int i = id + k, x = i * apart + int(hm_hash(i, 800 + L) * 5.0), y = (L == 0 ? 2 : 8) - hm_ridge(x, 30.0, 6.0, 60.0 + float(L) * 3.0) + int(hm_hash(i, 810 + L) * 3.0);
                int tone = hm_heap(H, p, int2(x, y), big, big * 2 / 3, 820 + i * 3 + L * 57, false);
                if (tone > 0) best = tone; else if (p.y > y) best = max(best, 1);
            }
            if (best > 0) c = hm_hour(H, best == 3 ? light[L] : best == 2 ? leaf[L] : dark[L], L == 0 ? 0.22 : 0.0);
        }
    } else {
        int turf = -hm_ridge(p.x, 24.0, 4.0, 31.0);
        if (p.y >= turf) {
            float patch = sk_noise(float2(p.x, p.y * 2.6) / 9.0 + 3.0) + (hm_weave(p) - 0.5) * 0.35;
            float3 g = patch > 0.62 ? float3(112, 178, 62) : patch < 0.36 ? float3(72, 140, 52) : float3(92, 160, 54);
            if (hm_hash(p.x, p.y) > 0.92) g = g * 1.2 + 8.0;
            if (p.y == turf) g = hm_hash(p.x, 7) > 0.4 ? float3(138, 196, 76) : g;
            c = hm_hour(H, min(g, 255.0), 0.0);
        } else if (p.y >= turf - 2 && hm_hash(p.x, 19) > (p.y == turf - 1 ? 0.45 : 0.78)) c = hm_hour(H, float3(116, 178, 66), 0.0);
    }
    return c;
}

/// What stands in front of its feet.
static float3 front(int place, thread HMPlace &H) {
    int2 p = H.p;
    float3 c = NONE;
    if (place == 5) return hm_blades(H, c, 6, 6, 11, 711, 0);
    if (place == 7) {
        // A clock lets some of what's behind it through, so there's a pale something behind it while it's drawn.
        H.part = 2;
        float3 air = mix(H.K.hor, H.K.lit, 0.3), d = hm_dandelions(H, air, 4, 6, 31, 231);
        if (any(d != air)) c = d;
    }
    if (place == 0) {
        // Fronds: a few leaves off a bent stem.
        int id = int(floor(float(p.x) / 23.0));
        for (int k = -1; k <= 1; k++) {
            int i = id + k;
            if (hm_hash(i, 41) > 0.62) continue;
            int x = i * 23 + int(hm_hash(i, 42) * 15.0), way = hm_hash(i, 43) > 0.5 ? 1 : -1, high = 6 + int(hm_hash(i, 44) * 5.0), up = 5 - p.y;
            if (up < 0 || up > high) continue;
            int bend = way * up * up / 16, q = p.x - x - bend, w = min((high - up) / 2 + 1, 3);
            if (q == 0) c = hm_hour(H, float3(70, 122, 46), 0.0);
            else if (up > 1 && abs(q) <= w && ((up + abs(q)) & 1) == 0) c = hm_hour(H, q * int(sign(H.S.side)) > 0 ? float3(150, 200, 86) : float3(92, 152, 60), 0.0);
        }
    }
    return c;
}

/// One thing that stands on it.
static float3 thing(int place, int n, thread HMPlace &H) {
    float3 c = NONE;
    const int2 o = int2(0, 3);
    if (place == 0) return n == 0 ? tree(H, c, o, 25, 20, 15, 3, 4, 0.10) : n == 1 ? tree(H, c, o, 17, 15, 9, 2, 11, 0.16) : tree(H, c, o, 31, 23, 21, 4, 18, 0.06);
    if (place == 1) {
        int tone = hm_heap(H, H.p, int2(0, n == 0 ? -30 : n == 1 ? -24 : -36), n == 0 ? 34 : n == 1 ? 20 : 26, n == 0 ? 12 : 7, 40 + n * 17, true);
        return tone > 0 ? cloud(H, tone, 0.12) : c;
    }
    if (place == 2) {
        if (n < 2) { int tone = hm_heap(H, H.p, int2(0, n == 0 ? -40 : -32), n == 0 ? 46 : 26, n == 0 ? 15 : 8, 60 + n * 9, true); return tone > 0 ? cloud(H, tone, 0.10) : c; }
        return hm_rock(H, c, 0, 11, 9, 0, 5, 0.40);
    }
    if (place == 3) return n == 0 ? hm_rock(H, c, 0, 9, 27, 0, 8, 0.10) : n == 1 ? hm_rock(H, c, 0, 7, 15, 0, 12, 0.22) : hm_rock(H, c, 0, 12, 20, 0, 3, 0.14);
    if (place == 4) {
        const float3 tones[6] = { float3(0), float3(30, 62, 72), float3(44, 86, 84), float3(74, 122, 104), float3(232, 242, 250), float3(74, 58, 54) };
        const int count[3] = { 1, 3, 2 };
        for (int i = 0; i < count[n]; i++) {
            const int x[3][3] = { { 0, 0, 0 }, { -9, 10, 1 }, { 6, -5, 0 } }, tall[3][3] = { { 38, 0, 0 }, { 20, 17, 31 }, { 18, 26, 0 } };
            int tone = hm_fir(H, H.p, int2(x[n][i], 2 + i), tall[n][i], n * 7 + i * 5 + 3);
            if (tone > 0) c = hm_hour(H, tones[tone], 0.04);
        }
        return c;
    }
    if (place == 5) return n == 0 ? hm_acacia(H, c, o, 1.25, 83, 0.08) : n == 1 ? hm_acacia(H, c, o, 0.8, 71, 0.18) : hm_acacia(H, c, o, 1.0, 75, 0.12);
    if (place == 6) {
        const float3 leaf[4] = { float3(0), float3(28, 84, 48), float3(60, 132, 58), float3(136, 188, 84) };
        const float reach[3] = { 30, 22, 34 };
        for (int i = 0; i < 5; i++) {
            const float2 way[5] = { float2(1.0, -0.42), float2(-1.0, -0.42), float2(0.7, -0.9), float2(-0.62, -0.9), float2(0.12, -1.0) };
            int k = hm_leaf(H.p, float2(float(i % 2), 7.0), way[i], reach[n] * (0.8 + 0.2 * hm_hash(i, n)), 9.0);
            if (k > 0) c = hm_hour(H, leaf[k], 0.0);
        }
        return c;
    }
    if (n < 2) return n == 0 ? tree(H, c, o, 23, 19, 9, 2, 5, 0.08) : tree(H, c, o, 15, 13, 5, 2, 13, 0.14);
    // The cottage, as the meadow has it.
    int side = H.S.side > 0.0 ? 1 : -1;
    int2 q = H.p - int2(0, 1);
    if (q.y <= 0 && q.y > -6 && abs(q.x) <= 7) {
        float3 w = float3(236, 220, 188);
        if (q.x * side < -3) w *= 0.84;
        if (abs(q.x - 1) <= 1 && q.y > -5) w = float3(74, 122, 92);
        bool pane = (q.x == -5 || q.x == -4 || q.x == 5 || q.x == 4) && (q.y == -3 || q.y == -2);
        c = hm_hour(H, w, 0.08);
        if (pane) c = mix(hm_hour(H, float3(108, 132, 150), 0.08), wk_lab(float3(255, 206, 112)), 1.0 - H.day);
    }
    if (q.x >= 3 && q.x <= 5 && q.y < -9 && q.y >= -15) c = hm_hour(H, q.x == 3 ? float3(150, 104, 88) : float3(176, 126, 104), 0.08);
    if (q.y <= -6 && q.y >= -12 && abs(q.x) <= 9 - (-6 - q.y)) {
        float3 r = (q.x + q.y * 3) % 4 == 0 ? float3(168, 122, 70) : float3(194, 146, 84);
        if (q.y <= -11) r *= 1.12;
        if (q.y == -6) r *= 0.76;
        c = hm_hour(H, r, 0.08);
    }
    return c;
}

static float3 foam(thread const HMPlace &H, int reach) {
    float3 was = H.K.mid, c = hm_foam(H, was, 0, reach);
    return abs(c.x - was.x) + abs(c.y - was.y) + abs(c.z - was.z) < 0.02 || c.x < was.x ? NONE : c;
}

kernel void piece(texture2d<half, access::write> out [[texture(0)]], constant Q& q [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    HMPlace H;
    H.p = int2(at) - q.at;
    H.left = -4000; H.right = 4000; H.top = -90; H.bottom = q.size.y - 1 - q.at.y;
    H.step = q.step; H.part = 0; H.under = 0;
    H.S = wk_sky_state(q.sun, q.moon); H.K = wk_look(H.S);
    H.day = smoothstep(-3.0, 16.0, H.S.elev);
    H.night = 1.0 - smoothstep(-13.0, -4.0, H.S.elev);
    H.low = (1.0 - smoothstep(2.0, 16.0, H.S.elev)) * smoothstep(-9.0, -3.0, H.S.elev);
    float3 c = q.piece == 0 ? ground(q.place, H) : q.piece == 1 ? front(q.place, H) : q.piece < 5 ? thing(q.place, q.piece - 2, H)
        : foam(H, q.place == 2 ? 34 : 17);
    if (c.x < 0.0) { out.write(half4(0), at); return; }
    c.x = clamp(c.x, 0.0, 0.99);
    out.write(half4(half3(saturate(sk_linear_to_srgb(sk_oklab_to_linear(c)))), 1.0h), at);
}
