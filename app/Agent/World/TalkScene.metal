#include "TalkKit.h"

/// One triangle over the whole picture, for every animal's TALK_SCENE.
[[vertex]] TalkOut talkSceneVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    return { float4(p * 2.0 - 1.0, 0.0, 1.0) };
}
