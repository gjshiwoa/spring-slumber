// 跨阶段 varying 声明宏：顶点阶段展开为 out，片段阶段展开为 in
#ifndef LIB_VARYING_IO_GLSL
#define LIB_VARYING_IO_GLSL

#ifdef STAGE_VERTEX
#define VARYING out
#else
#define VARYING in
#endif

#endif
