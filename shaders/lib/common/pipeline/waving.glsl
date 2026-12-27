// 植物顶点晃动：基于世界坐标的风场位移，gbuffers 与 shadow 两侧共用以保持阴影同步
// 依赖：constants.glsl（WAVING_* / TAU）、uniforms.glsl（noisetex / frameTimeCounter /
//   rainStrength / cameraPosition）、utils/space.glsl（remapSaturate）
#ifndef LIB_WAVING_GLSL
#define LIB_WAVING_GLSL

#ifdef STAGE_VERTEX

// 按方块族返回 (幅度, 竖直权重)；矮草与双高下半仅上顶点晃动（根部钉地）
vec2 plantWavingParams(float blockId, float texCoordT, float midTexCoordT) {
    bool upperVertex = texCoordT < midTexCoordT;
    if (blockId == 31.0)    return upperVertex ? vec2(WAVING_SHORT_AMPLITUDE, 0.0) : vec2(0.0);
    if (blockId == 10175.0) return upperVertex ? vec2(WAVING_TALL_AMPLITUDE, 0.0) : vec2(0.0);
    if (blockId == 11175.0) return vec2(WAVING_TALL_AMPLITUDE, 0.0);
    if (blockId == 18.0)    return vec2(WAVING_LEAVES_AMPLITUDE, 1.0);
    return vec2(0.0);
}

// 世界空间风场偏移：慢摆 + 阵风带调制的快摆，消费 noisetex 无缝多尺度通道（空间连续、三分量去相关）
vec3 plantWavingField(vec3 worldPos, float amplitude, float yWeight) {
    float t = frameTimeCounter;
    float invScale = 1.0 / WAVING_NOISE_SCALE;

    // 两次错角多尺度采样：R/A 提供低频慢摆相位，G 提供高频率独立快摆相位（避开鱼鳞细胞 B 通道）
    vec4 nSlow = textureLod(noisetex, worldPos.xz * (WAVING_SLOW_SCALE * invScale), 0.0);
    vec4 nFast = textureLod(noisetex, (WAVING_FAST_ROT * worldPos.xz) * (WAVING_FAST_SCALE * invScale) + vec2(0.37, 0.71), 0.0);

    vec3 rand0 = vec3(nSlow.r, nFast.r, nSlow.a);
    vec3 slow = 0.01 * sin((0.33 * WAVING_RATE * t + rand0) * TAU);

    vec3 rand1 = vec3(nFast.g, nSlow.g, nFast.g + nFast.r);
    vec3 fast = 0.05 * sin((WAVING_RATE * t + rand1) * TAU);

    vec2 gustCoord = WAVING_GUST_ROT * worldPos.xz;
    gustCoord = vec2(gustCoord.x * 3.0 + t * WAVING_GUST_SPEED, gustCoord.y);
    float gust = textureLod(noisetex, gustCoord * (WAVING_GUST_SCALE * invScale), 0.0).g;
    fast *= remapSaturate(gust, 0.33 * (1.0 - rainStrength), 1.0, 0.2 * rainStrength, 1.0);

    vec3 offset = slow + fast;
    offset.y *= yWeight;
    return offset * amplitude;
}

// 总入口（观察空间进出）：先按族早退避免非植物顶点做矩阵变换，再按距玩家世界距离淡出
vec4 applyPlantWaving(vec4 viewPos, mat4 viewToWorld, mat3 worldToView,
                      float blockId, float texCoordT, float midTexCoordT) {
    vec2 params = plantWavingParams(blockId, texCoordT, midTexCoordT);
    if (params.x <= 0.0) return viewPos;

    vec3 relativeWorldPos = (viewToWorld * viewPos).xyz;
    float fade = 1.0 - remapSaturate(length(relativeWorldPos),
                                     WAVING_DISTANCE - WAVING_FADE_RANGE, WAVING_DISTANCE, 0.0, 1.0);
    if (fade <= 0.0) return viewPos;

    vec3 offset = plantWavingField(relativeWorldPos + cameraPosition, params.x, params.y) * fade;
    return vec4(viewPos.xyz + worldToView * offset, viewPos.w);
}

#endif

#endif
