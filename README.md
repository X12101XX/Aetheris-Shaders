# Aetheris Shaders

[![CI & Release](https://github.com/X12101XX/Aetheris-Shaders/actions/workflows/ci.yml/badge.svg)](https://github.com/X12101XX/Aetheris-Shaders/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/X12101XX/Aetheris-Shaders)](https://github.com/X12101XX/Aetheris-Shaders/releases)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

专为现代 **Minecraft Java Edition（1.20.1 – 26.4.1+）**、**Iris Shaders（1.7 – 1.12.5+，完整支持 Vulkan 与 OpenGL 后端）** 与 **Sodium（0.6 – 0.9.4+）** 打造的高画质电影级光影包。

> 当前 **v1.0.1** 专注打磨**主世界（Overworld）**视觉效果与稳定性；下界与末地采用轻量原版透传管线，将在后续版本独立重制。

---

## 核心特性（v1.0.1）

- **混合世界空间光追反射 + 彩色漫反射全局光照（Hybrid RT + RSM GI）**
  - **世界空间 3D 阴影深度场光追反射（`RT_REFLECTIONS`）**：结合精确 3D 命中验证与可选 **SSR 加速层（`SSR_REFLECTIONS`）**，在水体、镜面水洼、金属与黑曜石上反射屏幕外建筑与地形，补充屏幕边缘缺失的反射。玩家保留地面投影，不出现在镜面倒影中。
  - 远景反射平滑过渡到环境光。世界空间追踪在 22–58 格之间淡出，屏幕空间追踪在 32–88 格之间淡出。雪面跳过屏幕空间接触阴影。
  - **反射阴影贴图彩色漫反射（`RT_GI`）**：强光照射彩色方块（羊毛、金块、草地、沙岩等）时，将方块本身的颜色柔和反射到周围墙面与地面。
- **物体投影与半透明方块柔影**
  - 水、半透明冰和玻璃共用阴影过滤。选择「物理变距柔影」或「极致变距柔影」时，遮挡物离表面越远，阴影边缘越柔和。选择「锐利硬阴影」可关闭柔化。
  - 方块和树影按世界坐标对齐，玩家投影单独补偿镜头位移。雪地和普通地面采用同一套连续加权采样，树叶与草木的镂空边缘按覆盖率投影。
  - 远处柔影使用 `colortex8`（RG16F）记录可见度和深度。只在前后帧深度接近、表面类型一致时混合，避免把水底投影带到水面。关闭 TAA 时也生效。
- **随天气和昼夜变化的多层云系**
  - `VOLUMETRIC_CLOUDS` 控制层云、层积云、积云与积雨云。雨天的强对流区可形成砧状云顶和下垂的乳状云底。
  - `PLANAR_CLOUDS` 控制中空的高积云、高层云、雨层云和荚状云，以及高空的卷云、卷积云与带日月晕的卷层云。晴天的鱼鳞云只在局部成片出现，偶尔能看到层叠荚状云。晨昏可见珠母云，入夜可见银蓝色夜光云。
  - 两个开关可独立使用。云层高度按游戏尺度压缩，中高层分别在 `CLOUD_ALTITUDE` 上方 240 和 560 格。低画质预设仅开启中高层。
- **3D 立体体积雾与丁达尔光柱（`VOLUMETRIC_FOG` & `VOLUMETRIC_LIGHT`）**
  - 带逐点阴影受光散射、彩色玻璃透光、山谷晨雾与无缝地平线融合的 3D 体积雾（可关闭以回退轻量级解析高度雾）。
- **群系专属物理水体（`BIOME_WATER`）**
  - 基于原版平滑群系水色自动区分暖海琉璃青、温海蔚蓝、沼泽/红树林浑绿与寒海/冻洋深靛，搭配 4 层按像素覆盖范围过滤的梯度噪声波浪、水下折射、RGB 棱镜色散焦散（`CHROMATIC_CAUSTICS`）、细腻岸边微沫与斯涅尔窗效应。
- **雷暴闪电等离子辉光与动态闪光（`LIGHTNING_EFFECTS`）**
  - 专属 `gbuffers_lightning` 加法电离等离子核心 + 强烈多尺度 HDR Bloom，并在雷击瞬间实时照亮地形、湿润水洼高光、风暴云、雨丝与体积雾。
- **黑体等离子火焰、热浪折射与雨天镜面水洼**
  - 物理黑体橙金火焰 & 电青灵魂火、上升空气热浪折射（`HEAT_DISTORTION`）、支持「雨天渐干 / 常驻展示模式」的镜面水洼与三层雨滴涟漪。
- **电影级后期与抗闪烁工程**
  - 压缩 HDR 空间 Catmull-Rom + YCoCg 方差裁剪 **TAA**（带手持深度隔离与瞬态闪光保护）、远景自适应 **CAS** 锐化、几何高光抗锯齿（Specular AA）、25 点抖动补偿防闪烁太阳光晕、3 尺度 HDR Bloom + 柯达 35mm 胶片晕影（`CINEMATIC_HALATION`），以及 **AgX / ACES / Reinhard / Khronos PBR Neutral** 四种色调映射。
  - 完整**简体中文 / 英文**配置菜单与 4 档预设（Low / Medium / High / Ultra）。

---

## 安装方法

1. 从 [Releases](https://github.com/X12101XX/Aetheris-Shaders/releases) 页面下载最新版本的 `Aetheris-Shaders-vX.Y.Z.zip`。
2. 确保游戏已安装 **Iris Shaders**（推荐搭配 **Sodium** 使用，支持 Minecraft `1.20.1` – `26.4.1+`）。
3. 进入游戏：`选项 (Options) -> 视频设置 (Video Settings) -> 光影包 (Shader Packs) -> 打开光影包文件夹`。
4. 将下载的 `.zip` 文件放入 `shaderpacks` 目录（无需解压），在游戏中选中并应用即可。

---

## 本地校验与打包

仓库内置零第三方依赖的 Python 校验与打包脚本（需要 PATH 中存在 `glslangValidator`）：

```bash
# 运行全部 78 对着色器 × 8 套预设（624 次 glslangValidator -l 链接）与配置/本地化静态检查
python scripts/validate_and_package.py

# 校验通过后打包为可直接安装的 Iris 光影包 zip
python scripts/validate_and_package.py --package dist/Aetheris-Shaders-v1.0.1.zip
```

## CI/CD 流程

- **持续集成（CI）**：每次 Push 到 `main` 或发起 Pull Request 时，GitHub Actions 会自动安装 `glslang-tools` 并运行完整的 624 组 GLSL 链接校验、孤立着色器与选项范围检查、Iris 选项扫描规则及中英文菜单一致性检查，并上传构建产物包。
- **自动发布（CD）**：推送 `v*` 格式标签（如 `v1.0.1`）时，校验通过后会自动创建 GitHub Release 并附带 `Aetheris-Shaders-vX.Y.Z.zip` 与 `SHA256SUMS.txt`。

## 许可证

本项目采用 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)（`LicenseRef-MITNC-1.0`，源码可用协议 / Source-Available License）发布。
