// Distant Horizons 前向半透明 pass（dh_water）：位于 deferred 之后、原版 water 之前。
// 片元内先按 depthtex1 剔除被原版不透明几何/手部遮挡的像素；水面复用 shadeWaterSurface，
// 其余半透明走光照图前向着色直通 alpha 交硬件混合。DRAWBUFFERS:6 位于入口文件。

#ifndef DISTANT_HORIZONS
#define DISTANT_HORIZONS
#endif

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/compat/lod/scene.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/aerial.glsl"
#include "/lib/lighting/ambient.glsl"
// 远景 DH 水面启用编译期精简（跳过视差、双相毛细与亚像素折射守卫），保留阴影/水雾/SSS/SSR 无缝衔接
#define WATER_LOD_SIMPLIFIED
#include "/lib/water/waves.glsl"
#include "/lib/water/fog.glsl"
#include "/lib/water/ssr.glsl"
#include "/lib/water/reflection.glsl"
#include "/lib/water/surface.glsl"

VARYING vec4 vColor;
VARYING vec2 vLmcoord;
VARYING vec3 vViewPos;
VARYING vec2 vRelWorldXZ;
flat VARYING vec3 vFaceNormalW;
flat VARYING vec2 vJitter;
flat VARYING vec3 vSunDirection;
flat VARYING vec3 vMoonDirection;
flat VARYING vec3 vLightDirection;
flat VARYING vec3 vDirectLight;
#ifndef DIM_NO_ATMOSPHERE
flat VARYING vec4 vSunDiskTrans;
flat VARYING vec3 vMoonDiskTrans;
#endif
flat VARYING vec3 vSkyAmbient;
flat VARYING vec3 vHorizon;
// 打包标量标记：x=skyLutValid, y=bgDecodeScale, z=isWater
flat VARYING vec3 vWaterFlags;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// DRAWBUFFERS:6 定义于入口文件
layout(location = 0) out vec4 outColor; // colortex6

void main() {
    if (outsideRenderRegion()) discard;
    // 水平距离小于 far * DH_CULL_FAR_FACTOR 直接丢弃，防止 DH 重叠带半透明方块穿透原版玻璃或与原版水面双混
    float cullDist = far * DH_CULL_FAR_FACTOR;
    if (dot(vRelWorldXZ, vRelWorldXZ) < cullDist * cullDist) discard;

    // DH 硬件深度测试不含原版几何：原版已存在不透明深度（含手部）一律丢弃，与 deferred_init 保持一致
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    float vanillaDepth = texelFetch(depthtex1, pixel, 0).r;
    if (vanillaDepth < 1.0) discard;

    vec2 lm = remapLightmap(vLmcoord);
    if (vWaterFlags.z > 0.5) {
#ifdef DIM_NO_ATMOSPHERE
        vec4 sunDiskTrans = vec4(0.0);
        vec3 moonDiskTrans = vec3(0.0);
#else
        vec4 sunDiskTrans = vSunDiskTrans;
        vec3 moonDiskTrans = vMoonDiskTrans;
#endif
        vec3 composited = shadeWaterSurface(vViewPos, vColor.rgb, lm,
                                            vSunDirection, vMoonDirection, vLightDirection, vHorizon,
                                            vWaterFlags.x, vDirectLight, sunDiskTrans, moonDiskTrans,
                                            vSkyAmbient, vWaterFlags.y, vJitter, vFaceNormalW,
                                            vanillaDepth);
        outColor = vec4(composited, 1.0);
    } else {
        vec4 color = vColor;
#ifdef DISTANT_HORIZONS_TEXTURES
        if (dh_hasTexture()) {
            vec4 tile = dh_sampleTexture();
            vec3 texturedColor = clamp(color.rgb * (tile.rgb * 2.0), 0.0, 1.0);
            color.rgb = mix(color.rgb, texturedColor, tile.a);
        }
#endif
        if (color.a < CUTOUT_REF) discard;
        vec3 lit = forwardLightmapShade(srgbToLinear(color.rgb), lm, vSkyAmbient);
        outColor = vec4(lit, color.a);
    }
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    gl_Position = applyTAAJitter(gl_ProjectionMatrix * viewPos);
    vColor = gl_Color;
    vLmcoord = gl_MultiTexCoord2.xy;
    vViewPos = viewPos.xyz;
    vRelWorldXZ = (gbufferModelViewInverse * viewPos).xz;
    vJitter = taaJitterUV();

#ifdef DH_BLOCK_WATER
    bool isWater = dhMaterialId == DH_BLOCK_WATER;
#else
    bool isWater = false;
#endif
    float lutValid = 0.0;
    vSkyAmbient = skyAmbientColor(lutValid);

    float bgDecodeScale = 1.0;
    if (isWater) {
        vec3 nView = gl_NormalMatrix * gl_Normal;
        float nLenSq = dot(nView, nView);
        vFaceNormalW = nLenSq > 1e-8 ? viewToWorldDirection(nView * inversesqrt(nLenSq)) : vec3(0.0, 1.0, 0.0);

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

        float bgExposure = texelFetch(gaux4, EXPOSURE_TEXEL, 0).r;
        bgExposure = (bgExposure > 1e-4 && bgExposure < 1e4) ? bgExposure : 1.0;
        bgDecodeScale = WATER_BG_SNAPSHOT_HEADROOM / bgExposure;
    } else {
        vFaceNormalW = vec3(0.0, 1.0, 0.0);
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
