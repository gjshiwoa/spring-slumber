// 视差映射（平滑视差含同步法线平滑 + 体素 2D DDA 视差）与视差自阴影
// 依赖：constants.glsl、uniforms.glsl、utils/space.glsl、utils/noise.glsl、
//   pipeline/material_texture.glsl、pipeline/material.glsl（仅片段阶段）
#ifndef LIB_PARALLAX_GLSL
#define LIB_PARALLAX_GLSL

#if defined(STAGE_FRAGMENT) && defined(PARALLAX_ACTIVE)

struct ParallaxTile {
    bool valid;
    vec2 uvOrigin;       // tile 在图集中的 UV 起点（vTexCoordAM.st）
    vec2 uvSpan;         // tile 在图集中的 UV 跨度（vTexCoordAM.pq）
    ivec2 texOriginPx;   // tile 在 normals 贴图中的像素起点
    ivec2 texSizePx;     // tile 在 normals 贴图中的像素尺寸
    vec2 texSizeF;       // float(texSizePx)
    vec2 invTexSizeF;    // 1.0 / texSizeF
    vec2 aspectScale;    // 非正方形 tile 宽高比校正（max(pq) / pq）
    float distFade;      // [0, 1] 距离收束因子（0=满强，1=完全淡出）
    float footprint;     // 经 EFFECTIVE_RENDER_SCALE 补偿的 normals 纹素足迹（纹素/像素）
};

struct ParallaxResult {
    vec2 uv;             // 用于 albedo / specular 采样的最终图集 UV
    vec2 hitLocalUV;     // 几何命中局部坐标（供视差阴影与平滑法线消费）
    float hitHeight;     // 命中高度 [0, 1]
    vec3 normalTS;       // 切线空间法线（单位向量）
    float normalAo;      // labPBR normals.b 微 AO [0, 1]
    bool hasNormal;      // 是否已由视差管线直接产出法线与微 AO
    bool isSideWall;     // 体素模式是否命中垂直侧壁
};

// 安全整数取模（确保负索引正确回绕到 [0, n - 1]）
int parallaxWrapInt(int x, int n) {
    int r = x % n;
    return r < 0 ? r + n : r;
}

// 局部坐标 [0, 1) -> 图集 UV（无缝回绕在当前 tile 内）
vec2 parallaxAtlasUv(ParallaxTile tile, vec2 localUV) {
    return tile.uvOrigin + fract(localUV) * tile.uvSpan;
}

// 清洗 labPBR 高度值（0 视为无高度图回退 1.0），并按距离平滑收平
float parallaxCleanHeight(float rawH, float distFade) {
    float h = rawH < PARALLAX_HEIGHT_MIN ? 1.0 : rawH;
    return mix(h, 1.0, distFade);
}

// 预计算当前片元的视差 tile 参数与早退门控（免循环内重复求 textureSize / length / remap）
void parallaxInitTile(vec4 texCoordAM, vec3 viewPos, vec2 duv1, vec2 duv2,
                      bool skipMaterial, out ParallaxTile tile) {
    tile.valid = false;
    tile.uvOrigin = texCoordAM.st;
    tile.uvSpan = texCoordAM.pq;
    tile.texOriginPx = ivec2(0);
    tile.texSizePx = ivec2(1);
    tile.texSizeF = vec2(1.0);
    tile.invTexSizeF = vec2(1.0);
    tile.aspectScale = vec2(1.0);
    tile.distFade = 1.0;
    tile.footprint = 10.0;

    if (skipMaterial) return;
    float dist = length(viewPos);
    if (dist >= PARALLAX_DISTANCE) return;
    if (any(lessThan(texCoordAM.pq, vec2(1e-6)))) return;

    ivec2 normalsSize = textureSize(normals, 0);
    if (any(lessThanEqual(normalsSize, ivec2(1)))) return;

    ivec2 originPx = clamp(ivec2(texCoordAM.st * vec2(normalsSize) + 0.5), ivec2(0), normalsSize - 1);
    ivec2 rawSizePx = ivec2(texCoordAM.pq * vec2(normalsSize) + 0.5);
    ivec2 sizePx = max(min(rawSizePx, normalsSize - originPx), ivec2(0));
    if (any(lessThanEqual(sizePx, ivec2(1)))) return;

    vec2 gradScale = vec2(normalsSize);
#if defined(TAAU) || defined(SR_UPSCALE)
    gradScale *= EFFECTIVE_RENDER_SCALE;
#endif
    float fp = max(length(duv1 * gradScale), length(duv2 * gradScale));

    tile.valid = true;
    tile.texOriginPx = originPx;
    tile.texSizePx = sizePx;
    tile.texSizeF = vec2(sizePx);
    tile.invTexSizeF = 1.0 / tile.texSizeF;
    tile.aspectScale = max(texCoordAM.p, texCoordAM.q) / texCoordAM.pq;
    tile.distFade = remapSaturate(dist, 0.5 * PARALLAX_DISTANCE, PARALLAX_DISTANCE, 0.0, 1.0);
    tile.footprint = fp;
}

// 离散体素格高度读取（单次 texelFetch + tile 内无缝 wrap）
float parallaxFetchVoxelHeight(ParallaxTile tile, ivec2 cell, float fade) {
    ivec2 px = tile.texOriginPx + ivec2(parallaxWrapInt(cell.x, tile.texSizePx.x),
                                        parallaxWrapInt(cell.y, tile.texSizePx.y));
    return parallaxCleanHeight(texelFetch(normals, px, 0).a, fade);
}

// tile 内无缝双线性平滑高度采样（4-tap texelFetch）
float parallaxSampleSmoothHeight(ParallaxTile tile, vec2 localUV) {
    vec2 texPos = fract(localUV) * tile.texSizeF - 0.5;
    vec2 f = fract(texPos);
    ivec2 i0 = ivec2(floor(texPos));
    int ix0 = parallaxWrapInt(i0.x, tile.texSizePx.x);
    int iy0 = parallaxWrapInt(i0.y, tile.texSizePx.y);
    int ix1 = (ix0 + 1) % tile.texSizePx.x;
    int iy1 = (iy0 + 1) % tile.texSizePx.y;

    vec4 hh = vec4(
        texelFetch(normals, tile.texOriginPx + ivec2(ix0, iy0), 0).a,
        texelFetch(normals, tile.texOriginPx + ivec2(ix1, iy0), 0).a,
        texelFetch(normals, tile.texOriginPx + ivec2(ix0, iy1), 0).a,
        texelFetch(normals, tile.texOriginPx + ivec2(ix1, iy1), 0).a
    );
    hh = mix(vec4(1.0), hh, step(vec4(PARALLAX_HEIGHT_MIN), hh));
    float hx0 = mix(hh.x, hh.y, f.x);
    float hx1 = mix(hh.z, hh.w, f.x);
    return mix(mix(hx0, hx1, f.y), 1.0, tile.distFade);
}

#if PARALLAX_TYPE == 0
// 平滑视差同步法线平滑：近景 2x2 双线性平滑 normals.rg/b（随屏幕足迹过渡至硬件 Mip 防远景闪烁），
// 并复用中心 2x2 + 四边外扩 8 纹素（总计 12-tap）求 C1 连续高度斜坡法线，以斜率空间叠加保平坦区细节。
void parallaxSampleSmoothNormalAndAo(ParallaxTile tile, vec2 localUV, vec2 parallaxUV,
                                     vec2 duv1, vec2 duv2, out vec3 normalTS, out float normalAo) {
    float smoothW = 1.0 - smoothstep(PARALLAX_SMOOTH_FP_LOW, PARALLAX_SMOOTH_FP_HIGH, tile.footprint);
    if (smoothW <= 0.001) {
        vec3 mipRgb = sampleMaterialTexture(normals, parallaxUV, duv1, duv2).rgb;
        normalTS = decodeNormalTS(mipRgb.rg);
        normalAo = mipRgb.b;
        return;
    }

    vec2 texPos = fract(localUV) * tile.texSizeF - 0.5;
    vec2 f = fract(texPos);
    ivec2 i0 = ivec2(floor(texPos));
    int ix0 = parallaxWrapInt(i0.x, tile.texSizePx.x);
    int iy0 = parallaxWrapInt(i0.y, tile.texSizePx.y);
    int ix1 = (ix0 + 1) % tile.texSizePx.x;
    int iy1 = (iy0 + 1) % tile.texSizePx.y;

    vec4 s00 = texelFetch(normals, tile.texOriginPx + ivec2(ix0, iy0), 0);
    vec4 s10 = texelFetch(normals, tile.texOriginPx + ivec2(ix1, iy0), 0);
    vec4 s01 = texelFetch(normals, tile.texOriginPx + ivec2(ix0, iy1), 0);
    vec4 s11 = texelFetch(normals, tile.texOriginPx + ivec2(ix1, iy1), 0);

    vec3 nSmoothRgb = mix(mix(s00.rgb, s10.rgb, f.x), mix(s01.rgb, s11.rgb, f.x), f.y);
    vec3 blendedRgb = smoothW < 0.999
        ? mix(sampleMaterialTexture(normals, parallaxUV, duv1, duv2).rgb, nSmoothRgb, smoothW)
        : nSmoothRgb;
    vec3 texNormalTS = decodeNormalTS(blendedRgb.rg);
    normalAo = blendedRgb.b;

    float slopeWeight = PARALLAX_NORMAL_STRENGTH * smoothW * (1.0 - tile.distFade);
    if (slopeWeight > 0.001) {
        int ixm = parallaxWrapInt(i0.x - 1, tile.texSizePx.x);
        int iym = parallaxWrapInt(i0.y - 1, tile.texSizePx.y);
        int ix2 = (ix1 + 1) % tile.texSizePx.x;
        int iy2 = (iy1 + 1) % tile.texSizePx.y;

        float h00 = s00.a < PARALLAX_HEIGHT_MIN ? 1.0 : s00.a;
        float h10 = s10.a < PARALLAX_HEIGHT_MIN ? 1.0 : s10.a;
        float h01 = s01.a < PARALLAX_HEIGHT_MIN ? 1.0 : s01.a;
        float h11 = s11.a < PARALLAX_HEIGHT_MIN ? 1.0 : s11.a;

        float hm0 = texelFetch(normals, tile.texOriginPx + ivec2(ixm, iy0), 0).a;
        float hm1 = texelFetch(normals, tile.texOriginPx + ivec2(ixm, iy1), 0).a;
        float h20 = texelFetch(normals, tile.texOriginPx + ivec2(ix2, iy0), 0).a;
        float h21 = texelFetch(normals, tile.texOriginPx + ivec2(ix2, iy1), 0).a;
        float h0m = texelFetch(normals, tile.texOriginPx + ivec2(ix0, iym), 0).a;
        float h1m = texelFetch(normals, tile.texOriginPx + ivec2(ix1, iym), 0).a;
        float h02 = texelFetch(normals, tile.texOriginPx + ivec2(ix0, iy2), 0).a;
        float h12 = texelFetch(normals, tile.texOriginPx + ivec2(ix1, iy2), 0).a;

        hm0 = hm0 < PARALLAX_HEIGHT_MIN ? 1.0 : hm0;
        hm1 = hm1 < PARALLAX_HEIGHT_MIN ? 1.0 : hm1;
        h20 = h20 < PARALLAX_HEIGHT_MIN ? 1.0 : h20;
        h21 = h21 < PARALLAX_HEIGHT_MIN ? 1.0 : h21;
        h0m = h0m < PARALLAX_HEIGHT_MIN ? 1.0 : h0m;
        h1m = h1m < PARALLAX_HEIGHT_MIN ? 1.0 : h1m;
        h02 = h02 < PARALLAX_HEIGHT_MIN ? 1.0 : h02;
        h12 = h12 < PARALLAX_HEIGHT_MIN ? 1.0 : h12;

        float gx00 = (h10 - hm0) * 0.5;
        float gx10 = (h20 - h00) * 0.5;
        float gx01 = (h11 - hm1) * 0.5;
        float gx11 = (h21 - h01) * 0.5;
        float gy00 = (h01 - h0m) * 0.5;
        float gy10 = (h11 - h1m) * 0.5;
        float gy01 = (h02 - h00) * 0.5;
        float gy11 = (h12 - h10) * 0.5;

        vec2 gradTexel = vec2(
            mix(mix(gx00, gx10, f.x), mix(gx01, gx11, f.x), f.y),
            mix(mix(gy00, gy10, f.x), mix(gy01, gy11, f.x), f.y)
        );
        vec2 slopeXY = gradTexel * (PARALLAX_HEIGHT * tile.texSizeF * tile.aspectScale);
        vec3 slopeN = normalize(vec3(-slopeXY, 1.0));
        normalTS = normalize(vec3(texNormalTS.xy + slopeN.xy * slopeWeight,
                                  max(texNormalTS.z * mix(1.0, slopeN.z, slopeWeight), 0.05)));
    } else {
        normalTS = texNormalTS;
    }
}

// 模式 0：平滑视差（自适应切片抖动步进 + 割线初估 + 2 次二分精修 + 同步平滑法线）
void parallaxTraceSmooth(ParallaxTile tile, vec2 baseUv, vec2 localUV0,
                         vec3 viewDirTS, vec2 duv1, vec2 duv2, float dither,
                         out ParallaxResult res) {
    res.uv = baseUv;
    res.hitLocalUV = localUV0;
    res.hitHeight = 1.0;
    res.normalTS = vec3(0.0, 0.0, 1.0);
    res.normalAo = 1.0;
    res.hasNormal = false;
    res.isSideWall = false;

    if (!tile.valid) return;

    float vz = max(viewDirTS.z, PARALLAX_VIEW_Z_MIN);
    int slices = clamp(int(float(PARALLAX_SAMPLES) / max(viewDirTS.z, 0.25)),
                       PARALLAX_SAMPLES, PARALLAX_SAMPLES * 2);
    float dHeight = 1.0 / float(slices);
    vec2 dLocal = -PARALLAX_HEIGHT * (viewDirTS.xy / vz) * dHeight;

    float prevHeight = parallaxSampleSmoothHeight(tile, localUV0);
    vec2 currOffset = vec2(0.0);
    float rayHeight = 1.0;

    if (prevHeight < PARALLAX_HEIGHT_TOP) {
        vec2 prevOffset = vec2(0.0);
        float prevRay = 1.0;
        rayHeight = 1.0 - dither * dHeight;
        currOffset = dither * dLocal;
        float currHeight = parallaxSampleSmoothHeight(tile, localUV0 + currOffset);

        bool hit = currHeight >= rayHeight;
        for (int i = 0; i < slices && !hit; ++i) {
            prevOffset = currOffset;
            prevRay = rayHeight;
            prevHeight = currHeight;

            currOffset += dLocal;
            rayHeight -= dHeight;
            if (rayHeight <= 0.0) {
                rayHeight = 0.0;
                currHeight = parallaxSampleSmoothHeight(tile, localUV0 + currOffset);
                break;
            }
            currHeight = parallaxSampleSmoothHeight(tile, localUV0 + currOffset);
            if (currHeight >= rayHeight) {
                hit = true;
            }
        }

        if (hit) {
            // 1 次割线估计 + 2 次二分精修，比纯 4 次二分更快收敛且少 1 次 4-tap 采样
            float denom = (prevRay - prevHeight) + (currHeight - rayHeight);
            float tSec = denom > 1e-6 ? clamp((prevRay - prevHeight) / denom, 0.0, 1.0) : 0.5;
            vec2 midOffset = mix(prevOffset, currOffset, tSec);
            float midRay = mix(prevRay, rayHeight, tSec);
            float midHeight = parallaxSampleSmoothHeight(tile, localUV0 + midOffset);

            float s = step(midRay, midHeight);
            prevOffset = mix(midOffset, prevOffset, s);
            currOffset = mix(currOffset, midOffset, s);
            prevRay = mix(midRay, prevRay, s);
            rayHeight = mix(rayHeight, midRay, s);

            for (int j = 0; j < 2; ++j) {
                midOffset = (prevOffset + currOffset) * 0.5;
                midRay = (prevRay + rayHeight) * 0.5;
                midHeight = parallaxSampleSmoothHeight(tile, localUV0 + midOffset);

                s = step(midRay, midHeight);
                prevOffset = mix(midOffset, prevOffset, s);
                currOffset = mix(currOffset, midOffset, s);
                prevRay = mix(midRay, prevRay, s);
                rayHeight = mix(rayHeight, midRay, s);
            }

            currOffset = (prevOffset + currOffset) * 0.5;
            rayHeight = (prevRay + rayHeight) * 0.5;
        }
    }

    res.hitLocalUV = localUV0 + currOffset;
    res.hitHeight = clamp(rayHeight, 0.0, 1.0);
    res.uv = parallaxAtlasUv(tile, res.hitLocalUV);

    parallaxSampleSmoothNormalAndAo(tile, res.hitLocalUV, res.uv, duv1, duv2, res.normalTS, res.normalAo);
    res.hasNormal = true;
}
#else
// 模式 1：体素视差（精确 2D Grid DDA 穿格，区分顶面与垂直侧壁，高格中心取色防渗色）
void parallaxTraceVoxel(ParallaxTile tile, vec2 baseUv, vec2 localUV0,
                        vec3 viewDirTS, vec2 duv1, vec2 duv2, out ParallaxResult res) {
    res.uv = baseUv;
    res.hitLocalUV = localUV0;
    res.hitHeight = 1.0;
    res.normalTS = vec3(0.0, 0.0, 1.0);
    res.normalAo = 1.0;
    res.hasNormal = false;
    res.isSideWall = false;

    if (!tile.valid) return;

    float voxelFade = max(tile.distFade,
                          remapSaturate(tile.footprint, PARALLAX_VOXEL_FP_LOW, PARALLAX_VOXEL_FP_HIGH, 0.0, 1.0));
    if (voxelFade >= 1.0) return;

    vec2 local0 = fract(localUV0);
    vec2 gridPos = local0 * tile.texSizeF;
    int ix = int(floor(gridPos.x));
    int iy = int(floor(gridPos.y));

    float hCurr = parallaxFetchVoxelHeight(tile, ivec2(ix, iy), voxelFade);
    if (hCurr >= PARALLAX_HEIGHT_TOP) return;

    float vz = max(viewDirTS.z, PARALLAX_VIEW_Z_MIN);
    vec2 rayLocalXY = -PARALLAX_HEIGHT * (viewDirTS.xy / vz);
    vec2 rayGrid = rayLocalXY * tile.texSizeF;

    int stepX = rayGrid.x > 0.0 ? 1 : -1;
    int stepY = rayGrid.y > 0.0 ? 1 : -1;
    float absRx = abs(rayGrid.x);
    float absRy = abs(rayGrid.y);
    float invDirX = absRx > 1e-7 ? (1.0 / absRx) : 1e20;
    float invDirY = absRy > 1e-7 ? (1.0 / absRy) : 1e20;

    float fracX = gridPos.x - float(ix);
    float fracY = gridPos.y - float(iy);
    float tMaxX = absRx > 1e-7 ? ((rayGrid.x > 0.0 ? (1.0 - fracX) : fracX) * invDirX) : 1e20;
    float tMaxY = absRy > 1e-7 ? ((rayGrid.y > 0.0 ? (1.0 - fracY) : fracY) * invDirY) : 1e20;

    float tEnter = 0.0;
    bool hit = false;
    int maxSteps = min(PARALLAX_SAMPLES * 2, 96);

    for (int i = 0; i < maxSteps; ++i) {
        if (tEnter >= 1.0) break;

        float tExit = min(tMaxX, tMaxY);
        float tExitClamped = min(tExit, 1.0);
        float tTop = 1.0 - hCurr;

        if (tTop >= tEnter && tTop <= tExitClamped) {
            vec2 localHit = local0 + rayLocalXY * tTop;
            res.hitLocalUV = localHit;
            res.hitHeight = hCurr;
            res.uv = parallaxAtlasUv(tile, localHit);
            res.isSideWall = false;
            res.normalTS = vec3(0.0, 0.0, 1.0);
            res.normalAo = sampleMaterialTexture(normals, res.uv, duv1, duv2).b;
            res.hasNormal = true;
            hit = true;
            break;
        }

        if (tExit >= 1.0) break;

        bool stepXaxis = tMaxX < tMaxY;
        int nx = ix + (stepXaxis ? stepX : 0);
        int ny = iy + (stepXaxis ? 0 : stepY);
        float hNext = parallaxFetchVoxelHeight(tile, ivec2(nx, ny), voxelFade);
        float heightB = 1.0 - tExit;

        if (hNext > heightB) {
            res.hitLocalUV = local0 + rayLocalXY * tExit;
            res.hitHeight = heightB;
            ivec2 highCell = ivec2(parallaxWrapInt(nx, tile.texSizePx.x),
                                   parallaxWrapInt(ny, tile.texSizePx.y));
            res.uv = parallaxAtlasUv(tile, (vec2(highCell) + 0.5) * tile.invTexSizeF);
            res.normalTS = stepXaxis ? vec3(-float(stepX), 0.0, 0.0)
                                     : vec3(0.0, -float(stepY), 0.0);
            res.normalAo = texelFetch(normals, tile.texOriginPx + highCell, 0).b;
            res.hasNormal = true;
            res.isSideWall = true;
            hit = true;
            break;
        }

        tEnter = tExit;
        if (stepXaxis) {
            tMaxX += invDirX;
            ix = nx;
        } else {
            tMaxY += invDirY;
            iy = ny;
        }
        hCurr = hNext;
    }

    if (!hit) {
        float tEnd = min(tEnter, 1.0);
        vec2 localEnd = local0 + rayLocalXY * tEnd;
        res.hitLocalUV = localEnd;
        res.hitHeight = max(1.0 - tEnd, 0.0);
        res.uv = parallaxAtlasUv(tile, localEnd);
    }
}
#endif

// 视差映射统一入口（按 PARALLAX_TYPE 分派平滑 / 体素模式）
void evalParallaxMapping(ParallaxTile tile, vec2 baseUv, vec2 localUV0,
                         vec3 viewDirTS, vec2 duv1, vec2 duv2, float dither,
                         out ParallaxResult res) {
#if PARALLAX_TYPE == 0
    parallaxTraceSmooth(tile, baseUv, localUV0, viewDirTS, duv1, duv2, dither, res);
#else
    parallaxTraceVoxel(tile, baseUv, localUV0, viewDirTS, duv1, duv2, res);
#endif
}

#ifdef PARALLAX_SHADOW_ACTIVE
// 视差自阴影：平滑模式用动态坡度 bias 抖动步进软阴影；体素模式升级为 2D Grid DDA 软阴影（单步 1 次 texelFetch）
float evalParallaxShadow(ParallaxTile tile, ParallaxResult res, vec3 lightDirTS,
                         float lmSkyRaw, float dither) {
    if (!tile.valid || tile.distFade >= 1.0 || res.hitHeight >= PARALLAX_HEIGHT_TOP) return 1.0;
    if (lmSkyRaw <= LIGHTMAP_MIN + DIRECT_SKYLIGHT_GATE_LOW * LIGHTMAP_SPAN) return 1.0;
    if (lightDirTS.z <= 0.02) return 1.0;
    if (res.isSideWall && dot(res.normalTS, lightDirTS) <= 0.0) return 1.0;

    float lz = max(lightDirTS.z, PARALLAX_LIGHT_Z_MIN);
    float occ = 0.0;

#if PARALLAX_TYPE == 0
    float invSamples = 1.0 / float(PARALLAX_SHADOW_SAMPLES);
    float dHeight = (1.0 - res.hitHeight) * invSamples;
    vec2 dLocal = PARALLAX_HEIGHT * (lightDirTS.xy / lz) * dHeight;
    float bias = 0.008 + 0.015 * (1.0 - clamp(lightDirTS.z, 0.0, 1.0));
    float softness = PARALLAX_SHADOW_SOFTNESS * 2.5;

    for (int i = 0; i < PARALLAX_SHADOW_SAMPLES; ++i) {
        float stepPos = float(i) + dither;
        float rayH = res.hitHeight + stepPos * dHeight;
        if (rayH >= 1.0) break;

        float h = parallaxSampleSmoothHeight(tile, res.hitLocalUV + stepPos * dLocal);
        if (h > rayH + bias) {
            float distFrac = (stepPos + 0.25) * invSamples;
            occ = max(occ, (h - rayH - bias) / distFrac * softness);
            if (occ >= 1.0) break;
        }
    }
#else
    float voxelFade = max(tile.distFade,
                          remapSaturate(tile.footprint, PARALLAX_VOXEL_FP_LOW, PARALLAX_VOXEL_FP_HIGH, 0.0, 1.0));
    if (voxelFade >= 1.0) return 1.0;

    vec2 startLocal = res.hitLocalUV;
    if (res.isSideWall) {
        startLocal += res.normalTS.xy * (1e-3 * tile.invTexSizeF);
    }
    vec2 gridPos = fract(startLocal) * tile.texSizeF;
    int ix = int(floor(gridPos.x));
    int iy = int(floor(gridPos.y));

    vec2 rayLocalXY = PARALLAX_HEIGHT * (lightDirTS.xy / lz);
    vec2 rayGrid = rayLocalXY * tile.texSizeF;

    int stepX = rayGrid.x > 0.0 ? 1 : -1;
    int stepY = rayGrid.y > 0.0 ? 1 : -1;
    float absRx = abs(rayGrid.x);
    float absRy = abs(rayGrid.y);
    float invDirX = absRx > 1e-7 ? (1.0 / absRx) : 1e20;
    float invDirY = absRy > 1e-7 ? (1.0 / absRy) : 1e20;

    float fracX = gridPos.x - float(ix);
    float fracY = gridPos.y - float(iy);
    float tMaxX = absRx > 1e-7 ? ((rayGrid.x > 0.0 ? (1.0 - fracX) : fracX) * invDirX) : 1e20;
    float tMaxY = absRy > 1e-7 ? ((rayGrid.y > 0.0 ? (1.0 - fracY) : fracY) * invDirY) : 1e20;

    float tTopLimit = 1.0 - res.hitHeight;
    int maxSteps = PARALLAX_SHADOW_SAMPLES * 2;
    float softness = PARALLAX_SHADOW_SOFTNESS * 5.0;

    for (int i = 0; i < maxSteps; ++i) {
        bool stepXaxis = tMaxX < tMaxY;
        float tBoundary = stepXaxis ? tMaxX : tMaxY;
        if (tBoundary >= tTopLimit) break;

        if (stepXaxis) {
            tMaxX += invDirX;
            ix += stepX;
        } else {
            tMaxY += invDirY;
            iy += stepY;
        }

        float rayH = res.hitHeight + tBoundary;
        float hNext = parallaxFetchVoxelHeight(tile, ivec2(ix, iy), voxelFade);
        if (hNext > rayH + PARALLAX_HEIGHT_MIN) {
            occ = max(occ, (hNext - rayH) / max(tBoundary, 0.02) * softness);
            if (occ >= 1.0) break;
        }
    }
#endif

    float vis = clamp(1.0 - occ, 0.0, 1.0);
    return mix(vis * vis, 1.0, tile.distFade);
}
#endif

#endif // STAGE_FRAGMENT && PARALLAX_ACTIVE

#endif
