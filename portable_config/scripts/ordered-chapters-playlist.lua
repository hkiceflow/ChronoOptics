--[[
    ordered-chapters-playlist.lua

    用于「文件系统无法被 mpv 直接扫描、又要使用有序章节（ordered chapters)」的 MKV：
    把 ordered-chapters-files 指向同目录下的 .ordered-chapters.m3u 相对路径播放列表。

    移植自 mpv.net 参考配置（CogentRedTester/mpv-scripts）。
    兼容性检查：
      - 只使用 mp.add_hook / mp.get_property / mp.set_property 与 mp.utils.file_info，
        chronooptics 的 libmpv（mpv 0.42 系）全部支持；
      - 原脚本把 get_extension / get_protocol 写成全局函数，这里改为 local，
        避免污染共享的 _G（mpv 每个脚本虽然独立 Lua 状态，但 local 更安全，行为不变）。

    独立脚本，不依赖 file-browser。
]]--

local playlist_name = ".ordered-chapters.m3u"

local mp = require 'mp'
local utils = require 'mp.utils'

local is_windows = package.config:sub(1, 1) == "\\" -- Windows 使用反斜杠

-- 返回文件扩展名（小写）
local function get_extension(filename, def)
    return string.lower(filename):match("%.([^%./\\]+)$") or def
end

-- 返回 URL 协议头（小写），没有则返回 def
local function get_protocol(filename, def)
    return string.lower(filename):match("^(%a[%w+-.]*)://") or def
end

local function main()
    local path = mp.get_property('stream-open-filename')
    if not path then return end
    if get_protocol(path) == "edl" then return end
    if get_extension(path) ~= "mkv" then return end
    -- 只有「mpv 无法直接访问该文件系统」时才需要外部播放列表；
    -- 本地可访问的文件 mpv 自己就能扫描目录。
    if utils.file_info(path) then return end

    if is_windows then path = path:gsub("\\", "/") end
    local directory = path:sub(1, path:find("/[^/]*$"))
    local playlist = directory .. playlist_name

    -- 让 ordered chapters 使用目录内的播放列表
    mp.set_property('file-local-options/ordered-chapters-files', playlist)
end

-- on_load 与 on_load_fail 都要跑：另一个脚本可能在 on_load_fail 期间改写路径
mp.add_hook('on_load', 45, main)
mp.add_hook('on_load_fail', 45, main)
