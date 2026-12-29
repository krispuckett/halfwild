// The same for the place it lives (AnimalHome.metal).
#define stitchable
#include SRC
struct H { float4 sun, moon, from; float2 size; float step; };
kernel void home(texture2d<half, access::write> out [[texture(0)]], constant H& h [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    out.write(animalHome(float2(at) + 0.5, half4(0), h.size, 1.0, h.step, h.sun, h.moon, h.from), at);
}
