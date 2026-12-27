// deferred3：合成 Voxy 最近半透明层至 colortex6，并同步更新 colortex4 背景快照。
// 位于 deferred2 之后、原版 water 之前；未启用 VOXY 时退化为 colortex6 透传。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/lighting/ambient.glsl"

#ifdef VOXY
#include "/lib/atmosphere/atmosphere.glsl"
#define FULLSCREEN_DIRECT_TRANSMITTANCE
#define FULLSCREEN_WATER_WAVES
#define FULLSCREEN_WATER_CELESTIAL
#include "/lib/common/pipeline/gbuffer_data.glsl"
#include "/lib/compat/voxy/scene.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/aerial.glsl"
#include "/lib/water/waves.glsl"
#include "/lib/water/fog.glsl"
#include "/lib/water/ssr.glsl"
#include "/lib/water/reflection.glsl"
#include "/lib/water/surface.glsl"
#include "/lib/compat/voxy/translucent.glsl"
#endif
#include "/program/fullscreen_vsh.glsl"

#ifdef STAGE_FRAGMENT
#ifdef VOXY
/* DRAWBUFFERS:64 */
#else
/* DRAWBUFFERS:6 */
#endif
layout(location = 0) out vec4 outColor;
#ifdef VOXY
layout(location = 1) out vec4 outSnapshot;
flat in vec2 vJitter;
flat in vec3 vSunDirection;
flat in vec3 vMoonDirection;
flat in vec3 vLightDirection;
flat in vec3 vDirectIrradiance;
flat in vec3 vDirectTransmittance;
#ifndef DIM_NO_ATMOSPHERE
flat in vec4 vSunDiskTrans;
flat in vec3 vMoonDiskTrans;
#endif
flat in vec3 vSkyAmbient;
flat in vec3 vHorizon;
flat in float vExposure;
flat in float vSkyLutValid;
flat in vec4 vWaveCapCS;
#endif

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
#ifdef VOXY
#ifdef DIM_NO_ATMOSPHERE
    vec4 sunDiskTrans = vec4(0.0);
    vec3 moonDiskTrans = vec3(0.0);
#else
    vec4 sunDiskTrans = vSunDiskTrans;
    vec3 moonDiskTrans = vMoonDiskTrans;
#endif
    vec3 color = compositeVoxyTranslucent(texelFetch(colortex6, pixel, 0).rgb,
        gl_FragCoord.xy, vJitter, vSunDirection, vMoonDirection, vLightDirection,
        vHorizon, vSkyLutValid, vDirectIrradiance * vDirectTransmittance,
        sunDiskTrans, moonDiskTrans, vSkyAmbient,
        WATER_BG_SNAPSHOT_HEADROOM / max(vExposure, 1e-5), vWaveCapCS);
    outColor = vec4(color, 1.0);
    outSnapshot = vec4(clamp(color * vExposure / WATER_BG_SNAPSHOT_HEADROOM, 0.0, 1.0), 1.0);
#else
    outColor = texelFetch(colortex6, pixel, 0);
#endif
}
#endif
