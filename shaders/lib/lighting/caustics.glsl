// 水焦散图案生成（shadow pass 片段阶段专用）：3D 值噪声生成焦散网，输出纯色透射强度（调用方乘水色）
// 依赖：constants.glsl、uniforms.glsl（仅片段阶段）
#ifdef STAGE_FRAGMENT

// smoothstep 加权双线性噪声采样（iq Better Filtering, MIT）
float causticsNoiseTexel(vec2 uv) {
    vec2 t = uv * float(noiseTextureResolution) + 0.5;
    vec2 i = floor(t);
    vec2 f = t - i;
    f = f * f * (3.0 - 2.0 * f);
    return textureLod(noisetex, (i + f - 0.5) / float(noiseTextureResolution), 0.0).x;
}

// 从 2D noisetex 构造双通道 3D 值噪声（z 轴以 17 texel 偏移切层并线性插值）
vec2 causticsNoise3D(vec3 p) {
    vec3 shifted = p + vec3(0.5);
    vec3 voxel = floor(shifted);
    vec3 f = shifted - voxel;
    vec2 uvLower = voxel.xy + voxel.z * vec2(17.0) + f.xy;
    vec2 uvUpper = uvLower + vec2(17.0);
    vec2 uvLowerB = uvLower + vec2(97.0, 57.0);
    vec2 uvUpperB = uvLowerB + vec2(17.0);
    float loA = causticsNoiseTexel((uvLower  + vec2(0.5)) / float(noiseTextureResolution));
    float hiA = causticsNoiseTexel((uvUpper  + vec2(0.5)) / float(noiseTextureResolution));
    float loB = causticsNoiseTexel((uvLowerB + vec2(0.5)) / float(noiseTextureResolution));
    float hiB = causticsNoiseTexel((uvUpperB + vec2(0.5)) / float(noiseTextureResolution));
    return vec2(mix(loA, hiA, f.z), mix(loB, hiB, f.z));
}

// 按绝对世界坐标与时间演化计算焦散透射强度 [CAUSTICS_BASE, 1]，雨天抹平
float waterCaustics(vec3 worldPos) {
    vec2 p = worldPos.xz - worldPos.y * CAUSTICS_TILT;
    p *= CAUSTICS_SCALE;
    p = CAUSTICS_ROT * p;
    p.y *= CAUSTICS_SQUASH;
    p -= CAUSTICS_DRIFT * frameTimeCounter;

    vec2 n = causticsNoise3D(vec3(p * float(noiseTextureResolution), frameTimeCounter * CAUSTICS_EVOLVE));
    float web = (1.0 - n.y) * mix(n.x, 1.0, CAUSTICS_MOD);
    web = pow(web, CAUSTICS_POWER);
    web *= 1.0 - 0.9 * rainStrength;

    return CAUSTICS_BASE + (1.0 - CAUSTICS_BASE) * web;
}

#endif
