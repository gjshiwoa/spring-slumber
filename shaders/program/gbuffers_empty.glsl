// 空 gbuffer：丢弃全部几何，用于禁用对应渲染阶段。

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:0 */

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
