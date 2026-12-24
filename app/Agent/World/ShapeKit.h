// Noise and color for the world's shader: a hash, value noise, fBm, and conversions between
// sRGB, linear light and OKLAB. WorldKit.h includes this; nothing here draws anything.
//
// Credits (CREDITS.md in this folder has the same list):
//   - sk_hash is "Hash without Sine" by Dave Hoskins (2014), used under the MIT license.
//     Its notice is below, above the function.
//   - sk_noise is value noise smoothed with Ken Perlin's quintic fade curve (6t^5 - 15t^4 +
//     10t^3, from "Improving Noise", 2002). Written here from that description.
//   - sk_fbm is fractal Brownian motion: octaves of noise, each at twice the frequency and half
//     the weight, turned by a fixed rotation between octaves so no ridge lines up with an axis.
//     A standard technique; Inigo Quilez's articles on fBm describe the rotation. Written here.
//   - sk_srgb_to_linear and sk_linear_to_srgb are the sRGB transfer functions from the sRGB
//     standard (IEC 61966-2-1).
//   - sk_linear_to_oklab and sk_oklab_to_linear use the OKLAB matrices by Björn Ottosson (2020),
//     which he released into the public domain and under the MIT license.

#pragma once
#include <metal_stdlib>
using namespace metal;

// MARK: Noise

// Hash without Sine
// Copyright (c) 2014 David Hoskins.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software
// and associated documentation files (the "Software"), to deal in the Software without
// restriction, including without limitation the rights to use, copy, modify, merge, publish,
// distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
// Software is furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all copies or
// substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING
// BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
// NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
// DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
static inline float sk_hash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

/// Value noise: a hash at each corner of the unit cell, blended with the quintic fade.
static inline float sk_noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = sk_hash(i);
    float b = sk_hash(i + float2(1.0, 0.0));
    float c = sk_hash(i + float2(0.0, 1.0));
    float d = sk_hash(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

/// fBm, normalized to about 0 to 1 with its middle at 0.5 whatever the octaves.
static inline float sk_fbm(float2 p, int octaves) {
    float value = 0.0;
    float amplitude = 0.5;
    float total = 0.0;
    float2x2 rot = float2x2(0.8, -0.6, 0.6, 0.8);
    for (int i = 0; i < octaves; i++) {
        value += amplitude * sk_noise(p);
        total += amplitude;
        p = rot * p * 2.0;
        amplitude *= 0.5;
    }
    return value / total;
}

// MARK: Color

static inline float3 sk_srgb_to_linear(float3 c) {
    c = max(c, 0.0);
    return select(c * (1.0 / 12.92), pow((c + 0.055) * (1.0 / 1.055), 2.4), c > 0.04045);
}

static inline float3 sk_linear_to_srgb(float3 c) {
    c = max(c, 0.0);
    return select(c * 12.92, 1.055 * pow(c, 1.0 / 2.4) - 0.055, c > 0.0031308);
}

// OKLAB, by Björn Ottosson (2020): https://bottosson.github.io/posts/oklab/
static inline float3 sk_linear_to_oklab(float3 c) {
    float l = 0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b;
    float m = 0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b;
    float s = 0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b;
    float l_ = pow(max(l, 0.0), 1.0 / 3.0);
    float m_ = pow(max(m, 0.0), 1.0 / 3.0);
    float s_ = pow(max(s, 0.0), 1.0 / 3.0);
    return float3(0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
                  1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
                  0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_);
}

static inline float3 sk_oklab_to_linear(float3 lab) {
    float l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
    float m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
    float s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
    float l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_;
    return float3( 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                  -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                  -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}
