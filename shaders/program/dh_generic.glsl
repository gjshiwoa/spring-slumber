// Distant Horizons 通用对象 gbuffer（dh_generic）：屏蔽 DH 云以免污染自定义 2.5D 云，
// 其余通用远景对象（信标光束、模组 LOD 实体等）按标准 LOD 打包写入 colortex4/5。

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
VARYING vec3 vViewNormal;
VARYING vec2 vRelWorldXZ;
flat VARYING float vDiscard;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:45 */

layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;   // colortex5

void main() {
    if (vDiscard > 0.5 || outsideRenderRegion()) discard;
    float cullDist = far * DH_CULL_FAR_FACTOR;
    if (dot(vRelWorldXZ, vRelWorldXZ) < cullDist * cullDist) discard;

    outMaterial = vec4(pack4x8To2x16(vec4(vColor, MATERIAL_LOD)), 0.0, 0.0);
    outDetail = vec4(encodeOctahedral(vViewNormal), vLmcoord);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
#ifdef MC_RENDER_STAGE_CLOUDS
    if (renderStage == MC_RENDER_STAGE_CLOUDS) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        vColor = vec3(0.0);
        vLmcoord = vec2(0.0);
        vViewNormal = vec3(0.0, 0.0, 1.0);
        vRelWorldXZ = vec2(0.0);
        vDiscard = 1.0;
        return;
    }
#endif
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    gl_Position = applyTAAJitter(gl_ProjectionMatrix * viewPos);
    vRelWorldXZ = (gbufferModelViewInverse * viewPos).xz;

    vViewNormal = gl_NormalMatrix * gl_Normal;

    vColor = gl_Color.rgb;
    vLmcoord = gl_MultiTexCoord2.xy;
    vDiscard = 0.0;
}

#endif
