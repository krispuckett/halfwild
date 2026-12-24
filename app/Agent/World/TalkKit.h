// The message bar's scene while you talk: an island animal's own shader, drawn one screen
// independent pixel to an art pixel (TalkRenderer.swift), for the bar to scale up square.
//
// An animal joins with one line at the end of its .metal file, after its shader:
//     TALK_SCENE(islandPixelWrenTalk, islandPixelWren)

#pragma once
#include <metal_stdlib>
using namespace metal;

/// TalkRenderer.Numbers, field for field.
struct TalkNumbers {
    float4 sun, moon;
    float2 size;        // the picture, art pixels
    float top;          // the row the animal's frame starts at
    float opened;       // how far across the scene has come in, art pixels
    float closed;       // how far across it has gone again
    float edge;         // how wide the broken edge of both is
    int count;          // the field's numbers
};

struct TalkOut { float4 position [[position]]; };

constant float tk_bayer4[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };

/// Whether the scene has come in here and not gone yet. Its edge is broken up in the grid's own
/// pixels, so it crosses the bar as part of the drawing.
static inline bool tk_covers(constant TalkNumbers &n, int2 cell) {
    float at = float(cell.x) + (tk_bayer4[(cell.y & 3) * 4 + (cell.x & 3)] + 0.5) / 16.0 * n.edge;
    return at < n.opened && at >= n.closed;
}

#define TALK_SCENE(name, draw) \
[[fragment]] half4 name(TalkOut in [[stage_in]], constant TalkNumbers &n [[buffer(0)]], \
                        device const float *field [[buffer(1)]]) { \
    if (!tk_covers(n, int2(in.position.xy))) return half4(0.0h); \
    return draw(in.position.xy - float2(0.0, n.top), half4(0.0h), n.sun, n.moon, float4(0.0), \
                float4(0.0, 0.0, 1.0, 0.0), field, n.count); \
}
