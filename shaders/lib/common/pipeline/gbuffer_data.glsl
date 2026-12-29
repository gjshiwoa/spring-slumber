// gbuffer 读取端工具：光照图重映射与材质标记解析
// 依赖：constants.glsl（LIGHTMAP_* / MATERIAL_* / VEGETATION_SSS_STRENGTH）
#ifndef LIB_GBUFFER_DATA_GLSL
#define LIB_GBUFFER_DATA_GLSL

// 将原版光照图坐标 [1/32, 31/32] 重映射到 [0, 1]
vec2 remapLightmap(vec2 lm) {
    return clamp((lm - LIGHTMAP_MIN) / LIGHTMAP_SPAN, 0.0, 1.0);
}

// 由打包后的材质标记解析次表面散射强度（半 8bit 容差防量化抖动）
float materialSSSStrength(float marker) {
#ifdef LOD_ACTIVE
    if (abs(marker - MATERIAL_LOD_VEGETATION) < 0.5 / 255.0) return VEGETATION_SSS_STRENGTH;
#endif
    return abs(marker - MATERIAL_VEGETATION) < 0.5 / 255.0 ? VEGETATION_SSS_STRENGTH : 0.0;
}

#ifdef LOD_ACTIVE
bool isLodMaterialMarker(float marker) {
    return abs(marker - MATERIAL_LOD) < 0.5 / 255.0
        || abs(marker - MATERIAL_LOD_VEGETATION) < 0.5 / 255.0;
}
#endif

// 颜色覆盖层保留 LOD 标记以维持远景坐标系与判定，原版路径置空避免继承植被 SSS
float compositedMaterialMarker(float previousMarker) {
#ifdef LOD_ACTIVE
    return isLodMaterialMarker(previousMarker) ? previousMarker : MATERIAL_NONE;
#else
    return MATERIAL_NONE;
#endif
}

#endif
