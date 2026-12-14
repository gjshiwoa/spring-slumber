// 颜色空间转换与亮度工具（无外部依赖）
#ifndef LIB_COLOR_GLSL
#define LIB_COLOR_GLSL

// sRGB -> 线性（gamma 2.2 的六阶多项式拟合，近零平切线，避免每像素 pow）
vec3 srgbToLinear(vec3 color) {
    return color * color * (0.489745929
                           + color * (1.603340030
                                     + color * (-2.710998662
                                               + color * (2.503631982 - 0.885719277 * color))));
}

// 线性 -> sRGB（gamma 1/2.2，用于最终输出矫正）
vec3 linearToSrgb(vec3 color) {
    return pow(color, vec3(1.0 / 2.2));
}

// Rec.709 相对亮度
float rgbToLuma(vec3 linearRgb) {
    return dot(linearRgb, vec3(0.2126, 0.7152, 0.0722));
}

// RGB <-> YCoCg 去相关变换，用于时域方差钳制与去噪统计
vec3 rgbToYCoCg(vec3 color) {
    return vec3(
        color.x * 0.25 + color.y * 0.5  + color.z * 0.25,
        color.x * 0.5  - color.z * 0.5,
       -color.x * 0.25 + color.y * 0.5  - color.z * 0.25
    );
}

vec3 yCoCgToRgb(vec3 color) {
    float yLessCg = color.x - color.z;
    return vec3(yLessCg + color.y, color.x + color.z, yLessCg - color.y);
}

#endif
