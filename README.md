# Aetheris Shaders

[![CI & Release](https://github.com/X12101XX/Aetheris-Shaders/actions/workflows/ci.yml/badge.svg)](https://github.com/X12101XX/Aetheris-Shaders/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/X12101XX/Aetheris-Shaders)](https://github.com/X12101XX/Aetheris-Shaders/releases)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

专为现代 **Minecraft Java Edition（1.20.1 – 26.4.1+）**、**Iris Shaders（1.7 – 1.12.5+，完整支持 Vulkan 与 OpenGL 后端）** 与 **Sodium（0.6 – 0.9.4+）** 打造的高画质电影级光影包。

> 当前版本专注打磨**主世界（Overworld）**与**幻想风格下界（Fantasy Nether）**视觉效果与稳定性；末地当前采用轻量原版透传管线，将在后续版本独立重制。

---

## 核心特性

- **幻想风格五群系下界（Fantasy Nether）**
  - **五群系无缝幻想氛围（`NETHER_BIOME_ATMOSPHERE`）**：基于原版平滑群系雾色无缝区分下界荒地（余烬紫红与熔金）、绯红森林（魅影绯红与蜜金光影）、诡异森林（星穹紫罗兰与青绿荧光梦境）、灵魂沙峡谷（幽蓝青冥灵雾与青焰）及玄武岩三角洲（银灰火山圣殿与熔金对比），并兼容自定义/模组下界群系。
  - **3D 体积洞穴雾霭与熔岩蒸气（`NETHER_VOLUMETRIC_MIST`）**：硬件加速 `noisetex` 3D 光线步进漂浮洞穴薄雾、Y=31 熔岩海热浪金辉、高海拔下界基岩顶部开放穹顶星穹光带，以及无接缝视野边缘融合（可关闭以回退轻量级高度雾）。
  - **三向雕塑级洞穴光照 + 实时 SSR 倒影**：融合主洞穴光、幻想冷暖互补轮廓光、随高度衰减的熔岩海底部热反射、双边滤波 GTAO，以及黑曜石/磨制黑石/玄武岩/金块/蓝冰高速路上的屏幕空间倒影与洞穴 IBL。
  - **生物荧光菌木、原版质感岩浆与电影级后期（`NETHER_BIOLUMINESCENCE`）**：保留 MC 原版鲜明橙红岩浆纹理与细腻热浪折射，搭配绯红/诡异菌柄呼吸微光脉络、热对流微风摇曳菌草藤蔓、梦幻荧光孢子粒子、扭曲漩涡下界传送门，以及完整共享主世界的黑体火焰/灵魂火、TAA、3 尺度 HDR Bloom、胶片光晕与 AgX/ACES 电影级色调映射。

- **混合世界空间光追反射 + 彩色漫反射全局光照（Hybrid RT + RSM GI）**
  - **世界空间 3D 阴影深度场光追反射（`RT_REFLECTIONS`）**：结合精确 3D 命中验证与可选 **SSR 加速层（`SSR_REFLECTIONS`）**，在水体、镜面水洼、金属与黑曜石上反射屏幕外建筑与地形，消除纯屏幕空间反射的边缘缺口与视角错位。
  - **反射阴影贴图彩色漫反射（`RT_GI`）**：强光照射彩色方块（羊毛、金块、草地、沙岩等）时，将方块本身的颜色柔和反射到周围墙面与地面。
- **共存双层云系（3D 立体体积云 + 高空平面云）**
  - 真 3D 光线步进积云（`VOLUMETRIC_CLOUDS`，Beer-Powder 多重散射、银边光晕、日落红霞底光与雷暴云内闪光）与高空平面卷云/层云（`PLANAR_CLOUDS`）默认同时开启并自然叠加，均支持独立开关。
- **3D 立体体积雾与丁达尔光柱（`VOLUMETRIC_FOG` & `VOLUMETRIC_LIGHT`）**
  - 带逐点阴影受光散射、彩色玻璃透光、山谷晨雾与无缝地平线融合的 3D 体积雾（可关闭以回退轻量级解析高度雾）。
- **群系专属物理水体（`BIOME_WATER`）**
  - 基于原版平滑群系水色自动区分暖海琉璃青、温海蔚蓝、沼泽/红树林浑绿与寒海/冻洋深靛，搭配 5 层抗锯齿 Gerstner 波浪、水下折射、RGB 棱镜色散焦散（`CHROMATIC_CAUSTICS`）、细腻岸边微沫与斯涅尔窗效应。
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
# 运行全部 64 对着色器 × 8 套预设（512 次 glslangValidator -l 链接）与配置/本地化静态检查
python scripts/validate_and_package.py

# 校验通过后打包为可直接安装的 Iris 光影包 zip
python scripts/validate_and_package.py --package dist/Aetheris-Shaders-v1.0.1.zip
```

## CI/CD 流程

- **持续集成（CI）**：每次 Push 到 `main` 或发起 Pull Request 时，GitHub Actions 会自动安装 `glslang-tools` 并运行完整的 512 组 GLSL 链接校验、孤立着色器与选项范围检查、Iris 选项扫描规则及中英文菜单一致性检查，并上传构建产物包。
- **自动发布（CD）**：推送 `v*` 格式标签（如 `v1.0.1`）时，校验通过后会自动创建 GitHub Release 并附带 `Aetheris-Shaders-vX.Y.Z.zip` 与 `SHA256SUMS.txt`。

## 许可证

本项目采用 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)（`LicenseRef-MITNC-1.0`，源码可用协议 / Source-Available License）发布。
