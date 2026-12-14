// 纯色手动合成 gbuffer（basic 等）：deferred 之前绘制，关闭引擎混合。
// 采样背景打包颜色手动 mix 后写回 colortex4.rg，保留高光与 colortex5。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"

VARYING vec4 vColor;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:4 */

layout(location = 0) out vec4 outMaterial; // colortex4

void main() {
    if (outsideRenderRegion()) discard;

    // 手动与背景打包颜色合成，保留背景高光与兼容标记
    vec4 previous = texelFetch(gaux1, ivec2(gl_FragCoord.xy), 0);
    vec4 previousAlbedo = unpack2x16To4x8(previous.rg);
    vec3 previousColor = previousAlbedo.rgb;
    vec3 color = mix(previousColor, vColor.rgb, vColor.a);

    float marker = compositedMaterialMarker(previousAlbedo.a);
    outMaterial = vec4(pack4x8To2x16(vec4(color, marker)), previous.ba);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    gl_Position = applyTAAJitter(ftransform());
    vColor = gl_Color;
}

#endif
