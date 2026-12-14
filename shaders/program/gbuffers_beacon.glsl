// 信标光柱 gbuffer（beaconbeam）：deferred 之前绘制，不启用引擎混合。
// 不透明核心写完整 gbuffer（自发光）；半透明外壳手动合成进 colortex4.rg 并保留背景细节。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/pipeline/material_texture.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"

VARYING vec2 vTexCoord;
VARYING vec4 vColor;
VARYING vec3 vViewPos;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:45 */

layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;  // colortex5

void main() {
    // 导数须在 discard 和分支前计算
    vec2 duv1 = dFdx(vTexCoord);
    vec2 duv2 = dFdy(vTexCoord);
    vec3 dp1 = dFdx(vViewPos);
    vec3 dp2 = dFdy(vViewPos);

    if (outsideRenderRegion()) discard;
    vec4 color = sampleMaterialTexture(tex, vTexCoord, duv1, duv2) * vColor;
    if (color.a < CUTOUT_REF) discard;

    vec4 previousMaterial = texelFetch(gaux1, ivec2(gl_FragCoord.xy), 0);

    if (color.a < ALPHA_BEACON_CORE) {
        // 半透明外壳：手动合成进背景 albedo，保留背景高光与法线/光照
        vec4 previousAlbedo = unpack2x16To4x8(previousMaterial.rg);
        vec3 previousColor = previousAlbedo.rgb;
        color.rgb = mix(previousColor, color.rgb, color.a);
        float marker = compositedMaterialMarker(previousAlbedo.a);
        outMaterial = vec4(pack4x8To2x16(vec4(color.rgb, marker)), previousMaterial.ba);
        outDetail = texelFetch(gaux2, ivec2(gl_FragCoord.xy), 0);
    } else {
        // 不透明核心：自发光整像素写入 gbuffer
        vec3 viewNormal = geomNormalFromDerivatives(dp1, dp2);
        vec4 specularMap = vec4(0.0, 0.0, 0.0, BEACON_CORE_EMISSIVE);
        outMaterial = vec4(pack4x8To2x16(vec4(color.rgb, MATERIAL_NONE)), pack4x8To2x16(specularMap));
        outDetail = vec4(encodeOctahedral(viewNormal), vec2(0.0));
    }
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    gl_Position = applyTAAJitter(ftransform());
    vViewPos = (gl_ModelViewMatrix * gl_Vertex).xyz;
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
}

#endif
