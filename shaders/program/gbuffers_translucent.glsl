// 前向半透明完整处理（water 入口）：按 mc_Entity 分流处理水面与玻璃等半透明方块。
// 水面走前向水体框架（波形/视差/折射快照/水雾/SSR 与天空反射），输出 alpha=1 覆盖 colortex6；
// 玻璃等走光照图前向着色，输出直通 alpha 交由引擎硬件混合。DRAWBUFFERS:6 位于入口文件。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/pipeline/material_texture.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/compat/lod/scene.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/aerial.glsl"
#include "/lib/lighting/ambient.glsl"
// 水面前向着色模块（按依赖顺序引入）
#include "/lib/water/waves.glsl"
#include "/lib/water/fog.glsl"
#include "/lib/water/ssr.glsl"
#include "/lib/water/reflection.glsl"
#include "/lib/water/surface.glsl"

VARYING vec2 vTexCoord;
VARYING vec4 vColor;
VARYING vec2 vLmcoord;
VARYING vec3 vViewPos;
flat VARYING vec3 vFaceNormalW;  // 顶点世界几何法线（flat 免插值与片元 dFdx/dFdy）
flat VARYING vec2 vJitter;       // TAA 抖动（UV 域，帧级常量免插值）
flat VARYING vec3 vSunDirection; // 帧级光照与大气数据（均免透视插值）
flat VARYING vec3 vMoonDirection;
flat VARYING vec3 vLightDirection;
flat VARYING vec3 vDirectLight;
#ifndef DIM_NO_ATMOSPHERE
flat VARYING vec4 vSunDiskTrans;
flat VARYING vec3 vMoonDiskTrans;
#endif
flat VARYING vec3 vSkyAmbient;
flat VARYING vec3 vHorizon;
// 打包标量标记降低插值属性加载：x=skyLutValid, y=bgDecodeScale, z=isWater
flat VARYING vec3 vWaterFlags;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// DRAWBUFFERS:6 定义于入口文件
layout(location = 0) out vec4 outColor; // colortex6

void main() {
    if (outsideRenderRegion()) discard;

    // water 族恒在 deferred 之后执行；vWaterFlags.z 为 flat varying，2x2 quad 内严格一致，免导数与隐式 mip 互扰
    vec2 lm = remapLightmap(vLmcoord);
    if (vWaterFlags.z > 0.5) {
        // 水面：免采图集（雾基色取顶点水色），着色器内完成合成并以 alpha=1 覆写
#ifdef DIM_NO_ATMOSPHERE
        vec4 sunDiskTrans = vec4(0.0);
        vec3 moonDiskTrans = vec3(0.0);
#else
        vec4 sunDiskTrans = vSunDiskTrans;
        vec3 moonDiskTrans = vMoonDiskTrans;
#endif
        // 尽早发射中心背景深度读取，利用后续去抖与坐标变换隐藏 depthtex1 LGSB 延迟
        float centerBgDepth = texelFetch(depthtex1, ivec2(gl_FragCoord.xy), 0).r;
        vec3 composited = shadeWaterSurface(vViewPos, vColor.rgb, lm,
                                            vSunDirection, vMoonDirection, vLightDirection, vHorizon,
                                            vWaterFlags.x, vDirectLight, sunDiskTrans, moonDiskTrans,
                                            vSkyAmbient, vWaterFlags.y, vJitter, vFaceNormalW,
                                            centerBgDepth);
        outColor = vec4(composited, 1.0);
    } else {
        // 玻璃等其余半透明：轻量前向光照，直通 alpha 交硬件混合（一致控制流直接走 TXB）
        vec4 color = sampleMaterialTexture(tex, vTexCoord) * vColor;
        if (color.a < CUTOUT_REF) discard;
        vec3 lit = forwardLightmapShade(srgbToLinear(color.rgb), lm, vSkyAmbient);
        outColor = vec4(lit, color.a);
    }
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

// 须使用 attribute vec4 声明以兼容旧版 OptiFine 属性绑定
attribute vec4 mc_Entity;

void main() {
    gl_Position = applyTAAJitter(ftransform());
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
    vLmcoord = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    vViewPos = (gl_ModelViewMatrix * gl_Vertex).xyz;

    bool isWater = mc_Entity.x == BLOCK_WATER;
    float lutValid = 0.0;
    vSkyAmbient = skyAmbientColor(lutValid);

    float bgDecodeScale = 1.0;
    if (isWater) {
        // 顶点世界几何法线（含零长度保护），免除片元 dFdx/dFdy 导数叉积与 2x2 边界跳变
        vec3 nView = gl_NormalMatrix * gl_Normal;
        float nLenSq = dot(nView, nView);
        vFaceNormalW = nLenSq > 1e-8 ? viewToWorldDirection(nView * inversesqrt(nLenSq)) : vec3(0.0, 1.0, 0.0);

        vJitter = taaJitterUV();
        vSunDirection = normalize(viewToWorldDirection(sunPosition));
        vMoonDirection = normalize(viewToWorldDirection(moonPosition));
        vLightDirection = normalize(viewToWorldDirection(shadowLightPosition));
        float r = EARTH_RADIUS + max(cameraPosition.y, 1.0);
#ifdef DIM_NO_DIRECT_LIGHT
        vDirectLight = vec3(0.0);
#elif defined(DIM_NO_ATMOSPHERE)
        vDirectLight = frameDirectIrradiance(vSunDirection.y, vMoonDirection.y)
                     * surfaceDirectTransmittance(r, vLightDirection, vSunDirection);
#else
        // 优先读取 composite14 预烘焙的 colortex7 gutter 帧级大气透射，避免海面数万顶点重复算 Chapman erfcx
        vec4 bakedDirect = texelFetch(gaux4, FRAME_DIRECT_LIGHT_TEXEL, 0);
        if (frameCounter > 1 && isSkyLutTexelValid(bakedDirect)) {
            vDirectLight = max(bakedDirect.rgb, vec3(0.0));
        } else {
            vDirectLight = frameDirectIrradiance(vSunDirection.y, vMoonDirection.y)
                         * surfaceDirectTransmittance(r, vLightDirection, vSunDirection);
        }
#endif
#ifndef DIM_NO_ATMOSPHERE
        vec4 bakedMoon = texelFetch(gaux4, FRAME_MOON_DISK_TEXEL, 0);
        if (frameCounter > 1 && isSkyLutTexelValid(bakedMoon)) {
            vSunDiskTrans = max(texelFetch(gaux4, FRAME_SUN_DISK_TEXEL, 0), vec4(0.0));
            vMoonDiskTrans = max(bakedMoon.rgb, vec3(0.0));
        } else {
            vSunDiskTrans = celestialSunTransmittance(r, vSunDirection);
            vMoonDiskTrans = celestialMoonTransmittance(r, vMoonDirection);
        }
#endif
        vHorizon = observerHorizonGeometry();

        // 背景快照解码系数：与 deferred_init 编码端读取同一曝光槽位
        float bgExposure = texelFetch(gaux4, EXPOSURE_TEXEL, 0).r;
        bgExposure = (bgExposure > 1e-4 && bgExposure < 1e4) ? bgExposure : 1.0;
        bgDecodeScale = WATER_BG_SNAPSHOT_HEADROOM / bgExposure;
    } else {
        vFaceNormalW = vec3(0.0, 1.0, 0.0);
        vJitter = vec2(0.0);
        vSunDirection = vec3(0.0, 1.0, 0.0);
        vMoonDirection = vec3(0.0, -1.0, 0.0);
        vLightDirection = vec3(0.0, 1.0, 0.0);
        vDirectLight = vec3(0.0);
#ifndef DIM_NO_ATMOSPHERE
        vSunDiskTrans = vec4(0.0);
        vMoonDiskTrans = vec3(0.0);
#endif
        vHorizon = vec3(0.0);
    }

    vWaterFlags = vec3(lutValid, bgDecodeScale, isWater ? 1.0 : 0.0);
}

#endif
