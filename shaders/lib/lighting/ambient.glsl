// 帧级光照环境数据（方向性天空光、直射辐照度、地平线几何）与前向简单光照（含单 tap 硬阴影）
// 依赖：uniforms.glsl、constants.glsl；片段阶段前向阴影另需 utils/space.glsl
#ifndef LIB_LIGHTING_AMBIENT_GLSL
#define LIB_LIGHTING_AMBIENT_GLSL

// 从 sky-view LUT 4 点求值方向性天空环境辐照度：skyUp（半球均值）、skySun（向阳侧）、skyAnti（背阳侧）
// 同时通过天顶探针校验 LUT 有效性输出 lutValid（0/1），无效时回退昼夜常量
void skyAmbientDirectional(out vec3 skyUp, out vec3 skySun, out vec3 skyAnti, out float lutValid) {
#ifdef END
    lutValid = 1.0;
    skyUp   = END_SKY_AMBIENT;
    skySun  = END_SKY_AMBIENT * 0.8;
    skyAnti = END_SKY_AMBIENT * 0.8;
#else
    // 天顶探针校验两半区有效性（使用 gaux4 别名以兼容 gbuffers 顶点阶段）
    vec4 skySunProbe  = texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X, SKYVIEW_LUT_H), 0);
    vec4 skyMoonProbe = texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X, 0), 0);
    bool skyLutValid = frameCounter > 0
                && abs(skySunProbe.a - SKYVIEW_LUT_VALID_MARKER) < 1e-3
                && abs(skyMoonProbe.a - SKYVIEW_LUT_VALID_MARKER) < 1e-3
                && all(lessThan(abs(skySunProbe.rgb), vec3(65000.0)))
                && all(lessThan(abs(skyMoonProbe.rgb), vec3(65000.0)));
    lutValid = skyLutValid ? 1.0 : 0.0;

    if (skyLutValid) {
        // 4 点 LUT 采样（天顶、向阳低空、侧向中空、背阳低空）；月半区方位与日相反，交叉相加保持同轴
        int xSun  = int(float(SKYVIEW_LUT_W - 1) * 0.15);
        int xSide = int(float(SKYVIEW_LUT_W - 1) * 0.707);
        int xAnti = SKYVIEW_LUT_W - 1;
        int ySun  = int(float(SKYVIEW_LUT_H - 1) * 0.33);
        int ySide = int(float(SKYVIEW_LUT_H - 1) * 0.23);
        int yAnti = int(float(SKYVIEW_LUT_H - 1) * 0.30);

        vec3 pZen  = max(skySunProbe.rgb, vec3(0.0)) + max(skyMoonProbe.rgb, vec3(0.0));
        vec3 pSun  = max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xSun,  SKYVIEW_LUT_H + ySun),  0).rgb, vec3(0.0))
                   + max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xAnti, yAnti),                 0).rgb, vec3(0.0));
        vec3 pSide = max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xSide, SKYVIEW_LUT_H + ySide), 0).rgb, vec3(0.0))
                   + max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xSide, ySide),                 0).rgb, vec3(0.0));
        vec3 pAnti = max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xAnti, SKYVIEW_LUT_H + yAnti), 0).rgb, vec3(0.0))
                   + max(texelFetch(gaux4, ivec2(SKYVIEW_LUT_ORIGIN_X + xSun,  ySun),                  0).rgb, vec3(0.0));

        float baseScale = SKY_AMBIENT_BRIGHTNESS * SKY_AMBIENT_MULTI_SCALE;
        skyUp   = (0.50 * pZen + 0.14 * pSun + 0.22 * pSide + 0.14 * pAnti) * baseScale;
        skySun  = (0.18 * pZen + 0.56 * pSun + 0.26 * pSide) * (baseScale * SKY_AMBIENT_SUN_SIDE_SCALE);
        skyAnti = (0.50 * pZen + 0.25 * pSide + 0.25 * pAnti) * (baseScale * SKY_AMBIENT_ANTI_SIDE_SCALE);
    } else {
        float dayFactor = smoothstep(-0.10, 0.25, sin(sunAngle * TAU));
        vec3 fallback = mix(NIGHT_SKY_AMBIENT, DAY_SKY_AMBIENT, dayFactor);
        skyUp   = fallback;
        skySun  = fallback * 0.8;
        skyAnti = fallback * 0.8;
    }

    // 雨天去饱和并柔化水平冷暖方向差
    if (rainStrength > 0.0) {
        skyUp   = mix(skyUp,   vec3(dot(skyUp,   vec3(0.3333))) * SKY_RAIN_TINT, rainStrength);
        skySun  = mix(skySun,  vec3(dot(skySun,  vec3(0.3333))) * SKY_RAIN_TINT, rainStrength);
        skyAnti = mix(skyAnti, vec3(dot(skyAnti, vec3(0.3333))) * SKY_RAIN_TINT, rainStrength);
        float overcast = rainStrength * 0.7;
        skySun  = mix(skySun,  skyUp * 0.82, overcast);
        skyAnti = mix(skyAnti, skyUp * 0.78, overcast);
    }
#endif
}

// 返回半球均值天空环境光（兼容单色调用方）
vec3 skyAmbientColor(out float lutValid) {
    vec3 skyUp;
    vec3 skySun;
    vec3 skyAnti;
    skyAmbientDirectional(skyUp, skySun, skyAnti, lutValid);
    return skyUp;
}

// 按太阳/月亮高度门控计算帧级直射辐照度（含雨天衰减）
vec3 frameDirectIrradiance(float sunHeight, float moonHeight) {
    float noonFactor  = clamp(sunHeight  * TIME_NOON_RAMP,  0.0, 1.0);
    float nightFactor = clamp(moonHeight * TIME_NIGHT_RAMP, 0.0, 1.0);
    return (noonFactor * SOLAR_IRRADIANCE + nightFactor * MOON_IRRADIANCE)
         * (1.0 - 0.75 * rainStrength);
}

// 地表环境光中的阳光间接反弹项（按光源高度平滑缩放，雨天随直射衰减，无直射维度剔除）
vec3 surfaceSunAmbientBounce(vec3 lightDirWorld, vec3 directIrradiance, vec3 directTransmittance) {
#ifndef DIM_NO_DIRECT_LIGHT
    float elev = 0.15 + 0.85 * clamp(lightDirWorld.y, 0.0, 1.0);
    return directIrradiance * directTransmittance * (SURFACE_AMBIENT_SUN_BOUNCE * elev);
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
    vec3 irradiance = skyAmbient * lmPow4.y
                    + TORCHLIGHT_COLOR * (lmPow4.x * TORCHLIGHT_NEAR_SCALE + lm.x * TORCHLIGHT_FLOOR_SCALE)
                    + MIN_AMBIENT;
    return (albedoLinear / PI) * irradiance * FORWARD_LIGHTMAP_BRIGHTNESS
         * underwaterSurfaceColorScale(lm.y);
}

#ifdef STAGE_FRAGMENT

// shadowtex1 单 tap 硬件 PCF 阴影可见性（供水面与前向实体共用，出屏返回 1）
float shadowTex1HardVisibility(vec3 shadowOrigin) {
    float distortFactor;
    vec3 shadowPos = relativeWorldToShadowScreen(shadowOrigin, distortFactor);
    if (any(notEqual(clamp(shadowPos.xy, 0.0, 1.0), shadowPos.xy))) return 1.0;
    return textureLod(shadowtex1, vec3(shadowPos.xy, shadowPos.z - SHADOW_BIAS_DEPTH), 0.0);
}

// 前向实体光照（直射 + 单 tap 阴影 + 半球天光 + 方块光）；无天光维度直射编译剔除
vec3 forwardEntityShade(vec3 albedoLinear, vec3 normalView, vec2 lm, vec3 viewPos,
                        vec3 lightDirWorld, vec3 directIrradiance, vec3 directTransmittance,
                        vec3 skyAmbient) {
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
        directTerm = directIrradiance * directTransmittance * skyGate * (ndl * sunVis);
    }
#else
    vec3 directTerm = vec3(0.0);
#endif

    float hemisphere = 0.6 + 0.4 * clamp(normalWorld.y * 0.5 + 0.5, 0.0, 1.0);
    vec3 sunBounce = surfaceSunAmbientBounce(lightDirWorld, directIrradiance, directTransmittance);
    vec3 irradiance = directTerm
                    + (skyAmbient + sunBounce) * (lmPow4.y * hemisphere)
                    + TORCHLIGHT_COLOR * (lmPow4.x * TORCHLIGHT_NEAR_SCALE + lm.x * TORCHLIGHT_FLOOR_SCALE)
                    + MIN_AMBIENT;
    return (albedoLinear / PI) * irradiance * underwaterSurfaceColorScale(lm.y);
}

#endif

#endif
