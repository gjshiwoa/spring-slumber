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
#ifndef PBR_MATERIALS
VARYING vec3 vViewNormal;
#endif
flat VARYING vec3 vSkyAmbient;
flat VARYING vec3 vLightDirection;
flat VARYING vec3 vDirectLight;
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
#ifdef PBR_MATERIALS
    // 导数须在 discard 前计算
    vec3 dp1 = dFdx(vViewPos);
    vec3 dp2 = dFdy(vViewPos);
    vec2 duv1 = dFdx(vTexCoord);
    vec2 duv2 = dFdy(vTexCoord);
#endif

    if (outsideRenderRegion()) discard;
    vec4 color = sampleMaterialTexture(tex, vTexCoord) * vColor;
    if (color.a < CUTOUT_REF) discard;
    color.rgb = mix(color.rgb, entityColor.rgb, entityColor.a);
    float texAlpha = color.a;

#ifdef SR_ENTITY_VELOCITY
    // 输出渲染分辨率归一化 UV 域的实体运动矢量
    outMotion = vec4(srEntityMotionVector(vViewPos, vVelocity,
                                          vClipTrue.xy / vClipTrue.w * 0.5 + 0.5), 1.0, 1.0);
#endif

    if (vAfterDeferred > 0.5) {
        // deferred 之后：简化前向光照，经 colortex6 硬件 alpha 混合输出；透传 colortex4/5 避免 Vulkan/严格驱动未初始化输出 UB
        ivec2 pixel = ivec2(gl_FragCoord.xy);
        outMaterial = texelFetch(gaux1, pixel, 0);
        outDetail = texelFetch(gaux2, pixel, 0);
        vec2 lm = remapLightmap(vLmcoord);
#ifdef PBR_MATERIALS
        vec3 viewNormal = gbufferViewNormal(dp1, dp2, duv1, duv2, vTexCoord);
#else
        vec3 viewNormal = gl_FrontFacing ? vViewNormal : -vViewNormal;
#endif
        vec3 lit = forwardEntityShade(srgbToLinear(color.rgb), viewNormal, lm, vViewPos,
                                      vLightDirection, vDirectLight, vSkyAmbient);
        outColor = vec4(lit, texAlpha);
    } else {
        color.a = MATERIAL_NONE;
#ifdef PBR_MATERIALS
        // deferred 之前：并发发射 normals/specular 隐藏长延迟，打包写入 colortex4/5；colortex6 写 0（混合下为 no-op）
        vec3 normalSample = sampleMaterialTexture(normals, vTexCoord, duv1, duv2).rgb;
        vec4 specularSample = sampleMaterialTexture(specular, vTexCoord, duv1, duv2);
        vec3 viewNormal = gbufferViewNormalFromSample(dp1, dp2, duv1, duv2, normalSample);
        outMaterial = packGbufferMaterialFromSample(color, specularSample);
#else
        vec3 viewNormal = gl_FrontFacing ? vViewNormal : -vViewNormal;
        outMaterial = vec4(pack4x8To2x16(color), 0.0, 0.0);
#endif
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
#ifndef PBR_MATERIALS
    vec3 nView = gl_NormalMatrix * gl_Normal;
    float nLenSq = dot(nView, nView);
    vViewNormal = nLenSq > 1e-8 ? nView * inversesqrt(nLenSq) : vec3(0.0, 0.0, 1.0);
#endif
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
    vLmcoord = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;

    // 先判定 pass 顺序：deferred 之前绘制的不透明实体（占绝大多数）跳过天光读取与 Chapman 大气透射计算
    bool afterDeferred = isAfterDeferred();
    vAfterDeferred = afterDeferred ? 1.0 : 0.0;
    if (afterDeferred) {
        float lutValid;
        vSkyAmbient = skyAmbientColor(lutValid);
        vLightDirection = normalize(viewToWorldDirection(shadowLightPosition));
#ifdef DIM_NO_DIRECT_LIGHT
        vDirectLight = vec3(0.0);
#elif defined(DIM_NO_ATMOSPHERE)
        vec3 sunDirWorld = normalize(viewToWorldDirection(sunPosition));
        vec3 directIrradiance = frameDirectIrradiance(sunDirWorld.y,
                                                      normalize(viewToWorldDirection(moonPosition)).y);
        vDirectLight = directIrradiance
                     * surfaceDirectTransmittance(EARTH_RADIUS + max(cameraPosition.y, 1.0),
                                                  vLightDirection, sunDirWorld);
#else
        vec4 bakedDirect = texelFetch(gaux4, FRAME_DIRECT_LIGHT_TEXEL, 0);
        if (frameCounter > 1 && isSkyLutTexelValid(bakedDirect)) {
            vDirectLight = max(bakedDirect.rgb, vec3(0.0));
        } else {
            vec3 sunDirWorld = normalize(viewToWorldDirection(sunPosition));
            vec3 directIrradiance = frameDirectIrradiance(sunDirWorld.y,
                                                          normalize(viewToWorldDirection(moonPosition)).y);
            vDirectLight = directIrradiance
                         * surfaceDirectTransmittance(EARTH_RADIUS + max(cameraPosition.y, 1.0),
                                                      vLightDirection, sunDirWorld);
        }
#endif
    } else {
        vSkyAmbient = vec3(0.0);
        vLightDirection = vec3(0.0, 1.0, 0.0);
        vDirectLight = vec3(0.0);
    }
}

#endif
