// gbuffer 写入端工具：植被 ID 判定与 colortex4/5 打包输出
// 依赖：constants.glsl、uniforms.glsl、utils/space.glsl、utils/packing.glsl、
//   pipeline/material_texture.glsl
#ifndef LIB_MATERIAL_GLSL
#define LIB_MATERIAL_GLSL

// 判断 block.properties 植被族方块 ID（矮草/花 31、双高植物 10175/11175、树叶 18、其他 10176）
bool isVegetationId(float blockId) {
    switch (int(round(blockId))) {
        case 31:
        case 10175:
        case 11175:
        case 18:
        case 10176:
            return true;
        default:
            return false;
    }
}

#ifdef STAGE_FRAGMENT

// 由已预取的法线贴图样本与预求屏幕导数构造 TBN 并变换至观察空间，便于调用方并发发射 normals/specular 隐藏 LGSB 延迟
vec3 gbufferViewNormalFromSample(vec3 dp1, vec3 dp2, vec2 duv1, vec2 duv2, vec3 normalTexRgb, out vec3 geomNormalView) {
    mat3 tbn = calculateTBN(dp1, dp2, duv1, duv2);
    geomNormalView = tbn[2];
    return normalize(tbn * (normalTexRgb * 2.0 - 1.0));
}

vec3 gbufferViewNormalFromSample(vec3 dp1, vec3 dp2, vec2 duv1, vec2 duv2, vec3 normalTexRgb) {
    vec3 geomNormalView;
    return gbufferViewNormalFromSample(dp1, dp2, duv1, duv2, normalTexRgb, geomNormalView);
}

// 由预求屏幕导数构造 TBN 并变换贴图法线至观察空间，同时输出几何法线
// 导数须在 discard 之前求好传入，避免 quad 内幸存像素导数未定义
vec3 gbufferViewNormal(vec3 dp1, vec3 dp2, vec2 duv1, vec2 duv2, vec2 texCoord, out vec3 geomNormalView) {
    return gbufferViewNormalFromSample(dp1, dp2, duv1, duv2,
                                       sampleMaterialTexture(normals, texCoord, duv1, duv2).rgb,
                                       geomNormalView);
}

vec3 gbufferViewNormal(vec3 dp1, vec3 dp2, vec2 duv1, vec2 duv2, vec2 texCoord) {
    vec3 geomNormalView;
    return gbufferViewNormal(dp1, dp2, duv1, duv2, texCoord, geomNormalView);
}

// colortex4：rg 为带材质标记的 albedo，ba 为预取的 labPBR 高光贴图
vec4 packGbufferMaterialFromSample(vec4 texcolorMarked, vec4 specularSample) {
    return vec4(pack4x8To2x16(texcolorMarked), pack4x8To2x16(specularSample));
}

// colortex4：rg 为带材质标记的 albedo，ba 为 labPBR 高光贴图
vec4 packGbufferMaterial(vec4 texcolorMarked, vec2 texCoord, vec2 duv1, vec2 duv2) {
    return packGbufferMaterialFromSample(texcolorMarked, sampleMaterialTexture(specular, texCoord, duv1, duv2));
}

// colortex5：rg 为八面体观察空间法线，ba 为原始 lmcoord
vec4 packGbufferDetail(vec3 viewNormal, vec2 lmcoordRaw) {
    return vec4(encodeOctahedral(viewNormal), lmcoordRaw);
}

#endif

#endif
