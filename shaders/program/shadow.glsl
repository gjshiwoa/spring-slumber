// 阴影贴图 pass：向 shadowtex0/1 写入深度，向 shadowcolor0 输出透射色或水面焦散（含水标记）。
// 顶点侧执行植物晃动（与 gbuffers 同步）及阴影空间扭曲/深度压缩，不施加 TAA 抖动。
// 片段侧手动 ALPHA_CUTOUT 剔除镂空几何（水面优先输出焦散，不参与 cutout）。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/pipeline/waving.glsl"
#include "/lib/lighting/caustics.glsl"

VARYING vec2 vTexCoord;
VARYING vec4 vColor;
#ifdef WATER_CAUSTICS
VARYING vec3 vWorldPos;      // 绝对世界坐标（仅水顶点计算，用于焦散锚定）
flat VARYING float vIsWater; // 水面标记
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:0 */

layout(location = 0) out vec4 outColor; // shadowcolor0：透射色（水面为焦散*tint + 水标记）

void main() {
#ifdef WATER_CAUSTICS
    if (vIsWater > 0.5) {
        // rgba8 仅存 [0,1] 焦散轮廓，读取端按水标记重建 HDR 焦点
        outColor = vec4(vColor.rgb * waterCaustics(vWorldPos), SHADOW_COLOR_WATER_A);
        return;
    }
#endif
    vec4 color = texture(tex, vTexCoord) * vColor;
    if (color.a < ALPHA_CUTOUT) discard; // 透贴镂空

    outColor = vec4(color.rgb, 1.0);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

#if defined(WATER_CAUSTICS) || defined(WAVING_PLANTS)
attribute vec4 mc_Entity; // block.properties 自定义 ID（须用 attribute 以兼容旧版 OptiFine）
#endif
#ifdef WAVING_PLANTS
attribute vec4 mc_midTexCoord; // 纹理中点 uv，用于判定草类上顶点
#endif

void main() {
    // 显式观察/投影变换以便在观察空间插入植物晃动
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
#ifdef WATER_CAUSTICS
    // 仅水顶点重建世界坐标以节省非水顶点逆矩阵开销
    vWorldPos = vec3(0.0);
    vIsWater = mc_Entity.x == BLOCK_WATER ? 1.0 : 0.0;
    if (vIsWater > 0.5) vWorldPos = (shadowModelViewInverse * viewPos).xyz + cameraPosition;
#endif
#ifdef WAVING_PLANTS
    // 植物晃动（与 gbuffers 同源，保证阴影随几何同步）
    viewPos = applyPlantWaving(viewPos, shadowModelViewInverse, mat3(shadowModelView),
                               mc_Entity.x, gl_MultiTexCoord0.t, mc_midTexCoord.t);
#endif
    vec4 clipPos = gl_ProjectionMatrix * viewPos;
    gl_Position = clipPos;
    gl_Position.xy = shadowDistort(gl_Position.xy); // 正交投影下 clip.xy 即 NDC.xy
    gl_Position.z *= SHADOW_DEPTH_SCALE;
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
}

#endif
