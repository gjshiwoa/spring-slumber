// 位打包与八面体方向编码工具（无外部依赖）
// 位打包粒度为 1/65535，须存入 16bit 无符号归一化纹理（RGBA16）
#ifndef LIB_PACKING_GLSL
#define LIB_PACKING_GLSL

// ---- 位打包（值域 [0, 1]）----

// 2 个 8bit 值 <-> 1 个 16bit 通道
float pack2x8To16(float a, float b) {
    int ai = int(clamp(a, 0.0, 1.0) * 255.0);
    int bi = int(clamp(b, 0.0, 1.0) * 255.0);
    return float((ai << 8) | bi) / 65535.0;
}

vec2 unpack16To2x8(float data) {
    int p = int(data * 65535.0);
    return vec2(float((p >> 8) & 255), float(p & 255)) / 255.0;
}

// 1 个 16bit 值 <-> 2 个 8bit 通道（用于 RGBA8 纹理高精度存储，读取端须用 texelFetch）
vec2 pack16To2x8(float data) {
    int q = int(clamp(data, 0.0, 1.0) * 65535.0 + 0.5);
    return vec2(float((q >> 8) & 255), float(q & 255)) / 255.0;
}

float unpack2x8To16(vec2 data) {
    int hi = int(clamp(data.x, 0.0, 1.0) * 255.0 + 0.5);
    int lo = int(clamp(data.y, 0.0, 1.0) * 255.0 + 0.5);
    return float((hi << 8) | lo) / 65535.0;
}

// 4 个 8bit 值 <-> 2 个 16bit 通道（16-bit 整数在 FP32 24-bit 尾数内无损精确，纯浮点免 FP/INT 往返转换）
vec2 pack4x8To2x16(vec4 abcd) {
    vec4 quantized = floor(clamp(abcd, 0.0, 1.0) * 255.0);
    return (quantized.xz * 256.0 + quantized.yw) * (1.0 / 65535.0);
}

vec4 unpack2x16To4x8(vec2 data) {
    vec2 scaled = floor(clamp(data, 0.0, 1.0) * 65535.0 + 0.5);
    vec2 hi = floor(scaled * (1.0 / 256.0));
    vec2 lo = scaled - hi * 256.0;
    return vec4(hi.x, lo.x, hi.y, lo.y) * (1.0 / 255.0);
}

// ---- 八面体编码（单位向量 <-> 二维 [0, 1]）----

// 将下半球方向折叠回八面体菱形区域（无分支版本）
vec2 octWrap(vec2 v) {
    vec2 w = 1.0 - abs(v.yx);
    return mix(-w, w, greaterThanEqual(v, vec2(0.0)));
}

// 非零方向向量 -> 二维八面体坐标（L1 投影天然齐次尺度不变，免多余 length/sqrt；零向量退化为 +Z）
vec2 encodeOctahedral(vec3 direction) {
    float l1 = abs(direction.x) + abs(direction.y) + abs(direction.z);
    if (l1 < 1e-8) {
        return vec2(0.5);
    }

    vec2 p = direction.xy / l1;
    if (direction.z < 0.0) {
        p = octWrap(p);
    }

    return p * 0.5 + 0.5;
}

// 二维八面体坐标 -> 单位向量
vec3 decodeOctahedral(vec2 oct) {
    oct = clamp(oct, 0.0, 1.0);

    vec2 p = oct * 2.0 - 1.0;
    vec3 v = vec3(p, 1.0 - abs(p.x) - abs(p.y));
    if (v.z < 0.0) {
        v.xy = octWrap(v.xy);
    }

    return normalize(v);
}

// ---- 上半球（+Y）八面体编码（单位向量 y >= 0 <-> [0, 1]^2，无分支且 100% 有效纹素）----

// 上半球方向向量 -> 二维 [0, 1]^2（将 L1 菱形旋转 45° 铺满整张正方形，边界严格对应地平线 y = 0）
vec2 encodeHemiOctahedralY(vec3 direction) {
    float y = max(direction.y, 0.0);
    float l1 = abs(direction.x) + y + abs(direction.z);
    if (l1 < 1e-8) {
        return vec2(0.5);
    }
    vec2 p = direction.xz / l1;
    return vec2(p.x + p.y, p.x - p.y) * 0.5 + 0.5;
}

// 二维 [0, 1]^2 -> 上半球单位向量（+Y 朝上）
vec3 decodeHemiOctahedralY(vec2 oct) {
    vec2 h = clamp(oct, 0.0, 1.0) * 2.0 - 1.0;
    vec2 p = vec2(h.x + h.y, h.x - h.y) * 0.5;
    float y = max(1.0 - abs(p.x) - abs(p.y), 0.0);
    return normalize(vec3(p.x, y, p.y));
}

#endif
