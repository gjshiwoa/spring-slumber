// 阴影贴图 pass：支持 3 档入口宏以在 Iris 下按几何类型特化，同时保留默认 shadow 兜底兼容 OptiFine：
// - SHADOW_SOLID ：实心地形纯深度 pass（零纹理、零 discard、空 DRAWBUFFERS，恢复硬件 Early-Z/Fast-Z）；
// - SHADOW_CUTOUT：镂空地形纯深度 pass（仅采样 tex.a 做 ALPHA_CUTOUT，免 vColor 插值与 shadowcolor0 写出）；
// - 默认（shadow）：完整兼容路径（OptiFine 全几何 + Iris 半透明/实体/方块实体，输出透射色或 16-bit 水深）。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/pipeline/waving.glsl"

#ifndef SHADOW_SOLID
VARYING vec2 vTexCoord;
#ifndef SHADOW_CUTOUT
VARYING vec4 vColor;
flat VARYING float vIsWater; // 水面标记（block.8）
#endif
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

#ifdef SHADOW_SOLID

/* DRAWBUFFERS: */

void main() {}

#elif defined(SHADOW_CUTOUT)

/* DRAWBUFFERS: */

void main() {
    if (texture(tex, vTexCoord).a < ALPHA_CUTOUT) discard;
}

#else

/* DRAWBUFFERS:0 */

layout(location = 0) out vec4 outColor; // shadowcolor0：非水为透射色(a=1)，水面为 16-bit 阴影深度(rg) + 水标记(a=0.5)

void main() {
    if (vIsWater > 0.5) {
        // 零纹理采样：16-bit 打包水面阴影深度（deferred 端以 texelFetch 无损解包），彻底免除 PCF 焦散糊化
        outColor = vec4(pack16To2x8(gl_FragCoord.z), 0.0, SHADOW_COLOR_WATER_A);
        return;
    }
    vec4 color = texture(tex, vTexCoord) * vColor;
    if (color.a < ALPHA_CUTOUT) discard; // 透贴镂空

    outColor = vec4(color.rgb, 1.0);
}

#endif

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

#if !defined(SHADOW_SOLID) || defined(WAVING_PLANTS)
attribute vec4 mc_Entity; // block.properties 自定义 ID（须用 attribute 以兼容旧版 OptiFine）
#endif
#if defined(WAVING_PLANTS) && !defined(SHADOW_SOLID)
attribute vec4 mc_midTexCoord; // 纹理中点 uv，用于判定草类上顶点
#endif

void main() {
    // 显式观察/投影变换以便在观察空间插入植物晃动
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
#ifdef WAVING_PLANTS
#ifdef SHADOW_SOLID
    // 兼容流畅画质（Fast Leaves）树叶进入 solid 队列时的阴影同步晃动
    viewPos = applyLeavesWaving(viewPos, shadowModelViewInverse, mat3(shadowModelView), mc_Entity.x);
#else
    // 植物晃动（与 gbuffers 同源，保证阴影随几何同步）
    viewPos = applyPlantWaving(viewPos, shadowModelViewInverse, mat3(shadowModelView),
                               mc_Entity.x, gl_MultiTexCoord0.t, mc_midTexCoord.t);
#endif
#endif
    vec4 clipPos = gl_ProjectionMatrix * viewPos;
    gl_Position = clipPos;
    gl_Position.xy = shadowDistort(gl_Position.xy); // 正交投影下 clip.xy 即 NDC.xy
    gl_Position.z *= SHADOW_DEPTH_SCALE;
#ifndef SHADOW_SOLID
    vTexCoord = gl_MultiTexCoord0.xy;
#ifndef SHADOW_CUTOUT
    vColor = gl_Color;
    vIsWater = mc_Entity.x == BLOCK_WATER ? 1.0 : 0.0;
#endif
#endif
}

#endif
