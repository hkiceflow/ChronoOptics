<div align="center">

<img src="./assets/chronooptics-banner.svg" width="100%" alt="ChronoOptics — Windows 视频播放器">

<br><br>

<img alt="Version 0.1.32" src="https://img.shields.io/badge/VERSION-0.1.32-48E5D0?style=for-the-badge&labelColor=111827">
<img alt="Windows x64" src="https://img.shields.io/badge/PLATFORM-WINDOWS%20x64-65A9FF?style=for-the-badge&labelColor=111827">
<img alt=".NET 8" src="https://img.shields.io/badge/.NET-8.0-A995FF?style=for-the-badge&labelColor=111827">
<img alt="Alpha" src="https://img.shields.io/badge/STATUS-ALPHA-FFBE76?style=for-the-badge&labelColor=111827">

<br><br>

[项目介绍](#项目介绍) · [注意事项](#注意事项) · [核心功能](#核心功能) · [快速开始](#快速开始) · [配置与定制](#配置与定制) · [已知限制](#已知限制)

</div>

---

## 项目介绍

**ChronoOptics** 是一款面向 Windows 的可定制视频播放器，提供播放控制、画面处理、补帧和色彩管理等能力。

本仓库对应 **0.1.32** 版本。功能说明以该版本为准；不同媒体、配置、显卡和驱动环境下，实际表现可能有所不同。

对mpv配置进行完美兼容，但并不意味着这是mpv，两者的底层逻辑并不相同。即使同样的配置，ChronoOptics在色彩映射上会有更好的表现。

0.2版本（未来的正式版）不做开源，为付费使用。

## 注意事项

**出现报错是默认方案不可行，会自行更改至可行方案，查看是否运行，而不是看有无报错**

**设为默认播放器会需要使用注册表，非必选项，根据需要自行选择**

**再三强调：我不会使用c盘及默认运行注册表，这是用户自行选择，不应由开发者强加进去**

## 核心功能

| 模块 | 功能 |
| :--- | :--- |
| 视频播放 | 支持常见媒体格式、硬件解码、字幕及网络媒体播放 |
| 补帧 | 提供补帧能力，默认关闭；可根据硬件和播放需求启用 |
| 画面处理 | 支持 GLSL、HLSL着色器（FX及FXH在0.2版本中新增管线处理）、着色器链、预设与诊断 |
| 色彩管理 | 提供 ICC、3D LUT、HDR 与色调映射相关配置能力 |
| 播放界面 | 自绘播放控制界面、OSD、右键菜单、设置中心与命令面板 |
| 文件浏览 | 内置文件浏览功能，支持自然排序及常见媒体来源 |
| 播放记录 | 支持断点续播、播放历史与书签 |
| 扩展与定制 | 支持脚本、快捷键、条件配置与主题设置 |

## 快速开始

1. 从仓库的 **Releases** 页面下载 `chronooptics-0.1.32-portable.zip`。
2. 将压缩包完整解压到可写目录。
3. 运行 `chronooptics.exe`。
4. 将媒体文件拖入窗口，或使用打开命令开始播放。

建议不要直接从压缩包内运行程序，也不要单独移动可执行文件。程序的便携配置保存在旁边的 `portable_config` 目录中。

## 系统要求

- Windows 10 21H2 x64 或更新版本
- 兼容的 x64 显卡及驱动
- 如果程序提示缺少 .NET，请安装 .NET 8 Desktop Runtime x64

具体渲染能力和性能取决于设备、驱动与当前配置。

## 配置与定制

ChronoOptics 提供独立配置目录 `portable_config/`。除了自身选项外，也兼容 mpv 配置文件格式。

| 文件或目录 | 用途 |
| :--- | :--- |
| `mpv.conf` | 兼容的播放与画面配置 |
| `input.conf` | 快捷键与右键菜单 |
| `profiles.conf` | 配置预设与条件 profile |
| `co.conf` | ChronoOptics 自身选项 |
| `shader-chain.conf` | 着色器链配置 |
| `scripts/` | 脚本 |
| `shaders/` | 着色器 |
| `shader-presets/` | 着色器参数预设 |
| `themes/` | 界面主题 |
| `fonts/` | 字幕字体 |
| `icc/` | ICC 配置文件 |
| `vs/` | 补帧脚本 |

不同配置和扩展可能需要额外文件或依赖。建议先备份配置，再逐项调整；启用补帧或复杂画面处理前，也请留意系统负载。

## 命令行

```text
chronooptics.exe [选项] [文件或 URL]

  --config-dir=<目录>   指定配置目录
  --no-config          不读取配置
  --list-options       列出 ChronoOptics 选项
  --list-properties    列出常用属性
  --list-commands      列出常用命令
  --default-player     打开默认播放器设置窗口
  --diagnose[=秒]      播放指定秒数后导出诊断，默认 6 秒
  --version            显示版本
