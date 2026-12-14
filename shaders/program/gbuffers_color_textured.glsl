// 带纹理手动合成 gbuffer（spidereyes / armor_glint 等）：deferred 之前绘制，关闭引擎混合。
// 采样背景打包颜色手动合成后写回 colortex4.rg（支持 MANUAL_COMPOSITE_ADDITIVE 加色档），保留 colortex5。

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

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:4 */

layout(location = 0) out vec4 outMaterial; // colortex4

void main() {
    // 导数须在 discard 前计算
    vec2 duv1 = dFdx(vTexCoord);
    vec2 duv2 = dFdy(vTexCoord);

    if (outsideRenderRegion()) discard;

    vec4 color = sampleMaterialTexture(tex, vTexCoord, duv1, duv2) * vColor;
    if (color.a < CUTOUT_REF) discard;

    // 手动与背景打包颜色合成，保留背景高光与兼容标记
    vec4 previous = texelFetch(gaux1, ivec2(gl_FragCoord.xy), 0);
    vec4 previousAlbedo = unpack2x16To4x8(previous.rg);
    vec3 previousColor = previousAlbedo.rgb;
#ifdef MANUAL_COMPOSITE_ADDITIVE
    color.rgb = min(previousColor + color.rgb * color.a, 1.0);
#else
    color.rgb = mix(previousColor, color.rgb, color.a);
#endif

    float marker = compositedMaterialMarker(previousAlbedo.a);
    outMaterial = vec4(pack4x8To2x16(vec4(color.rgb, marker)), previous.ba);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    gl_Position = applyTAAJitter(ftransform());
    vTexCoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy; // 保留纹理矩阵（附魔光效滚动动画）
    vColor = gl_Color;
}

#endif
