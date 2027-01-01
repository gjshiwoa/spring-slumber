// 植物顶点晃动：基于世界坐标的风场位移，gbuffers 与 shadow 两侧共用以保持阴影同步
// 依赖：constants.glsl（WAVING_* / TAU）、uniforms.glsl（noisetex / frameTimeCounter /
//   rainStrength / cameraPosition）、utils/space.glsl（remapSaturate）
#ifndef LIB_WAVING_GLSL
#define LIB_WAVING_GLSL

#ifdef STAGE_VERTEX

// 按方块族返回 (幅度, 竖直权重)；矮草与双高下半仅上顶点晃动（根部钉地）
vec2 plantWavingParams(float blockId, float texCoordT, float midTexCoordT) {
    // 非特殊方块(-1/0)与水(8)一条比较直接早退，免去后续上顶点与多族判定
    if (blockId < 17.5) return vec2(0.0);
    if (blockId == 18.0) return vec2(WAVING_LEAVES_AMPLITUDE, 1.0);
    if (blockId == 11175.0) return vec2(WAVING_TALL_AMPLITUDE, 0.0);
    bool upperVertex = texCoordT < midTexCoordT;
    if (blockId == 31.0)    return upperVertex ? vec2(WAVING_SHORT_AMPLITUDE, 0.0) : vec2(0.0);
    if (blockId == 10175.0) return upperVertex ? vec2(WAVING_TALL_AMPLITUDE, 0.0) : vec2(0.0);
    return vec2(0.0);
}

// 世界空间风场偏移：慢摆 + 阵风带调制的快摆，消费 noisetex 无缝多尺度通道（2 次采样复用全部通道）
vec3 plantWavingField(vec3 worldPos, float amplitude, float yWeight) {
    float t = frameTimeCounter;
    float invScale = 1.0 / WAVING_NOISE_SCALE;

    vec4 nBase = textureLod(noisetex, worldPos.xz * (WAVING_SLOW_SCALE * invScale), 0.0);
    vec2 gustCoord = WAVING_GUST_ROT * worldPos.xz;
    gustCoord = vec2(gustCoord.x * 3.0 + t * WAVING_GUST_SPEED, gustCoord.y);
    vec4 nGust = textureLod(noisetex, gustCoord * (WAVING_GUST_SCALE * invScale), 0.0);

    float gustScale = remapSaturate(nGust.g, 0.33 * (1.0 - rainStrength), 1.0, 0.2 * rainStrength, 1.0);
    float tSlow = 0.33 * WAVING_RATE * t;
    float tFast = WAVING_RATE * t;

    vec2 slowXZ = 0.01 * sin((tSlow + vec2(nBase.r, nGust.r)) * TAU);
    vec2 fastXZ = (0.05 * gustScale) * sin((tFast + vec2(nBase.g, nBase.g + nBase.r)) * TAU);
    vec3 offset;
    offset.xz = slowXZ + fastXZ;
    offset.y = yWeight > 0.0
             ? (0.01 * sin((tSlow + nBase.a) * TAU)
              + (0.05 * gustScale) * sin((tFast + nGust.g) * TAU)) * yWeight
             : 0.0;
    return offset * amplitude;
}

// 观察空间植物晃动核心（已确定幅度与竖直权重，按距离平方早退免超距 sqrt）
vec4 applyPlantWavingWithParams(vec4 viewPos, mat4 viewToWorld, mat3 worldToView, vec2 params) {
    vec3 relativeWorldPos = (viewToWorld * viewPos).xyz;
    float distSq = dot(relativeWorldPos, relativeWorldPos);
    if (distSq >= WAVING_DISTANCE * WAVING_DISTANCE) return viewPos;

    float fade = 1.0 - remapSaturate(sqrt(distSq),
                                     WAVING_DISTANCE - WAVING_FADE_RANGE, WAVING_DISTANCE, 0.0, 1.0);
    vec3 offset = plantWavingField(relativeWorldPos + cameraPosition, params.x, params.y) * fade;
    return vec4(viewPos.xyz + worldToView * offset, viewPos.w);
}

// 总入口（观察空间进出）：先按族早退避免非植物顶点做矩阵变换，再按距玩家世界距离淡出
vec4 applyPlantWaving(vec4 viewPos, mat4 viewToWorld, mat3 worldToView,
                      float blockId, float texCoordT, float midTexCoordT) {
    vec2 params = plantWavingParams(blockId, texCoordT, midTexCoordT);
    if (params.x <= 0.0) return viewPos;
    return applyPlantWavingWithParams(viewPos, viewToWorld, worldToView, params);
}

// 实心地形轻量入口（兼容流畅画质 Fast Leaves 进入 solid 队列，免绑定 mc_midTexCoord）
vec4 applyLeavesWaving(vec4 viewPos, mat4 viewToWorld, mat3 worldToView, float blockId) {
    if (blockId != 18.0) return viewPos;
    return applyPlantWavingWithParams(viewPos, viewToWorld, worldToView, vec2(WAVING_LEAVES_AMPLITUDE, 1.0));
}

// 阴影侧零纹理纯解析风场（消除顶点纹理采样 VTF 停顿，频率与幅度与主风场同阶）
vec3 plantWavingFieldAnalytic(vec3 worldPos, float amplitude, float yWeight) {
    float t = frameTimeCounter;
    float tSlow = (0.33 * WAVING_RATE * TAU) * t;
    float tFast = (WAVING_RATE * TAU) * t;

    vec2 gustCoord = WAVING_GUST_ROT * worldPos.xz;
    float gustWave = 0.5 + 0.5 * sin(gustCoord.x * 0.24 + t * (WAVING_GUST_SPEED * 0.08) + gustCoord.y * 0.08);
    float gustScale = mix(0.2 * rainStrength, 1.0, smoothstep(0.33 * (1.0 - rainStrength), 1.0, gustWave));

    vec2 slowPhase = vec2(tSlow) + worldPos.xz * vec2(0.58, 0.63) + worldPos.zx * vec2(0.21, -0.19);
    vec2 fastPhase = vec2(tFast) + worldPos.xz * vec2(2.35, -2.15) + worldPos.zx * vec2(0.85, 0.95);
    vec2 slowXZ = 0.01 * sin(slowPhase);
    vec2 fastXZ = (0.05 * gustScale) * sin(fastPhase);

    vec3 offset;
    offset.xz = slowXZ + fastXZ;
    offset.y = yWeight > 0.0
             ? (0.01 * sin(tSlow + (worldPos.x - worldPos.z) * 0.60)
              + (0.05 * gustScale) * sin(tFast + (worldPos.x + worldPos.z) * 2.25)) * yWeight
             : 0.0;
    return offset * amplitude;
}

// 阴影侧植物晃动入口（缩距 + 纯解析风场，消除阴影顶点着色器 VTF 停顿）
vec4 applyPlantWavingShadow(vec4 viewPos, mat4 viewToWorld, mat3 worldToView,
                            float blockId, float texCoordT, float midTexCoordT) {
    vec2 params = plantWavingParams(blockId, texCoordT, midTexCoordT);
    if (params.x <= 0.0) return viewPos;
    vec3 relativeWorldPos = (viewToWorld * viewPos).xyz;
    float distSq = dot(relativeWorldPos, relativeWorldPos);
    if (distSq >= WAVING_SHADOW_DISTANCE * WAVING_SHADOW_DISTANCE) return viewPos;

    float fade = 1.0 - remapSaturate(sqrt(distSq),
                                     WAVING_SHADOW_DISTANCE - WAVING_SHADOW_FADE_RANGE,
                                     WAVING_SHADOW_DISTANCE, 0.0, 1.0);
    vec3 offset = plantWavingFieldAnalytic(relativeWorldPos + cameraPosition, params.x, params.y) * fade;
    return vec4(viewPos.xyz + worldToView * offset, viewPos.w);
}

#endif

#endif
