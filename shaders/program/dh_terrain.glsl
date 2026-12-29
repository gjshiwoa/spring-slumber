// Distant Horizons 不透明地形 gbuffer（dh_terrain）：早于原版地形执行，打包写入 colortex4/5。
// 复用原版观察空间与 TAAU/SR 渲染子区域；支持新版 DISTANT_HORIZONS_TEXTURES 纹理混合与树叶 SSS 标记。

#ifndef DISTANT_HORIZONS
#define DISTANT_HORIZONS
#endif

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/pipeline/material_texture.glsl"
#include "/lib/common/pipeline/material.glsl"

VARYING vec4 vColor;
VARYING vec2 vLmcoord;
VARYING vec3 vViewNormal;
flat VARYING float vMaterialID;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:45 */

layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;   // colortex5

void main() {
    if (outsideRenderRegion()) discard;

    vec4 color = vColor;
#ifdef DISTANT_HORIZONS_TEXTURES
    if (dh_hasTexture()) {
        vec4 tile = dh_sampleTexture();
        vec3 texturedColor = clamp(color.rgb * (tile.rgb * 2.0), 0.0, 1.0);
        color.rgb = mix(color.rgb, texturedColor, tile.a);
    }
#endif
    color.a = vMaterialID;

    outMaterial = vec4(pack4x8To2x16(color), 0.0, 0.0);
    outDetail = packGbufferDetail(vViewNormal, vLmcoord);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    gl_Position = applyTAAJitter(gl_ProjectionMatrix * viewPos);

    vec3 nView = gl_NormalMatrix * gl_Normal;
    float nLenSq = dot(nView, nView);
    vViewNormal = nLenSq > 1e-8 ? nView * inversesqrt(nLenSq) : vec3(0.0, 0.0, 1.0);

    vColor = gl_Color;
    vLmcoord = gl_MultiTexCoord2.xy;
#ifdef DH_BLOCK_LEAVES
    vMaterialID = dhMaterialId == DH_BLOCK_LEAVES ? MATERIAL_LOD_VEGETATION : MATERIAL_LOD;
#else
    vMaterialID = MATERIAL_LOD;
#endif
}

#endif
