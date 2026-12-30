// 延迟表面光照（线性空间）：辐照度汇总（直射 + 方向性天光 + 方块光）乘 Lambert BRDF，另加直射 GGX 高光
// 消费调用方声明的帧数据 varying（vLightDirection / vDirectIrradiance / vSunDirection / vSkyAmbient*）
// 依赖：uniforms.glsl、constants.glsl、utils/space.glsl、lighting/shadow.glsl、lighting/ambient.glsl（仅片段阶段）
#ifndef LIB_LIGHTING_GLSL
#define LIB_LIGHTING_GLSL

#ifdef STAGE_FRAGMENT

// 表面光照主入口（normalView 须为单位向量，lm 为 remapLightmap 后值；distWorld / dither 由调用方预计算以隐藏 gbuffer 延迟）
// sssStrength 控制植被 wrap 漫反射与阴影软化，specularMap 为 labPBR 高光贴图（r=光滑度, g=金属度）
vec3 shadeSurface(vec3 albedo, vec3 normalView, vec2 lm, vec3 viewPos, float distWorld, float dither,
                  vec3 directTransmittance, float sssStrength, vec4 specularMap) {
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

    // 仅直射有贡献时重建世界位置、采样阴影并计算高光
    vec3 directTerm = vec3(0.0);
    vec3 directSpecular = vec3(0.0);
    if (skyGate > DIRECT_SKYLIGHT_GATE_EPS && ndlWrapped > 0.0) {
#ifndef DIM_NO_SHADOW
        vec3 shadowVis = vec3(1.0);
        float effShadowDist = effectiveShadowDistance();
        if (distWorld <= effShadowDist) {
            vec3 relativeWorldPos = viewToRelativeWorld(viewPos);
            float waterSkyAtten = isEyeInWater == 1 ? 1.0 : underwaterDirectSkyAtten(lm.y);
            shadowVis = sampleShadowVisibility(relativeWorldPos, normalWorld, lightDirWorld,
                                               ndl, distWorld, sssStrength, dither, waterSkyAtten);
        }

#ifdef SHADOW_SCREEN_SPACE
        // 近景只对向光非 SSS 追踪保薄叶透光，远景接管区含 SSS 并向 0.9D 平滑渐入（低 far + LOD 时随 effShadowDist 提前交接）
        bool nearRange = distWorld < SHADOW_SS_NEAR_BOUNDARY * effShadowDist;
        bool traceable = nearRange ? (ndl > 0.0 && sssStrength <= 0.0)
                                   : (ndl > 0.0 || sssStrength > 0.0);
        if (traceable && max(max(shadowVis.x, shadowVis.y), shadowVis.z) > SHADOW_SS_GATE) {
            float ssVis = screenSpaceShadowVisibility(viewPos, normalView, distWorld,
                                                      vLightDirView, vJitter, fract(dither + 0.5));
            float sssFade = sssStrength > 0.0
                ? remapSaturate(distWorld, SHADOW_SS_NEAR_BOUNDARY * effShadowDist,
                                SHADOW_SS_HANDOVER * effShadowDist, 0.0, 1.0)
                : 1.0;
            shadowVis = min(shadowVis, vec3(mix(1.0, ssVis, sssFade * SHADOW_SS_STRENGTH)));
        }
#endif
#else
        vec3 shadowVis = vec3(1.0);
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
    vec3 directTerm = vec3(0.0);
    vec3 directSpecular = vec3(0.0);
#endif

    // 方向性冷暖天空环境光（已于 fullscreen_vsh 折叠阳光间接反弹，免逐像素重算）
    float sunFacing = dot(normalWorld.xz, vSunHorizDir) * 0.5 + 0.5;
    vec3 sideAmbient = mix(vSkyAmbientAnti, vSkyAmbientSun, sunFacing);
    float upMix = clamp(normalWorld.y, 0.0, 1.0);
    float downScale = 0.6 + 0.4 * clamp(normalWorld.y + 1.0, 0.0, 1.0);
    vec3 skyIrradiance = mix(sideAmbient, vSkyAmbient, upMix) * (lmPow4.y * downScale);

    // 方块光（近距幂衰减 + 线性小地板）
    vec3 blockIrradiance = TORCHLIGHT_COLOR * (lmPow4.x * TORCHLIGHT_NEAR_SCALE + lm.x * TORCHLIGHT_FLOOR_SCALE);

    return ((albedo / PI) * (directTerm + skyIrradiance + blockIrradiance + MIN_AMBIENT) + directSpecular)
         * underwaterSurfaceColorScale(lm.y);
}

#endif

#endif
