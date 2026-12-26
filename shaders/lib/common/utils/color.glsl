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

// 线性色域转换矩阵（Rec.709 与线性 sRGB 共用原色和 D65 白点）
const mat3 REC709_TO_REC2020 = mat3(
    0.6274039, 0.0690973, 0.0163914,
    0.3292830, 0.9195404, 0.0880133,
    0.0433131, 0.0113623, 0.8955953
);

const mat3 REC2020_TO_REC709 = mat3(
    1.6604910, -0.1245505, -0.0181508,
    -0.5876411, 1.1328999, -0.1005789,
    -0.0728499, -0.0083494, 1.1187297
);

// Rec.709 相对亮度
float rgbToLuma(vec3 linearRgb) {
    return dot(linearRgb, vec3(0.2126, 0.7152, 0.0722));
}

// RGB <-> HSV 转换（供 AgX 形成前后色相恢复使用）
vec3 rgbToHsv(vec3 color) {
    float maxChannel = max(color.r, max(color.g, color.b));
    float minChannel = min(color.r, min(color.g, color.b));
    float delta = maxChannel - minChannel;

    float hue = 0.0;
    if (delta > 0.0) {
        if (maxChannel == color.r) {
            hue = (color.g - color.b) / delta;
        } else if (maxChannel == color.g) {
            hue = (color.b - color.r) / delta + 2.0;
        } else {
            hue = (color.r - color.g) / delta + 4.0;
        }
        hue = fract(hue / 6.0);
    }

    float saturation = maxChannel > 0.0 ? delta / maxChannel : 0.0;
    return vec3(hue, saturation, maxChannel);
}

vec3 hsvToRgb(vec3 hsv) {
    vec3 hueRgb = clamp(
        abs(fract(hsv.x + vec3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0,
        0.0,
        1.0
    );
    return mix(vec3(1.0), hueRgb, hsv.y) * hsv.z;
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
