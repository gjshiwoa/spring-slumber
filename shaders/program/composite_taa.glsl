// TAA / TAAU 解析 pass：结合历史缓冲 colortex3 与当前 colortex6 输出抗锯齿场景色，
// 并将混合色与锚点线性深度写回 colortex3 供下帧重投影。
// SR 超分接管时仅透传 colortex6（不可 discard），停止写入 colortex3。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/compat/voxy/scene.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/lighting/ambient.glsl"
#include "/program/fullscreen_vsh.glsl"
#include "/lib/post/taa.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// 通用全屏 vsh 传入的帧数据
in vec2 vTexCoord;
in vec2 vJitter;
in float vExposure; // 上一帧自适应曝光，用于钳制域归一化

// 引擎输出指令须直接检查 SR 注入宏，避免旧版 OptiFine 将失活分支中的派生宏误判为启用
#if defined(SR_INSTALLED) && defined(SR_SHOULD_APPLY_SCALE) && SR_SHOULD_APPLY_SCALE == 1
/* DRAWBUFFERS:6 */
#else
/* DRAWBUFFERS:63 */
#endif

layout(location = 0) out vec4 outColor;   // colortex6：解析后的场景颜色
#ifndef SR_UPSCALE
layout(location = 1) out vec4 outHistory; // colortex3：rgb = 混合色，a = 锚点线性深度
#endif

void main() {
#ifdef SR_UPSCALE
    // SR 接管时透传超分结果，不可 discard 以维持缓冲翻转语义
    outColor = texelFetch(colortex6, ivec2(gl_FragCoord.xy), 0);
#else
    float historyDepth;
    float debugValue;
    vec3 color = resolveTAA(vTexCoord, ivec2(gl_FragCoord.xy), vJitter, vExposure, historyDepth, debugValue);

#if TAA_DEBUG_VIEW > 0
    // 诊断值写入 alpha，保持 RGB 不变以免干扰 bloom 与自动曝光
    outColor = vec4(color, debugValue);
#else
    outColor = vec4(color, 1.0);
#endif
    outHistory = vec4(color, historyDepth);
#endif
}

#endif
