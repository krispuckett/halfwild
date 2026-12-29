// Wraps one animal's stitchable shader (SRC, its function FN), as the app ships it, in a compute kernel.
// One pixel out is one art pixel.
#define stitchable
#include SRC
struct P { float4 sun, moon, solid, place; int count; };
kernel void animal(texture2d<half, access::write> out [[texture(0)]], constant P& p [[buffer(0)]],
                   device const float *field [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {
    out.write(FN((float2(at) + 0.5) * p.place.z, half4(0), p.sun, p.moon, p.solid, p.place, field, p.count), at);
}
