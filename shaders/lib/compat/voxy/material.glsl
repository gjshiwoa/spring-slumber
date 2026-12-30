// Voxy 片段补丁：面法线、植被判定与 gbuffer/半透明编码
// 依赖：constants.glsl、utils/packing.glsl（voxy_emitFragment 为宿主回调）
#ifndef LIB_COMPAT_VOXY_MATERIAL_GLSL
#define LIB_COMPAT_VOXY_MATERIAL_GLSL

// 直接按立方体面索引抽取 vxModelView 对应列向量（免 mat3*vec3 与 normalize；encodeOctahedral 天然 L1 尺度不变）
vec3 voxyViewNormal(uint face) {
    uint axis = face >> 1u;
    vec3 col = axis == 0u ? vxModelView[1].xyz
             : (axis == 1u ? vxModelView[2].xyz
                           : (axis == 2u ? vxModelView[0].xyz : vec3(0.0)));
    return (face & 1u) != 0u ? col : -col;
}

bool voxyVegetation(uint id) {
    return id == 31u || id == 10175u || id == 11175u || id == 18u || id == 10176u;
}

#ifdef VOXY_TRANSLUCENT_PATCH
void voxy_emitFragment(VoxyFragmentParameters p) {
    outTransColor = p.sampledColour * p.tinting;
    // 16bit lightmap 整数码 + 1：0 留给清屏，负号标记水面（纯浮点编码免 int/float 往返与 65535 乘除）
    vec2 lmq = floor(clamp(p.lightMap, 0.0, 1.0) * 255.0);
    float lmCode = lmq.x * 256.0 + lmq.y + 1.0;
    // 仅水面需要法线，玻璃跳过变换与编码
    vec2 normalOct = vec2(0.0);
    if (p.customId == uint(BLOCK_WATER)) {
        lmCode = -lmCode;
        normalOct = encodeOctahedral(voxyViewNormal(p.face));
    }
    outTransDetail = vec4(normalOct, lmCode, 0.0);
}
#else
void voxy_emitFragment(VoxyFragmentParameters p) {
    vec4 albedo = p.sampledColour * p.tinting;
    albedo.a = voxyVegetation(p.customId) ? MATERIAL_LOD_VEGETATION : MATERIAL_LOD;
    outMaterial = vec4(pack4x8To2x16(albedo), 0.0, 0.0);
    outDetail = vec4(encodeOctahedral(voxyViewNormal(p.face)), p.lightMap);
}
#endif
#endif
