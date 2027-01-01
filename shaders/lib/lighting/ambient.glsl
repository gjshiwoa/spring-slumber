// 帧级光照环境数据（方向性天空盒环境光、纯大气天光、直射辐照度、地平线几何）与前向简单光照（含单 tap 硬阴影）
// 依赖：uniforms.glsl、constants.glsl、utils/space.glsl（WEATHER_PASS 另需 utils/color.glsl）
#ifndef LIB_LIGHTING_AMBIENT_GLSL
#define LIB_LIGHTING_AMBIENT_GLSL

// 校验 sky-view LUT 或 gutter 预烘焙天光纹素是否携带有效标记且未溢出半精度上限
bool isSkyLutTexelValid(vec4 texel) {
    return abs(texel.a - SKYVIEW_LUT_VALID_MARKER) < 1e-3
        && all(lessThan(abs(texel.rgb), vec3(65000.0)));
}

// 仅基于 sky-view LUT 与夜空气辉的纯大气方向环境光（不含云层，供云层着色及 gutter 尚未就绪时回退）
void skyAmbientPureDirectional(out vec3 skyUp, out vec3 skySun, out vec3 skyAnti, out float lutValid) {
#ifdef END
    lutValid = 1.0;
    skyUp   = END_SKY_AMBIENT;
    skySun  = END_SKY_AMBIENT * 0.8;
    skyAnti = END_SKY_AMBIENT * 0.8;
#elif defined(NETHER)
    lutValid = 1.0;
    vec3 netherAmb = PI * DIMENSION_SKY_COLOR;
    skyUp   = netherAmb;
    skySun  = netherAmb * 0.8;
    skyAnti = netherAmb * 0.8;
#else
    float sunHeight = normalize(viewToWorldDirection(sunPosition)).y;

    // 天顶探针校验两半区有效性（使用 gaux4 别名以兼容 gbuffers 顶点阶段）
    vec4 skySunProbe  = texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X, SKYVIEW_LUT_H), 0);
    vec4 skyMoonProbe = texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X, 0), 0);
    bool skyLutValid = frameCounter > 0
                    && isSkyLutTexelValid(skySunProbe)
                    && isSkyLutTexelValid(skyMoonProbe);
    lutValid = skyLutValid ? 1.0 : 0.0;

    if (skyLutValid) {
        // 4 点 LUT 采样（天顶、向阳低空、侧向中空、背阳低空）；向阳点错开 0° 避开 dawnFan 窄核，月半区交叉相加保持同轴
        int xSun  = int(float(SKYVIEW_LUT_W - 1) * 0.22);
        int xSide = int(float(SKYVIEW_LUT_W - 1) * 0.707);
        int xAnti = SKYVIEW_LUT_W - 1;
        int ySun  = int(float(SKYVIEW_LUT_H - 1) * 0.33);
        int ySide = int(float(SKYVIEW_LUT_H - 1) * 0.23);
        int yAnti = int(float(SKYVIEW_LUT_H - 1) * 0.30);

        vec3 pZen  = max(skySunProbe.rgb, vec3(0.0)) + max(skyMoonProbe.rgb, vec3(0.0));
        vec3 pSun  = max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xSun,  SKYVIEW_LUT_H + ySun),  0).rgb, vec3(0.0))
                   + max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xAnti, ySun),                  0).rgb, vec3(0.0));
        vec3 pSide = max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xSide, SKYVIEW_LUT_H + ySide), 0).rgb, vec3(0.0))
                   + max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xSide, ySide),                 0).rgb, vec3(0.0));
        vec3 pAnti = max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xAnti, SKYVIEW_LUT_H + yAnti), 0).rgb, vec3(0.0))
                   + max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xSun,  yAnti),                 0).rgb, vec3(0.0));

        // 同步 sky.glsl 的夜空大气气辉，保证无月黑夜露天环境光与夜空一致
        if (sunHeight < SKY_AIRGLOW_SUN_MAX) {
            float nightFade = 1.0 - smoothstep(SKY_AIRGLOW_SUN_MIN, SKY_AIRGLOW_SUN_MAX, sunHeight);
            float airglowScale = nightFade * (1.0 - SKY_AIRGLOW_RAIN_FADE * rainStrength);
            pZen  += SKY_AIRGLOW_ZENITH * airglowScale;
            pSun  += mix(SKY_AIRGLOW_HORIZON, SKY_AIRGLOW_ZENITH, sqrt(0.18)) * airglowScale;
            pSide += mix(SKY_AIRGLOW_HORIZON, SKY_AIRGLOW_ZENITH, sqrt(0.44)) * airglowScale;
            pAnti += mix(SKY_AIRGLOW_HORIZON, SKY_AIRGLOW_ZENITH, sqrt(0.25)) * airglowScale;
        }

        float baseScale = SKY_AMBIENT_BRIGHTNESS * SKY_AMBIENT_MULTI_SCALE;
        skyUp   = (0.50 * pZen + 0.14 * pSun + 0.22 * pSide + 0.14 * pAnti) * baseScale;
        skySun  = (0.18 * pZen + 0.56 * pSun + 0.26 * pSide) * (baseScale * SKY_AMBIENT_SIDE_SCALE);
        skyAnti = (0.50 * pZen + 0.25 * pSide + 0.25 * pAnti) * (baseScale * SKY_AMBIENT_SIDE_SCALE);

        // sky-view LUT 已含完整雨天调制（去饱和 / SKY_RAIN_TINT / 压暗），此处仅柔化水平方向差避免双重偏色
        if (rainStrength > 0.0) {
            float overcast = rainStrength * 0.7;
            skySun  = mix(skySun,  skyUp * SKY_AMBIENT_SIDE_SCALE, overcast);
            skyAnti = mix(skyAnti, skyUp * SKY_AMBIENT_SIDE_SCALE, overcast);
        }
    } else {
        float dayFactor = smoothstep(-0.10, 0.25, sunHeight);
        vec3 fallback = mix(NIGHT_SKY_AMBIENT, DAY_SKY_AMBIENT, dayFactor);
        if (rainStrength > 0.0) {
            float lum = dot(fallback, vec3(0.2126, 0.7152, 0.0722));
            fallback = mix(fallback, SKY_RAIN_TINT * lum, SKY_RAIN_DESAT * rainStrength)
                     * (1.0 - (1.0 - SKY_RAIN_DARKEN) * rainStrength);
        }
        skyUp   = fallback;
        skySun  = fallback * SKY_AMBIENT_SIDE_SCALE;
        skyAnti = fallback * SKY_AMBIENT_SIDE_SCALE;
    }
#endif
}

// 返回纯大气半球均值天光（不含云，供 composite14 烘焙端与首帧回退用）
vec3 skyAmbientPureColor(out float lutValid) {
    vec3 skyUp;
    vec3 skySun;
    vec3 skyAnti;
    skyAmbientPureDirectional(skyUp, skySun, skyAnti, lutValid);
    return skyUp;
}

// 优先单次读取 colortex7 gutter 预烘焙纯大气天光（不含云，防云环境光自反馈），未就绪时回退 4 点 LUT 采样
vec3 skyAmbientPureCached(out float lutValid) {
#if defined(END) || defined(NETHER)
    return skyAmbientPureColor(lutValid);
#else
    vec4 bakedPure = texelFetch(gaux4, AMBIENT_PURE_TEXEL, 0);
    if (frameCounter > 1 && isSkyLutTexelValid(bakedPure)) {
        lutValid = 1.0;
        return max(bakedPure.rgb, vec3(0.0));
    }
    return skyAmbientPureColor(lutValid);
#endif
}

// 场景世界坐标 L1 球谐天空盒环境光：优先读取 colortex7 gutter 预烘焙的 4 槽 SH（大气 + 气辉 + 云），
// 仅对 sh0 钳非负，shX/shY/shZ 保留完整符号；首帧未就绪时由纯大气方向天光无损折算为等效 L1 SH
void skyAmbientSH(out vec3 sh0, out vec3 shX, out vec3 shY, out vec3 shZ, out float lutValid) {
#ifdef END
    lutValid = 1.0;
    sh0 = END_SKY_AMBIENT * 0.71;
    shY = END_SKY_AMBIENT * 0.29;
    shX = vec3(0.0);
    shZ = vec3(0.0);
#elif defined(NETHER)
    lutValid = 1.0;
    vec3 netherAmb = PI * DIMENSION_SKY_COLOR;
    sh0 = netherAmb * 0.71;
    shY = netherAmb * 0.29;
    shX = vec3(0.0);
    shZ = vec3(0.0);
#else
    vec4 baked0 = texelFetch(gaux4, AMBIENT_SH0_TEXEL, 0);
    vec4 bakedX = texelFetch(gaux4, AMBIENT_SHX_TEXEL, 0);
    vec4 bakedY = texelFetch(gaux4, AMBIENT_SHY_TEXEL, 0);
    vec4 bakedZ = texelFetch(gaux4, AMBIENT_SHZ_TEXEL, 0);
    bool bakedValid = frameCounter > 2
                   && isSkyLutTexelValid(baked0)
                   && isSkyLutTexelValid(bakedX)
                   && isSkyLutTexelValid(bakedY)
                   && isSkyLutTexelValid(bakedZ);
    if (bakedValid) {
        lutValid = 1.0;
        sh0 = max(baked0.rgb, vec3(0.0));
        shX = bakedX.rgb;
        shY = bakedY.rgb;
        shZ = bakedZ.rgb;
        return;
    }
    vec3 skyUp;
    vec3 skySun;
    vec3 skyAnti;
    skyAmbientPureDirectional(skyUp, skySun, skyAnti, lutValid);
    vec3 sideMid  = 0.5 * (skySun + skyAnti);
    vec3 sideDiff = 0.5 * (skySun - skyAnti);
    vec2 sunHoriz = viewToWorldDirection(sunPosition).xz;
    float sunHorizLen = length(sunHoriz);
    sunHoriz = sunHorizLen > 1e-4 ? (sunHoriz / sunHorizLen) : vec2(1.0, 0.0);
    sh0 = sideMid;
    shY = skyUp - sideMid;
    shX = sideDiff * sunHoriz.x;
    shZ = sideDiff * sunHoriz.y;
#endif
}

// 由世界空间单位法线求值 L1 球谐漫反射天光（3 次 FMA，C^∞ 平滑且有非负下限防强霞振铃）
vec3 evalSkyAmbientSH(vec3 sh0, vec3 shX, vec3 shY, vec3 shZ, vec3 normalWorld) {
    return max(sh0 + shX * normalWorld.x + shY * normalWorld.y + shZ * normalWorld.z,
               sh0 * 0.15);
}

// 返回场景水平朝上面天空盒环境光（读取 gutter 预烘焙 sh0 + shY，未就绪时回退纯大气天光）
vec3 skyAmbientColor(out float lutValid) {
#if defined(END) || defined(NETHER)
    return skyAmbientPureColor(lutValid);
#else
    vec4 baked0 = texelFetch(gaux4, AMBIENT_SH0_TEXEL, 0);
    vec4 bakedY = texelFetch(gaux4, AMBIENT_SHY_TEXEL, 0);
    if (frameCounter > 2 && isSkyLutTexelValid(baked0) && isSkyLutTexelValid(bakedY)) {
        lutValid = 1.0;
        return max(baked0.rgb + bakedY.rgb, vec3(0.0));
    }
    return skyAmbientPureColor(lutValid);
#endif
}

// 按太阳/月亮高度门控计算帧级直射辐照度（含雨天衰减）
vec3 frameDirectIrradiance(float sunHeight, float moonHeight) {
    float noonFactor  = clamp(sunHeight  * TIME_NOON_RAMP,  0.0, 1.0);
    float nightFactor = clamp(moonHeight * TIME_NIGHT_RAMP, 0.0, 1.0);
    return (noonFactor * SOLAR_IRRADIANCE + nightFactor * MOON_IRRADIANCE)
         * (1.0 - 0.75 * rainStrength);
}

// 地表环境光中的阳光间接反弹项（按光源高度平滑缩放，雨天随直射衰减，无直射维度剔除）
vec3 surfaceSunAmbientBounce(vec3 lightDirWorld, vec3 directLight) {
#ifndef DIM_NO_DIRECT_LIGHT
    float elev = 0.15 + 0.85 * clamp(lightDirWorld.y, 0.0, 1.0);
    return directLight * (SURFACE_AMBIENT_SUN_BOUNCE * elev);
#else
    return vec3(0.0);
#endif
}

// 计算观察者地平线几何 (cosBeta, beta, zenithHorizon)
vec3 observerHorizonGeometry() {
    float r = EARTH_RADIUS + max(cameraPosition.y, 1.0);
    float altitudeTerm = max((r - EARTH_RADIUS) * (r + EARTH_RADIUS), 0.0);
    float cosBeta = sqrt(altitudeTerm) / r;
    float beta = acos(cosBeta);
    return vec3(cosBeta, beta, PI - beta);
}

// 水下直射天光衰减：浅中水保持通透，深水低天光区平滑归零以消除硬分界
float underwaterDirectSkyAtten(float lmSky) {
    float t = smoothstep(DIRECT_SKYLIGHT_UW_LOW, DIRECT_SKYLIGHT_UW_HIGH, lmSky);
    return t * t;
}

// 直射天光门：水下随天光平滑衰减，陆地保留洞穴/深室内窄窗反漏光门控
float directSkylightGate(float lmSky) {
    if (isEyeInWater == 1) return underwaterDirectSkyAtten(lmSky);
    float skyGate = smoothstep(DIRECT_SKYLIGHT_GATE_LOW, DIRECT_SKYLIGHT_GATE_HIGH, lmSky);
    skyGate *= skyGate;
    skyGate *= skyGate;
    return skyGate;
}

// 水下物体按天光级（remapLightmap 后 lm.y）施加温和比尔-朗伯深水过滤
vec3 underwaterSurfaceColorScale(float lmSky) {
#ifdef WATER_FOG
    if (isEyeInWater == 1) {
        float skyLight = clamp(lmSky, 0.0, 1.0);
        float absorption = (1.0 - skyLight * skyLight) * WATER_UW_SURFACE_ABSORPTION;
        vec3 uwAbs = WATER_UW_ABSORPTION;
        if (rainStrength > 0.0) {
            uwAbs = mix(uwAbs, vec3(dot(uwAbs, vec3(0.3333))), WATER_RAIN_DESAT * 0.65 * rainStrength);
        }
        return exp(-uwAbs * absorption) * WATER_UW_SURFACE_BRIGHTNESS;
    }
#endif
    return vec3(1.0);
}

// 前向光照图轻量着色（无直射与法线，用于粒子、雨雪、玻璃等半透明路径）
vec3 forwardLightmapShade(vec3 albedoLinear, vec2 lm, vec3 skyAmbient) {
    vec2 lmPow4 = lm * lm;
    lmPow4 *= lmPow4;
#ifdef DIM_NO_ATMOSPHERE
    // 无天空光维度（下界 / 末地）lm.y 恒 0 且无直射光，直接按与延迟路径一致的定标消费维度环境光
    vec3 skyTerm = skyAmbient;
    const float brightnessScale = 1.0;
#else
    vec3 skyTerm = skyAmbient * lmPow4.y;
    const float brightnessScale = FORWARD_LIGHTMAP_BRIGHTNESS;
#endif
    vec3 irradiance = skyTerm
                    + TORCHLIGHT_COLOR * (lmPow4.x * TORCHLIGHT_NEAR_SCALE + lm.x * TORCHLIGHT_FLOOR_SCALE)
                    + MIN_AMBIENT;
    return (albedoLinear / PI) * irradiance * (brightnessScale * underwaterSurfaceColorScale(lm.y));
}

#ifdef STAGE_FRAGMENT

#ifdef WEATHER_PASS
// 天气前向着色（雨 / 雪）：识别原版高饱和蓝色雨滴贴图并压回中性微凉水雾色，同时收敛亮度与雨丝透明度；
// 雪花近白无蓝色偏，自动保持洁白与较高不透明度，仅避免沿用通用半透明的 3x 过曝补偿
vec4 forwardWeatherShade(vec4 srgbColor, vec2 lm, vec3 skyAmbient) {
    float rainBlue = srgbColor.b - 0.5 * (srgbColor.r + srgbColor.g);
    float rainMask = smoothstep(WEATHER_RAIN_BLUE_LOW, WEATHER_RAIN_BLUE_HIGH, rainBlue);

    // 在 sRGB 域按通道混合保留原版雨丝明暗纹理，避免 srgbToLinear 放大蓝通道纯度
    float rainValue = mix(rgbToLuma(srgbColor.rgb), srgbColor.b, 0.55);
    vec3 neutralRainSrgb = vec3(rainValue) * WEATHER_RAIN_TINT;
    vec3 baseSrgb = mix(srgbColor.rgb, neutralRainSrgb, rainMask * WEATHER_RAIN_DESAT);
    vec3 albedoLinear = srgbToLinear(clamp(baseSrgb, 0.0, 1.0));

    vec2 lmPow4 = lm * lm;
    lmPow4 *= lmPow4;
    vec3 irradiance = skyAmbient * lmPow4.y
                    + TORCHLIGHT_COLOR * (lmPow4.x * TORCHLIGHT_NEAR_SCALE + lm.x * TORCHLIGHT_FLOOR_SCALE)
                    + MIN_AMBIENT;
    float brightness = mix(WEATHER_SNOW_BRIGHTNESS, WEATHER_RAIN_BRIGHTNESS, rainMask);
    vec3 lit = (albedoLinear / PI) * irradiance * brightness
             * underwaterSurfaceColorScale(lm.y);
    float alpha = srgbColor.a * mix(WEATHER_SNOW_ALPHA, WEATHER_RAIN_ALPHA, rainMask);
    return vec4(lit, alpha);
}
#endif

// shadowtex1 单 tap 阴影可见性（shadowtex1 存原始深度供 RSM，点采样显式比较免双线性深边界伪影；供水面与前向实体共用，出屏返回 1）
float shadowTex1HardVisibility(vec3 shadowOrigin) {
    float distortFactor;
    vec3 shadowPos = relativeWorldToShadowScreen(shadowOrigin, distortFactor);
    if (any(notEqual(clamp(shadowPos.xy, 0.0, 1.0), shadowPos.xy))) return 1.0;
    ivec2 maxShadowTexel = ivec2(shadowMapResolution - 1);
    ivec2 texel = clamp(ivec2(shadowPos.xy * float(shadowMapResolution)), ivec2(0), maxShadowTexel);
    return step(shadowPos.z - SHADOW_BIAS_DEPTH, texelFetch(shadowtex1, texel, 0).r);
}

// 前向实体光照（直射 + 单 tap 阴影 + 半球天光 + 方块光）；无天光维度直射编译剔除
vec3 forwardEntityShade(vec3 albedoLinear, vec3 normalView, vec2 lm, vec3 viewPos,
                        vec3 lightDirWorld, vec3 directLight, vec3 skyAmbient) {
    vec3 normalWorld = normalize(viewToWorldDirection(normalView));
    vec2 lmPow4 = lm * lm;
    lmPow4 *= lmPow4;

#ifndef DIM_NO_DIRECT_LIGHT
    float skyGate = directSkylightGate(lm.y);
    float ndl = dot(normalWorld, lightDirWorld);
    vec3 directTerm = vec3(0.0);
    if (skyGate > DIRECT_SKYLIGHT_GATE_EPS && ndl > 0.0) {
        float sunVis = 1.0;
#ifndef DIM_NO_SHADOW
        float distWorld = length(viewPos);
        if (distWorld <= shadowDistance) {
            vec3 relativeWorldPos = viewToRelativeWorld(viewPos);
            vec3 shadowOrigin = relativeWorldPos
                              + normalWorld * (SHADOW_BIAS_NORMAL * (1.0 + distWorld * 0.01)
                                               * (2.0 - clamp(ndl, 0.0, 1.0)));
            sunVis = shadowTex1HardVisibility(shadowOrigin);
        }
#endif
        directTerm = directLight * (skyGate * ndl * sunVis);
    }
#else
    vec3 directTerm = vec3(0.0);
#endif

    float hemisphere = 0.6 + 0.4 * clamp(normalWorld.y * 0.5 + 0.5, 0.0, 1.0);
    vec3 sunBounce = surfaceSunAmbientBounce(lightDirWorld, directLight);
#ifdef DIM_NO_ATMOSPHERE
    float skyWeight = hemisphere;
#else
    float skyWeight = lmPow4.y * hemisphere;
#endif
    vec3 irradiance = directTerm
                    + (skyAmbient + sunBounce) * skyWeight
                    + TORCHLIGHT_COLOR * (lmPow4.x * TORCHLIGHT_NEAR_SCALE + lm.x * TORCHLIGHT_FLOOR_SCALE)
                    + MIN_AMBIENT;
    return (albedoLinear / PI) * irradiance * underwaterSurfaceColorScale(lm.y);
}

#endif

#endif
