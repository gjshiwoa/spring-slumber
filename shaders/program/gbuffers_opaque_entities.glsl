// 实体 gbuffer（entities）：叠加 entityColor 后按 pass 顺序自适应输出。
// deferred 之前写入 colortex4/5；deferred 之后走简化前向光照并经 colortex6 硬件 alpha 混合输出。
// 启用 SR_ENTITY_VELOCITY 时两路路径均输出 colortex31 实体运动矢量。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/pipeline/material_texture.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"
#include "/lib/common/pipeline/pass_order_marker.glsl"
#include "/lib/common/pipeline/material.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/lighting/ambient.glsl"

VARYING vec2 vTexCoord;
VARYING vec4 vColor;
VARYING vec2 vLmcoord;
VARYING vec3 vViewPos;
VARYING vec3 vSkyAmbient;
VARYING vec3 vLightDirection;
VARYING vec3 vDirectIrradiance;
VARYING vec3 vDirectTransmittance;
flat VARYING float vAfterDeferred; // pass 顺序标记（0/1）
#ifdef SR_ENTITY_VELOCITY
VARYING vec3 vVelocity;
VARYING vec4 vClipTrue; // 抖动前裁剪坐标（未除 w，避免大三角形透视插值误差）
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// 须直接检查引擎注入宏而非派生宏，避免旧版 OptiFine 误扫失活分支导致漏掉 DRAWBUFFERS
#if defined(SR_INSTALLED) && defined(SR_SHOULD_APPLY_SCALE) && SR_SHOULD_APPLY_SCALE == 1 && defined(SR_IRIS_EXT_VELOCITY) && SR_IRIS_EXT_VELOCITY == 1
/* RENDERTARGETS: 4,5,6,31 */
#else
/* DRAWBUFFERS:456 */
#endif

layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;   // colortex5
layout(location = 2) out vec4 outColor;    // colortex6
#ifdef SR_ENTITY_VELOCITY
layout(location = 3) out vec4 outMotion;   // colortex31
#endif

void main() {
    // 导数须在 discard 前计算
    vec3 dp1 = dFdx(vViewPos);
    vec3 dp2 = dFdy(vViewPos);
    vec2 duv1 = dFdx(vTexCoord);
    vec2 duv2 = dFdy(vTexCoord);

    if (outsideRenderRegion()) discard;
    vec4 color = sampleMaterialTexture(tex, vTexCoord, duv1, duv2) * vColor;
    if (color.a < CUTOUT_REF) discard;
    color.rgb = mix(color.rgb, entityColor.rgb, entityColor.a);
    float texAlpha = color.a;

#ifdef SR_ENTITY_VELOCITY
    // 输出渲染分辨率归一化 UV 域的实体运动矢量
    outMotion = vec4(srEntityMotionVector(vViewPos, vVelocity,
                                          vClipTrue.xy / vClipTrue.w * 0.5 + 0.5), 1.0, 1.0);
#endif

    if (vAfterDeferred > 0.5) {
        // deferred 之后：简化前向光照，经 colortex6 硬件 alpha 混合输出
        vec2 lm = remapLightmap(vLmcoord);
        vec3 viewNormal = gbufferViewNormal(dp1, dp2, duv1, duv2, vTexCoord);
        vec3 lit = forwardEntityShade(srgbToLinear(color.rgb), viewNormal, lm, vViewPos,
                                      vLightDirection, vDirectIrradiance, vDirectTransmittance,
                                      vSkyAmbient);
        outColor = vec4(lit, texAlpha);
    } else {
        // deferred 之前：打包写入 colortex4/5；colortex6 写 0（混合下为 no-op）
        color.a = MATERIAL_NONE;
        vec3 viewNormal = gbufferViewNormal(dp1, dp2, duv1, duv2, vTexCoord);
        outMaterial = packGbufferMaterial(color, vTexCoord, duv1, duv2);
        outDetail = packGbufferDetail(viewNormal, vLmcoord);
        outColor = vec4(0.0);
    }
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

#ifdef SR_ENTITY_VELOCITY
attribute vec3 at_velocity; // 须使用 attribute 声明以兼容旧版 OptiFine
#endif

void main() {
    vec4 clipPos = ftransform();
#ifdef SR_ENTITY_VELOCITY
    // 在抖动前记录无抖动裁剪坐标与实体速度
    vClipTrue = clipPos;
    vVelocity = at_velocity;
#endif
    gl_Position = applyTAAJitter(clipPos);
    vViewPos = (gl_ModelViewMatrix * gl_Vertex).xyz;
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
    vLmcoord = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;

    // 帧级天光与直射数据（供 deferred 之后的前向路径使用）
    float lutValid;
    vSkyAmbient = skyAmbientColor(lutValid);
    vLightDirection = normalize(viewToWorldDirection(shadowLightPosition));
    float sunHeight = normalize(viewToWorldDirection(sunPosition)).y;
    vDirectIrradiance = frameDirectIrradiance(sunHeight,
                                              normalize(viewToWorldDirection(moonPosition)).y);
    vDirectTransmittance = exp(-opticalDepthToSpace(EARTH_RADIUS + max(cameraPosition.y, 1.0),
                                                    vLightDirection.y) * DIRECT_TRANSMITTANCE_TAU_SCALE);

#ifndef DIM_NO_DIRECT_LIGHT
    float dawn = clearDawnWeight() * smoothstep(0.0, 0.015, sunHeight);
    vDirectTransmittance = surfaceDawnTransmission(vDirectTransmittance, dawn);
    vSkyAmbient = dawnSideLight(vSkyAmbient, vSkyAmbient, dawn);
#endif
    vAfterDeferred = isAfterDeferred() ? 1.0 : 0.0;
}

#endif
