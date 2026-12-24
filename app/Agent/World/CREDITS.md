# Credits for the world and the animals

The world (the mountains under a real sky in the turn's Live Activity) is drawn by
`WorldPeaks.metal`, on `WorldKit.h` and `ShapeKit.h`. The eight animals (wren, crow, whale, dolphin,
wolf, lion, bat and corgi) are the `IslandPixel` files, and the places they live, in a new thread,
are `AnimalHome.metal`, on the same two headers. Their drawings, their movement and their shaders are made for this app, and
most of the rest is written for it. These parts use other people's work or well-known techniques.

## Code used under a license

**Hash without Sine**, by Dave Hoskins (2014). MIT license. `sk_hash` in `ShapeKit.h` is his
`hash12`. Every random number in the world comes from it: the noise, the stars, the firs, the
cloud lobes, the grain and the dither. So does the dust that streaks past the wren.

```
Copyright (c) 2014 David Hoskins.

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
associated documentation files (the "Software"), to deal in the Software without restriction,
including without limitation the rights to use, copy, modify, merge, publish, distribute,
sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or
substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT
OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

**OKLAB**, by Björn Ottosson (2020). Public domain, and also offered under the MIT license
(Copyright (c) 2020 Björn Ottosson). `sk_linear_to_oklab` and `sk_oklab_to_linear` in
`ShapeKit.h` use his matrices. Every color in the world and on the animals is mixed in OKLAB, so
the light never jumps between hours. Source: https://bottosson.github.io/posts/oklab/

## Techniques, written here

- **Value noise with a quintic fade** (`sk_noise`). The fade curve 6t^5 - 15t^4 + 10t^3 is Ken
  Perlin's, from "Improving Noise" (2002).
- **Fractal Brownian motion with a rotation between octaves** (`sk_fbm`). Octaves of noise at
  twice the frequency and half the weight, each turned by a fixed rotation so no ridge lines up
  with an axis. Inigo Quilez's articles on fBm describe the rotation.
- **Domain warping** (`pk_range` in `WorldPeaks.metal`). The line between each peak's lit and
  shaded face is pushed sideways by fBm before it is drawn, one step of the technique Inigo
  Quilez describes in his article on domain warping.
- **Ridged noise** (`pk_crags` and `pk_foot` in `WorldPeaks.metal`). Noise folded as
  1 - |2n - 1| makes sharp crests, F. Kenton Musgrave's idea from "Texturing and Modeling: A
  Procedural Approach" (1994).
- **The sRGB transfer functions** (`sk_srgb_to_linear`, `sk_linear_to_srgb`), from the sRGB
  standard, IEC 61966-2-1.
- **Triangular dither** (`wk_finish` in `WorldKit.h`). Two random values summed add one code
  value of noise before the color is rounded to 8 bits, the usual way to hide banding in a
  gradient.

- **Hashing whole numbers** (`hash` in the animals' simulations). The two large primes it
  multiplies by, 73856093 and 19349663, are the ones in Teschner and others, "Optimized Spatial
  Hashing for Collision Detection of Deformable Objects" (2003). It picks which plant or star
  stands where, so nothing is random and a turn always looks the same.

Everything else (the sky's seven moments, the sun and the moon at their real places and phase,
the cloud towers, the haze, the mountain ranges, the firs, the snow, the animals and what they
move through) is this app's own.
