// Distant Horizons 不透明地形 gbuffer（dh_terrain）：早于原版地形执行，打包写入 colortex4/5。
// 复用原版观察空间与 TAAU/SR 渲染子区域；支持新版 DISTANT_HORIZONS_TEXTURES 纹理混合与树叶 SSS 标记。

#ifndef DISTANT_HORIZONS
#define DISTANT_HORIZONS
#endif

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/noise.glsl"

VARYING vec3 vColor;
VARYING vec2 vLmcoord;
flat VARYING vec2 vNormalOct;
flat VARYING float vMaterialID;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:45 */

layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;   // colortex5

void main() {
    if (outsideRenderRegion()) discard;

    vec3 rgb = vColor;
#ifdef DISTANT_HORIZONS_TEXTURES
    if (dh_hasTexture()) {
        vec4 tile = dh_sampleTexture();
        vec3 texturedColor = clamp(rgb * (tile.rgb * 2.0), 0.0, 1.0);
        rgb = mix(rgb, texturedColor, tile.a);
    }
#endif

    outMaterial = vec4(pack4x8To2x16(vec4(rgb, vMaterialID)), 0.0, 0.0);
    outDetail = vec4(vNormalOct, vLmcoord);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    gl_Position = applyTAAJitter(gl_ProjectionMatrix * viewPos);

    // DH 体素面为平面法线，顶点阶段直接完成八面体编码并 flat 传递，省片元编码与 1 路 varying
    vNormalOct = encodeOctahedral(gl_NormalMatrix * gl_Normal);

    vColor = gl_Color.rgb;
    vLmcoord = gl_MultiTexCoord2.xy;
#ifdef DH_BLOCK_LEAVES
    vMaterialID = dhMaterialId == DH_BLOCK_LEAVES ? MATERIAL_LOD_VEGETATION : MATERIAL_LOD;
#else
    vMaterialID = MATERIAL_LOD;
#endif
}

#endif
