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

// 解码 labPBR / oldPBR 切线空间法线（由 rg 重建 z，避免 labPBR b 通道微 AO 污染法线朝向）
vec3 decodeNormalTS(vec2 normalRg) {
    vec2 xy = normalRg * 2.0 - 1.0;
    float zSq = 1.0 - dot(xy, xy);
    if (zSq <= 0.0) {
        float invLen = inversesqrt(max(dot(xy, xy), 1e-8));
        return vec3(xy * invLen, 0.0);
    }
    return vec3(xy, sqrt(zSq));
}

// 将 labPBR normals.b 微 AO 轻微施加至 sRGB albedo（线性域仅按 NORMAL_MICRO_AO_STRENGTH 轻压，再开方映射回 sRGB）
vec3 applyNormalMicroAoSrgb(vec3 srgbColor, float normalAo) {
    float aoLinear = mix(1.0, clamp(normalAo, 0.0, 1.0), NORMAL_MICRO_AO_STRENGTH);
    return srgbColor * sqrt(aoLinear);
}

// 将视差自阴影可见性编码进 colortex4.g 低 8-bit 槽位（0=无遮蔽, 1..250=遮蔽度, >=251 保留给植被/LOD）
float encodeParallaxShadowMarker(float baseMarker, float parallaxShadow) {
#ifdef PARALLAX_SHADOW_ACTIVE
    if (baseMarker < 0.5 / 255.0) {
        float occCode = floor(clamp(1.0 - parallaxShadow, 0.0, 1.0) * PARALLAX_SHADOW_OCC_MAX + 0.5);
        return occCode * (1.0 / 255.0);
    }
#endif
    return baseMarker;
}

// 由已预取的法线贴图样本与预求屏幕导数构造 TBN 并变换至观察空间，便于调用方并发发射 normals/specular 隐藏 LGSB 延迟
vec3 gbufferViewNormalFromSample(vec3 dp1, vec3 dp2, vec2 duv1, vec2 duv2, vec3 normalTexRgb, out vec3 geomNormalView) {
    bool tbnValid;
    mat3 tbn = calculateTBN(dp1, dp2, duv1, duv2, tbnValid);
    geomNormalView = tbn[2];
    if (!tbnValid) return geomNormalView;
    return normalize(tbn * decodeNormalTS(normalTexRgb.rg));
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
