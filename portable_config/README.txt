ChronoOptics 配置文件

本目录是便携配置目录（portable_config）的模板，包含：

  mpv.conf           mpv 选项（与 mpv 完全兼容）
  co.conf            ChronoOptics 外壳选项
  input.conf         快捷键与右键菜单
  profiles.conf      条件配置预设组
  shader-chain.conf  着色器链
  theme.conf         旧版主题（兼容，会迁移到 themes/）

还可以放入：

  shaders/            GLSL 着色器（mpv 钩子格式）
  shaders-fx/         ReShade FX 着色器（.fx / .fxh）
  shaders-hlsl/       HLSL 着色器
  shader-presets/     着色器参数预设（JSON）
  themes/             主题（<name>.conf）
  scripts/            Lua / JS 脚本
  script-opts/        脚本选项
  fonts/              字幕字体
  icc/                ICC 配置文件
  vs/                 VapourSynth 脚本（补帧）
  watch_later/        断点续播记录
  cache/              缓存

直接把现有的 mpv.net portable_config 目录内容复制过来即可复用。
