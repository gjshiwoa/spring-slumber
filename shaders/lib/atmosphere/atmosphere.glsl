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

    // 瑞利高空有效散射高度修正（有限路径受 0.5*t*z 约束以保无穷档渐近一致）
    vec3 tauS = lightOpticalDepth;
    vec3 tauSRay = tauS;
    if (z > 0.0) {
        float hEff = SKY_RAYLEIGH_ALT_CORRECTION * z;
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

        vec3 tauSRay = z > 0.0
            ? opticalDepthToSpace(observerRadius + SKY_RAYLEIGH_ALT_CORRECTION * z, zS)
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

// 晴晨低仰角地表直射透射率校色：保留暖日光感，避免把日盘红偏直接带到地表
vec3 surfaceDawnTransmission(vec3 transmission, float dawn) {
    float energy = dot(transmission, vec3(0.2126, 0.7152, 0.0722));
    vec3 sunlight = energy * vec3(1.88, 0.76, 0.15);
    return mix(transmission, sunlight * 0.45, dawn * 0.86);
}

// 晴晨竖直面侧向补光：借漫射天光柔化暖地平线对立面的着色
vec3 dawnSideLight(vec3 side, vec3 sky, float dawn) {
    float energy = dot(sky, vec3(0.2126, 0.7152, 0.0722));
    vec3 fill = mix(sky, energy * vec3(0.88, 1.01, 1.22), 0.74);
    return mix(side, fill * 1.15, dawn * 0.59);
}

// 以平方弦距度量距太阳竖直平面的横向张角：随仰角展开并在转入日间前消退
vec3 dawnFan(vec3 sky, float air, float y, float sunY, float mu) {
    float h = y - sunY;
    float fade = smoothstep(-0.032, 0.002, sunY)
               * (1.0 - smoothstep(0.025, 0.105, sunY));
    if (fade <= 0.0 || h <= -0.042 || h >= 0.24) return sky;
    float lateral2 = max(2.0 * (1.0 - mu) - h * h, 0.0);
    // 暗红外缘伸入灰雾，橙色扇面向上展开，窄金芯只沿日盘上方透出。
    vec3 width = vec3(0.052, 0.023, 0.013) + vec3(1.65, 1.38, 0.42) * max(h, 0.0);
    vec3 layers = exp2(-1.25 * lateral2 / (width * width));
    layers *= 2.0 - layers;
    layers *= smoothstep(vec3(-0.042, -0.022, -0.008), vec3(-0.005, 0.012, 0.017), vec3(h))
            * (1.0 - smoothstep(vec3(0.025, 0.025, 0.012), vec3(0.24, 0.20, 0.095), vec3(h)));
    float rise = smoothstep(0.002, 0.092, h);
    vec3 outer = mix(vec3(4.8, 0.22, 0.10), vec3(12.0, 2.3, 0.14), rise);
    vec3 inner = mix(vec3(24.0, 0.48, 0.012), vec3(46.0, 8.4, 0.032), rise);
    vec3 color = mix(sky, air * outer, 0.86 * layers.x);
    color = mix(color, air * inner, layers.y);
    return mix(sky, color + air * vec3(14.0, 4.2, 0.18) * layers.z, fade);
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
    float east = smoothstep(0.32, 1.0, mu);
    float lift = smoothstep(0.045, 0.20, sunY);
    float lowSun = 1.0 - smoothstep(0.03, 0.12, sunY);
    float air = dot(airlight, vec3(0.2126, 0.7152, 0.0722));

    // 天空至薄雾连续过渡：在切线附近依据路径消光着色，避免放大尖锐前向散射峰
    float clear = smoothstep(-0.055, 0.31, elevY);
    float horizonGlow = smoothstep(-0.15, 0.19, elevY) * (0.30 * east + 0.70 * forward);
    // 低日角：水际偏暖灰，高空云隙透淡金
    float sunrise = lowSun * east;
    vec3 slate = mix(SKY_DAWN_SLATE, vec3(0.80, 0.78, 0.80), sunrise);
    vec3 haze = mix(slate, vec3(1.54, 0.95, 0.52), horizonGlow);
    haze *= air * mix(1.28 + 1.36 * horizonGlow, 0.98, sunrise);
    // 背阳侧灰雾上沿与远云重叠，地平线下沿用同一雾色。
    float bank = (1.0 - smoothstep(-0.012, 0.084, elevY)) * (1.0 - east);
    haze = mix(haze, air * vec3(0.59, 0.72, 0.94), bank);
    float warmth = east * exp2(-2.8 * elev) + 0.28 * forward;
    float pearl = 1.0 - smoothstep(0.29, 0.51, elev);
    vec3 tintSky = mix(vec3(0.58, 0.99, 1.62), vec3(1.66, 0.94, 0.43), min(warmth, 1.0));
    tintSky = mix(tintSky, mix(vec3(0.75, 1.06, 1.28), vec3(1.95, 1.36, 0.72), pearl), sunrise);
    vec3 upper = mix(radiance, lumBefore * tintSky, 0.92) * (0.77 + 0.37 * east + 0.44 * forward);
    vec3 result = mix(haze, upper, clear);
    float glow = exp2(-5.0 * elev) * smoothstep(-0.04, 0.16, elevY);
    result += air * vec3(8.4, 2.34, 0.18) * glow * (0.65 * east + 1.54 * forward) * lowSun;

    if (includeDawnFan)
        result = dawnFan(result, air, elevY, sunY, mu);
    float gold = morning * lift * forward;
    graded = mix(graded, lumBefore * vec3(1.19, 1.01, 0.70), 0.50 * gold);
    graded = mix(graded, lumBefore * vec3(0.89, 1.00, 1.12) * 0.68, morning * (1.0 - clear));
    return mix(graded, result, dawn);
}

// 单次 + 多次散射天光（未乘 SKY_BRIGHTNESS），并施加晨昏调色
vec3 atmosphericRadiance(vec3 origin, vec3 direction, vec3 phaseDirection, vec3 lightDirection,
                         vec3 lightOpticalDepth, float t, vec3 irradiance,
                         vec3 ambientField, bool includeDawnFan, out vec3 viewTransmittance) {
    vec3 viewCapture;
    vec3 single = atmosphericRadianceSingle(origin, direction, phaseDirection, lightDirection,
                                            lightOpticalDepth, t, irradiance, viewCapture, viewTransmittance);
    // 保能量一阶太阳方向偏置（球面均值为 1），拉开朝阳侧与背阳侧明暗层次
    float mu = dot(lightDirection, phaseDirection);
    float msDirWeight = 1.0 + SKY_MS_DIR_BIAS * mu;
    vec3 radiance = single + viewCapture * ambientField * (SKY_MS_STRENGTH * msDirWeight);
    // 太阳辐照度远大于月亮，用 irradiance.r > 1.0 仅对太阳半区启用晨昏调色
    return applyTwilightArtGrade(radiance, phaseDirection.y, mu, lightDirection.y, irradiance.r > 1.0,
                                 ambientField * (1.0 - viewTransmittance), includeDawnFan);
}

// 雨天天空去饱和与压暗（线性算子，保证 sky-view LUT 与 aerial 无穷档一致）
vec3 applySkyRainModulation(vec3 radiance, float rain) {
    if (rain <= 0.0)
        return radiance;
    float lum = dot(radiance, vec3(0.2126, 0.7152, 0.0722));
    vec3 rainy = SKY_RAIN_TINT * lum;
    vec3 desat = mix(radiance, rainy, SKY_RAIN_DESAT * rain);
    return desat * (1.0 - (1.0 - SKY_RAIN_DARKEN) * rain);
}

// 起点沿给定方向到大气顶的直射透过率
vec3 solarTransmittance(vec3 origin, vec3 direction) {
    vec3  zenith = normalize(origin);
    float r = length(origin);
    float z = dot(zenith, direction);

    return exp(-opticalDepthToSpace(r, z));
}

#endif
