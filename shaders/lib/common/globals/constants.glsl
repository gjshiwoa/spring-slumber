// 全局常量、引擎指令与游戏内选项声明（须先于依赖它的 lib 引入）
// 选项约定：开关用裸 #define；自定义数值用 `#define NAME val // [值表]`；内置选项用 camelCase const。
#ifndef LIB_CONSTANTS_GLSL
#define LIB_CONSTANTS_GLSL

// ---- 通用 ----
const float TAU                = 6.28318530718;
const float PI                 = TAU * 0.5;
const float GOLDEN_ANGLE       = 2.39996323;
const float GOLDEN_RATIO       = 0.61803398875;
const float ALPHA_CUTOUT       = 0.1;  // cutout 默认下限阈值
const float ALPHA_TEST_REF_MAX = 1.0;  // 防止异常 alphaTestRef 哨兵剔除整 draw
// pass 侧统一 cutout 阈值（需引入 uniforms.glsl 后展开）
#define CUTOUT_REF (clamp(alphaTestRef, ALPHA_CUTOUT, ALPHA_TEST_REF_MAX))
// 原版平滑光照 AO 强度（默认关闭，避免与 GTAO 叠加导致双重黑角）
const float ambientOcclusionLevel = 0.0; // [0.0 0.5 1.0]
const float LIGHTMAP_MIN       = 1.0 / 32.0;
const float LIGHTMAP_SPAN      = 15.0 / 16.0;

// ---- 缓冲格式与清屏指令 ----
// colortexNFormat 放在注释块内由引擎扫描，避免格式名进入 GLSL 编译
/*
const int colortex0Format  = RGBA16F;        // GI+AO 跨帧历史 + REBLUR 递归输出（rgb=线性归一化RSM反弹, a=GTAO）
const int colortex1Format  = R11F_G11F_B10F; // bloom 金字塔 + 云形状场
const int colortex2Format  = RGBA16F;        // GI+AO 重投影元数据（r=线性深度, gb=世界八面体法线, a=historyLen）
const int colortex3Format  = RGBA16F;        // TAA 历史（rgb=Reinhard压缩域, a=线性深度）
const int colortex4Format  = RGBA16;         // gbuffer（albedo+specular）/ 背景快照
const int colortex5Format  = RGBA16;         // gbuffer（八面体法线+lmcoord）
const int colortex6Format  = RGBA16F;        // 线性 HDR 主颜色（deferred1 阶段临时承载半分辨率 GI+AO 输出）
const int colortex7Format  = RGBA16F;        // 杂项簇（云天空盒 / LUT / 曝光 / 顺序标记）
const int colortex31Format   = RGBA16F;        // SR 运动矢量（仅 SR 启用时引用）
const int shadowcolor1Format = RG8;            // RSM VPL 迎光半球法线 xy（无效 VPL 写 0）
*/
#if defined(VOXY) || defined(DISTANT_HORIZONS)
#define LOD_ACTIVE
/*
const int colortex20Format = R32F; // SR 合并原版与 LOD 深度
*/
#endif
#ifdef DISTANT_HORIZONS
const float DH_CULL_FAR_FACTOR = 0.80; // DH 水平重叠剔除系数（距离 < far * 系数直接丢弃，防穿帮与双混）
#endif
#ifdef VOXY
/*
const int colortex16Format = RGBA16F;
const int colortex17Format = RGBA32F;
*/
const bool colortex16Clear = true;
const bool colortex17Clear = true;
#endif
const bool colortex0Clear      = false;                    // GI+AO 历史跨帧保留
const vec4 colortex1ClearColor = vec4(0.0, 0.0, 0.0, 0.0); // 显式清零（默认纯白会污染 bloom 边缘）
const bool colortex2Clear      = false;                    // GI+AO 重投影元数据跨帧保留
const bool colortex3Clear      = false;                    // TAA 历史跨帧保留
const bool colortex7Clear      = false;                    // 杂项槽位跨帧保留

// ---- 维度门控（NETHER / END 由维度入口定义）----
#if defined(NETHER) || defined(END)
#define DIM_NO_SHADOW       // 不渲染 / 采样阴影贴图
#define DIM_NO_ATMOSPHERE   // 不生成 / 采样大气 LUT 与云
#define DIM_NO_DIRECT_LIGHT // 无日月直射光
#endif
#ifdef NETHER
#define FOG_UNIFIED_COLOR   // 下界使用统一常量雾色
const vec3 DIMENSION_SKY_COLOR = vec3(0.020, 0.0045, 0.0035);
#elif defined(END)
const vec3 DIMENSION_SKY_COLOR = vec3(0.003, 0.002, 0.005);
#endif

// ---- 天空与大气（colortex7 左下角杂项簇布局 + Chapman 解析散射）----
// colortex7 texel 布局：[0,180)² 上半球云天空盒 | 4px gutter（曝光/顺序标记 y=0、帧光 y=1..3、L1球谐天光 y=16..19、纯大气天光 y=20）| [184,384) 天空 LUT | [384,448) aerial LUT
const int   SKYBOX_LUT_SIZE        = 180;
const int   SKYVIEW_LUT_W          = 200;
const int   SKYVIEW_LUT_H          = 100; // 日 / 月上下半区各 200×100
const int   SKYVIEW_LUT_ORIGIN_X   = SKYBOX_LUT_SIZE + 4;
const int   AERIAL_LUT_ORIGIN_X    = SKYVIEW_LUT_ORIGIN_X + SKYVIEW_LUT_W;
const ivec2 EXPOSURE_TEXEL          = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 0);
const ivec2 PASS_ORDER_MARKER_TEXEL = ivec2(SKYVIEW_LUT_ORIGIN_X - 1, 0);
const ivec2 FRAME_DIRECT_LIGHT_TEXEL = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 1);
const ivec2 FRAME_SUN_DISK_TEXEL     = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 2);
const ivec2 FRAME_MOON_DISK_TEXEL    = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 3);
const ivec2 AMBIENT_SH0_TEXEL        = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 16);
const ivec2 AMBIENT_SHX_TEXEL        = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 17);
const ivec2 AMBIENT_SHY_TEXEL        = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 18);
const ivec2 AMBIENT_SHZ_TEXEL        = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 19);
const ivec2 AMBIENT_PURE_TEXEL       = ivec2(SKYVIEW_LUT_ORIGIN_X - 2, 20);

// Chapman r² 高斯密度散射模型（有效尺度高度 = H² / (2R)）
const float EARTH_RADIUS                     = 6360e3;
const float SKY_NO_HIT                       = 1e30; // 视线未命中行星哨兵距离
const float RAYLEIGH_SCALE_HEIGHT            = 320000.0;
const vec3  RAYLEIGH_SCATTERING_COEFFICIENTS = vec3(5.00e-6, 12.80e-6, 35.00e-6);
const float MIE_SCALE_HEIGHT                 = 110000.0;
const vec3  MIE_SCATTERING_COEFFICIENTS      = vec3(1.30e-6, 1.30e-6, 1.30e-6);
const vec3  MIE_EXTINCTION_COEFFICIENTS      = MIE_SCATTERING_COEFFICIENTS * 1.11;
const float OZONE_SCALE_HEIGHT_HIGH          = 620000.0; // 平流层差分臭氧壳层上/下标高
const float OZONE_SCALE_HEIGHT_LOW           = 480000.0;
const float OZONE_SHELL_NORM                 = 1.345686;
const vec3  OZONE_EXTINCTION_COEFFICIENTS    = vec3(1.35e-6, 5.20e-6, 1.20e-7);
const vec3  SOLAR_IRRADIANCE                 = vec3(218.0, 222.0, 226.0);
const float SKY_RAYLEIGH_ALT_CORRECTION      = 10000.0; // 高空瑞利透射率海拔修正（米）
const float DIRECT_TRANSMITTANCE_TAU_SCALE   = 0.56;    // 直射光 / 日盘光学深度缩放
const float SKY_TWILIGHT_ART_STRENGTH        = 0.38;    // 晨昏玫瑰紫过渡艺术调色强度
// 晴晨专用调色板（线性 RGB，近似单位相对亮度；强度 0 回退普通晨昏）
const float SKY_DAWN_STRENGTH        = 1.0;
const vec3  SKY_DAWN_CORE            = vec3(1.80, 0.85, 0.11);
const vec3  SKY_DAWN_AMBER           = vec3(2.74, 0.58, 0.055);
const vec3  SKY_DAWN_SLATE           = vec3(0.51, 0.83, 1.42);
const float SKY_DAWN_CLOUD_END       = 255000.0;
// 晴晨低日角与霞扇共享几何参数（天空 LUT、边界雾绕行与水面波光同源消费）
const float SKY_DAWN_LOW_SUN_START   = 0.028;
const float SKY_DAWN_LOW_SUN_END     = 0.175;
const float SKY_DAWN_FAN_SUN_MIN     = -0.032;
const float SKY_DAWN_FAN_SUN_RISE    = 0.002;
const float SKY_DAWN_FAN_SUN_FADE0   = 0.022;
const float SKY_DAWN_FAN_SUN_FADE1   = 0.145;
const float SKY_DAWN_FAN_H_MIN       = -0.042;
const float SKY_DAWN_FAN_H_RISE      = -0.005;
const float SKY_DAWN_FAN_H_FADE0     = 0.025;
const float SKY_DAWN_FAN_H_FADE1     = 0.24;
const float SKY_DAWN_FAN_OUTER_W0    = 0.052;
const float SKY_DAWN_FAN_OUTER_SLOPE = 1.65;
const float SKY_DAWN_FAN_DECAY       = 1.25;

const vec3  MOON_IRRADIANCE          = SOLAR_IRRADIANCE * vec3(0.871, 1.013, 1.228) * 5.0e-4;
const float SKY_BRIGHTNESS           = 1.0;
const float SKY_LIGHT_MIN_HEIGHT     = -0.15; // 光源低于此高度时 LUT 半区置黑且采样跳过
const float SKYVIEW_LUT_VALID_MARKER = 0.625; // LUT alpha 有效标记
const float SKY_ERFCX_EXP_MAX        = 80.0;  // erfcx 负支防溢出上限
const float SKY_AIRMASS_MAX          = 1e15;  // airMass 防溢出 / NaN 上限

// 将地平线以下的天空视线钳到地平线切线，保留暮光延展
#define SKY_CLAMP_TO_HORIZON
const float SKY_BELOW_HORIZON_DEPTH  = 0.45;
const float SKY_BELOW_HORIZON_DARKEN = 0.45;

// HG + Draine 混合 Mie 相函数（LUT 用柔和 g1，窄日晕由解析太阳补回）
const float MIE_PHASE_G1      = 0.76;
const float MIE_PHASE_G1_HALO = 0.862;
const float MIE_PHASE_G2      = 0.5069161813017329;
const float MIE_PHASE_A       = 250.0;
const float MIE_PHASE_W       = 0.24075857115188248;

// 各向同性多次散射近似
const float SKY_MS_STRENGTH      = 0.78;
const vec3  SKY_GROUND_ALBEDO    = vec3(0.10, 0.11, 0.08);
const float SKY_MS_DIR_BIAS      = 0.28;
const int   SKY_MS_SKY_BANDS     = 6;
const int   SKY_MS_GND_BANDS     = 2;
const int   SKY_MS_MIE_AZIMUTHS  = 6;
const int   SKY_MS_GND_AZIMUTHS  = 2;
const float SKY_MS_CAPTURE_MAX   = 0.9;

// 雨天天空调制（sky-view LUT 与 aerial LUT 共用）
const float SKY_RAIN_DESAT  = 0.87;
const float SKY_RAIN_DARKEN = 0.62;
const vec3  SKY_RAIN_TINT   = vec3(0.89, 0.95, 1.04);

// 夜空大气气辉（采样端叠加，白天早退）
const vec3  SKY_AIRGLOW_ZENITH    = vec3(0.00035, 0.00062, 0.00120);
const vec3  SKY_AIRGLOW_HORIZON   = vec3(0.00075, 0.00120, 0.00190);
const float SKY_AIRGLOW_SUN_MIN   = -0.18;
const float SKY_AIRGLOW_SUN_MAX   = 0.02;
const float SKY_AIRGLOW_RAIN_FADE = 0.65;

// ---- 太阳盘与解析日晕 ----
// 太阳盘视角半径（弧度）
#define SUN_DISK_RADIUS 0.0188 // [0.0094 0.0141 0.0188 0.0282]
const float SUN_DISK_SOFTEN     = 0.0015;
// 太阳盘亮度定标
#define SUN_DISK_BRIGHTNESS 450.0 // [150.0 300.0 450.0 700.0]
const float SUN_DISK_RAIN_FADE      = 1.0;
const float SUN_HALO_MAX_ANGLE      = 0.27;
const float SUN_HALO_FADE_ANGLE     = 0.105;
const float SUN_HALO_RAIN_FADE      = 1.0;
const float CELESTIAL_RAIN_FADE_END = 0.90; // 日月与日晕随雨势平滑归零的 rainStrength 上界

// ---- 月亮盘与星盘 ----
#define MOON_DISK
#ifdef MOON_DISK
const float MOON_DISK_RADIUS     = 0.0188;
const float MOON_DISK_SOFTEN     = 0.0015;
// 月盘亮度定标
#define MOON_DISK_BRIGHTNESS 250.0 // [125.0 250.0 500.0]
const float MOON_DISK_RAIN_FADE  = 1.0;
#endif

#define STARS
#ifdef STARS
const float STARS_GRID_SCALE    = 60.0;
// 星盘占格密度
#define STARS_DENSITY 0.15 // [0.08 0.15 0.3]
const float STARS_FALLOFF       = 8.0;
// 星点线性亮度峰值
#define STARS_BRIGHTNESS 0.3 // [0.15 0.3 0.6 1.2]
const float STARS_TWINKLE_SPEED = 2.0;
const float STARS_TWINKLE_DEPTH = 0.5;
const float STARS_RAIN_FADE     = 1.0;
const float STARS_FADE_LOW      = -0.25;
const float STARS_FADE_HIGH     = -0.05;
#endif

// ---- 云层（双层 2.5D 立体云 + 高空卷云，噪声绑定至 noisetex）----
#ifndef DIM_NO_ATMOSPHERE
#define CLOUDS_2D
#endif
#ifdef CLOUDS_2D
// 云层模式：0 = 2.5D 立体双层，1 = 极速纯 2D
#define CLOUDS_2D_STYLE 0 // [0 1]
const float CLOUDS_2D_HEIGHT            = 4000.0;
const float CLOUDS_2D_THICKNESS         = 780.0;
const float CLOUDS_2D_MAX_MARCH_LEN     = 2700.0;
const float CLOUDS_2D_CIRRUS_HEIGHT     = 9600.0;
// 云层覆盖率
#define CLOUDS_2D_COVERAGE 0.55 // [0.35 0.45 0.55 0.65 0.75]
const float CLOUDS_2D_COVERAGE_COMP     = -0.19;
const float CLOUDS_2D_COVERAGE_RAIN     = 0.98;
const float CLOUDS_2D_UV_SCALE          = 256.0;
const float CLOUDS_2D_SHEAR             = 0.008;
const float CLOUDS_2D_MACRO_SCALE       = 0.39;
const float CLOUDS_2D_WARP_SCALE        = 1.35;
const float CLOUDS_2D_DETAIL_SCALE      = 2.83;
const float CLOUDS_2D_MICRO_SCALE       = 5.47;
const float CLOUDS_2D_FINE_SCALE        = 10.61;
// 卷云在风向坐标系中按米采样，云带、羽丝和鱼鳞共享平移。
const vec2  CLOUDS_2D_CIRRUS_BAND_SIZE  = vec2(84000.0, 36000.0);
const vec2  CLOUDS_2D_CIRRUS_CELL_SIZE  = vec2(16500.0, 13200.0);
const vec2  CLOUDS_2D_CIRRUS_WISP_SIZE  = vec2(11300.0, 12800.0);
const mat2  CLOUDS_2D_WIND_ROT          = mat2( 0.8829476, -0.4694716, 0.4694716, 0.8829476);
const mat2  CLOUDS_2D_WARP_ROT          = mat2( 0.9271839,  0.3746066, -0.3746066, 0.9271839);
const mat2  CLOUDS_2D_DETAIL_ROT        = mat2( 0.80,  0.60, -0.60,  0.80);
const mat2  CLOUDS_2D_MICRO_ROT         = mat2(-0.36, -0.93295,  0.93295, -0.36);
const mat2  CLOUDS_2D_FINE_ROT          = mat2( 0.5446390, -0.8386706, 0.8386706, 0.5446390);
const float CLOUDS_2D_SPEED             = 0.0012;
const float CLOUDS_2D_WEATHER_CONTRAST  = 0.31;
const float CLOUDS_2D_FLOW_WARP         = 0.020; // 宏观气流弯曲幅度
const float CLOUDS_2D_SWIRL_WARP        = 0.014; // 云体中尺度涡旋扭曲幅度（baseUv 域）
const float CLOUDS_2D_DETAIL_WARP       = 0.032; // 细尺度棉絮轻度卷曲幅度（micro/fine 域）
const float CLOUDS_2D_EROSION           = 0.58;
const float CLOUDS_2D_DETAIL_SUN_OFFSET = 0.018; // 云冠棉絮向日微探针偏移（detailUv 域）
const float CLOUDS_2D_SIGMA             = 0.0068;
const float CLOUDS_2D_CIRRUS_STRENGTH   = 0.69;  // 高空卷云（鱼鳞卷积云 + 扭曲羽毛卷云）峰值不透明度
const float CLOUDS_2D_CIRRUS_DETAIL_START = 15500.0;
const float CLOUDS_2D_CIRRUS_DETAIL_END   = 45000.0;
const float CLOUDS_2D_CIRRUS_DIRECT_SCALE = 0.52;
const float CLOUDS_2D_CIRRUS_AMBIENT_SCALE = 1.05;
const float CLOUDS_2D_DETAIL_FADE_START = 11000.0;
const float CLOUDS_2D_DETAIL_FADE_END   = 34000.0;
const float CLOUDS_2D_FINE_FADE_START   = 9500.0;
const float CLOUDS_2D_FINE_FADE_END     = 21000.0;
const float CLOUDS_2D_PHASE_G1          = 0.58;
const float CLOUDS_2D_PHASE_G2          = -0.22;
const float CLOUDS_2D_PHASE_FWD_W       = 0.50;
const float CLOUDS_2D_SILVER_G          = 0.82;
const float CLOUDS_2D_SILVER_STRENGTH   = 0.12;
const float CLOUDS_2D_SUN_STEP_NEAR     = 310.0;
const float CLOUDS_2D_SUN_STEP_FAR      = 980.0;
const float CLOUDS_2D_LIGHT_DRIFT       = 3200.0;
const float CLOUDS_2D_SUN_OPTICAL_SCALE = 1.85;
const float CLOUDS_2D_DIRECT_SCALE      = 0.53;
const float CLOUDS_2D_AMBIENT_SCALE     = 1.18;
const float CLOUDS_2D_AERIAL_START      = 9000.0;
const float CLOUDS_2D_AERIAL_DENSITY    = 0.000054;
// colortex1 右侧云形状场槽位参数（128² texel，覆盖 360 km）
const int   CLOUDS_2D_FIELD_RES         = 128;
const float CLOUDS_2D_FIELD_WORLD       = 368640.0;
const float CLOUDS_2D_FAR_MELT_END      = 160000.0;
const float CLOUDS_2D_CIRRUS_FAR_END    = 230000.0;
// 云层亮度倍率（实际亮度 = CLOUDS_2D_BRIGHTNESS * CLOUDS_2D_BRIGHTNESS_BASE）
#define CLOUDS_2D_BRIGHTNESS 1.0 // [0.6 0.8 1.0 1.25 1.5]
const float CLOUDS_2D_BRIGHTNESS_BASE   = 0.50;
#endif

// ---- 边界雾与下界统一雾 ----
#if !defined(DIM_NO_ATMOSPHERE) || defined(FOG_UNIFIED_COLOR)
#define BOUNDARY_FOG
#endif
#ifdef BOUNDARY_FOG
const float BOUNDARY_FOG_START  = 0.70; // 起始距离（×far）
const float BOUNDARY_FOG_END    = 0.90; // 满强距离（×far）
const float BOUNDARY_FOG_ZENITH = 0.28; // 天顶淡出上沿（sin 仰角）
#endif

#ifdef FOG_UNIFIED_COLOR
const vec3  NETHER_FOG_COLOR        = DIMENSION_SKY_COLOR;
const float NETHER_AERIAL_DENSITY   = 1.0 / 48.0;
const float NETHER_AERIAL_FOG_START = 1.0 / 12.0;
const float NETHER_AERIAL_FOG_END   = 0.70;
#endif

// ---- 空气透视（Aerial Perspective）----
#if !defined(DIM_NO_ATMOSPHERE) || defined(FOG_UNIFIED_COLOR)
#define AERIAL_PERSPECTIVE
#endif
#ifdef AERIAL_PERSPECTIVE
const int   AERIAL_LUT_W          = 64;
const int   AERIAL_LUT_H          = 48;
const int   AERIAL_LUT_SLICES     = 4; // 3 档有限等效距离 + 末档无穷远
const float AERIAL_DIST_SLICES[3] = float[3](1024.0, 4096.0, 16384.0);
// 等效距离放大倍数（控制中远距空气透视强度）
#define AERIAL_DIST_SCALE 7.111111 // [3.556 7.111111 14.222 28.444]
const float AERIAL_RAIN_BOOST     = 2.0;
const float AERIAL_FOG_START      = 1.0 / 6.0;
const float AERIAL_FOG_END        = 0.70;
#endif

// ---- 信标、材质标记与方块 ID ----
const float ALPHA_BEACON_CORE    = 254.1 / 255.0;
const float BEACON_CORE_EMISSIVE = 240.0 / 255.0;

// colortex4 albedo.a 8-bit 材质槽位（0=无, 251=植被, 252/253=远景 LOD）
#ifdef LOD_ACTIVE
const float MATERIAL_LOD            = 252.0 / 255.0;
const float MATERIAL_LOD_VEGETATION = 253.0 / 255.0;
#endif
const float MATERIAL_NONE       = 0.0;
const float MATERIAL_VEGETATION = 251.0 / 255.0;

// 与 shaders/block.properties 保持同步：8=水；31/10175/11175/18/10176=植被五族（material.glsl）
const float BLOCK_WATER = 8.0;

// ---- 植物晃动 ----
#define WAVING_PLANTS
const float WAVING_RATE       = 1.0;
// 矮草 / 花 / 农作物幅度倍率（仅上顶点）
#define WAVING_SHORT_AMPLITUDE 1.0 // [0.5 1.0 1.5 2.0]
// 双高植物幅度倍率
#define WAVING_TALL_AMPLITUDE 0.4 // [0.2 0.4 0.8 1.2]
// 树叶 / 藤蔓幅度倍率（含竖直分量）
#define WAVING_LEAVES_AMPLITUDE 0.4 // [0.2 0.4 0.8 1.2]
const float WAVING_NOISE_SCALE = 1.0;
const float WAVING_SLOW_SCALE  = 0.026; // noisetex.r（3.67 cyc/tile）对应约 10.5 格慢摆周期
const float WAVING_FAST_SCALE  = 0.038; // noisetex.g（10.15 cyc/tile）对应约 2.6 格快摆周期
const float WAVING_GUST_SCALE  = 0.0012; // noisetex.g（10.79 cyc/tile）对应顺风 ~26 格 / 横风 ~77 格阵风带（约 4~6 秒一阵）
const mat2  WAVING_FAST_ROT    = mat2(0.80, -0.60, 0.60, 0.80);
const float WAVING_DISTANCE          = 60.0;
const float WAVING_FADE_RANGE        = 10.0;
const float WAVING_SHADOW_DISTANCE   = 32.0; // 阴影侧晃动上限（超距 2 cm 摆幅 < 0.2 阴影纹素，平滑收束）
const float WAVING_SHADOW_FADE_RANGE = 8.0;
const mat2  WAVING_GUST_ROT    = mat2(0.900447, -0.434966, 0.434966, 0.900447);
const float WAVING_GUST_SPEED  = 12.0;

// ---- Bloom ----
// 泛光合成强度（tonemap 前能量守恒线性混合）
#define BLOOM_STRENGTH 0.075 // [0.0 0.04 0.075 0.12 0.18]
const float BLOOM_UW_STRENGTH_MULT = 4.5;  // 水下泛光倍率（能量守恒 mix 下强化水体散射柔光）
const float BLOOM_UW_STRENGTH_MAX  = 0.65; // 水下泛光混合比上限（防高档位过度失焦）
const float BLOOM_BLUR_STEP        = 1.0;
const float BLOOM_UPSAMPLE_RADIUS  = 1.0;
// 逐级上采样 mix 系数（tile0~4 混入更粗级的比例），等效 6 级权重 (0.70, 0.85, 0.95, 1.05, 1.15, 1.30) / 6.0，每级保持能量守恒
const float BLOOM_UPSAMPLE_MIX[5]  = float[5](
    5.30 / 6.00, 4.45 / 5.30, 3.50 / 4.45, 2.45 / 3.50, 1.30 / 2.45
);

// ---- Tonemap 与色彩滤镜 ----
// 色调映射算子：0=AgX, 1=Filmic, 2=ACES, 3=Hable, 4=OpenDRT
#define TONEMAP 4 // [0 1 2 3 4]
// OpenDRT 官方风格预设：0=Standard, 1=Arriba, 2=Sylvan, 3=Colorful, 4=Aery, 5=Dystopic, 6=Umbra, 7=Base
#define OPENDRT_LOOK 0 // [0 1 2 3 4 5 6 7]
#define AGX_LOOK 1 // [0 1]
const float AGX_EXPOSURE       = 0.71;
const float AGX_MID_GRAY       = 0.18;
const float AGX_MIN_EV         = -10.0; // 相对 0.18 中灰的 EV 下限（须 < 0）
const float AGX_MAX_EV         = 6.5;   // 相对 0.18 中灰的 EV 上限（须 > 0）
const float AGX_CONTRAST_SLOPE = 2.4;
const float AGX_TOE_POWER      = 1.5;
const float AGX_SHOULDER_POWER = 1.5;
const float AGX_CURVE_GAMMA    = 2.4;
const float AGX_POST_HUE_MIX   = 0.4;   // Blender 4.0 形成后色相混合比（保留 60% 形成前色相）
const float ACES_ADDITIVE      = 1.03;
const float FILMIC_ADDITIVE    = 0.12;
const float HABLE_ADDITIVE     = 2.15;
const float HABLE_WHITE_POINT  = 16.29;

// 色彩滤镜（tonemap 前线性域，1.0 为直通）
#define COLOR_BRIGHTNESS 1.0 // [0.6 0.8 0.9 1.0 1.1 1.2 1.4]
#define COLOR_CONTRAST   1.0 // [0.6 0.8 0.9 1.0 1.1 1.2 1.4]
#define COLOR_SATURATION 1.0 // [0.0 0.4 0.6 0.8 1.0 1.2 1.4 1.6]
const float COLOR_CONTRAST_PIVOT = 0.18;

// ---- RCAS 锐化（SR 接管时在 final 消费点自动跳过）----
#define RCAS
#ifdef RCAS
// 锐化档位（stops，0.0 最锐）
#define RCAS_SHARPNESS 0.5 // [0.0 0.5 1.0 1.5 2.0]
#define RCAS_DENOISE
const float RCAS_SURROGATE_K = 1.0; // 感知域代理曲线锚点 x/(x+k)
#endif

// ---- 自动曝光 ----
const float AUTO_EXPOSURE_RATE          = 2.0;
const float AUTO_EXPOSURE_KEY_VALUE     = 0.18;
// 测光亮度下限（曝光上限 = KEY / BASE，调大则夜晚更暗）
#define AUTO_EXPOSURE_BASE_LUMINANCE 0.01 // [0.005 0.01 0.02 0.04]
const float AUTO_EXPOSURE_MIN_LUMINANCE = 0.00025;
const int   EXPOSURE_SAMPLE_COUNT       = 16;
const vec2  EXPOSURE_SAMPLE_KERNEL[16]  = vec2[16](
    vec2(0.063, 0.061), vec2(0.302, 0.106), vec2(0.574, 0.038), vec2(0.811, 0.152),
    vec2(0.148, 0.306), vec2(0.421, 0.273), vec2(0.687, 0.342), vec2(0.934, 0.289),
    vec2(0.091, 0.537), vec2(0.356, 0.618), vec2(0.609, 0.555), vec2(0.873, 0.641),
    vec2(0.219, 0.766), vec2(0.473, 0.824), vec2(0.742, 0.779), vec2(0.951, 0.898)
);

// ---- TAA / TAAU ----
// 有效历史固定混合基线（删宏切自适应混合）
#define TAA_FIXED_BLEND

// TAA 诊断视图（不进菜单）：0=正常, 1=深度置信, 2=当前帧权重, 3=总钳制, 4=极值盒, 5=方差盒
#define TAA_DEBUG_VIEW 0 // [0 1 2 3 4 5]
const float TAA_DEBUG_CLIP_GAIN = 16.0;

// TAAU 历史钳制与深度验证开关（源码诊断 A/B）
#define TAAU_HISTORY_RAW_BOUNDS
#define TAAU_HISTORY_COMPONENT_CLAMP
#define TAAU_HISTORY_BOUND_SLACK
const float TAAU_HISTORY_MARGIN_SCALE = 0.03;
const float TAAU_HISTORY_MARGIN_FLOOR = 0.003;
const float TAAU_HISTORY_MARGIN_MAX   = 0.02;

#define TAAU_DEPTH_RANGE_CLIP
const float TAA_DEPTH_LINEAR_REL_TOL = 0.02;
const float TAA_DEPTH_LINEAR_ABS_TOL = 0.05;

const ivec2 taaCrossOffsets[4] = ivec2[4](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1));
const float TAA_MOTION_LOW             = 0.5;
const float TAA_MOTION_HIGH            = 8.0;
const float TAA_RECTIFY_STABLE         = 0.35;
const float TAA_RECTIFY_CHANGE_LOW     = 0.05;
const float TAA_RECTIFY_CHANGE_HIGH    = 0.25;
const float TAAU_EDGE_CONTRAST_LOW     = 0.08;
const float TAAU_EDGE_CONTRAST_HIGH    = 0.25;
const float TAAU_EDGE_CLIP_GAMMA       = 2.0;
const float TAAU_CONFIDENCE_POWER      = 1.0;
const float TAA_JITTER_SCALE           = 1.0;
// Halton(2,3) 16 相位抖动表（±0.5 渲染纹素；原生 TAA 取前 8 相位，TAAU 用满 16 相位提升细镂空覆盖精度）
const vec2 TAA_JITTER_SAMPLES[16] = vec2[16](
    vec2( 0.0,      -0.16666667), vec2(-0.25,      0.16666667),
    vec2( 0.25,     -0.38888889), vec2(-0.375,    -0.05555556),
    vec2( 0.125,     0.27777778), vec2(-0.125,    -0.27777778),
    vec2( 0.375,     0.05555556), vec2(-0.4375,    0.38888889),
    vec2( 0.0625,   -0.46296296), vec2(-0.1875,   -0.12962963),
    vec2( 0.3125,    0.20370370), vec2(-0.3125,   -0.35185185),
    vec2( 0.1875,   -0.01851852), vec2(-0.0625,    0.31481481),
    vec2( 0.4375,   -0.24074074), vec2(-0.46875,   0.09259259)
);
const float TAA_HISTORY_SHARPNESS   = 0.6;
const float TAA_HIST_RING_LOW       = 0.45; // Catmull-Rom 历史抗振铃钳制起点（常规纹理零损失）
const float TAA_HIST_RING_HIGH      = 0.75; // Catmull-Rom 历史抗振铃钳制终点
const float TAA_CLIP_GAMMA          = 2.0;
const float TAA_CLIP_DISTANCE_GAIN  = 5.0;
const float TAA_OFFCENTER_REJECTION = 0.15;
const float TAA_BLEND_BASE          = 0.03;
const float TAA_BLEND_MOTION        = 0.012;
const float TAA_BLEND_DISOCCCLUSION = 0.4;
const float TAA_BLEND_MIN           = 0.01;
const float TAA_BLEND_HAND_MIN      = 0.1;
const float TAA_HAND_DEPTH          = 0.56;    // 手部 NDC 深度分界（TAA 与 SS 阴影共用）
const float TAA_DEPTH_SENTINEL      = 65504.0; // 半精度天空深度哨兵

#define TAAU
#ifdef TAAU
// 渲染分辨率缩放比例 S
#define RENDER_SCALE 0.7 // [0.5 0.6 0.7 0.8 0.9 1.0]
const float TAAU_KERNEL_BIAS           = 1.35;  // 3x3 径向支撑，须在 [4/3, sqrt(2)) 内
const float TAAU_BLEND_BASE            = 0.03;
// 极端高对比重建回退与 9-tap Top-3 孤立高亮噪点压制
const float TAAU_RECON_CONTRAST_LOW    = 0.45;  // 高对比向正权双线性回退起点（保留常规纹理 Lanczos 锐度）
const float TAAU_RECON_CONTRAST_HIGH   = 0.80;  // 高对比向正权双线性回退终点
const float TAAU_FIREFLY1_LOW          = 0.18;  // 1 纹素孤立高亮噪点（max1-max2）起压阈值
const float TAAU_FIREFLY1_HIGH         = 0.45;  // 1 纹素孤立高亮噪点满压阈值
const float TAAU_FIREFLY1_PAD          = 0.02;  // 1 纹素孤立噪点压回次亮值之上的保留余量
const float TAAU_FIREFLY2_LOW          = 0.25;  // 2 纹素细缝高亮尖峰（max1-max3）起压阈值
const float TAAU_FIREFLY2_HIGH         = 0.55;  // 2 纹素细缝高亮尖峰满压阈值
const float TAAU_FIREFLY2_PAD          = 0.06;  // 2 纹素细缝尖峰压回第三亮值之上的保留余量
const float TAAU_FIREFLY2_STRENGTH     = 0.88;  // 2 纹素细缝尖峰压缩强度（保留微弱透光感）
// 静止细镂空稳态保护与运动去拖影门控
const float TAAU_FLICKER_CONTRAST_LOW  = 0.35;  // 高对比细镂空防闪烁起效对比度下限
const float TAAU_FLICKER_CONTRAST_HIGH = 0.70;  // 高对比细镂空防闪烁满强对比度上限
const float TAAU_FLICKER_DAMP_GAIN     = 1.5;   // 静止高对比细镂空混合权重衰减系数
const float TAAU_FLICKER_JUMP_GAIN     = 2.2;   // 静止帧间亮度跳变抑制增益
const float TAAU_STILL_MOTION_LOW      = 0.02;  // 纯静止像素速度门控下限（px/frame）
const float TAAU_STILL_MOTION_HIGH     = 0.20;  // 纯静止像素速度门控上限（移动即恢复 100% 硬钳制与全额重置）
const float TAAU_STILL_CAM_SQ_LOW      = 1e-6;  // 纯静止相机位移平方下限（0.001 格）
const float TAAU_STILL_CAM_SQ_HIGH     = 1e-4;  // 纯静止相机位移平方上限（0.010 格，前进中心立即退出静止保护）
const float TAAU_SUBPIXEL_CLAMP_MIN    = 0.20;  // 纯静止高对比细镂空软钳制下限
const float TAAU_EDGE_DEPTH_RESET_MIN  = 0.35;  // 纯静止高对比边缘深度失配温和重置下限
const float TAAU_MOTION_TIGHT_LOW      = 0.20;  // 运动收紧历史盒与抬升混合权重的速度起点（px/frame）
const float TAAU_MOTION_TIGHT_HIGH     = 2.0;   // 运动收紧历史盒与抬升混合权重的速度终点（px/frame）
const float TAAU_BLEND_MOTION_MAX      = 0.10;  // 常规区域运动混合权重上限（消除移动拖影）
const float TAAU_BLEND_EDGE_MOTION_MAX = 0.055; // 极端高对比细镂空运动混合权重上限（兼顾去拖影与防闪）
const float TAAU_BLEND_CLIP_MAX        = 0.16;  // 常规区域历史被显著裁剪时的快速刷新权重上限
#endif

// ---- SR 超分模组接管（由 superresolution.v3.json 注入宏驱动）----
#if defined(SR_INSTALLED) && defined(SR_SHOULD_APPLY_SCALE) && SR_SHOULD_APPLY_SCALE == 1
#define SR_UPSCALE
#endif
#if defined(SR_UPSCALE) && defined(SR_IRIS_EXT_VELOCITY) && SR_IRIS_EXT_VELOCITY == 1
#define SR_ENTITY_VELOCITY
#endif
// 派生渲染比例（不重定义 RENDER_SCALE 本名，避免旧 OptiFine 选项扫描器误绑）
#ifdef SR_UPSCALE
#define EFFECTIVE_RENDER_SCALE SR_RENDER_SCALE_FACTOR
#elif defined(TAAU)
#define EFFECTIVE_RENDER_SCALE RENDER_SCALE
#endif

// ---- 光照 ----
const float TIME_NOON_RAMP              = 20.0; // 太阳过地平线淡入斜率
const float TIME_NIGHT_RAMP             = 40.0; // 月亮过地平线淡入斜率
const float SKY_AMBIENT_BRIGHTNESS      = 4.5;
const float SKY_AMBIENT_MULTI_SCALE     = 0.62;
const float SKY_AMBIENT_SIDE_SCALE      = 0.73; // 竖直面天空盒半球环境光对称标定（日 / 夜同权）
const float SURFACE_AMBIENT_SUN_BOUNCE  = 0.015; // 地表环境光中的阳光间接反弹比重（RSM 覆盖区内由真实反弹替代）
const vec3  DAY_SKY_AMBIENT             = vec3(6.4, 8.9, 17.6);     // LUT 无效时的回退天光
const vec3  NIGHT_SKY_AMBIENT           = DAY_SKY_AMBIENT * 5.0e-4;
const vec3  TORCHLIGHT_COLOR            = vec3(1.12, 0.48, 0.17) * PI;
const float TORCHLIGHT_NEAR_SCALE       = 1.30;
const float TORCHLIGHT_FLOOR_SCALE      = 0.02;
const float FORWARD_LIGHTMAP_BRIGHTNESS = 3.0; // 前向轻量半透明亮度补偿
// 天气（雨 / 雪，gbuffers_weather）：纠正原版蓝雨贴图线性化后的高饱和偏色与过亮/过实观感
const float WEATHER_RAIN_BLUE_LOW       = 0.10;
const float WEATHER_RAIN_BLUE_HIGH      = 0.24;
const float WEATHER_RAIN_DESAT          = 1.00;
const vec3  WEATHER_RAIN_TINT           = vec3(0.95, 0.98, 1.00);
const float WEATHER_RAIN_BRIGHTNESS     = 1.50;
const float WEATHER_SNOW_BRIGHTNESS     = 1.15;
const float WEATHER_RAIN_ALPHA          = 0.55;
const float WEATHER_SNOW_ALPHA          = 0.85;

// 全黑环境最低可见地板（按维度区分）
#ifdef NETHER
const vec3 MIN_AMBIENT = vec3(0.0080, 0.0030, 0.0020);
#elif defined(END)
const vec3 MIN_AMBIENT = vec3(0.0040, 0.0035, 0.0060);
#else
const vec3 MIN_AMBIENT = vec3(0.0035, 0.0040, 0.0055);
#endif
#ifdef END
const vec3 END_SKY_AMBIENT = PI * DIMENSION_SKY_COLOR;
#endif

// 直射天光门（陆地防止洞穴 / 深室内超距漏光；水下浅中水保通透、深水随天光平滑衰减）
const float DIRECT_SKYLIGHT_GATE_LOW  = 0.05;
const float DIRECT_SKYLIGHT_GATE_HIGH = 0.10;
const float DIRECT_SKYLIGHT_UW_LOW    = 0.0;
const float DIRECT_SKYLIGHT_UW_HIGH   = 0.65;
const float DIRECT_SKYLIGHT_GATE_EPS  = 1e-6;

// ---- 表面材质与视差（labPBR + 平滑/体素视差 + 视差自阴影）----
// 资源包 labPBR 材质贴图（开启后采样 normals/specular 并构造片元 TBN；原版材质关闭可省 2/3 图集带宽与 TBN 开销）
//#define PBR_MATERIALS

// 视差映射（需开启 PBR_MATERIALS；支持平滑视差含法线平滑与体素视差）
//#define PARALLAX_MAPPING
// 视差模式：0=平滑视差（同步平滑法线），1=体素视差
#define PARALLAX_TYPE 0 // [0 1]
// 视差深度（相对方块宽度，0.25 对齐 labPBR 1.3 标准 25% 深度）
#define PARALLAX_HEIGHT 0.25 // [0.05 0.10 0.15 0.20 0.25 0.35 0.50]
// 视差采样步数（平滑控制切片数，体素按 2x 映射最大穿格步数）
#define PARALLAX_SAMPLES 24 // [16 24 32 48 64]
// 视差有效距离（格，0.5x 起平滑淡出）
#define PARALLAX_DISTANCE 32.0 // [16.0 24.0 32.0 48.0 64.0]
// 平滑视差高度斜坡法线融合强度
#define PARALLAX_NORMAL_STRENGTH 0.5 // [0.0 0.25 0.5 0.75 1.0]
// 视差自阴影（仅主世界直射光生效）
#define PARALLAX_SHADOW
// 视差自阴影步数
#define PARALLAX_SHADOW_SAMPLES 8 // [6 8 12 16]
// 视差自阴影柔和度
#define PARALLAX_SHADOW_SOFTNESS 1.0 // [0.5 1.0 1.5 2.0]

// 内部派生宏（须使用裸 #ifdef 引用选项名，确保 Iris / OptiFine 扫描器识别为布尔开关；不得用于门控 DRAWBUFFERS / shaders.properties）
#ifdef PARALLAX_MAPPING
#ifdef PBR_MATERIALS
#define PARALLAX_ACTIVE
#endif
#endif
#ifdef PARALLAX_SHADOW
#if defined(PARALLAX_ACTIVE) && !defined(DIM_NO_DIRECT_LIGHT)
#define PARALLAX_SHADOW_ACTIVE
#endif
#endif

const float PARALLAX_HEIGHT_MIN        = 0.5 / 255.0;
const float PARALLAX_HEIGHT_TOP        = 254.5 / 255.0;
const float PARALLAX_VIEW_Z_MIN        = 0.12;
const float PARALLAX_LIGHT_Z_MIN       = 0.10;
const float PARALLAX_SMOOTH_FP_LOW     = 0.75;  // 平滑法线近景双线性 -> 远景硬件 Mip 过渡起点（纹素/像素）
const float PARALLAX_SMOOTH_FP_HIGH    = 1.50;  // 平滑法线过渡终点（纹素/像素）
const float PARALLAX_VOXEL_FP_LOW      = 1.25;  // 体素视差远景足迹收束起点（纹素/像素）
const float PARALLAX_VOXEL_FP_HIGH     = 2.25;  // 体素视差远景足迹跳过终点（纹素/像素）
const float PARALLAX_VOXEL_GRAZE_END   = 0.25;  // 体素侧壁掠视法线平滑回退上沿（NdotV）
const float PARALLAX_SHADOW_OCC_MAX    = 250.0; // colortex4.g 低 8-bit 视差遮蔽量化上限（0=无遮蔽, 1..250=遮蔽, 251..253=植被/LOD）
const float NORMAL_MICRO_AO_STRENGTH   = 0.20;  // labPBR normals.b 微 AO 轻微叠加权重（防凹槽过度发黑）

// 直射 GGX 高光（开启 PBR_MATERIALS 时消费 labPBR 高光贴图，关闭时按默认漫粗糙度解析求值）
#define DIRECT_SPECULAR
#define DIRECT_SPECULAR_STRENGTH 1.0 // [0.5 1.0 1.5]
const float SPECULAR_ALPHA_MIN = 0.002;

// 植被次表面散射（弱化 cos(N, L) 让明暗以阴影主导，同时保留柔和背光梯度 + 轻度阴影软化）
#define VEGETATION_SSS_STRENGTH 0.5 // [0.0 0.25 0.5 0.75 1.0]
const float SSS_BACK_NDL         = 0.62; // 软背光曲线在正背光处（ndl=-1）的相对受光比（向光 1.0 -> 正背光 0.62）
const float SSS_FLAT_BLEND_MAX   = 0.95; // 满档位向软背光曲线的混合上限（不完全抹平，保留背光层次）
const float SSS_UNDERWATER_SCALE = 0.65; // 水下混合收敛（保留背光通透同时防泛荧光绿）
const float SSS_SOFT_RADIUS_MAX  = 1.0;

// ---- 阴影贴图与水焦散 ----
// 阴影贴图分辨率
const int   shadowMapResolution      = 2048;  // [1024 2048 4096]
// 阴影覆盖半径（米）
const float shadowDistance           = 128.0; // [64.0 96.0 128.0 192.0 256.0]
const float shadowDistanceRenderMul  = 1.0;
const float entityShadowDistanceMul  = 0.25;  // 实体阴影距离倍率（默认 128 格档对应 32 格，中远景交由屏幕空间阴影补齐）
// 太阳轨迹倾角（度）
const float sunPathRotation          = -30.0; // [-40.0 -30.0 -20.0 -10.0 0.0 10.0 20.0 30.0 40.0]
const bool  shadowHardwareFiltering0 = true;  // shadowtex0 硬件 PCF
const bool  shadowHardwareFiltering1 = false; // shadowtex1 保留原始不透明深度（供 RSM 重建坐标，PCF 显式比较）
const bool  shadowtex1Mipmap         = false; // 禁用 shadow mipmap 生成，节省低配每帧开销
const bool  shadowcolor0Mipmap       = false;
const bool  shadowcolor1Mipmap       = false;
const bool  shadowcolor0Clear        = false; // 消费端以 shadowtex1 < 1.0 门控，免每帧清屏写带宽
const bool  shadowcolor1Clear        = false;
const float SHADOW_DISTORT_FACTOR    = 0.85;
const float SHADOW_DEPTH_SCALE       = 0.2;
const int   SHADOW_PCF_SAMPLES       = 12;
const int   SHADOW_PCF_SAMPLES_LOW   = 6;
const float SHADOW_PCF_LOW_TIER_TEXELS = 2.5;
// 预烘焙黄金螺旋 PCF 偏移（含径向分布 sqrt((i + 0.5) / N)，免去循环内每 tap sqrt）
// [0..11] = 12-tap 高档两批，[12..17] = 6-tap 低档单批，统一单循环查表避免 3 倍内联膨胀
const vec2 SHADOW_PCF_OFFSETS[SHADOW_PCF_SAMPLES + SHADOW_PCF_SAMPLES_LOW] = vec2[SHADOW_PCF_SAMPLES + SHADOW_PCF_SAMPLES_LOW](
    vec2( 0.204124145,  0.000000000),
    vec2(-0.260699267,  0.238821884),
    vec2( 0.039904201, -0.454687792),
    vec2( 0.328594540,  0.428593391),
    vec2(-0.603011395, -0.106664225),
    vec2( 0.571225035, -0.363366610),
    vec2(-0.191063595,  0.710747050),
    vec2(-0.364378997, -0.701589585),
    vec2( 0.790556672,  0.288710029),
    vec2(-0.822442486,  0.339492302),
    vec2( 0.396471625, -0.847236833),
    vec2( 0.292982445,  0.934074204),
    vec2( 0.288675135,  0.000000000),
    vec2(-0.368684439,  0.337745147),
    vec2( 0.056433063, -0.643025642),
    vec2( 0.464702855,  0.606122586),
    vec2(-0.852786893, -0.150845994),
    vec2( 0.807834192, -0.513877987)
);
const float SHADOW_RADIUS_BASE = 0.25;
const float SHADOW_RADIUS_DIST = 2.0;
const float SHADOW_BIAS_NORMAL = 0.05;
const float SHADOW_BIAS_DEPTH  = 0.00005;

// 水焦散（shadow pass 将水面深度写入 shadowcolor0.rg + 水标记 a=0.5，deferred1 采样 colortex3、composite2 采样 colortex5 的 3D 光学焦散纹理）
#define WATER_CAUSTICS
const float CAUSTICS_TILE_SIZE        = 7.4;    // 宏观大涌层平铺世界尺寸（格）
const float CAUSTICS_FINE_TILE_SIZE   = 3.5;    // 微观毛细层平铺世界尺寸（格，塑造粗细变化与细丝分叉）
const mat2  CAUSTICS_FINE_ROT         = mat2(0.9659258, 0.2588190, -0.2588190, 0.9659258); // +15° 错角旋转
const vec2  CAUSTICS_WIND_DIR         = vec2(0.5299193, 0.8480481); // 58° 主风向单位向量（与 waves.glsl 同轴）
const float CAUSTICS_DRIFT_SPEED      = 0.155;  // 宏观层顺风平移速率（平铺/秒，约 1.15 格/秒，原生满帧）
const float CAUSTICS_FINE_DRIFT_SPEED = 0.250;  // 微观层顺风平移速率（平铺/秒，约 0.88 格/秒，与大涌自然错速）
const float CAUSTICS_ANIM_SPEED       = 0.16;   // 32 帧共动色散形变速率（周/秒，零跳帧重影）
const float CAUSTICS_TEX_MAX          = 7.0;    // R8 sqrt 编码解码峰值（与离线烘焙一致）
const float CAUSTICS_DISPERSION       = 0.0024; // 真纹理 RGB 微色散 UV 偏移（浅滩显现、深水淡出）
const float CAUSTICS_FOCUS_DEPTH      = 0.85;  // 浅水焦散由零渐聚至满强的水深（格）
const float CAUSTICS_DEPTH_FADE       = 13.0;  // 深水焦散衰减特征水深（格）
const float CAUSTICS_DIST_FADE_START  = 28.0;  // 远距焦散柔和淡出起点（格）
const float CAUSTICS_DIST_FADE_END    = 68.0;  // 远距焦散淡出终点（格）
const vec3  WATER_SUN_ABSORPTION      = vec3(0.18, 0.045, 0.025); // 阳光穿透水柱的比尔-朗伯吸收系数（每格）
const float SHADOW_COLOR_WATER_A      = 0.5;
const float SHADOW_COLOR_WATER_TEST   = 0.75;
const float SHADOW_COLOR_RSM_SKY_BASE = 0.78;  // 不透明 RSM 天光掩码打包下界（> WATER_TEST 避免与水面标记冲突）
const float SHADOW_SOLID_RSM_MIP      = 3.0;   // 实心 RSM 颜色高 mip 采样（缩小地形图集工作集，提升 L1/L2 命中）
// 水焦散 HDR 重建亮度倍率
#define WATER_CAUSTICS_BOOST 2.0 // [1.5 2.0 2.8 3.6]

// ---- 屏幕空间追踪阴影（近距接触影 + 超距接管）----
#define SHADOW_SCREEN_SPACE
#ifdef SHADOW_SCREEN_SPACE
const int   SHADOW_SS_STEPS               = 8;
const int   SHADOW_SS_CONTACT_STEPS       = 4;
const float SHADOW_SS_START_BIAS_NEAR     = 0.01;
const float SHADOW_SS_START_BIAS_FAR      = 0.03;
const float SHADOW_SS_DEPTH_BIAS_ULPS     = 2.0;
const float SHADOW_SS_LENGTH_NEAR         = 1.2;
const float SHADOW_SS_LENGTH_FAR          = 10.0;
const float SHADOW_SS_LOD_LENGTH_SLOPE    = 0.06; // 超出有效阴影距离后的 LOD 射线长度增长斜率（米/米）
const float SHADOW_SS_STEP_QUAD_WEIGHT    = 0.85; // 渐进步进二次项权重（首步紧贴细节与 1 格台阶，末步保持长程覆盖）
const float SHADOW_SS_THICKNESS_NEAR      = 0.22;
const float SHADOW_SS_THICKNESS_FAR       = 10.0;
const float SHADOW_SS_THICKNESS_RAY_RATIO = 0.20; // 随射线长度保持的最小厚度窗比例，防止中近距步进跳过薄几何
const float SHADOW_SS_EDGE_START          = 0.75;
const float SHADOW_SS_EDGE_END            = 0.9;
const float SHADOW_SS_NEAR_BOUNDARY       = 0.7;
const float SHADOW_SS_HANDOVER            = 0.9;
const float SHADOW_SS_GATE                = 0.01;
// 屏幕空间阴影整体强度
#define SHADOW_SS_STRENGTH 1.0 // [0.5 0.75 1.0]
const float SHADOW_SS_FAR_SCALE           = 1.0;
#endif

// ---- 水面与水下雾 ----
#define WATER_FOG
#ifdef WATER_FOG
const vec3  WATER_FOG_COLOR             = vec3(0.08, 0.66, 0.82);
const float WATER_FOG_BIOME_MIX         = 0.28;
const float WATER_FOG_BIOME_SAT         = 0.80; // 群系水色温和色度收敛，维持清透基调
const float WATER_RAIN_DESAT            = 0.52; // 雨天水雾与透射吸收去饱和强度，避免阴雨天水面发蓝跳戏
const float WATER_FOG_SUN_SCALE         = 0.165;
const float WATER_UW_SUN_SCALE          = 0.042; // 启用体积光柱时压低无阴影前向漫散，保背光轮廓层次
const float WATER_UW_SUN_SCALE_NO_RAYS  = 0.075; // 关闭体积光柱时的水下日光散射回退
const float WATER_FOG_SKY_SCALE         = 0.235;
const float WATER_UW_SKY_SCALE          = 0.46;
const float WATER_FOG_TORCH_SCALE       = 0.06; // 水体方块光柔和散射（点亮灯火河道与地下湖）
const float WATER_FOG_BRIGHTNESS        = 1.0 / 24.0;
const float WATER_MIST_VISIBILITY       = 9.8;
const float WATER_FOG_TRANSMIT          = 0.59;
const float WATER_CREST_SKY_MIN         = 0.80; // 波谷天光轻度自遮蔽下限（保持俯视自然不发条纹）
const float WATER_CREST_SKY_MAX         = 1.25; // 波脊天光抬亮上限
// 水体前向次表面散射（Water SSS，柔和前向散射并在高空俯视与低日角掠射时衰减，避免青绿亮条）
#define WATER_SSS_STRENGTH 1.0 // [0.0 0.25 0.5 0.75 1.0 1.25 1.5 2.0]
const float WATER_SSS_BASE_SCALE        = 0.014;
const float WATER_SSS_DISTORT           = 0.45;
const float WATER_SSS_PHASE_G           = 0.42;
const float WATER_SSS_SUN_Y_SCALE       = 0.25;
// 水下雾满强视距（格）
#define WATER_UW_VISIBILITY 64.0 // [32.0 48.0 64.0 96.0 128.0]
const vec3  WATER_UW_SCATTER_COLOR      = vec3(0.055, 0.48, 0.78); // 清澈深青蓝水体散射基色（低红通道防背光发灰）
const vec3  WATER_UW_ABSORPTION         = vec3(0.24, 0.068, 0.038); // 水下比尔-朗伯光吸收系数（每格）
const float WATER_UW_FOG_BRIGHTNESS     = 1.0 / 30.0;
const float WATER_UW_DEPTH_GRAD_DOWN    = 0.30; // 朝下看海沟的深邃渐变下限
const float WATER_UW_DEPTH_GRAD_UP      = 1.35; // 朝上看水面的清亮渐变上限
const float WATER_UW_PHASE_G            = 0.60; // 水下前向散射 HG 系数
const float WATER_UW_SUN_PHASE_STRENGTH = 0.20; // 启用光柱时仅留柔和多次散射余晕，避免背光罩灰幕
const float WATER_UW_SUN_PHASE_NO_RAYS  = 0.55; // 关闭光柱时的前向散射光晕回退
const float WATER_UW_SURFACE_ABSORPTION = 4.5;  // 水下深处表面环境光温和吸收等效深度（格）
const float WATER_UW_SURFACE_BRIGHTNESS = 1.0;  // 水下表面亮度定标（避免浅滩过曝）
const float WATER_UW_ENV_LIGHT_SCALE    = 1.0 / 240.0;
const float WATER_UW_ENV_POWER          = 2.2;
const float WATER_UW_ENV_FLOOR          = 0.001;
const float WATER_DIFFUSE_STRENGTH      = 1.0;

// 水下焦散对齐体积光柱（20 步指数重要性分层采样 + 双层 Mie 相函数，仅水下启用、陆地零开销）
#define WATER_UW_GODRAYS
#ifdef WATER_UW_GODRAYS
const int   WATER_UW_GODRAYS_STEPS        = 20;
const float WATER_UW_GODRAYS_MAX_DIST     = 64.0;
const float WATER_UW_GODRAYS_STRENGTH     = 0.00058;
const float WATER_UW_GODRAYS_EXTINCT      = 0.075;
const float WATER_UW_GODRAYS_DEPTH_ATTEN  = 0.045;
const float WATER_UW_GODRAYS_PHASE_G1     = 0.15; // 超宽瓣：确保侧视与背向太阳方向光柱同样可见
const float WATER_UW_GODRAYS_PHASE_G2     = 0.85; // 窄前向瓣：聚焦太阳方向拉出更强高峰
const float WATER_UW_GODRAYS_PHASE_W1     = 0.62;
const float WATER_UW_GODRAYS_PHASE_W2     = 0.58;
const float WATER_UW_GODRAYS_PHASE_PEAK_K = 1.0 / 65.0; // 前向窄瓣平滑软限幅，避免正对太阳硬平顶
#endif
#endif

// 水波、视差、折射与反射
const float WAVE_SPEED               = 1.00;
const float WAVE_FREQUENCY           = 1.45;
// 水波幅度
#define WAVE_HEIGHT 0.2 // [0.1 0.2 0.4 0.6]
// 低频波浪粗糙度遮罩（让水面各处在平静与起伏间自然过渡）
#define WAVE_ROUGHNESS_MASK
const float WAVE_DISPERSION_SPEED        = 1.05; // 深水重力波色散基准速度（舒缓顺风推进）
const float WAVE_SHARPNESS               = 1.22; // 指数波脊系数（赋予风涌清晰波脊与宽阔波谷）
const float WAVE_DOMAIN_WARP             = 0.28; // 适度导数域推挤（柔和弯折涌浪波前）
const float WAVE_MACRO_WARP              = 0.85; // 大尺度风场流线坐标微弯系数（经噪声标准化放大后约 1~2 格柔和弯折）
const float WAVE_SLOPE_GAIN              = 1.46; // 混合波谱（风涌 + 各向异性毛细风纹）斜率总定标
const float WAVE_FILTER_LOW              = 0.20; // 平方域方向频率足迹带限起点（cycles/px）
const float WAVE_FILTER_HIGH             = 0.56; // 平方域方向频率足迹带限终点（cycles/px，奈奎斯特附近平滑归零）
const float WAVE_FAR_SLOPE_COMP          = 0.1; // 远景高频滤除后对剩余解析涌浪的温和斜率能量补偿强度
const float WAVE_FAR_SLOPE_COMP_FLOOR    = 0.20; // 远景斜率补偿的解析能量下限（封顶约 1.04x，防极远残余放大）
const float WAVE_FOOTPRINT_NDOTV_MIN     = 0.02; // 掠视纵向足迹反余弦下限
const float WAVE_SHORE_CALM_DEPTH        = 0.60; // 近岸浅滩波幅温和收敛水深（格）
const float WAVE_SHORE_CALM_MIN          = 0.65; // 近岸波幅保留下限
const float WATER_FALL_FLOW_SPEED        = 3.20; // 瀑布 / 竖直流面下坠流速（格/秒）
const float WAVE_REFL_BACK_SLOPE_SCALE   = 0.65; // 反射背坡自遮挡平滑压限系数（相对 NdotV）
const float WAVE_REFL_PARA_FILTER_LOW    = 0.32; // 反射纵向斜率轻柔化足迹起点（米）
const float WAVE_REFL_PARA_FILTER_HIGH   = 2.6; // 反射纵向斜率轻柔化足迹终点（米）
const float WAVE_REFL_PARA_FLOOR         = 0.56; // 远距纵向反射斜率下限（保留中远景波面明暗层次）
const float WAVE_REFL_LIFT_MIN           = 0.015; // 反射方向连续软抬升最小半径
const float WAVE_REFL_LIFT_SCALE         = 0.06;
const float WATER_REFL_FOG_ZENITH        = 0.14; // 反射专用地平线雾上沿（收窄以保留波面天空亮度梯度）
const float WATER_DEJIT_MIN_UPNESS       = 0.5;  // 陡坡 / 瀑布跳过去抖与视差的水平度阈值

#define WAVE_PARALLAX
#ifdef WAVE_PARALLAX
const int   WAVE_PARALLAX_STEPS_MIN    = 4;     // 俯视最小步进次数
const int   WAVE_PARALLAX_STEPS_MAX    = 8;     // 掠视最大步进次数（搭配循环外割线 + 1 步精修消除分层条纹）
const float WAVE_PARALLAX_HEIGHT       = 1.05;  // 满幅视差包络层厚基准（米）
const float WAVE_PARALLAX_AMP_SCALE    = 4.20;  // 波幅至视差层厚响应斜率（软饱和兼顾默认与巨浪档）
const float WAVE_PARALLAX_GRAZING_BIAS = 0.10;  // 掠角步进阻尼偏置（保留中景高度遮挡同时防地平线过拉伸）
const float WAVE_PARALLAX_MAX_SHIFT    = 2.20;  // 视差沿射线最大行程软上限（米）
const float WAVE_PARALLAX_SHORE_DEPTH  = 0.80;  // 浅岸视差平滑收束水深，避免岸边错位
const float WAVE_PARALLAX_ANGLE_LOW    = 0.015; // 极小掠角平滑收束视差位移（保留 4° 以上完整高度遮挡）
const float WAVE_PARALLAX_ANGLE_HIGH   = 0.07;
const float WAVE_PARALLAX_FP_LOW       = 0.50;  // 中远距足迹平滑收束视差位移（米）
const float WAVE_PARALLAX_FP_HIGH      = 1.25;
#endif

// 水面折射位移强度
#define WATER_REFRACTION_STRENGTH 0.8 // [0.2 0.5 0.8 1.2]
const float WATER_REFRACTION_MAX          = 0.036;
const float WATER_REFRACTION_DEPTH_FADE   = 1.0;  // 浅岸折射平滑衰减水深（格），消除岸边硬切缝
const float WATER_REFRACTION_MIN_OFFSET_SQ = 0.25; // 亚像素折射跳过阈值平方（0.5px，免远景二次深度采样）
const float WATER_BG_SNAPSHOT_HEADROOM    = 16.0; // colortex4 背景快照曝光归一化余量
const float WATER_REFRAT_IOR            = 1.333; // 真实水体折射率（Snell 临界角约 48.6°）
const float WATER_F0                    = 0.02;
const float WATER_UW_WAVE_SCALE         = 0.36; // 水下仰望水面波幅柔和系数（保波纹且免碎裂 Snell 窗）
const float WATER_UW_NORMAL_GRAZING     = 0.42; // 水下掠视 Snell 边缘法线柔化下限
const float WATER_UW_TIR_EDGE_LOW       = 0.84; // Snell 临界角柔化过渡起点（sin²θt）
const float WATER_UW_TIR_EDGE_HIGH      = 1.04; // Snell 临界角柔化过渡终点（sin²θt）
const vec3  WATER_UW_SNELL_RIM_TINT     = vec3(0.76, 0.96, 1.00); // Snell 窗口边缘柔和青蓝水膜
const float WATER_UW_REFL_DOWN_DIM      = 0.55; // 水下 TIR 朝深海方向的温和压暗下限
const float WATER_REFL_SKY_GATE_LOW     = 0.1;
const float WATER_REFL_SKY_GATE_GAMMA   = 2.2;

// 2D 屏幕空间反射（SSR）
const float WATER_SSR_SHORT_EDGE_STEPS       = 28.0;
const float WATER_SSR_INITIAL_STEP_SCALE     = 0.85;  // 渐进步进首步倍率（近距精细、远距快速跨屏）
const float WATER_SSR_STEP_GROWTH            = 1.30;  // 渐进步进每步步长增长倍率（12 步覆盖 2.26x 短边 > 16:9 对角线）
const int   WATER_SSR_MAX_STEPS              = 12;    // 渐进步进最大步数上限（3 批 4-way 预取）
const float WATER_SSR_MIN_FRESNEL            = 0.032; // 低于此 Fresnel 直接跳过 SSR 走天空回退
const float WATER_SSR_FRESNEL_FADE           = 0.055; // SSR 置信度平滑淡入上限 Fresnel
#define WATER_SSR_ADAPTIVE_STRIDE
const float WATER_SSR_STRIDE_ANGLE_LOW       = 0.45;
const float WATER_SSR_STRIDE_ANGLE_HIGH      = 0.85;
const float WATER_SSR_STRIDE_MAX_EXTRA       = 0.25;
const float WATER_SSR_DIST_STRIDE_START      = 18.0;  // 中远距海面 SSR 步距放宽起点（米，近岸保持 1.0x）
const float WATER_SSR_DIST_STRIDE_END        = 72.0;  // 中远距海面 SSR 步距放宽终点（米）
const float WATER_SSR_DIST_STRIDE_EXTRA      = 0.65;  // 远景最大额外步距倍率
const float WATER_SSR_ELEV_STRIDE_LOW        = 0.25;  // 朝天高仰角反射射线步距放宽起点（reflDirW.y）
const float WATER_SSR_ELEV_STRIDE_HIGH       = 0.65;  // 朝天高仰角反射射线步距放宽终点
const float WATER_SSR_ELEV_STRIDE_EXTRA      = 0.70;  // 朝天射线最大额外步距倍率（近岸保守收敛）
const float WATER_SSR_FAR_FADE_START         = 0.72;  // 远水边界雾区 SSR 平滑淡出起点（×boundaryFogDistance）
const float WATER_SSR_FAR_FADE_END           = 0.88;  // 远水边界雾区 SSR 跳过终点（×boundaryFogDistance）
#define WATER_SSR_SHORT_SEGMENT_SAMPLES
const float WATER_SSR_SHORT_SEGMENT_MIN_STEPS = 3.0;
const float WATER_SSR_HIT_TOLERANCE          = 0.1;
const float WATER_SSR_HIT_BIAS               = 1.0;
const float WATER_SSR_CONFIDENCE_START       = 0.65;
const float WATER_SSR_DIR_MIN_DOT            = 0.94;
const float WATER_SSR_EDGE_FADE_X            = 0.015; // 屏幕左右边缘倒影柔化宽度
const float WATER_SSR_EDGE_FADE_Y            = 0.03;  // 屏幕上下边缘倒影柔化宽度
#define WATER_SSR_DIR_TRUST
const float WATER_GLINT_EXP                  = 384.0;
const float WATER_GLINT_EXP_MIN              = 18.0;
const float WATER_GLINT_ROUGHNESS_SCALE      = 0.85; // 滤除波谱斜率方差转高光粗糙度系数
// 水面波光亮度
#define WATER_GLINT_BRIGHTNESS 1.0 // [0.5 1.0 2.0]

// ---- 全局光照与环境光遮蔽（RSM + GTAO，1/4 交错时域累积 + REBLUR 自适应递归降噪）----
// RSM 漫反射全局光照开关（关闭时 shadow_solid/cutout 退回纯深度 Early-Z，仅主世界生效）
#define RSM_GI
#ifdef RSM_GI
// Iris shadow.culling = reversed 的玩家周围免剔除半径（覆盖 32 格最大 RSM 半径 + 4 格余量）
const float voxelDistance            = 36.0;
#endif
// RSM 阴影空间采样数（4=核显极速, 8=默认均衡, 12=精细）
#define RSM_SAMPLES 8 // [4 8 12]
// RSM 物理搜索半径（格，在未扭曲阴影空间撒点后扭曲，不受相机距离与阴影距离影响）
#define RSM_RADIUS 20.0 // [8.0 14.0 20.0 26.0 32.0]
// RSM 间接光反弹强度
#define RSM_GI_STRENGTH 1.0 // [0.5 1.0 1.5 2.0]

// GTAO 屏幕空间环境光遮蔽开关（全维度生效：主世界 / 下界 / 末地）
#define GTAO
// GTAO 方位角切片数（每切片双向 3 步；1=极速 6 taps, 2=默认 12 taps, 3=精细 18 taps）
#define GTAO_SLICES 2 // [1 2 3]
// GTAO 环境光遮蔽强度
#define GTAO_STRENGTH 1.0 // [0.5 1.0 1.5]

// 内部激活派生宏（仅逻辑消费，不得用于门控 DRAWBUFFERS / shaders.properties）
#if defined(RSM_GI) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
#define RSM_ACTIVE
#endif
#if defined(RSM_ACTIVE) || defined(GTAO)
#define GI_AO_ACTIVE
#endif

const float RSM_BOUNCE_GAIN          = 1.35;  // 1-bounce 能量补偿（以 RSM_REF_RADIUS 为亮度基准）
const float RSM_REF_RADIUS           = 14.0;  // 跨半径亮度归一化基准半径（格）
const float RSM_REF_HEIGHT           = 4.0;   // 参考视角因子特征高度（格，水平+垂直墙综合）
const float RSM_DIST_BIAS_SQ         = 0.75;  // 1/(d^2 + bias) 防近距奇点萤火虫
const float RSM_NORMAL_OFFSET        = 0.15;  // 接收点沿法线微偏（格），避免同平面自采样过爆
const float RSM_BOUNCE_CAP           = 1.35;  // 归一化反弹反射率上限（防极端角落叠加溢出）
const float RSM_SKY_POWER            = 2.4;   // 接收点天光幂次调制（露天 1.0，窗边柔和漫入，室内深处平滑暗下防穿墙漏光）
const float RSM_VPL_SKY_HIGH         = 0.25;  // VPL 表面天光权重上限
const float RSM_FADE_START_FRAC      = 0.80;  // 接近有效阴影距离时的 RSM 淡出起点（×effShadowDist）
const float RSM_SKY_AMBIENT_SCALE_DOWN = 0.15; // RSM 覆盖区内朝下面天光基底倍率（压低假蓝地反，由真实彩色反弹主导）
const float RSM_SKY_AMBIENT_SCALE_SIDE = 0.60; // 完全外露立面的天光倍率
const float RSM_SKY_AMBIENT_SCALE_UP   = 0.55; // RSM 覆盖区内朝天面天光基底倍率（保留树荫蓝天冷光并柔和 0.8D~1.0D 过渡）
const int   RSM_FLUX_TILE_RES        = 128;   // colortex1 左下角预降采样线性 RSM Flux 槽位边长（64 KB 驻留 L1/L2）

// 每侧非均匀步进次数（固定 3-way 并发展开，与 rsm_gtao.glsl 编译期校验配对）
#define GTAO_STEPS 3
const float GTAO_RADIUS              = 2.2;   // GTAO 世界空间搜索半径（格）
const float GTAO_MIN_RADIUS_PX       = 4.0;   // 最小屏幕搜索半径（渲染像素）
const float GTAO_MAX_RADIUS_PX       = 84.0;  // 最大屏幕搜索半径（渲染像素，限制贴脸 Cache Miss）
const float GTAO_POWER               = 1.4;   // 线性域 GTAO 对比幂次（搭配多反弹近似保持柔和自然的墙角接触影）
const float GTAO_FADE_START          = 96.0;  // GTAO 观察距离淡出起点（格）
const float GTAO_FADE_END            = 160.0; // GTAO 观察距离淡出终点（格）
const float GTAO_BLOCK_AO_WEIGHT     = 0.60;  // 方块光受 AO 调制的柔和比重（非发光体洞穴/下界保留清晰接触暗角）

const float GI_MAX_HISTORY           = 24.0;  // 最大有效历史累积帧数
const float GI_TEMPORAL_DEPTH_REL    = 0.05;  // 重投影相对线性深度容差
const float GI_TEMPORAL_DEPTH_ABS    = 0.08;  // 重投影绝对线性深度容差（格）
const float GI_TEMPORAL_NORMAL_MIN   = 0.85;  // 重投影世界法线点积下限
const float GI_REBLUR_CONVERGE       = 14.0;  // GTAO 半径收束至最小值的参考累积帧数
const float GI_REBLUR_CONVERGE_GI    = 20.0;  // RSM GI 半径收束至最小值的参考累积帧数（线性缓降保低帧平滑）
const float GI_REBLUR_WORLD_MAX_GI   = 1.35;  // 解遮挡初帧 RSM GI 物理搜索半径（格）
const float GI_REBLUR_WORLD_MIN_GI   = 0.55;  // 收敛后 RSM GI 物理搜索半径（格，< 1 格墙厚防跨墙漏光）
const float GI_REBLUR_MAX_RADIUS_MIN = 18.0;  // 初帧 RSM GI 像素半径下限（@720p 渲染高度基准）
const float GI_REBLUR_MAX_RADIUS_MAX = 36.0;  // 初帧 RSM GI 像素半径上限（@720p 渲染高度基准）
const float GI_REBLUR_MIN_RADIUS_MIN = 9.5;   // 收敛 RSM GI 像素半径下限（@720p 渲染高度基准）
const float GI_REBLUR_MIN_RADIUS_MAX = 20.0;  // 收敛 RSM GI 像素半径上限（@720p 渲染高度基准）
const float GI_REBLUR_MAX_RADIUS_AO  = 2.4;   // 解遮挡初帧 GTAO 最大模糊半径（渲染像素，防抹平墙角）
const float GI_REBLUR_MIN_RADIUS_AO  = 1.15;  // 收敛后 GTAO 最小递归模糊半径（渲染像素，保底座锐度且覆盖紧邻像素）

// ---- 雨天地表湿滑（deferred6 清漆水膜法线压平 + SSR）----
#define WET_SURFACE
#ifdef WET_SURFACE
const float WET_SKY_LM_LOW        = 0.90;
const float WET_SKY_LM_HIGH       = 0.95;
const float WET_NOISE_LOW         = 0.0;
const float WET_NOISE_HIGH        = 0.7;
const float WET_NOISE_FLOOR       = 0.1;
const float WET_NOISE_SCALE       = 1.0 / 38.5; // noisetex.r(~10.5格) + .g(~3.8格) 单次采样合成双尺度水洼
const float WET_TOP_NORMAL_LOW    = -1.0;
const float WET_TOP_NORMAL_HIGH   = 1.0;
const float WET_FLAT_UP_LOW       = 0.50; // 湿滑水膜向世界 +Y 压平的朝上法线 Y 下限（保护竖直墙与体素侧壁）
const float WET_FLAT_UP_HIGH      = 0.85; // 湿滑水膜向世界 +Y 压平的朝上法线 Y 上限
const float WET_SSR_MIN_WETNESS   = 0.03;
const float WET_SSR_FADE_START    = 112.0; // 雨天湿滑 SSR 中远距淡出起点（格，防数千格 LOD 全屏 SSR 与水洼噪点）
const float WET_SSR_FADE_END      = 224.0; // 雨天湿滑 SSR 跳过终点（格）
#endif

#endif
