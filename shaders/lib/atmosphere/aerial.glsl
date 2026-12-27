// 大气散射雾 / 空气透视（AERIAL_PERSPECTIVE 门控）：LUT 档从 colortex7 采样，下界统一雾档走均匀介质解析式
// 依赖：constants.glsl、uniforms.glsl；LUT 档另需 atmosphere.glsl、sky.glsl、utils/space.glsl
#ifndef LIB_ATMOSPHERE_AERIAL_GLSL
#define LIB_ATMOSPHERE_AERIAL_GLSL

#ifdef AERIAL_PERSPECTIVE

#ifndef FOG_UNIFIED_COLOR

// 生成 aerial LUT 纹素（rgb = 入散射 * SKY_BRIGHTNESS，a = 绿通道透射率）；末档取 SKY_NO_HIT 与天空渐近
vec4 aerialLutTexel(ivec2 localPos, float observerRadius, vec3 horizon,
                    vec3 sunDirection, vec3 sunOpticalDepth, vec3 sunAmbientField,
                    vec3 moonDirection, vec3 moonOpticalDepth, vec3 moonAmbientField) {
    int slice = localPos.y / AERIAL_LUT_H;
    int row   = localPos.y - slice * AERIAL_LUT_H;

    // 方位锚取主导光源（与采样端保持一致），次光源为其反向
    bool sunAnchored = sunDirection.y > SKY_LIGHT_MIN_HEIGHT;
    vec3 anchorWorld = sunAnchored ? sunDirection : moonDirection;
    float szCos = clamp(anchorWorld.y, -1.0, 1.0);
    float szSin = sqrt(max(1.0 - szCos * szCos, 0.0));
    vec3 localAnchor = vec3(szSin, szCos, 0.0);
    vec3 localSun  = sunAnchored ?  localAnchor : -localAnchor;
    vec3 localMoon = sunAnchored ? -localAnchor :  localAnchor;

    float t = slice < AERIAL_LUT_SLICES - 1 ? AERIAL_DIST_SLICES[slice] : SKY_NO_HIT;

    vec3 origin = vec3(0.0, observerRadius, 0.0);
    vec3 dirLocal = skyViewLutLocalDirection(float(localPos.x) / float(AERIAL_LUT_W - 1),
                                             float(row) / float(AERIAL_LUT_H - 1),
                                             horizon);
    // 与 skyRadianceAnalytic 对齐：地平线以下射线钳至切线防止 erfcx 负支溢出与俯视钻地，末档施加同步暗化
    vec3 rayDir = dirLocal;
    float belowDarken = 1.0;
#ifdef SKY_CLAMP_TO_HORIZON
    bool clampedToHorizon;
    rayDir = clampDirectionToHorizon(observerRadius, dirLocal, clampedToHorizon);
    if (clampedToHorizon && slice == AERIAL_LUT_SLICES - 1) {
        float dipFade = smoothstep(0.0, SKY_BELOW_HORIZON_DEPTH, rayDir.y - dirLocal.y);
        belowDarken = mix(1.0, SKY_BELOW_HORIZON_DARKEN, dipFade);
    }
#endif
    vec3 inscatter = vec3(0.0);
    // 透射率与光源无关，取任一活动光源分支的带回结果；双光源均在地下时直接求路径消光
    vec3 transmittance = vec3(1.0);
    bool hasTrans = false;
    if (sunDirection.y > SKY_LIGHT_MIN_HEIGHT) {
        inscatter += atmosphericRadiance(origin, rayDir, dirLocal, localSun,
                                         sunOpticalDepth, t, SOLAR_IRRADIANCE,
                                         sunAmbientField, false, transmittance);
        hasTrans = true;
    }
    if (moonDirection.y > SKY_LIGHT_MIN_HEIGHT) {
        vec3 transMoon;
        inscatter += atmosphericRadiance(origin, rayDir, dirLocal, localMoon,
                                         moonOpticalDepth, t, MOON_IRRADIANCE,
                                         moonAmbientField, false, transMoon);
        if (!hasTrans) {
            transmittance = transMoon;
            hasTrans = true;
        }
    }
    if (!hasTrans) {
        vec3 tauV = RAYLEIGH_SCATTERING_COEFFICIENTS * airMass(observerRadius, rayDir.y, t, RAYLEIGH_SCALE_HEIGHT)
                  + MIE_EXTINCTION_COEFFICIENTS      * airMass(observerRadius, rayDir.y, t, MIE_SCALE_HEIGHT)
                  + OZONE_EXTINCTION_COEFFICIENTS    * ozoneAirMass(observerRadius, rayDir.y, t);
        transmittance = exp(-tauV);
    }
    vec3 finalScatter = applySkyRainModulation(inscatter * (SKY_BRIGHTNESS * belowDarken), rainStrength);
    // 与 sky.glsl / fog.glsl 共用夜空大气气辉，防止无月黑夜空气透视将远山压黑
    finalScatter += skyAirglow(dirLocal.y, sunDirection.y) * (1.0 - transmittance.g);
    return vec4(finalScatter, transmittance.g);
}

// 按世界方向与等效距离 tEff 采样 aerial LUT；统一单次参数计算与双档插值，静态 textureLod 从 6 条减至 3 条
vec4 sampleAerialLut(vec3 dirWorld, float tEff, vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon) {
    vec3 anchorLight = sunDirWorld.y > SKY_LIGHT_MIN_HEIGHT ? sunDirWorld : moonDirWorld;
    vec2 param = vec2(skyViewLutAzimuthParam(dirWorld, anchorLight),
                      skyViewLutZenithParam(dirWorld, horizon));
    vec2 texel = 1.0 / vec2(textureSize(gaux4, 0));
    vec2 localUv = vec2(lutParamToTexelCenter(param.x, float(AERIAL_LUT_W)),
                        lutParamToTexelCenter(param.y, float(AERIAL_LUT_H)));
    vec2 rectSize = vec2(float(AERIAL_LUT_W), float(AERIAL_LUT_H)) * texel;
    float baseU = float(AERIAL_LUT_ORIGIN_X) * texel.x + localUv.x * rectSize.x;

    if (tEff < AERIAL_DIST_SLICES[0]) {
        vec4 s0 = textureLod(gaux4, vec2(baseU, localUv.y * rectSize.y), 0.0);
        float w = tEff / AERIAL_DIST_SLICES[0];
        return vec4(s0.rgb * w, mix(1.0, s0.a, w));
    }

    int slice0;
    float w;
    if (tEff < AERIAL_DIST_SLICES[1]) {
        slice0 = 0;
        w = (tEff - AERIAL_DIST_SLICES[0]) / (AERIAL_DIST_SLICES[1] - AERIAL_DIST_SLICES[0]);
    } else if (tEff < AERIAL_DIST_SLICES[2]) {
        slice0 = 1;
        w = (tEff - AERIAL_DIST_SLICES[1]) / (AERIAL_DIST_SLICES[2] - AERIAL_DIST_SLICES[1]);
    } else {
        slice0 = 2;
        w = clamp(1.0 - AERIAL_DIST_SLICES[2] / tEff, 0.0, 1.0);
    }
    vec4 a = textureLod(gaux4, vec2(baseU, (float(slice0) + localUv.y) * rectSize.y), 0.0);
    vec4 b = textureLod(gaux4, vec2(baseU, (float(slice0 + 1) + localUv.y) * rectSize.y), 0.0);
    return mix(a, b, w);
}

#endif // !FOG_UNIFIED_COLOR

// 按已归一化世界方向与距离施加空气透视（供主场景雾与水面 SSR 命中雾共用）
#ifndef FOG_UNIFIED_COLOR
void applyAerialPerspectiveDist(inout vec3 color, vec3 dirWorld, float distWorld,
                                vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    if (isEyeInWater != 0 || !lutValid) return;

    // 效果域 C1 起始门，不改变档位映射与无穷远渐近
    float fade = smoothstep(far * AERIAL_FOG_START, far * AERIAL_FOG_END, distWorld);
    if (fade <= 0.0) return;

    // 距离域缩放与雨天加浓（保持无穷远渐近天空色）
    float tEff = distWorld * AERIAL_DIST_SCALE * (1.0 + AERIAL_RAIN_BOOST * rainStrength);

    vec4 aerial = sampleAerialLut(dirWorld, tEff, sunDirWorld, moonDirWorld, horizon);
    color = mix(color, color * aerial.a + aerial.rgb, fade);
}
#else
// 下界统一雾档：均匀介质指数透射解析式（保持与 LUT 档一致的签名）
void applyAerialPerspectiveDist(inout vec3 color, vec3 dirWorld, float distWorld,
                                vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    if (isEyeInWater != 0) return;

    float fade = smoothstep(far * NETHER_AERIAL_FOG_START, far * NETHER_AERIAL_FOG_END, distWorld);
    if (fade <= 0.0) return;

    float transmit = exp(-distWorld * NETHER_AERIAL_DENSITY);
    color = mix(color, color * transmit + NETHER_FOG_COLOR * (1.0 - transmit), fade);
}
#endif

// 对几何像素就地施加空气透视（surface * T + S）；水下、LUT 无效或起始门内直接跳过
void applyAerialPerspective(inout vec3 color, vec3 viewPos,
                            vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    float distWorld = length(viewPos);
    vec3 dirWorld = distWorld > 1e-4 ? (viewToWorldDirection(viewPos) / distWorld) : vec3(0.0, 1.0, 0.0);
    applyAerialPerspectiveDist(color, dirWorld, distWorld, sunDirWorld, moonDirWorld, horizon, lutValid);
}

#endif

#endif
