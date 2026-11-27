# 第一句 — Logo Kit

本地优先的语言学习客户端「第一句」完整标识包。方向为**五环透明叠层**：圆环向右上连续叠出，用透明度表现记忆与内容的深度；不回到无限循环，也不使用独立圆点。

## 快速预览

- 浅色横标：`png/lockup-horizontal-light-1600.png`
- 深色横标：`png/lockup-horizontal-dark-1600.png`
- 浅色纵标：`png/lockup-stacked-light-1200.png`
- 深色纵标：`png/lockup-stacked-dark-1200.png`
- App 图标：`png/app-icon-1024.png`
- 单色印刷版：`png/symbol-print-light-1024.png` / `png/symbol-print-dark-1024.png`
- 紧凑横标：`png/lockup-compact-light-1200.png` / `png/lockup-compact-dark-1200.png`
- 使用规范：`guidelines/LOGO-GUIDELINES.md`
- 品牌展示板：`presentation/brand-presentation.html`
- Android 裁切检查：`presentation/android-icon-check.png`

## 目录

```text
assets/brand/first-sentence/
├─ logo/            横向/纵向/符号/字标 SVG（全部轮廓，无 live text）
├─ mono/            单色数字版 Ink / Black / White
├─ print/           单色纸面留白版（印刷、刺绣）
├─ app/             App icon、自适应前景、单色层、favicon
├─ png/             主要预览与母版 PNG
├─ web/             favicon、PWA 图标、manifest
├─ presentation/    品牌展示板与 Android 图标检查图
├─ guidelines/      使用规范
├─ licenses/        Noto Sans SC OFL 1.1
└─ brand-tokens.json
```

## 使用规则摘要

- 主标固定五环，变化只允许换背景配色，不可增减环数。
- 数字版透明度顺序固定为 `20 / 32 / 46 / 64 / 96%`。
- 深底用 Paper 前环；浅底用 Ink 前环。
- 16–24px 使用三环小尺寸切图，不硬缩五环。
- 完整双语横标最低 300px 宽；窄场景使用 `lockup-compact-*`。
- 印刷/刺绣使用 `print/`，其中纸色环是基底留白，不是第二种油墨。

## Android

`scripts/build_brand_kit.py` 已同步更新：

- `mipmap-*/ic_launcher.png`：旧版启动图标
- `mipmap-*/ic_launcher_foreground.png`：自适应前景（108dp canvas，66dp 安全区）
- `mipmap-*/ic_launcher_monochrome.png`：三环小尺寸单色层
- 自适应背景仍使用 `drawable/ic_launcher_background.xml` 的 `#0C2842`

重新生成全部资产：

```powershell
python scripts\build_brand_kit.py
```

脚本依赖本机安装的 `C:\Windows\Fonts\NotoSansSC-VF.ttf`，或通过 `NOTO_SANS_SC_PATH` 指向 Noto Sans SC 变量字体；SVG 输出本身不再需要字体。

## Web / PWA

`web/` 包含 favicon.ico、16/32/48px PNG、180px Apple Touch Icon、192/512px PWA 图标、maskable 图标和 `site.webmanifest`。`head-snippet.html` 可直接用于 HTML `<head>`。

## 质量检查

- 符号 SVG：100% 路径、无 live text、无 raster、无 filter、无 gradient。
- SVG audit：主符号 98/100；单色印刷版 100/100；透明版本保留“需实色 fallback”的说明。
- 完整双语横标含复杂中文字形，低尺寸下会出现小细节警告，因此已提供紧凑标和小尺寸符号，并设置最低使用宽度。
- 所有 App 图标已在 48 / 72 / 96 / 144 / 192 / 432px 以及圆形/圆角遮罩下检查。
- `flutter build apk --debug` 已通过，Android 资源可正常打包。
- 未进行商标检索；正式发布前需另行完成。

## 待确认事项

- CMYK/Pantone 为近似值，正式印刷前需打样。
- 对外发布前建议做商标与反向图片检索。