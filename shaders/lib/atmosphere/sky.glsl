// 天空渲染与 sky-view / 云层天空盒 LUT 封装（线性 HDR）：含 LUT 读写、解析日月盘与星盘
// sky-view LUT 存于 colortex7（日/月两半区，非线性方位/天顶参数化），云天空盒用八面体映射
// 依赖：uniforms.glsl、constants.glsl、utils/space.glsl、utils/packing.glsl、utils/noise.glsl、atmosphere.glsl
#ifndef LIB_SKY_GLSL
#define LIB_SKY_GLSL

// 世界系太阳方向（+Y 朝上）
vec3 sunDirectionWorld() {
    return normalize(viewToWorldDirection(sunPosition));
}

// 世界系月亮方向
vec3 moonDirectionWorld() {
    return normalize(viewToWorldDirection(moonPosition));
}

// sky-view LUT 全区域矩形（colortex7 归一化坐标：xy=原点, zw=尺寸）
vec4 skyViewLutRegionRect() {
    vec2 texel = 1.0 / vec2(viewWidth, viewHeight);
    vec2 origin = vec2(float(SKYVIEW_LUT_ORIGIN_X), 0.0) * texel;
    vec2 size = vec2(float(SKYVIEW_LUT_W), float(2 * SKYVIEW_LUT_H)) * texel;
    return vec4(origin, size);
}

// 太阳半区矩形（上半）
vec4 skyViewLutSunRect() {
    vec4 region = skyViewLutRegionRect();
    return vec4(region.xy + vec2(0.0, region.w * 0.5), vec2(region.z, region.w * 0.5));
}

// 月亮半区矩形（下半）
vec4 skyViewLutMoonRect() {
    vec4 region = skyViewLutRegionRect();
    return vec4(region.xy, vec2(region.z, region.w * 0.5));
}

// 参数域 [0, 1] 映射到首末纹素中心，防止采样跨出槽位边界
float lutParamToTexelCenter(float p, float resolution) {
    return p * (resolution - 1.0) / resolution + 0.5 / resolution;
}

// 世界方向 -> LUT 天顶参数 v（0=天顶、0.5=地平线、1=天底），向地平线加密
// 采用 3 阶多项式快速 acos 近似（最大误差 < 6.8e-5 rad，远小于 100 纹素 LUT 间距），显著降低指令与 XU 压力
float skyViewLutZenithParam(vec3 dirWorld, vec3 horizon) {
    float vzc = clamp(dirWorld.y, -1.0, 1.0);
    float ax = abs(vzc);
    float fastAcos = sqrt(max(1.0 - ax, 0.0))
                   * (1.5707288 + ax * (-0.2121144 + ax * (0.0742610 - 0.0187293 * ax)));
    float vzcAngle = vzc >= 0.0 ? fastAcos : (PI - fastAcos);
    if (vzc >= -horizon.x) {
        float t = 1.0 - vzcAngle / horizon.z;
        return (1.0 - sqrt(clamp(t, 0.0, 1.0))) * 0.5;
    } else {
        float t = (vzcAngle - horizon.z) / horizon.y;
        return sqrt(clamp(t, 0.0, 1.0)) * 0.5 + 0.5;
    }
}

// 世界方向 -> LUT 方位参数 a（sqrt 向光源侧加密）；inversesqrt 合并归一化免除双除法，近天顶平滑退化
float skyViewLutAzimuthParam(vec3 dirWorld, vec3 lightWorld) {
    float vLenSq = dot(dirWorld.xz, dirWorld.xz);
    float lLenSq = dot(lightWorld.xz, lightWorld.xz);
    float validAzim = smoothstep(1e-8, 1e-4, min(vLenSq, lLenSq));
    float lvCos = dot(dirWorld.xz, lightWorld.xz) * inversesqrt(max(vLenSq * lLenSq, 1e-12)) * validAzim;
    return sqrt(clamp(0.5 - 0.5 * lvCos, 0.0, 1.0));
}

// 半区双线性采样（显式 LOD 0）
vec3 sampleSkyViewLutHalf(vec4 rect, vec2 param) {
    vec2 localUv = vec2(lutParamToTexelCenter(param.x, float(SKYVIEW_LUT_W)),
                        lutParamToTexelCenter(param.y, float(SKYVIEW_LUT_H)));
    return textureLod(gaux4, rect.xy + localUv * rect.zw, 0.0).rgb;
}

// LUT 未就绪时的回退天空色（同步雨天去饱和与压暗，与 ambient 回退一致）
vec3 fallbackSkyColor(vec3 dirWorld, vec3 sunDirWorld) {
    float day = smoothstep(-0.10, 0.25, sunDirWorld.y);
    vec3 ambientRadiance = mix(NIGHT_SKY_AMBIENT, DAY_SKY_AMBIENT, day) / PI;
    float hemisphere = mix(0.18, 1.0, smoothstep(-0.15, 0.55, dirWorld.y));
    return applySkyRainModulation(ambientRadiance * (0.45 * SKY_BRIGHTNESS * hemisphere), rainStrength);
}

// 世界系方向天空采样（dirWorld 须已归一化）：叠加日/月半区并附加夜晚大气气辉
vec3 getSkyColorWorld(vec3 dirWorld, vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    float zenithParam = skyViewLutZenithParam(dirWorld, horizon);

    vec3 color = vec3(0.0);
    if (sunDirWorld.y > SKY_LIGHT_MIN_HEIGHT)
        color += sampleSkyViewLutHalf(skyViewLutSunRect(),
                                      vec2(skyViewLutAzimuthParam(dirWorld, sunDirWorld), zenithParam));
    if (moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT)
        color += sampleSkyViewLutHalf(skyViewLutMoonRect(),
                                      vec2(skyViewLutAzimuthParam(dirWorld, moonDirWorld), zenithParam));
    color = lutValid ? color : fallbackSkyColor(dirWorld, sunDirWorld);

    // 夜晚大气气辉（防止无月夜空坠入纯黑）
    return color + skyAirglow(dirWorld.y, sunDirWorld.y);
}

// 晴晨 LUT 已含贴地薄雾：远景几何保持实际仰角采样，天空本身不再叠压第二道边界雾带
float fogElevation(float y, vec3 horizon) {
    return mix(min(y, -horizon.x), y, clearDawnWeight());
}

float skyBoundaryWeight(float y, float top) {
    return (1.0 - smoothstep(0.0, top, y)) * (1.0 - clearDawnWeight());
}

// 边界雾最大距离（含远景 LOD 视距，供水面 SSR 命中雾等消费）
float boundaryFogDistance() {
    float boundaryDistance = max(far, 1.0);
#ifdef VOXY
    boundaryDistance = max(boundaryDistance, float(vxRenderDistance) * 16.0);
#elif defined(DISTANT_HORIZONS)
    boundaryDistance = max(boundaryDistance, float(dhRenderDistance));
#endif
    return boundaryDistance;
}

// 晴晨边界雾的太阳半区方位参数：在 dawnFan 红斑仰角带内沿同仰角平滑外推至红斑外缘采样，
// 保持天空 LUT 原样不变而避免几何边界雾被太阳附近红斑污染
float boundaryFogSunAzimuthParam(vec3 dirWorld, vec3 sunDirWorld) {
    float sunAzim = skyViewLutAzimuthParam(dirWorld, sunDirWorld);
    float dawn = clearDawnWeight();
    if (dawn <= 0.0) return sunAzim;

    float h = dirWorld.y - sunDirWorld.y;
    float fanAmp = dawn * dawnFanSunFade(sunDirWorld.y)
                 * smoothstep(SKY_DAWN_FAN_H_MIN, SKY_DAWN_FAN_H_RISE, h)
                 * (1.0 - smoothstep(SKY_DAWN_FAN_H_FADE0, SKY_DAWN_FAN_H_FADE1, h));
    if (fanAmp <= 0.04) return sunAzim;

    float k = sqrt(log2(fanAmp / 0.04) / SKY_DAWN_FAN_DECAY) * smoothstep(0.04, 0.10, fanAmp);
    float wOuter = SKY_DAWN_FAN_OUTER_W0 + SKY_DAWN_FAN_OUTER_SLOPE * max(h, 0.0);
    float cosProd = sqrt(max((1.0 - dirWorld.y * dirWorld.y)
                           * (1.0 - sunDirWorld.y * sunDirWorld.y), 1e-4));
    float minAz = min(0.5 * k * wOuter / sqrt(cosProd), 0.35) * (1.0 - sunAzim * sunAzim);
    return sqrt(sunAzim * sunAzim + minAz * minAz);
}

// 边界雾目标天色（统一供 fog.glsl 与水面 SSR 命中雾消费）：同步 fogElevation、dawnFan 方位绕行与夜空气辉
vec3 getBoundaryFogColorWorld(vec3 dirWorld, vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    dirWorld.y = fogElevation(dirWorld.y, horizon);
    if (!lutValid)
        return getSkyColorWorld(dirWorld, sunDirWorld, moonDirWorld, horizon, false);

    float zenithParam = skyViewLutZenithParam(dirWorld, horizon);
    vec3 color = vec3(0.0);
    if (sunDirWorld.y > SKY_LIGHT_MIN_HEIGHT)
        color += sampleSkyViewLutHalf(skyViewLutSunRect(),
                                      vec2(boundaryFogSunAzimuthParam(dirWorld, sunDirWorld), zenithParam));
    if (moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT)
        color += sampleSkyViewLutHalf(skyViewLutMoonRect(),
                                      vec2(skyViewLutAzimuthParam(dirWorld, moonDirWorld), zenithParam));
    return color + skyAirglow(dirWorld.y, sunDirWorld.y);
}

// 主天空 + 地平线边界雾复用采样：仅查一次 gaux4 尺寸并复用日/月方位角参数，免除边界雾二次求值
vec3 getSkyAndHorizonWorld(vec3 dirWorld, vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon,
                           bool lutValid, bool needHorizon, out vec3 outHorizonColor) {
    vec2 invAux4 = 1.0 / vec2(textureSize(gaux4, 0));
    vec2 lutOrigin = vec2(float(SKYVIEW_LUT_ORIGIN_X), 0.0) * invAux4;
    vec2 lutHalfSize = vec2(float(SKYVIEW_LUT_W), float(SKYVIEW_LUT_H)) * invAux4;
    vec4 moonRect = vec4(lutOrigin, lutHalfSize);
    vec4 sunRect  = vec4(lutOrigin + vec2(0.0, lutHalfSize.y), lutHalfSize);

    bool hasSun  = sunDirWorld.y  > SKY_LIGHT_MIN_HEIGHT;
    bool hasMoon = moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT;
    float sunAzim  = (lutValid && hasSun)  ? skyViewLutAzimuthParam(dirWorld, sunDirWorld)  : 0.0;
    float moonAzim = (lutValid && hasMoon) ? skyViewLutAzimuthParam(dirWorld, moonDirWorld) : 0.0;

    float zenithParam = skyViewLutZenithParam(dirWorld, horizon);
    vec3 color = vec3(0.0);
    if (lutValid) {
        if (hasSun)  color += sampleSkyViewLutHalf(sunRect,  vec2(sunAzim,  zenithParam));
        if (hasMoon) color += sampleSkyViewLutHalf(moonRect, vec2(moonAzim, zenithParam));
    } else {
        color = fallbackSkyColor(dirWorld, sunDirWorld);
    }

    float airglowScale = skyAirglowScale(sunDirWorld.y);
    color += skyAirglowFromScale(dirWorld.y, airglowScale);

    outHorizonColor = vec3(0.0);
    if (needHorizon) {
        float fogY = fogElevation(dirWorld.y, horizon);
        vec3 fogDir = vec3(dirWorld.x, fogY, dirWorld.z);
        float fogZenith = fogY == dirWorld.y ? zenithParam
                        : (fogY == -horizon.x ? 0.5 : skyViewLutZenithParam(vec3(0.0, fogY, 0.0), horizon));
        if (lutValid) {
            float fogSunAzim = hasSun ? boundaryFogSunAzimuthParam(fogDir, sunDirWorld) : 0.0;
            if (hasSun)  outHorizonColor += sampleSkyViewLutHalf(sunRect,  vec2(fogSunAzim, fogZenith));
            if (hasMoon) outHorizonColor += sampleSkyViewLutHalf(moonRect, vec2(moonAzim,   fogZenith));
        } else {
            outHorizonColor = fallbackSkyColor(fogDir, sunDirWorld);
        }
        outHorizonColor += skyAirglowFromScale(fogY, airglowScale);
    }
    return color;
}

// 云层对天体的分项透射遮挡（主天空与水面反射共用）：日盘随厚云快衰、散射日晕可穿透薄云
void skyCloudCelestialVisibility(float cloudAlpha, float sunY,
                                 out float diskVis, out float haloVis, out float celestialVis) {
    float trans = 1.0 - cloudAlpha;
    haloVis = trans * trans;
    float trans4 = haloVis * haloVis;
    float trans8 = trans4 * trans4;
    float daylight = smoothstep(0.10, 0.32, sunY) * (1.0 - rainStrength);
    diskVis = trans8 * mix(trans8, haloVis, daylight);
    haloVis = mix(haloVis, trans, 0.65 * daylight);
    celestialVis = 1.0 - smoothstep(0.08, 0.50, cloudAlpha);
    celestialVis *= celestialVis;
    celestialVis *= celestialVis;
}

// 视图系方向天空采样包装
vec3 getSkyColor(vec3 dirView, vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    return getSkyColorWorld(normalize(viewToWorldDirection(dirView)),
                            sunDirWorld, moonDirWorld, horizon, lutValid);
}

#ifdef CLOUDS_2D

// 云天空盒纹素坐标 -> 世界方向（上半球八面体逆映射，y >= 0）
vec3 cloudSkyboxDir(ivec2 local) {
    vec2 oct = (vec2(local) + 0.5) / float(SKYBOX_LUT_SIZE);
    return decodeHemiOctahedralY(oct);
}

// 按世界方向采样上半球八面体云天空盒，返回未预乘 (rgb, alpha)；地平线以下直接返回 0
vec4 sampleCloudSkybox(vec3 dirWorld) {
    if (dirWorld.y <= 0.0) return vec4(0.0);
    vec2 texel = 1.0 / vec2(textureSize(gaux4, 0));
    vec2 oct = encodeHemiOctahedralY(dirWorld);
    vec2 localUv = vec2(lutParamToTexelCenter(oct.x, float(SKYBOX_LUT_SIZE)),
                        lutParamToTexelCenter(oct.y, float(SKYBOX_LUT_SIZE)));
    return textureLod(gaux4, localUv * vec2(float(SKYBOX_LUT_SIZE)) * texel, 0.0);
}
#endif

// 雨天天体淡出基因子：随 rainStrength 平滑收敛，配合幂次在 HDR 感知域匀速隐去并彻底归零
float celestialRainFactor(float fadeStrength) {
    return clamp(1.0 - fadeStrength * smoothstep(0.0, CELESTIAL_RAIN_FADE_END, rainStrength), 0.0, 1.0);
}

// 日/月盘与散射日晕雨天可见度（主天空与水面反射共用）
float celestialDiskRainVis(float fadeStrength) {
    float r = celestialRainFactor(fadeStrength);
    float r2 = r * r;
    return r2 * r2;
}

float celestialHaloRainVis(float fadeStrength) {
    float r = celestialRainFactor(fadeStrength);
    return r * r;
}

// 晨昏窄前向日晕调色与能量压暗（主天空与水面反射共用；能量跟 dawnMask 防晴转雨反冲变亮）
vec3 applyDawnSunHaloGrade(vec3 halo, float dirY, float dawn, float dawnMask) {
    if (dawnMask <= 0.0) return halo;
    float haloEnergy = dot(halo, vec3(0.2126, 0.7152, 0.0722));
    float lift = smoothstep(-0.005, 0.045, dirY);
    vec3 dawnHaloTint = mix(vec3(1.0), SKY_DAWN_AMBER, dawn);
    return mix(halo, dawnHaloTint * haloEnergy * (0.04 + 0.18 * lift), dawnMask);
}

// 太阳盘低仰角与晨昏压暗因子（主天空与水面反射共用）
float sunDiskHorizonDim(float dirY, float dawnMask) {
    float elevRamp = smoothstep(0.0, 0.32, max(dirY, 0.0));
    return (0.025 + 0.975 * (elevRamp * elevRamp)) * (1.0 - 0.965 * dawnMask);
}

// 解析太阳盘与窄前向 Mie 日晕（1 - cos 域度量角距，地平线以下由行星求交裁切）
vec3 getSunDiskWorld(vec3 dirWorld, vec3 sunDirWorld, out vec3 halo) {
    halo = vec3(0.0);
    if (sunDirWorld.y <= SKY_LIGHT_MIN_HEIGHT)
        return vec3(0.0);

    float diskRainVis = celestialDiskRainVis(SUN_DISK_RAIN_FADE);
    float haloRainVis = celestialHaloRainVis(SUN_HALO_RAIN_FADE);
    if (diskRainVis <= 0.0 && haloRainVis <= 0.0)
        return vec3(0.0);

    float mu = dot(dirWorld, sunDirWorld);

    // 解析日晕外截断角早退
    float haloOuter = 1.0 - cos(SUN_HALO_MAX_ANGLE);
    float d = 1.0 - mu;
    if (d > haloOuter)
        return vec3(0.0);

    float r = EARTH_RADIUS + max(cameraPosition.y, 1.0);
    float dawn = clearDawnWeight();
    float dawnMask = dawnWeight();
    float zView = max(dirWorld.y, 0.0);
    vec3 tauV = opticalDepthToSpace(r, zView);
    vec3 result = vec3(0.0);

    // 解析日晕：补回自 LUT 拆出的窄前向 Mie 峰差额，沿地平线平滑渐隐
    float deltaPhase = max(henyeyGreensteinPhaseG(mu, MIE_PHASE_G1_HALO)
                         - henyeyGreensteinPhase(mu), 0.0) * (1.0 - MIE_PHASE_W);
    if (haloRainVis > 0.0 && deltaPhase > 0.0) {
        float haloInner = 1.0 - cos(SUN_HALO_FADE_ANGLE);
        float edgeFade = 1.0 - smoothstep(haloInner, haloOuter, d);
        float horFade = smoothstep(-0.035, 0.015, dirWorld.y);
        float mieAm = airMass(r, zView, SKY_NO_HIT, MIE_SCALE_HEIGHT);
        vec3 tauS = opticalDepthToSpace(r, sunDirWorld.y);
        vec3 scatter;
        scatter.r = energyIntegralRatio(tauS.r, tauV.r);
        scatter.g = energyIntegralRatio(tauS.g, tauV.g);
        scatter.b = energyIntegralRatio(tauS.b, tauV.b);
        halo = SOLAR_IRRADIANCE * (MIE_SCATTERING_COEFFICIENTS * (mieAm * deltaPhase)) * scatter
                * (SKY_BRIGHTNESS * edgeFade * horFade * haloRainVis);
        halo = applyDawnSunHaloGrade(halo, dirWorld.y, dawn, dawnMask);
    }

    // 太阳盘本体：低仰角按仰角压暗防自动曝光下 Bloom 过曝，晨昏压暗使用 dawnMask 保证晴转雨单调渐隐
    float edgeOuter = 1.0 - cos(SUN_DISK_RADIUS + SUN_DISK_SOFTEN);
    if (diskRainVis > 0.0 && d <= edgeOuter && planetHitDistance(r, dirWorld.y) >= 1e29) {
        float edgeInner = 1.0 - cos(SUN_DISK_RADIUS);
        float disk = 1.0 - smoothstep(edgeInner, edgeOuter, d * (1.0 + 1.45 * dawnMask));
        vec3 transmittance = exp(-(dirWorld.y >= 0.0 ? tauV : opticalDepthToSpace(r, dirWorld.y))
                                 * DIRECT_TRANSMITTANCE_TAU_SCALE);
        float horizonDim = sunDiskHorizonDim(dirWorld.y, dawnMask);
        result += SOLAR_IRRADIANCE * transmittance * (SUN_DISK_BRIGHTNESS * horizonDim * disk * diskRainVis);
    }
    return result;
}

// 视图系方向太阳盘包装
vec3 getSunDisk(vec3 dirView, vec3 sunDirWorld) {
    vec3 halo;
    vec3 disk = getSunDiskWorld(normalize(viewToWorldDirection(dirView)), sunDirWorld, halo);
    return disk + halo;
}

#ifdef MOON_DISK
// 解析满月圆盘（地平线以下由行星求交裁切）
vec3 getMoonDiskWorld(vec3 dirWorld, vec3 moonDirWorld) {
    float moonRainVis = celestialDiskRainVis(MOON_DISK_RAIN_FADE);
    if (moonRainVis <= 0.0)
        return vec3(0.0);

    float mu = dot(dirWorld, moonDirWorld);

    float edgeInner = 1.0 - cos(MOON_DISK_RADIUS);
    float edgeOuter = 1.0 - cos(MOON_DISK_RADIUS + MOON_DISK_SOFTEN);
    float d = 1.0 - mu;
    if (d > edgeOuter)
        return vec3(0.0);

    float r = EARTH_RADIUS + max(cameraPosition.y, 1.0);
    if (planetHitDistance(r, dirWorld.y) < 1e29)
        return vec3(0.0);

    float disk = 1.0 - smoothstep(edgeInner, edgeOuter, d);
    vec3 transmittance = exp(-opticalDepthToSpace(r, dirWorld.y));
    return MOON_IRRADIANCE * transmittance * (MOON_DISK_BRIGHTNESS * disk * moonRainVis);
}

vec3 getMoonDisk(vec3 dirView, vec3 moonDirWorld) {
    return getMoonDiskWorld(normalize(viewToWorldDirection(dirView)), moonDirWorld);
}
#endif

#ifdef STARS
// 解析星盘（立方体网格 hash 点星）：绕世界 Z 锁定月亮相位随天球旋转，末地常显且不裁地平线
vec3 getStars(vec3 dirWorld, vec3 sunDirWorld, vec3 moonDirWorld) {
#ifdef END
    float nightGate = 1.0;
#else
    float nightGate = 1.0 - smoothstep(STARS_FADE_LOW, STARS_FADE_HIGH, sunDirWorld.y);
    if (nightGate <= 0.0)
        return vec3(0.0);
#endif

    // 绕世界 Z 旋回月亮相位，使星图随天球自然东升西落
    vec2 anchor = moonDirWorld.xy;
    float anchorLen = length(anchor);
    vec2 rot = anchorLen > 1e-4 ? anchor / anchorLen : vec2(1.0, 0.0);
    vec3 starDir = vec3(dirWorld.x * rot.x + dirWorld.y * rot.y,
                        -dirWorld.x * rot.y + dirWorld.y * rot.x,
                        dirWorld.z);

    vec3 sp = starDir * STARS_GRID_SCALE;
    vec3 cell = floor(sp);
    float cellRand = hash13(cell);
    if (cellRand > STARS_DENSITY)
        return vec3(0.0);

#ifndef END
    float r = EARTH_RADIUS + max(cameraPosition.y, 1.0);
    if (planetHitDistance(r, dirWorld.y) < 1e29)
        return vec3(0.0);
#endif

    vec3 h3 = hash33(cell);
    float d = length(sp - cell - (vec3(0.25) + 0.5 * h3));
    float point = clamp(1.0 - d * STARS_FALLOFF, 0.0, 1.0);
    point *= point;

    float magnitude = 0.2 + 0.8 * h3.z * h3.z;
    float twinkle = 1.0 - STARS_TWINKLE_DEPTH
                  * (0.5 + 0.5 * sin(frameTimeCounter * STARS_TWINKLE_SPEED * TAU + h3.y * TAU));
    return vec3(STARS_BRIGHTNESS * magnitude * point * twinkle * nightGate
              * (1.0 - STARS_RAIN_FADE * rainStrength));
}
#endif

// 单光源解析天色（LUT 生成核心）；开启 SKY_CLAMP_TO_HORIZON 时地平线下钳至切线并温和暗化
vec3 skyRadianceAnalytic(float observerRadius, vec3 dirWorld, vec3 lightWorld,
                         vec3 lightOpticalDepth, vec3 irradiance, vec3 ambientField) {
    vec3 origin = vec3(0.0, observerRadius, 0.0);
    vec3 rayDir = dirWorld;
    float t;
    float belowDarken = 1.0;
#ifdef SKY_CLAMP_TO_HORIZON
    bool clampedToHorizon;
    rayDir = clampDirectionToHorizon(observerRadius, dirWorld, clampedToHorizon);
    t = clampedToHorizon ? SKY_NO_HIT : planetHitDistance(observerRadius, rayDir.y);
    if (clampedToHorizon) {
        float dipFade = smoothstep(0.0, SKY_BELOW_HORIZON_DEPTH, rayDir.y - dirWorld.y);
        belowDarken = mix(1.0, SKY_BELOW_HORIZON_DARKEN, dipFade);
    }
#else
    t = planetHitDistance(observerRadius, rayDir.y);
#endif
    vec3 transmittance;
    vec3 radiance = atmosphericRadiance(origin, rayDir, dirWorld, lightWorld, lightOpticalDepth, t, irradiance,
                                        ambientField, true, transmittance)
                  * (SKY_BRIGHTNESS * belowDarken);
    return applySkyRainModulation(radiance, rainStrength);
}

// LUT 纹素参数 -> 局部系方向（光源水平投影对齐 +X），供 sky-view 与 aerial LUT 共用
vec3 skyViewLutLocalDirection(float azimuthParam, float zenithParam, vec3 horizon) {
    float beta = horizon.y;
    float zenithHorizon = horizon.z;

    float vzc;
    if (zenithParam < 0.5) {
        float q = 1.0 - 2.0 * zenithParam;
        vzc = cos(zenithHorizon * (1.0 - q * q));
    } else {
        float q = 2.0 * zenithParam - 1.0;
        vzc = cos(zenithHorizon + beta * (q * q));
    }
    float vzSin = sqrt(max(1.0 - vzc * vzc, 0.0));

    float lvCos = 1.0 - 2.0 * azimuthParam * azimuthParam;
    float lvSin = sqrt(max(1.0 - lvCos * lvCos, 0.0));

    return vec3(vzSin * lvCos, vzc, vzSin * lvSin);
}

// 生成 sky-view LUT 单半区纹素
vec3 skyViewLutTexel(ivec2 local, float observerRadius, vec3 horizon,
                     vec3 lightWorld, vec3 lightOpticalDepth, vec3 irradiance,
                     vec3 ambientField) {
    float azimuthParam = float(local.x) / float(SKYVIEW_LUT_W - 1);
    float zenithParam = float(local.y) / float(SKYVIEW_LUT_H - 1);

    float szCos = clamp(lightWorld.y, -1.0, 1.0);
    float szSin = sqrt(max(1.0 - szCos * szCos, 0.0));

    vec3 localLight = vec3(szSin, szCos, 0.0);
    return skyRadianceAnalytic(observerRadius,
                               skyViewLutLocalDirection(azimuthParam, zenithParam, horizon),
                               localLight, lightOpticalDepth, irradiance, ambientField);
}

// 完整天空盒（sky-view LUT + 夜空气辉 + 云层天空盒）25 方向半球积分，预烘焙至 colortex7 gutter（3 纹素）
// slot: 0 = 半球均值 skyUp, 1 = +sunHoriz 竖直面 skySun, 2 = -sunHoriz 竖直面 skyAnti
// 半步错开 8 方位（±22.5° 起）避开 0° 处 dawnFan 窄核与正前向 Mie 尖峰，且对日/夜完全对称无跳变
vec4 skyboxAmbientBakeTexel(int slot, vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    if (!lutValid) return vec4(0.0);

    vec2 sunHoriz = sunDirWorld.xz;
    float sunHorizLen = length(sunHoriz);
    sunHoriz = sunHorizLen > 1e-4 ? (sunHoriz / sunHorizLen) : vec2(1.0, 0.0);
    vec2 sideHoriz = vec2(-sunHoriz.y, sunHoriz.x);

    // 4 层仰角：天顶 1 点 + 高/中/低 3 环各 8 点（共 25 方向），预烘焙 sinT 与 8 方位三角常量免循环内 SFU
    const float ringY[4]     = float[4](1.0,  0.72, 0.42, 0.16);
    const float ringSinT[4]  = float[4](0.0,  0.69397406, 0.90752410, 0.98711701);
    const float ringUpW[4]   = float[4](0.18, 0.36, 0.30, 0.16);
    const float ringSideW[4] = float[4](0.12, 0.28, 0.32, 0.28);
    const vec2  azimDir[8]   = vec2[8](
        vec2( 0.92387953,  0.38268343), vec2( 0.38268343,  0.92387953),
        vec2(-0.38268343,  0.92387953), vec2(-0.92387953,  0.38268343),
        vec2(-0.92387953, -0.38268343), vec2(-0.38268343, -0.92387953),
        vec2( 0.38268343, -0.92387953), vec2( 0.92387953, -0.38268343)
    );

    // 天顶首点展开到循环外，内层固定 8 方位无条件分歧
    vec3 zenRad = max(getSkyColorWorld(vec3(0.0, 1.0, 0.0), sunDirWorld, moonDirWorld, horizon, true), vec3(0.0));
#ifdef CLOUDS_2D
    vec4 zenCloud = sampleCloudSkybox(vec3(0.0, 1.0, 0.0));
    zenRad = mix(zenRad, max(zenCloud.rgb, vec3(0.0)), clamp(zenCloud.a, 0.0, 1.0) * SKY_AMBIENT_CLOUD_INFLUENCE);
#endif
    float zenW = slot == 0 ? ringUpW[0] : (ringSideW[0] * 0.20);
    vec3 accum = zenRad * zenW;
    float weightSum = zenW;

    for (int r = 1; r < 4; r++) {
        float y = ringY[r];
        float sinT = ringSinT[r];
        float upW = ringUpW[r] * 0.125;
        float sideBase = ringSideW[r] * 0.125;
        for (int k = 0; k < 8; k++) {
            float cosPhi = azimDir[k].x;
            float sinPhi = azimDir[k].y;
            vec2 horiz = sunHoriz * cosPhi + sideHoriz * sinPhi;
            vec3 dir = vec3(horiz.x * sinT, y, horiz.y * sinT);

            vec3 rad = max(getSkyColorWorld(dir, sunDirWorld, moonDirWorld, horizon, true), vec3(0.0));
#ifdef CLOUDS_2D
            vec4 cloud = sampleCloudSkybox(dir);
            rad = mix(rad, max(cloud.rgb, vec3(0.0)), clamp(cloud.a, 0.0, 1.0) * SKY_AMBIENT_CLOUD_INFLUENCE);
#endif

            float w;
            if (slot == 0) {
                w = upW;
            } else {
                float sideProj = slot == 1 ? max(cosPhi, 0.0) : max(-cosPhi, 0.0);
                w = sideBase * (0.20 * y + 0.80 * sinT * sideProj);
            }
            accum += rad * w;
            weightSum += w;
        }
    }

    float baseScale = SKY_AMBIENT_BRIGHTNESS * SKY_AMBIENT_MULTI_SCALE;
    float slotScale = slot == 0 ? baseScale : (baseScale * SKY_AMBIENT_SIDE_SCALE);
    return vec4(accum * (slotScale / max(weightSum, 1e-5)), SKYVIEW_LUT_VALID_MARKER);
}

#endif
