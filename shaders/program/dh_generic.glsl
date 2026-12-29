// Distant Horizons 通用对象 gbuffer（dh_generic）：屏蔽 DH 云以免污染自定义 2.5D 云，
// 其余通用远景对象（信标光束、模组 LOD 实体等）按标准 LOD 打包写入 colortex4/5。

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
flat VARYING float vDiscard;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:45 */

layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;   // colortex5

void main() {
    if (vDiscard > 0.5 || outsideRenderRegion()) discard;

    vec4 color = vec4(vColor.rgb, MATERIAL_LOD);
    outMaterial = vec4(pack4x8To2x16(color), 0.0, 0.0);
    outDetail = packGbufferDetail(vViewNormal, vLmcoord);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
#ifdef MC_RENDER_STAGE_CLOUDS
    if (renderStage == MC_RENDER_STAGE_CLOUDS) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        vColor = vec4(0.0);
        vLmcoord = vec2(0.0);
        vViewNormal = vec3(0.0, 0.0, 1.0);
        vDiscard = 1.0;
        return;
    }
#endif
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    gl_Position = applyTAAJitter(gl_ProjectionMatrix * viewPos);

    vec3 nView = gl_NormalMatrix * gl_Normal;
    float nLenSq = dot(nView, nView);
    vViewNormal = nLenSq > 1e-8 ? nView * inversesqrt(nLenSq) : vec3(0.0, 0.0, 1.0);

    vColor = gl_Color;
    vLmcoord = gl_MultiTexCoord2.xy;
    vDiscard = 0.0;
}

#endif
