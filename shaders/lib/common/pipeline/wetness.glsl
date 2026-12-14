// 雨天地表湿滑场：露天门控 * 朝上度权重 * 水坑噪声 * 降雨强度
// 供 gbuffer 湿面法线压平与延迟反射共用，确保两侧湿度一致
// 依赖：constants.glsl（WET_*）、uniforms.glsl（noisetex / rainStrength）
#ifndef LIB_WETNESS_GLSL
#define LIB_WETNESS_GLSL

#ifdef WET_SURFACE

// 双 octave 世界坐标水坑噪声，约 [0, 1]
float wetnessPuddleNoise(vec2 worldXz) {
    vec2 p = worldXz * WET_NOISE_SCALE;
    return textureLod(noisetex, p, 0.0).r * (2.0 / 3.0)
         + textureLod(noisetex, p * WET_NOISE_OCTAVE2_SCALE + vec2(0.37), 0.0).r * (1.0 / 3.0);
}

// 门控拆分为独立函数，便于调用方在重建世界坐标与采样噪声前早退
float terrainWetnessSkyGate(float lmSkyRaw) {
    return smoothstep(WET_SKY_LM_LOW, WET_SKY_LM_HIGH, lmSkyRaw);
}

float terrainWetnessUpGate(float topUpness) {
    return smoothstep(WET_TOP_NORMAL_LOW, WET_TOP_NORMAL_HIGH, topUpness);
}

// 由组合门控（skyGate * upGate）计算湿度 [0, 1]
float terrainWetnessFromGate(vec2 worldXz, float gate) {
    if (gate <= 0.0 || rainStrength <= 0.0) return 0.0;
    // 抬高微潮底值并平方收紧水坑边缘
    float puddle = mix(WET_NOISE_FLOOR, 1.0, smoothstep(WET_NOISE_LOW, WET_NOISE_HIGH, wetnessPuddleNoise(worldXz)));
    puddle *= puddle;
    return gate * puddle * rainStrength;
}

// 计算地表湿滑程度 [0, 1]：worldXz 锚定噪声，lmSkyRaw 判露天，topUpness 为世界法线 Y
float terrainWetness(vec2 worldXz, float lmSkyRaw, float topUpness) {
    float skyGate = terrainWetnessSkyGate(lmSkyRaw);
    if (skyGate <= 0.0 || rainStrength <= 0.0) return 0.0;
    float gate = skyGate * terrainWetnessUpGate(topUpness);
    return terrainWetnessFromGate(worldXz, gate);
}

#endif // WET_SURFACE

#endif
