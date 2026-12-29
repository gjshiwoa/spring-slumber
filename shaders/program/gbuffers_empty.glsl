// 空 gbuffer：丢弃全部几何，用于禁用对应渲染阶段。
// 对齐主地形 DRAWBUFFERS:45 以共享 FBO，避免 skybasic/skytextured/clouds 触发多余 FBO/RenderPass 切换。

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:45 */

layout(location = 0) out vec4 outMaterial;
layout(location = 1) out vec4 outDetail;

void main() {
    discard;
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // 移出裁剪空间以跳过光栅化
}

#endif
