// 全局 uniform 声明（由各 program 按需引入）
#ifndef LIB_UNIFORMS_GLSL
#define LIB_UNIFORMS_GLSL

// ---- 材质与噪声纹理 ----
uniform sampler2D tex;      // 几何基础贴图
uniform sampler2D noisetex; // 外部 512x512 无缝 4 通道噪声纹理（R=积云骨架/低频, G=棉絮/毛细波, B=鱼鳞细胞, A=宏观天气/旋度势）
uniform sampler2D normals;  // labPBR 切线空间法线贴图（不翻 Y）
uniform sampler2D specular; // labPBR 高光贴图（r=光滑度, g=F0, b=孔隙/SSS, a=自发光）

// ---- 渲染缓冲（gbuffers 阶段仅可经 gaux1~4 采样 colortex4~7）----
uniform sampler2D colortex0; // GI+AO 跨帧历史 + REBLUR 递归输出（rgb=RSM反弹, a=GTAO）
uniform sampler2D colortex1; // Bloom 金字塔图集 + 云形状场
uniform sampler2D colortex2; // GI+AO 重投影元数据（r=线性深度, gb=世界八面体法线, a=historyLen）
#ifdef CAUSTICS_3D_ON_COLORTEX3
uniform sampler3D colortex3; // deferred 阶段只读绑定为 3D 水焦散纹理（不改动 TAA 历史显存）
#define CAUSTICS_3D_SAMPLER colortex3
#else
uniform sampler2D colortex3; // TAA 历史缓冲（rgb=上帧Reinhard压缩域, a=上帧线性深度）
#endif
#ifdef OPENDRT_LUT
uniform sampler3D colortex4; // final 阶段只读绑定为 32^3 x 8 Z 轴堆叠 RGB8 OpenDRT 3D LUT
#else
uniform sampler2D colortex4; // gbuffer（打包 albedo + specular）；deferred_init 后覆写为曝光归一化背景快照
#endif
#ifdef CAUSTICS_3D_ON_COLORTEX5
uniform sampler3D colortex5; // composite 阶段只读绑定为 3D 水焦散纹理（供水下光柱消费）
#define CAUSTICS_3D_SAMPLER colortex5
#else
uniform sampler2D colortex5; // gbuffer（八面体观察空间法线 + 原始 lmcoord）
#endif
uniform sampler2D colortex6; // 线性 HDR 主颜色缓冲（deferred1 阶段临时承载半分辨率 GI+AO）

uniform sampler2D gaux1; // = colortex4（gbuffers 阶段别名）
uniform sampler2D gaux2; // = colortex5
uniform sampler2D gaux3; // = colortex6
uniform sampler2D gaux4; // = colortex7

uniform sampler2D colortex7; // 杂项簇（云天空盒 / 天空 LUT / aerial LUT / 曝光槽 / 顺序标记）

uniform sampler2D depthtex0; // 全部几何深度
uniform sampler2D depthtex1; // 仅不透明几何深度（含手部）

// ---- SR 超分模组 ----
#if defined(SR_UPSCALE)
uniform sampler2D colortex31;       // 运动矢量缓冲（rg=本帧→上帧位移, b=实体标记）
uniform vec2 SRScaledViewportSize;  // SR 实际整数渲染尺寸
uniform vec2 SRJitterOffset;        // SR 当前帧抖动（渲染分辨率像素域）
#endif

// ---- 渲染状态与视口 ----
uniform vec4  entityColor;      // 实体叠加色（受伤红闪等，a=权重）
uniform float alphaTestRef;     // 引擎 alpha test 参考值（经 CUTOUT_REF 钳制消费）
uniform float viewWidth;
uniform float viewHeight;
uniform float far;
uniform float frameTime;        // 帧间隔（秒）
uniform float frameTimeCounter; // 累计时间（秒）
uniform int   frameCounter;

// ---- 相机与矩阵 ----
uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;

// ---- 天体与环境 ----
uniform vec3  sunPosition;          // 太阳视图空间方向
uniform vec3  moonPosition;         // 月亮视图空间方向
uniform vec3  shadowLightPosition;  // 当前主导光源（白天太阳 / 夜晚月亮，视图空间）
uniform float sunAngle;             // 太阳角度 [0,1)
uniform float rainStrength;         // 雨强度 [0,1]
uniform int   isEyeInWater;         // 0=空气, 1=水中, 2=熔岩
uniform ivec2 eyeBrightnessSmooth;  // 眼位平滑光照（x=方块光, y=天光，0..240）

// ---- 阴影贴图 ----
uniform mat4 shadowModelView;
uniform mat4 shadowProjection;
uniform mat4 shadowModelViewInverse;
uniform sampler2DShadow shadowtex0; // 全几何阴影深度（开启硬件 PCF）
uniform sampler2D       shadowtex1; // 仅不透明阴影原始深度（供 RSM 重建坐标与半透明比较）
uniform sampler2D       shadowcolor0; // 不透明 albedo+天光掩码（RSM）/ 透射色 / 水焦散打包深度
uniform sampler2D       shadowcolor1; // RSM VPL 迎光半球法线 xy（RG8；水面/半透明/零天光写 0）

// ---- Voxy 远景 LOD ----
#ifdef VOXY
uniform sampler2D colortex16;
uniform sampler2D colortex17;
uniform sampler2D vxDepthTexOpaque;
uniform sampler2D vxDepthTexTrans;
uniform mat4 vxProjInv;
uniform mat4 vxModelViewInv;
uniform int vxRenderDistance;
#endif

// ---- Distant Horizons 远景 LOD ----
#ifdef DISTANT_HORIZONS
uniform sampler2D dhDepthTex0;
uniform sampler2D dhDepthTex1;
uniform mat4 dhProjection;
uniform float dhNearPlane;
uniform int dhRenderDistance; // 单位：格（blocks）
uniform int renderStage;
#endif

#endif
