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

// 4 个 8bit 值 <-> 2 个 16bit 通道
vec2 pack4x8To2x16(vec4 abcd) {
    ivec4 quantized = ivec4(clamp(abcd, 0.0, 1.0) * 255.0);
    int combined1 = (quantized.x << 8) | quantized.y;
    int combined2 = (quantized.z << 8) | quantized.w;
    return vec2(float(combined1), float(combined2)) / 65535.0;
}

vec4 unpack2x16To4x8(vec2 data) {
    ivec2 combined = ivec2(data * 65535.0);
    ivec4 unpacked;
    unpacked.x = (combined.x >> 8) & 0xFF;
    unpacked.y = combined.x & 0xFF;
    unpacked.z = (combined.y >> 8) & 0xFF;
    unpacked.w = combined.y & 0xFF;
    return vec4(unpacked) / 255.0;
}

// ---- 八面体编码（单位向量 <-> 二维 [0, 1]）----

// 将下半球方向折叠回八面体菱形区域
vec2 octWrap(vec2 v) {
    vec2 w = 1.0 - abs(v.yx);
    if (v.x < 0.0) w.x = -w.x;
    if (v.y < 0.0) w.y = -w.y;
    return w;
}

// 单位向量 -> 二维八面体坐标（零向量退化为 +Z）
vec2 encodeOctahedral(vec3 direction) {
    float length_ = length(direction);
    if (length_ < 1e-8) {
        return vec2(0.5);
    }

    direction /= length_;

    vec2 p = direction.xy / (abs(direction.x) + abs(direction.y) + abs(direction.z));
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

#endif
