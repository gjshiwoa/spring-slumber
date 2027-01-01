// 延迟表面光照（线性空间）：辐照度汇总（直射 + L1 球谐天光 + RSM GI + GTAO 多反弹 + 方块光）乘 Lambert BRDF，另加直射 GGX 高光
// 消费调用方声明的帧数据 varying（vLightDirection / vDirectIrradiance / vSunDirection / vSkyAmbientSh* / vSunAmbientBounce / vRsmSunFactor）
// 依赖：uniforms.glsl、constants.glsl、utils/color.glsl、utils/space.glsl、utils/noise.glsl、lighting/shadow.glsl、lighting/ambient.glsl、lighting/rsm_gtao.glsl（仅片段阶段）
#ifndef LIB_LIGHTING_GLSL
#define LIB_LIGHTING_GLSL

#ifdef STAGE_FRAGMENT

// 表面光照主入口（normalView 须为单位向量，lm 为 remapLightmap 后值；giAo 为已解码的 colortex0，isHand 跳过 GI/AO）
// sssStrength 控制植被 wrap 漫反射与阴影软化，parallaxShadow 为地形视差自阴影可见性，specularMap 为 labPBR 高光贴图（r=光滑度, g=金属度）
vec3 shadeSurface(vec3 albedo, vec3 normalView, vec2 lm, vec3 viewPos, float distWorld,
                  vec3 directTransmittance, float sssStrength, float parallaxShadow,
                  vec4 specularMap, vec4 giAo, bool isHand) {
    vec3 normalWorld = viewToWorldDirection(normalView);
    vec2 lmPow4 = lm * lm;
    lmPow4 *= lmPow4;

#ifndef DIM_NO_DIRECT_LIGHT
    vec3 lightDirWorld = vLightDirection;
    vec3 directFull = vDirectIrradiance * directTransmittance;

    // 植被 SSS：大幅弱化 cos(N, L) 让明暗以软阴影主导，同时用向光->背光平滑斜率保留自然背光感
    float ndl = dot(normalWorld, lightDirWorld);
    float ndlPos = max(ndl, 0.0);
    float ndlWrapped = ndlPos;
    if (sssStrength > 0.0) {
        float invS = 1.0 - sssStrength;
        float softBlend = (1.0 - invS * invS) * SSS_FLAT_BLEND_MAX
                        * (isEyeInWater == 1 ? SSS_UNDERWATER_SCALE : 1.0);
        float softNdl = mix(SSS_BACK_NDL, 1.0, ndl * 0.5 + 0.5);
        ndlWrapped = mix(ndlPos, softNdl, softBlend);
    }

    // 直射天光门（水下浅中水保通透、深水随天光平滑衰减，陆地保留洞穴低天光反漏光门控）
    float skyGate = directSkylightGate(lm.y);

    // 仅直射有贡献时重建世界位置、求时域抖动、采样阴影并计算高光（背光面与洞穴免算 temporalBayer64）
    vec3 directTerm = vec3(0.0);
    vec3 directSpecular = vec3(0.0);
    if (skyGate > DIRECT_SKYLIGHT_GATE_EPS && ndlWrapped > 0.0) {
#ifndef DIM_NO_SHADOW
        float dither = temporalBayer64(gl_FragCoord.xy);
        vec3 shadowVis = vec3(1.0);
        float effShadowDist = effectiveShadowDistance();
        if (distWorld <= effShadowDist) {
            vec3 relativeWorldPos = viewToRelativeWorld(viewPos);
            float waterSkyAtten = isEyeInWater == 1 ? 1.0 : underwaterDirectSkyAtten(lm.y);
            shadowVis = sampleShadowVisibility(relativeWorldPos, normalWorld, lightDirWorld,
                                               ndl, distWorld, sssStrength, dither, waterSkyAtten);
        }

#ifdef SHADOW_SCREEN_SPACE
        // 近景植被仅用阴影贴图，接管区渐入屏幕空间阴影，远景共用追踪起点。
        float ssWeight = sssStrength > 0.0
            ? remapSaturate(distWorld, SHADOW_SS_NEAR_BOUNDARY * effShadowDist,
                            SHADOW_SS_HANDOVER * effShadowDist, 0.0, 1.0)
            : 1.0;
        if (ssWeight > 0.0 && max(max(shadowVis.x, shadowVis.y), shadowVis.z) > SHADOW_SS_GATE) {
            float ssVis = screenSpaceShadowVisibility(viewPos, normalView, distWorld, ndl,
                                                      vLightDirView, vJitter, fract(dither + 0.5));
            shadowVis = min(shadowVis, vec3(mix(1.0, ssVis, ssWeight * SHADOW_SS_STRENGTH)));
        }
#endif
#else
        vec3 shadowVis = vec3(1.0);
#endif
#ifdef PARALLAX_SHADOW_ACTIVE
        shadowVis = min(shadowVis, vec3(parallaxShadow));
#endif

        vec3 directLight = directFull * skyGate;
        directTerm = directLight * (ndlWrapped * shadowVis);

#ifdef DIRECT_SPECULAR
        // 直射 GGX 高光：全影像素直接跳过，并复用 distWorld 避免二次 normalize(viewPos)
        if (ndl > 0.0 && max(max(shadowVis.r, shadowVis.g), shadowVis.b) > 1e-4) {
            vec3 viewDirWorld = viewToWorldDirection(viewPos * (-1.0 / max(distWorld, 1e-5)));
            float ndv = dot(normalWorld, viewDirWorld);
            if (ndv > 0.0) {
                vec3 halfDir = normalize(viewDirWorld + lightDirWorld);
                float vdh = clamp(dot(viewDirWorld, halfDir), 0.0, 1.0);
                float grazing = 1.0 - vdh;
                grazing *= grazing;
                grazing *= grazing;
                grazing *= 1.0 - vdh;

#ifdef PBR_MATERIALS
                float specAlpha = clamp((1.0 - specularMap.r) * (1.0 - specularMap.r), SPECULAR_ALPHA_MIN, 1.0);
                vec3 f0 = mix(vec3(0.04), albedo, clamp(specularMap.g, 0.0, 1.0));

                float ndh = clamp(dot(normalWorld, halfDir), 0.0, 1.0);
                vec3 nCrossH = cross(normalWorld, halfDir);
                float alpha2 = specAlpha * specAlpha;
                float dDenom = dot(nCrossH, nCrossH) + alpha2 * ndh * ndh;
                float dGgx = alpha2 / (PI * dDenom * dDenom);

                float viewMask = ndl * sqrt(ndv * ndv * (1.0 - alpha2) + alpha2);
                float lightMask = ndv * sqrt(ndl * ndl * (1.0 - alpha2) + alpha2);
                float visibility = 0.5 / max(viewMask + lightMask, 1e-10);
                vec3 fresnel = f0 + (vec3(1.0) - f0) * grazing;

                directSpecular = directLight * (ndl * shadowVis)
                               * fresnel * (dGgx * visibility) * DIRECT_SPECULAR_STRENGTH;
#else
                // 非 PBR 档等价解析化简（specAlpha = 1, alpha2 = 1, f0 = 0.04 -> dGgx = 1/PI, V = 0.5/(ndl+ndv)）
                float fresnel = 0.04 + 0.96 * grazing;
                float specScale = fresnel * (0.5 / PI) / max(ndl + ndv, 1e-10) * DIRECT_SPECULAR_STRENGTH;
                directSpecular = directLight * (ndl * shadowVis * specScale);
#endif
            }
        }
#endif
    }
#else
    vec3 directFull = vec3(0.0);
    vec3 directTerm = vec3(0.0);
    vec3 directSpecular = vec3(0.0);
#endif

    // 世界坐标 L1 球谐天光（C^∞ 平滑，自动映射云层与天空四向不对称明暗）
    vec3 shSky = evalSkyAmbientSH(vSkyAmbientSh0, vSkyAmbientShX, vSkyAmbientShY, vSkyAmbientShZ, normalWorld);

#ifdef RSM_ACTIVE
    float downScale = 0.6 + 0.4 * clamp(normalWorld.y + 1.0, 0.0, 1.0);
    // 仅在 RSM 实际生效覆盖区（非手部/非水下/阴影距离内/晴日直射）按法向朝上度分级压低天光基底：
    // 朝天面保留较多蓝天冷光并柔和 0.8D~1.0D 过渡，朝下面压低假地面蓝反由真实彩色 RSM 反弹主导
    float rsmCoverage = 0.0;
    if (!isHand && isEyeInWater == 0 && vRsmSunFactor > 0.0) {
        float rsmShadowDist = effectiveShadowDistance();
        float rsmDistFade = 1.0 - smoothstep(rsmShadowDist * RSM_FADE_START_FRAC, rsmShadowDist, distWorld);
        rsmCoverage = rsmDistFade * vRsmSunFactor;
    }
    vec3 skyBase = shSky;
    if (rsmCoverage > 0.0) {
        // 复用光照图天光权重提亮外露立面，朝天面适当减轻背阴蓝偏
        float upN = max(normalWorld.y, 0.0);
        float downN = max(-normalWorld.y, 0.0);
        float sideScale = mix(0.48, RSM_SKY_AMBIENT_SCALE_SIDE, lmPow4.y);
        float dirSkyScale = sideScale
                          + (RSM_SKY_AMBIENT_SCALE_DOWN - sideScale) * downN
                          + (RSM_SKY_AMBIENT_SCALE_UP - sideScale) * upN;
        float skyDesat = mix(0.22, 0.65, upN);
        skyBase = mix(shSky, vec3(rgbToLuma(shSky)), skyDesat * rsmCoverage)
                * mix(1.0, dirSkyScale, rsmCoverage);
    }
    vec3 skyIrradiance = (skyBase + vSunAmbientBounce * ((1.0 - rsmCoverage) * downScale)) * lmPow4.y;
    vec3 giIrradiance = (!isHand && isEyeInWater == 0)
                      ? (giAo.rgb * directFull * RSM_GI_STRENGTH)
                      : vec3(0.0);
#elif defined(DIM_NO_ATMOSPHERE)
    // 下界 / 末地无天空光通道（lm.y 恒 0），直接消费维度方向性 L1 环境光并由 GTAO 提供局部遮蔽
    vec3 skyIrradiance = shSky;
    vec3 giIrradiance = vec3(0.0);
#else
    float downScale = 0.6 + 0.4 * clamp(normalWorld.y + 1.0, 0.0, 1.0);
    vec3 skyIrradiance = (shSky + vSunAmbientBounce * downScale) * lmPow4.y;
    vec3 giIrradiance = vec3(0.0);
#endif

    // 方块光（近距幂衰减 + 线性小地板）与保底环境光
    vec3 blockIrradiance = TORCHLIGHT_COLOR * (lmPow4.x * TORCHLIGHT_NEAR_SCALE + lm.x * TORCHLIGHT_FLOOR_SCALE);
    vec3 minAmb = MIN_AMBIENT;

#ifdef GTAO
    // 原生施加 Jimenez 多反弹 AO：同步作用于天光、RSM 间接反弹（修复白天墙角被宽核 GI 冲淡）、柔和方块光与暗部地板
    if (!isHand) {
        float aoScalar = pow(max(clamp(giAo.a, 0.0, 1.0), 1e-4), GTAO_POWER * GTAO_STRENGTH);
        vec3 aoFactor = gtaoMultiBounce(albedo, aoScalar);
        float blockAoGate = GTAO_BLOCK_AO_WEIGHT * (1.0 - smoothstep(0.85, 1.0, lm.x));
        skyIrradiance *= aoFactor;
        giIrradiance *= aoFactor;
        blockIrradiance *= mix(vec3(1.0), aoFactor, blockAoGate);
        minAmb *= mix(vec3(1.0), aoFactor, 0.85);
    }
#endif

    return ((albedo / PI) * (directTerm + skyIrradiance + giIrradiance + blockIrradiance + minAmb) + directSpecular)
         * underwaterSurfaceColorScale(lm.y);
}

#endif

#endif
