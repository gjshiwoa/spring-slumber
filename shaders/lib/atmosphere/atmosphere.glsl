// 大气物理核心：Chapman 闭式光学深度、保能量单次散射与各向同性环境场多次散射（零 raymarch）
// 依赖：constants.glsl、uniforms.glsl
// 核心算法移植自 Shadertoy WcdSW4，保留其 MIT 许可声明如下：
//
// MIT License
//
// Copyright (c) 2024 John Payne
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#ifndef LIB_ATMOSPHERE_GLSL
#define LIB_ATMOSPHERE_GLSL

// 缩放互补误差函数 exp(x^2) * erfc(x) 的有理逼近；负支钳制指数上限防 float32 溢出
float erfcx(float x) {
    float t  = abs(x);
    float t2 = t * t;
    float num = 0.56418958354775629
              * (t2 + 2.71078540045147805 * t + 5.80755613130301624)
              * (t2 + 3.47469513777439592 * t + 12.07402036406381411)
              * (t2 + 4.00561509202259545 * t + 9.30596659485887898)
              * (t2 + 5.16722705817812584 * t + 9.1266167673673262)
              * (t2 + 5.95908795446633271 * t + 9.19435612886969243);
    float den = (t + 2.06955023132914151)
              * (t2 + 3.47954057099518960 * t + 12.06166887286239555)
              * (t2 + 3.72068443960225092 * t + 8.44319781003968454)
              * (t2 + 3.90225704029924078 * t + 6.36161630953880464)
              * (t2 + 4.03296893109262491 * t + 5.13578530585681539)
              * (t2 + 4.11240942957450885 * t + 4.48640329523408675);
    float y = num / den;

    if (x < 0.0)
        return 2.0 * exp(min(t2, SKY_ERFCX_EXP_MAX)) - y;
    else
        return y;
}

// 指数大气闭式光学空气质量（Chapman 函数），t = SKY_NO_HIT 表示无穷远；钳制防下视消减误差
float airMass(float r, float z, float t, float H) {
    float a = 0.5 * sqrt(PI) * H * exp(-(r - EARTH_RADIUS) * (r + EARTH_RADIUS) / (H * H));
    float b = r * z / H;

    if (t > 1e29)
        return clamp(a * erfcx(b), 0.0, SKY_AIRMASS_MAX);

    float c = t / H + b;
    float d = exp(min(b * b - c * c, SKY_ERFCX_EXP_MAX));

    if (z >= 0.0 || t + r * z >= 0.0)
        return clamp(a * (erfcx(b) - d * erfcx(c)), 0.0, SKY_AIRMASS_MAX);
    else
        return clamp(a * (d * erfcx(-c) - erfcx(-b)), 0.0, SKY_AIRMASS_MAX);
}

// 平流层臭氧壳层光学空气质量（双尺度高斯差分）；负仰角无穷路径走对称延续保 C1 连续
float ozoneAirMass(float r, float z, float t) {
    if (t > 1e29 && z < 0.0) {
        float f0 = max(airMass(r, 0.0, SKY_NO_HIT, OZONE_SCALE_HEIGHT_HIGH)
                     - airMass(r, 0.0, SKY_NO_HIT, OZONE_SCALE_HEIGHT_LOW), 0.0);
        float fAbs = max(airMass(r, -z, SKY_NO_HIT, OZONE_SCALE_HEIGHT_HIGH)
                       - airMass(r, -z, SKY_NO_HIT, OZONE_SCALE_HEIGHT_LOW), 0.0);
        return max(2.0 * f0 - fAbs, 0.0) * OZONE_SHELL_NORM;
    }
    return max(airMass(r, z, t, OZONE_SCALE_HEIGHT_HIGH)
             - airMass(r, z, t, OZONE_SCALE_HEIGHT_LOW), 0.0) * OZONE_SHELL_NORM;
}

// (exp(-a) - exp(-b)) / (b - a) 的保形实现，b 趋近 a 时走泰勒展开避免 0/0
float energyIntegralRatio(float a, float b) {
    float x = b - a;
    if (abs(x) < 1e-4)
        return exp(-a) * (1.0 - x * 0.5);
    return (exp(-a) - exp(-b)) / x;
}

// Rayleigh 相函数
float rayleighPhase(float mu) {
    return 3.0 / (16.0 * PI) * (1.0 + mu * mu);
}

// Henyey-Greenstein 单叶相函数（通用不对称度 g）
float henyeyGreensteinPhaseG(float mu, float g) {
    float d = 1.0 + g * g - 2.0 * g * mu;
    return 1.0 / (4.0 * PI) * (1.0 - g * g) / (d * sqrt(d));
}

// LUT 端 Mie 主叶相函数
float henyeyGreensteinPhase(float mu) {
    return henyeyGreensteinPhaseG(mu, MIE_PHASE_G1);
}

// Draine 相函数（强后向瓣修正）
float drainePhase(float mu) {
    float d = 1.0 + MIE_PHASE_G2 * MIE_PHASE_G2 - 2.0 * MIE_PHASE_G2 * mu;
    return (1.0 - MIE_PHASE_G2 * MIE_PHASE_G2) * (1.0 + MIE_PHASE_A * mu * mu)
         / (4.0 * (1.0 + (MIE_PHASE_A * (1.0 + 2.0 * MIE_PHASE_G2 * MIE_PHASE_G2)) / 3.0) * PI * d * sqrt(d));
}

// Mie 混合相函数（HG 与 Draine 加权）
float miePhase(float mu) {
    return mix(henyeyGreensteinPhase(mu),
               drainePhase(mu),
               MIE_PHASE_W);
}

// 视线与行星球面相交距离（未命中返回 SKY_NO_HIT）；用 (r-R)(r+R) 防地表附近有效位消减
float planetHitDistance(float r, float z) {
    float altitudeTerm = (r - EARTH_RADIUS) * (r + EARTH_RADIUS);
    float d = r * r * z * z - altitudeTerm;
    if (d < 0.0)
        return SKY_NO_HIT;

    float root = sqrt(d);
    float t1 =  root - r * z;
    float t2 = -root - r * z;
    t1 = t1 < 0.0 ? SKY_NO_HIT : t1;
    t2 = t2 < 0.0 ? SKY_NO_HIT : t2;
    return min(t1, t2);
}

// 将低于观察者地平线的方向钳制到地表切线仰角（保留方位）；被钳射线应按未命中大气顶处理
vec3 clampDirectionToHorizon(float observerRadius, vec3 dirWorld, out bool clamped) {
    float horizonCos = observerRadius > EARTH_RADIUS
        ? -sqrt(max((observerRadius - EARTH_RADIUS) * (observerRadius + EARTH_RADIUS), 0.0)) / observerRadius
        : 0.0;

    clamped = dirWorld.y < horizonCos;
    if (!clamped)
        return dirWorld;

    vec2 horizontal = dirWorld.xz;
    float hLen = length(horizontal);
    horizontal = hLen < 1e-4 ? vec2(1.0, 0.0) : horizontal / hLen;
    float horizonSin = sqrt(max(1.0 - horizonCos * horizonCos, 0.0));
    return vec3(horizontal.x * horizonSin, horizonCos, horizontal.y * horizonSin);
}

// 起点沿给定方向到大气顶的 RGB 消光光学深度
vec3 opticalDepthToSpace(float r, float z) {
    return RAYLEIGH_SCATTERING_COEFFICIENTS  * airMass(r, z, SKY_NO_HIT, RAYLEIGH_SCALE_HEIGHT)
         + MIE_EXTINCTION_COEFFICIENTS       * airMass(r, z, SKY_NO_HIT, MIE_SCALE_HEIGHT)
         + OZONE_EXTINCTION_COEFFICIENTS     * ozoneAirMass(r, z, SKY_NO_HIT);
}

// 各向同性辐射场沿视线路径的散射截获比：散射反照率 * (1 - exp(-tauV))
vec3 ambientCapture(vec3 rayleighView, vec3 mieView, vec3 tauV) {
    vec3 scatterAlbedo = (rayleighView + mieView) / max(tauV, vec3(1e-8));
    return scatterAlbedo * (vec3(1.0) - exp(-tauV));
}

// 高空瑞利海拔修正随光源沉入地平线平滑退出：
// 光源为负仰角时 r + hEff 的切线高度与 0.5 * R * zS^2 竞争，若保留按 z 缩放的 hEff，
// 会使低仰角先落入地影而天顶仍处日照区，在头顶形成随太阳下沉不断缩小的假光圈
float rayleighAltCorrectionScale(float zS) {
    return smoothstep(-0.025, 0.0, zS);
}

// 单次散射天光（线性 HDR，未乘 SKY_BRIGHTNESS），同时输出散射截获比与路径透射率
// direction 用于散射路径几何，phaseDirection 用于相函数夹角（支持地平线钳制与相位分离）
vec3 atmosphericRadianceSingle(vec3 origin, vec3 direction, vec3 phaseDirection, vec3 lightDirection,
                               vec3 lightOpticalDepth, float t, vec3 irradiance,
                               out vec3 viewCapture, out vec3 viewTransmittance) {
    vec3  zenith = normalize(origin);
    float r   = length(origin);
    float z   = dot(direction, zenith);
    float zS  = dot(lightDirection, zenith);
    float mu  = dot(lightDirection, phaseDirection);
    float muRay = dot(lightDirection, direction);

    vec3 rayleighView = RAYLEIGH_SCATTERING_COEFFICIENTS  * airMass(r, z, t, RAYLEIGH_SCALE_HEIGHT);
    vec3 mieView      = MIE_SCATTERING_COEFFICIENTS       * airMass(r, z, t, MIE_SCALE_HEIGHT);
    vec3 ozoneView    = OZONE_EXTINCTION_COEFFICIENTS     * ozoneAirMass(r, z, t);
    vec3 tauV = rayleighView + mieView * 1.11 + ozoneView;

    // 瑞利高空有效散射高度修正（有限路径受 0.5*t*z 约束以保无穷档渐近一致；负日角平滑退出防天顶假光圈）
    vec3 tauS = lightOpticalDepth;
    vec3 tauSRay = tauS;
    float rayAltScale = rayleighAltCorrectionScale(zS);
    if (z > 0.0 && rayAltScale > 0.0) {
        float hEff = SKY_RAYLEIGH_ALT_CORRECTION * z * rayAltScale;
        if (t < 1e29) hEff = min(hEff, 0.5 * t * z);
        tauSRay = opticalDepthToSpace(r + hEff, zS);
    }

    // 有限路径终点消光；rP 钳至地表防下视等效放大路径钻地
    vec3 tauSp = vec3(0.0);
    if (t < 1e29) {
        float rP  = sqrt(t * t + 2.0 * z * r * t + r * r);
        rP = max(rP, EARTH_RADIUS);
        float zSp = (zS * r + muRay * t) / rP;
        tauSp = opticalDepthToSpace(rP, zSp);
    }

    vec3 endTau = tauSp + tauV;
    vec3 scatterRay;
    scatterRay.r = energyIntegralRatio(tauSRay.r, endTau.r);
    scatterRay.g = energyIntegralRatio(tauSRay.g, endTau.g);
    scatterRay.b = energyIntegralRatio(tauSRay.b, endTau.b);
    vec3 scatterMie;
    scatterMie.r = energyIntegralRatio(tauS.r, endTau.r);
    scatterMie.g = energyIntegralRatio(tauS.g, endTau.g);
    scatterMie.b = energyIntegralRatio(tauS.b, endTau.b);

    viewCapture = ambientCapture(rayleighView, mieView, tauV);
    viewTransmittance = exp(-tauV);
    return irradiance * (rayleighView * rayleighPhase(mu) * scatterRay
                       + mieView * miePhase(mu) * scatterMie);
}

// 多次散射各向同性环境场：按天顶环外提光学质量并利用日-天顶平面对称性在 [0, pi] 求积
vec3 skyAmbientField(float observerRadius, vec3 lightWorld,
                     vec3 lightOpticalDepth, vec3 irradiance) {
    float zS = clamp(lightWorld.y, -1.0, 1.0);
    float sinZSSq = max(1.0 - zS * zS, 0.0);
    float sinZS = sqrt(sinZSSq);
    float horizonCos = observerRadius > EARTH_RADIUS
        ? -sqrt(max((observerRadius - EARTH_RADIUS) * (observerRadius + EARTH_RADIUS), 0.0)) / observerRadius
        : 0.0;
    float skySpan = 1.0 - horizonCos;
    float gndSpan = horizonCos + 1.0;

    vec3 fieldSum   = vec3(0.0);
    vec3 captureSum = vec3(0.0);

    // 天空半球：z = horizonCos + skySpan * u^2 向地平线加密，每环仅算一次 airMass / 透射率
    float invSkyBands = 1.0 / float(SKY_MS_SKY_BANDS);
    float invMieAzim  = 1.0 / float(SKY_MS_MIE_AZIMUTHS);
    float rayAltScale = rayleighAltCorrectionScale(zS);
    for (int band = 0; band < SKY_MS_SKY_BANDS; band++) {
        float u = (float(band) + 0.5) * invSkyBands;
        float z = horizonCos + skySpan * (u * u);
        float wSky = 0.5 * skySpan * (2.0 * u * invSkyBands);
        float sinZSq = max(1.0 - z * z, 0.0);
        float sinZ = sqrt(sinZSq);

        vec3 rayleighView = RAYLEIGH_SCATTERING_COEFFICIENTS * airMass(observerRadius, z, SKY_NO_HIT, RAYLEIGH_SCALE_HEIGHT);
        vec3 mieView      = MIE_SCATTERING_COEFFICIENTS      * airMass(observerRadius, z, SKY_NO_HIT, MIE_SCALE_HEIGHT);
        vec3 ozoneView    = OZONE_EXTINCTION_COEFFICIENTS    * ozoneAirMass(observerRadius, z, SKY_NO_HIT);
        vec3 tauV = rayleighView + mieView * 1.11 + ozoneView;

        vec3 tauSRay = (z > 0.0 && rayAltScale > 0.0)
            ? opticalDepthToSpace(observerRadius + SKY_RAYLEIGH_ALT_CORRECTION * z * rayAltScale, zS)
            : lightOpticalDepth;
        vec3 scatterRay = vec3(
            energyIntegralRatio(tauSRay.r, tauV.r),
            energyIntegralRatio(tauSRay.g, tauV.g),
            energyIntegralRatio(tauSRay.b, tauV.b)
        );
        vec3 scatterMie = vec3(
            energyIntegralRatio(lightOpticalDepth.r, tauV.r),
            energyIntegralRatio(lightOpticalDepth.g, tauV.g),
            energyIntegralRatio(lightOpticalDepth.b, tauV.b)
        );

        // Rayleigh 相函数沿完整方位环的闭式均值；Mie 相函数按对称半环求均值
        float avgRayPhase = (3.0 / (16.0 * PI)) * (1.0 + z * z * zS * zS + 0.5 * sinZSq * sinZSSq);
        float avgMiePhase = 0.0;
        for (int j = 0; j < SKY_MS_MIE_AZIMUTHS; j++) {
            float cosPhi = cos((float(j) + 0.5) * (PI * invMieAzim));
            avgMiePhase += miePhase(z * zS + sinZ * sinZS * cosPhi);
        }
        avgMiePhase *= invMieAzim;

        vec3 bandRadiance = irradiance * (rayleighView * (avgRayPhase * scatterRay)
                                        + mieView * (avgMiePhase * scatterMie));
        fieldSum   += bandRadiance * wSky;
        captureSum += ambientCapture(rayleighView, mieView, tauV) * wSky;
    }

    // 地面半球：外提视线路径 airMass 与透射率，仅对地表落点太阳消光与漫反射反弹按半环采样
    float wGnd = 0.5 * gndSpan / float(SKY_MS_GND_BANDS);
    float invGndAzim = 1.0 / float(SKY_MS_GND_AZIMUTHS);
    for (int band = 0; band < SKY_MS_GND_BANDS; band++) {
        float z = -1.0 + (float(band) + 0.5) * (gndSpan / float(SKY_MS_GND_BANDS));
        float sinZ = sqrt(max(1.0 - z * z, 0.0));
        float t = planetHitDistance(observerRadius, z);

        vec3 rayleighView = RAYLEIGH_SCATTERING_COEFFICIENTS * airMass(observerRadius, z, t, RAYLEIGH_SCALE_HEIGHT);
        vec3 mieView      = MIE_SCATTERING_COEFFICIENTS      * airMass(observerRadius, z, t, MIE_SCALE_HEIGHT);
        vec3 ozoneView    = OZONE_EXTINCTION_COEFFICIENTS    * ozoneAirMass(observerRadius, z, t);
        vec3 tauV = rayleighView + mieView * 1.11 + ozoneView;
        vec3 viewTrans = exp(-tauV);

        captureSum += ambientCapture(rayleighView, mieView, tauV) * wGnd;

        vec3 gndSum = vec3(0.0);
        for (int j = 0; j < SKY_MS_GND_AZIMUTHS; j++) {
            float cosPhi = cos((float(j) + 0.5) * (PI * invGndAzim));
            float mu = z * zS + sinZ * sinZS * cosPhi;
            float zSp = (zS * observerRadius + mu * t) / EARTH_RADIUS;
            vec3 tauSp = opticalDepthToSpace(EARTH_RADIUS, zSp);
            vec3 endTau = tauSp + tauV;
            vec3 scatter = vec3(
                energyIntegralRatio(lightOpticalDepth.r, endTau.r),
                energyIntegralRatio(lightOpticalDepth.g, endTau.g),
                energyIntegralRatio(lightOpticalDepth.b, endTau.b)
            );
            gndSum += irradiance * (rayleighView * rayleighPhase(mu) + mieView * miePhase(mu)) * scatter;
            if (zSp > 0.0) {
                vec3 groundSun = irradiance * exp(-tauSp);
                gndSum += (SKY_GROUND_ALBEDO / PI) * groundSun * zSp * viewTrans;
            }
        }
        fieldSum += gndSum * (wGnd * invGndAzim);
    }

    vec3 rho = clamp(captureSum, vec3(0.0), vec3(SKY_MS_CAPTURE_MAX));
    return fieldSum / (vec3(1.0) - rho);
}

// 晨昏晴空对称相位：将 sunAngle 沿正午 (0.25) / 午夜 (0.75) 折叠为相对地平线的有符号相位
// [-0.25, 0.25]，使日出 (0) 与日落 (0.5) 严格镜像对称（正值在地上、负值在地下）
float dawnPhase() {
    return 0.25 - abs(fract(sunAngle + 0.25) - 0.5);
}

// 晨昏相位窗口权重（不含雨天衰减，供日盘低仰角压暗避免晴转雨期间反冲暴亮）
float dawnWeight() {
    float phase = dawnPhase();
    return smoothstep(-0.014, 0.0, phase) * (1.0 - smoothstep(0.018, 0.050, phase))
         * SKY_DAWN_STRENGTH;
}

float clearDawnWeight() {
    return dawnWeight() * (1.0 - rainStrength);
}

// 晴晨低日角衰减权重（天空霞光与水面晨光波纹共用）
float dawnLowSunWeight(float sunY) {
    return 1.0 - smoothstep(SKY_DAWN_LOW_SUN_START, SKY_DAWN_LOW_SUN_END, sunY);
}

// 晴晨霞扇太阳高度窗权重（天空 LUT 霞扇与边界雾方位绕行共用）
float dawnFanSunFade(float sunY) {
    return smoothstep(SKY_DAWN_FAN_SUN_MIN, SKY_DAWN_FAN_SUN_RISE, sunY)
         * (1.0 - smoothstep(SKY_DAWN_FAN_SUN_FADE0, SKY_DAWN_FAN_SUN_FADE1, sunY));
}

// 雨天大气色度调制（保亮度向 SKY_RAIN_TINT 去饱和，供天空、散射雾、地表与云直射光共用）
vec3 applyAtmosphereRainTint(vec3 color, float rain) {
    if (rain <= 0.0)
        return color;
    float lum = dot(color, vec3(0.2126, 0.7152, 0.0722));
    return mix(color, SKY_RAIN_TINT * lum, SKY_RAIN_DESAT * rain);
}

// 雨天天空去饱和与压暗（线性算子，保证 sky-view LUT 与 aerial 无穷档一致）
vec3 applySkyRainModulation(vec3 radiance, float rain) {
    if (rain <= 0.0)
        return radiance;
    return applyAtmosphereRainTint(radiance, rain) * (1.0 - (1.0 - SKY_RAIN_DARKEN) * rain);
}

// 夜空大气气辉强度因子（白天早退，雨天平滑衰减；天空、空气透视、边界雾与水面反射共用）
float skyAirglowScale(float sunY) {
    if (sunY >= SKY_AIRGLOW_SUN_MAX)
        return 0.0;
    float nightFade = 1.0 - smoothstep(SKY_AIRGLOW_SUN_MIN, SKY_AIRGLOW_SUN_MAX, sunY);
    return nightFade * (1.0 - SKY_AIRGLOW_RAIN_FADE * rainStrength);
}

// 按仰角与已求强度因子求夜空大气气辉（供 skyAirglow 与 getSkyAndHorizonWorld 共用）
vec3 skyAirglowFromScale(float elevY, float scale) {
    if (scale <= 0.0)
        return vec3(0.0);
    float elev = clamp(elevY, 0.0, 1.0);
    return mix(SKY_AIRGLOW_HORIZON, SKY_AIRGLOW_ZENITH, sqrt(elev)) * scale;
}

// 按仰角与太阳高度求夜空大气气辉（防止无月黑夜天空、雾效与倒影坠入纯黑）
vec3 skyAirglow(float elevY, float sunY) {
    return skyAirglowFromScale(elevY, skyAirglowScale(sunY));
}

// 晴晨低仰角地表直射透射率校色：保留暖日光感，避免把日盘红偏直接带到地表
vec3 surfaceDawnTransmission(vec3 transmission, float dawn) {
    float energy = dot(transmission, vec3(0.2126, 0.7152, 0.0722));
    vec3 sunlight = energy * vec3(1.88, 0.76, 0.15);
    return mix(transmission, sunlight * 0.45, dawn * 0.86);
}

// 统一地表/水体/实体直射光大气透射率：白天走物理消光、晴晨平滑衔接暖金校色、
// 夜间保留冷银月光色度（避免低月角瑞利红偏与冷蓝夜空冲突）、雨天同步向 SKY_RAIN_TINT 去饱和
vec3 surfaceDirectTransmittance(float observerRadius, vec3 lightDirWorld, vec3 sunDirWorld) {
    vec3 tau = opticalDepthToSpace(observerRadius, lightDirWorld.y) * DIRECT_TRANSMITTANCE_TAU_SCALE;
    vec3 trans = exp(-tau);
    if (sunDirWorld.y > 0.0) {
        float dawn = clearDawnWeight() * smoothstep(0.0, 0.015, sunDirWorld.y);
        trans = surfaceDawnTransmission(trans, dawn);
    } else {
        // 夜间月光保留高度消光衰减，但以绿通道中性消光为主以维持 MOON_IRRADIANCE 的冷银蓝基调
        trans = mix(vec3(exp(-tau.g)), trans, 0.15);
    }
    return applyAtmosphereRainTint(trans, rainStrength);
}

#ifdef CLOUDS_2D
// 统一云层海拔直射光大气透射率（主天空云与云天空盒共用，夜间与雨天色度同地表与大气一致）
vec3 cloudDirectTransmittance(vec3 lightDirWorld, vec3 sunDirWorld) {
    vec3 tau = opticalDepthToSpace(EARTH_RADIUS + CLOUDS_2D_HEIGHT, lightDirWorld.y);
    vec3 trans = exp(-tau);
    if (sunDirWorld.y <= 0.0) {
        trans = mix(vec3(exp(-tau.g)), trans, 0.15);
    }
    return applyAtmosphereRainTint(trans, rainStrength);
}
#endif

// 解析日盘/日晕反射用纯物理太阳透射率（rgb=日盘透射率, a=Mie 散射系数×空气质量）
vec4 celestialSunTransmittance(float observerRadius, vec3 sunDirWorld) {
    vec3 tauS = opticalDepthToSpace(observerRadius, sunDirWorld.y);
    float mieAm = MIE_SCATTERING_COEFFICIENTS.r
                * airMass(observerRadius, max(sunDirWorld.y, 0.0), SKY_NO_HIT, MIE_SCALE_HEIGHT);
    return vec4(exp(-tauS * DIRECT_TRANSMITTANCE_TAU_SCALE), mieAm);
}

// 解析月盘反射用纯物理月亮透射率
vec3 celestialMoonTransmittance(float observerRadius, vec3 moonDirWorld) {
    return exp(-opticalDepthToSpace(observerRadius, moonDirWorld.y));
}

// 晴晨竖直面侧向补光：借漫射天光柔化暖地平线对立面的着色
vec3 dawnSideLight(vec3 side, vec3 sky, float dawn) {
    float energy = dot(sky, vec3(0.2126, 0.7152, 0.0722));
    vec3 fill = mix(sky, energy * vec3(0.88, 1.01, 1.22), 0.74);
    return mix(side, fill * 1.15, dawn * 0.59);
}

// 天空与双层云共用宽幅向阳权重，侧向仍有余晖，背阳侧保留冷色。
float twilightSunward(float mu) {
    return smoothstep(-0.48, 0.98, mu);
}

// 以平方弦距度量距太阳竖直平面的横向张角：随仰角展开并在转入日间前消退
vec3 dawnFan(vec3 sky, float air, float y, float sunY, float mu) {
    float h = y - sunY;
    float fade = dawnFanSunFade(sunY);
    if (fade <= 0.0 || h <= SKY_DAWN_FAN_H_MIN || h >= SKY_DAWN_FAN_H_FADE1) return sky;
    float lateral2 = max(2.0 * (1.0 - mu) - h * h, 0.0);
    // 暗红外缘伸入灰雾，橙色扇面向上展开，窄金芯只沿日盘上方透出。
    vec3 width = vec3(SKY_DAWN_FAN_OUTER_W0, 0.033, 0.016)
               + vec3(SKY_DAWN_FAN_OUTER_SLOPE, 1.14, 0.46) * max(h, 0.0);
    vec3 layers = exp2(-SKY_DAWN_FAN_DECAY * lateral2 / (width * width));
    layers *= 1.0 + 0.24 * (1.0 - layers);
    layers *= smoothstep(vec3(SKY_DAWN_FAN_H_MIN, -0.022, -0.008),
                         vec3(SKY_DAWN_FAN_H_RISE, 0.012, 0.017), vec3(h))
            * (1.0 - smoothstep(vec3(SKY_DAWN_FAN_H_FADE0, 0.025, 0.012),
                                vec3(SKY_DAWN_FAN_H_FADE1, 0.20, 0.095), vec3(h)));
    float rise = smoothstep(0.002, 0.092, h);
    // 核心压低浅色雾底的占比，外沿保留横向霞光，金光随高度渐隐。
    vec3 outer = mix(vec3(5.0, 0.24, 0.10), vec3(10.5, 2.0, 0.18), rise);
    vec3 inner = mix(vec3(24.0, 0.36, 0.025), vec3(40.0, 7.5, 0.08), rise);
    vec3 color = mix(sky, air * outer, 0.60 * layers.x);
    color = mix(color, air * inner, 0.86 * layers.y);
    color += air * vec3(12.5, 3.95, 0.18) * layers.z * smoothstep(-0.004, 0.036, h);
    return mix(sky, color, fade);
}

// 晨昏低仰角太阳光的三段色相微调与日出清晓调色（includeDawnFan 仅对天空 LUT 开启，几何雾不带红斑）
vec3 applyTwilightArtGrade(vec3 radiance, float elevY, float mu, float sunY, bool isSolar, vec3 airlight,
                           bool includeDawnFan) {
    if (!isSolar)
        return radiance;
    float twilight = smoothstep(-0.08, 0.01, sunY) * (1.0 - smoothstep(0.06, 0.24, sunY))
                   * SKY_TWILIGHT_ART_STRENGTH;
    float dawn = clearDawnWeight();
    float phase = dawnPhase();
    float morning = smoothstep(-0.014, 0.0, phase)
                  * (1.0 - smoothstep(0.045, 0.085, phase))
                  * (1.0 - rainStrength) * SKY_DAWN_STRENGTH;
    if (twilight <= 0.0 && morning <= 0.0)
        return radiance;
    twilight *= 1.0 - morning;

    float elev = clamp(elevY, 0.0, 1.0);
    float sunSide = clamp(mu * 0.5 + 0.5, 0.0, 1.0);

    // 地平线暖珊瑚、中低空玫瑰过渡带、高空冷蓝三段塑形
    float horBand = 1.0 - smoothstep(0.0, 0.16, elev);
    vec3 horTint = mix(vec3(1.08, 0.88, 1.08), vec3(1.10, 0.90, 0.86), sunSide);
    float roseBand = smoothstep(0.02, 0.14, elev) * (1.0 - smoothstep(0.18, 0.46, elev));
    vec3 roseTint = mix(vec3(1.10, 0.84, 1.18), vec3(1.18, 0.84, 1.04), sunSide);
    float zenBand = smoothstep(0.20, 0.65, elev);
    vec3 zenTint = vec3(0.88, 0.90, 1.12);

    vec3 tint = mix(vec3(1.0), horTint, horBand * twilight)
              * mix(vec3(1.0), roseTint, roseBand * twilight)
              * mix(vec3(1.0), zenTint, zenBand * twilight);

    vec3 graded = radiance * tint;
    float lumBefore = dot(radiance, vec3(0.2126, 0.7152, 0.0722));
    float lumAfter  = dot(graded,   vec3(0.2126, 0.7152, 0.0722));
    float scale = lumBefore / max(lumAfter, 1e-6);
    graded *= mix(1.0, scale, 0.75);

    if (morning <= 0.0) return graded;

    // 天空与有限距离空气透视共用同一角度响应，并保持消光积分（零光程严格归零）
    float separation = max(1.0 - mu, 0.0);
    float forward = 1.0 / (1.0 + 16.0 * separation);
    float east = twilightSunward(mu);
    float lift = smoothstep(0.045, 0.20, sunY);
    float lowSun = dawnLowSunWeight(sunY);
    float air = dot(airlight, vec3(0.2126, 0.7152, 0.0722));

    // 天空至薄雾连续过渡：在切线附近依据路径消光着色，避免放大尖锐前向散射峰
    float clear = smoothstep(-0.055, 0.31, elevY);
    float horizonGlow = smoothstep(-0.15, 0.19, elevY) * (0.68 * east + 0.32 * forward);
    // 低日角：水际偏暖灰，高空云隙透淡金
    float sunrise = lowSun * east;
    vec3 slate = mix(SKY_DAWN_SLATE, vec3(0.80, 0.78, 0.80), sunrise);
    vec3 haze = mix(slate, vec3(1.54, 0.95, 0.52), horizonGlow);
    haze *= air * mix(1.28 + 1.36 * horizonGlow, 0.98, sunrise);
    // 背阳侧灰雾上沿与远云重叠，地平线下沿用同一雾色。
    float bank = (1.0 - smoothstep(-0.012, 0.084, elevY)) * (1.0 - east);
    haze = mix(haze, air * vec3(0.59, 0.72, 0.94), bank);
    float warmth = east * exp2(-2.8 * elev) + 0.28 * forward;
    float pearl = 1.0 - smoothstep(0.14, 0.56, elev);
    vec3 tintSky = mix(vec3(0.58, 0.99, 1.62), vec3(1.66, 0.94, 0.43), min(warmth, 1.0));
    tintSky = mix(tintSky, mix(vec3(0.72, 0.94, 1.29), vec3(1.92, 1.00, 0.51), pearl), sunrise);
    vec3 upper = mix(radiance, lumBefore * tintSky, 0.92) * (0.77 + 0.39 * east + 0.26 * forward);
    vec3 result = mix(haze, upper, clear);
    // 水际留灰，低空橙红横向铺开，向上渐变为柔和的杏粉色。
    float glow = exp2(-5.6 * elev) * smoothstep(-0.035, 0.135, elevY);
    vec3 afterglow = mix(vec3(9.6, 2.10, 0.36), vec3(6.2, 2.68, 1.32),
                         smoothstep(0.075, 0.34, elev));
    result += air * afterglow * glow * (0.93 * east + 0.92 * forward) * lowSun;

    // 低空宽幅琥珀光衔接日盘和远处霞光，背阳侧雾顶保留一层淡玫瑰色。
    float aureole = lowSun * smoothstep(-0.045, 0.047, elevY)
                  * (1.0 - smoothstep(0.065, 0.38, elev)) / (1.0 + 18.0 * separation);
    result *= mix(vec3(1.0), vec3(1.42, 0.80, 0.43), aureole);
    float belt = lowSun * (1.0 - east) * smoothstep(0.0, 0.105, elev)
               * (1.0 - smoothstep(0.105, 0.31, elev));
    result *= mix(vec3(1.0), vec3(1.73, 0.95, 0.87), belt);

    if (includeDawnFan)
        result = dawnFan(result, air, elevY, sunY, mu);
    float gold = morning * lift * forward;
    graded = mix(graded, lumBefore * vec3(1.19, 1.01, 0.70), 0.50 * gold);
    graded = mix(graded, lumBefore * vec3(0.89, 1.00, 1.12) * 0.68, morning * (1.0 - clear));
    return mix(graded, result, dawn);
}

// 昼夜调色在晨昏窗口外渐入，云层与空气透视共用太阳相位。
vec2 skyDayNightWeights() {
    float phase = dawnPhase();
    return vec2(smoothstep(0.021, 0.061, phase), 1.0 - smoothstep(-0.046, -0.014, phase))
         * (1.0 - rainStrength);
}

// 单次 + 多次散射天光（未乘 SKY_BRIGHTNESS），并施加晨昏与昼夜调色
// isSkyView = true 用于 sky-view LUT（含日出霞扇与窄核心辉光），false 用于空气透视 LUT（保留同源色相与宽前向散射，避免低分辨热点与红斑）
vec3 atmosphericRadiance(vec3 origin, vec3 direction, vec3 phaseDirection, vec3 lightDirection,
                         vec3 lightOpticalDepth, float t, vec3 irradiance,
                         vec3 ambientField, bool isSkyView, out vec3 viewTransmittance) {
    vec3 viewCapture;
    vec3 single = atmosphericRadianceSingle(origin, direction, phaseDirection, lightDirection,
                                            lightOpticalDepth, t, irradiance, viewCapture, viewTransmittance);
    // 保能量一阶太阳方向偏置（球面均值为 1），拉开朝阳侧与背阳侧明暗层次
    float mu = dot(lightDirection, phaseDirection);
    float msDirWeight = 1.0 + SKY_MS_DIR_BIAS * mu;
    vec3 radiance = single + viewCapture * ambientField * (SKY_MS_STRENGTH * msDirWeight);
    // 太阳辐照度远大于月亮，用 irradiance.r > 1.0 仅对太阳半区启用晨昏调色
    bool solar = irradiance.r > 1.0;
    vec3 graded = applyTwilightArtGrade(radiance, phaseDirection.y, mu, lightDirection.y, solar,
                                        ambientField * (1.0 - viewTransmittance), isSkyView);
    vec2 weights = skyDayNightWeights();
    float amount = solar ? weights.x : weights.y;
    if (amount <= 0.0) return graded;
    float altitude = smoothstep(0.015, 0.72, phaseDirection.y);
    float angleDist = max(1.0 - mu, 0.0);
    float halo = 1.0 / (1.0 + 92.0 * angleDist);
    float spread = 1.0 / (1.0 + 12.0 * angleDist);
    vec3 tint = solar ? mix(vec3(0.96, 1.05, 1.10), vec3(0.87, 1.12, 1.09), altitude)
                      : mix(vec3(0.65, 0.81, 1.01), vec3(0.48, 0.61, 0.85), altitude);
    // 以实际散射亮度驱动柔光，近处零光程不叠加常量雾；极窄核心辉光仅对天空 LUT 开启，防低分辨空气透视出现热点锯齿
    float lum = dot(graded, vec3(0.2126, 0.7152, 0.0722));
    float core = isSkyView ? (1.0 / (1.0 + 780.0 * angleDist)) : 0.0;
    vec3 glow = solar ? vec3(1.12, 1.02, 0.90) * (1.75 * core + 0.74 * halo + 0.15 * spread)
                      : vec3(0.82, 1.02, 1.27) * (4.20 * core + 1.48 * halo + 0.19 * spread);
    return mix(graded, graded * tint + lum * glow, amount);
}

// 起点沿给定方向到大气顶的直射透过率
vec3 solarTransmittance(vec3 origin, vec3 direction) {
    vec3  zenith = normalize(origin);
    float r = length(origin);
    float z = dot(zenith, direction);

    return exp(-opticalDepthToSpace(r, z));
}

#endif
