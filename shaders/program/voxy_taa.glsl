// Voxy TAA 抖动注入片段：返回与当前渲染分辨率对齐的 NDC 抖动偏移。
#include "/lib/common/globals/constants.glsl"
#ifdef SR_UPSCALE
vec2 jitter = voxyTaaJitter;
#elif defined(TAAU)
vec2 jitter = TAA_JITTER_SAMPLES[frameCounter & 15] * TAA_JITTER_SCALE;
#else
vec2 jitter = TAA_JITTER_SAMPLES[frameCounter & 7] * TAA_JITTER_SCALE;
#endif
#if defined(SR_UPSCALE)
// 对齐 Voxy setupViewport 的浮点缩放后向下取整逻辑
return 2.0 * jitter / max(floor(vec2(viewWidth, viewHeight) * EFFECTIVE_RENDER_SCALE), vec2(1.0));
#elif defined(EFFECTIVE_RENDER_SCALE)
return 2.0 * jitter / (vec2(viewWidth, viewHeight) * EFFECTIVE_RENDER_SCALE);
#else
return 2.0 * jitter / vec2(viewWidth, viewHeight);
#endif
