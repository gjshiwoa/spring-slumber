# 春眠

面向 OptiFine 和 Iris 的 Minecraft 光影包。当前版本采用 GNU GPL 第 3 版（GPL-3.0-only），完整条款见 [LICENSE](LICENSE)。第三方代码的原始署名和许可声明保留在相应源文件中。

## 色调映射

在「画质与后期」中选择色调映射。默认使用 OpenDRT，选择 AgX 后可单独调整 AgX 风格。

OpenDRT 查找表由 [Jed Smith 的 OpenDRT v1.1.0](https://github.com/jedypod/open-display-transform/blob/main/display-transforms/opendrt/OpenDRT.dctl)（GPLv3）适配生成。使用 Standard 风格、D65 白点、100 nit SDR 和线性 Rec.709 输入输出。最终的 sRGB 编码由光影包完成。

仓库已包含生成的 `shaders/textures/opendrt.dat`。如需重新生成，在安装了 NumPy 的 Python 3 环境中从仓库根目录运行以下命令。

```sh
python tools/bake_opendrt.py
```
