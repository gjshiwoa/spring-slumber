// 天空纹理 gbuffer（备选，当前未链接）：直通日月贴图颜色到 colortex6。
// 若重新启用，需避免被 deferred_init 天空分支覆盖。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"

VARYING vec2 vTexCoord;
VARYING vec4 vColor;

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:6 */

layout(location = 0) out vec4 outColor;

void main() {
    outColor = texture(tex, vTexCoord) * vColor;
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    gl_Position = ftransform();
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
}

#endif
