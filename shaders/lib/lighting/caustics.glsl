// 双尺度 3D 光学水焦散采样（deferred_init 片段阶段专用，使用 CAUSTICS_3D_SAMPLER 绑定的 sampler3D）：
// 256x256x32 R8 宽频域共动光学光子映射 3D 纹理，宏观大涌层 + 错角错速微观毛细层干涉叠加，
// 塑造宽光弧与细亮丝分叉的丰富粗细层次；顺风连续 UV 平移保证原生满帧丝滑推进，Z 轴负责低速色散形变。
// 依赖：constants.glsl、uniforms.glsl（须定义 CAUSTICS_3D_ON_COLORTEX3/5 以提供 CAUSTICS_3D_SAMPLER，仅片段阶段）
#ifndef LIB_LIGHTING_CAUSTICS_GLSL
#define LIB_LIGHTING_CAUSTICS_GLSL

#ifdef STAGE_FRAGMENT

// 屏幕分辨率双尺度 3D 光学水焦散：返回能量守恒的 RGB 焦散强度调制乘子（均值约 1，无焦散区平滑回落至 1）
vec3 waterCaustics(vec3 relativeWorldPos, vec3 lightDirWorld, vec3 normalWorld,
                   float waterDepth, float distWorld) {
    // 浅水渐聚 + 深水衰减 + 远距淡出 + 雨天抑制 + 坡面温和调制
    float focusIn   = smoothstep(0.0, CAUSTICS_FOCUS_DEPTH, waterDepth);
    float depthFade = exp(-waterDepth / CAUSTICS_DEPTH_FADE);
    float distFade  = 1.0 - smoothstep(CAUSTICS_DIST_FADE_START, CAUSTICS_DIST_FADE_END, distWorld);
    float rainFade  = 1.0 - 0.85 * rainStrength;
    float slopeFade = mix(0.45, 1.0, clamp(normalWorld.y * 0.5 + 0.5, 0.0, 1.0));
    float weight = focusIn * depthFade * distFade * rainFade * slopeFade;
    if (weight <= 1e-3) return vec3(1.0);

    // 按斯涅尔定律沿水下折射光线将水底反投至真实水面交点（P_water.xz = P_bed.xz + waterDepth * R.xz / R.y）：
    // 枢轴锚定于真实水面而非 y=0 平面，消除海拔放大引发的太阳转动横向伪漂移；
    // 水下折射倾角受临界角自然约束（|R.xz/R.y| <= 1.134），免低日角拉伸与导数发散，
    // 保证全天任意太阳角度与海拔下焦散均严格沿 CAUSTICS_WIND_DIR（垂直于长条纹/顺水流）流动。
    const float n2Minus1 = WATER_REFRAT_IOR * WATER_REFRAT_IOR - 1.0;
    vec2 refrSlope = lightDirWorld.xz * inversesqrt(n2Minus1 + lightDirWorld.y * lightDirWorld.y);
    vec2 projBase = relativeWorldPos.xz + waterDepth * refrSlope;

    // 宏观大涌层（7.4 格平铺，约 1.15 格/秒连续顺风平移，大坐标先取小数保精度）
    vec2 driftMacro = CAUSTICS_WIND_DIR * (frameTimeCounter * CAUSTICS_DRIFT_SPEED);
    vec2 uvMacro = fract(cameraPosition.xz / CAUSTICS_TILE_SIZE - driftMacro)
                 + projBase / CAUSTICS_TILE_SIZE;

    // 微观毛细层（3.5 格平铺，+15° 错角、约 0.88 格/秒略慢顺风推进，与大涌自然干涉出粗细变化与分叉）
    vec2 camRot = CAUSTICS_FINE_ROT * cameraPosition.xz;
    vec2 projRot = CAUSTICS_FINE_ROT * projBase;
    vec2 driftFine = (CAUSTICS_FINE_ROT * CAUSTICS_WIND_DIR) * (frameTimeCounter * CAUSTICS_FINE_DRIFT_SPEED);
    vec2 uvFine = fract(camRot / CAUSTICS_FINE_TILE_SIZE - driftFine + vec2(0.37, 0.61))
                + projRot / CAUSTICS_FINE_TILE_SIZE;

    // 硬件三线性 Z 轴共动色散演化（双层错开 0.41 周期彻底去相关）
    float zMacro = fract(frameTimeCounter * CAUSTICS_ANIM_SPEED);
    float zFine  = fract(zMacro + 0.41);

    // 宏观层沿日光水平方向施加微弱 RGB 色散偏移；深水/远距偏移低于 0.2 纹素时省去左右 2 次 3D 采样
    float dispScale = CAUSTICS_DISPERSION * focusIn * depthFade * distFade;
    float fineMix = 1.0 - smoothstep(14.0, 44.0, distWorld);

    float sR;
    float sG;
    float sB;
    float sFine = 0.0;
    if (dispScale > 0.0008) {
        float sunHorizLen = length(lightDirWorld.xz);
        vec2 sunHorizDir = sunHorizLen > 1e-4 ? (lightDirWorld.xz / sunHorizLen) : vec2(0.7071, 0.7071);
        vec2 dispUv = sunHorizDir * dispScale;
        sR = textureLod(CAUSTICS_3D_SAMPLER, vec3(uvMacro + dispUv, zMacro), 0.0).r;
        sG = textureLod(CAUSTICS_3D_SAMPLER, vec3(uvMacro,          zMacro), 0.0).r;
        sB = textureLod(CAUSTICS_3D_SAMPLER, vec3(uvMacro - dispUv, zMacro), 0.0).r;
    } else {
        sG = textureLod(CAUSTICS_3D_SAMPLER, vec3(uvMacro, zMacro), 0.0).r;
        sR = sG;
        sB = sG;
    }
    if (fineMix > 1e-3) {
        sFine = textureLod(CAUSTICS_3D_SAMPLER, vec3(uvFine, zFine), 0.0).r;
    }

    // 解码 R8 sqrt 压缩曲线；远距平滑收敛细纹防闪烁，仅保留宏观大涌光弧
    vec3 macroI = vec3(sR, sG, sB);
    macroI = macroI * macroI * CAUSTICS_TEX_MAX;
    float fineRaw = sFine * sFine * CAUSTICS_TEX_MAX;
    float fineI = mix(1.0, fineRaw, fineMix);

    // 双尺度光学干涉合成：宽亮弧与细亮丝自然交错、宽窄暗池层次分明
    vec3 combined = macroI * (0.43 + 0.43 * fineI) + vec3(0.14 * fineI);

    // 全程 C^∞ 连续平滑对比曲线（1.0 / pow(1.08, e) = exp2(-log2(1.08) * e) 省去除法与额外 log2）
    float contrastExp = 0.85 + WATER_CAUSTICS_BOOST * 0.30;
    vec3 shaped = pow(combined + vec3(0.08), vec3(contrastExp)) * exp2(-0.111031312 * contrastExp);
    vec3 causticPattern = (shaped + vec3(0.16)) / (0.95 + shaped * 0.21);
    return mix(vec3(1.0), causticPattern, weight);
}

#endif

#endif
