-- Script home: https://github.com/d87/mpv-persist-properties
local utils = require "mp.utils"
local msg = require "mp.msg"

local opts = {
    properties = "volume,sub-scale",
}
(require 'mp.options').read_options(opts, "persist_properties")

-- chronooptics 兼容：脚本运行在 config=no 下，mp.options 读不到 script-opts/*.conf，
-- 因此这里根据脚本自身路径（config_dir/scripts/xxx.lua）推导配置目录，
-- 既用于写 persistent_config.json，也用于直接读取 script-opts/persist_properties.conf。
-- （mpv.net 中 mp.options 会自动读该文件，无需这段代码。）
local function current_script_dir()
    local source = debug.getinfo(1, 'S').source or ''
    if source:sub(1, 1) == '@' then source = source:sub(2) end
    return source:match('^(.*)[/\\][^/\\]+$')
end

local CONFIG_ROOT = nil
local scripts_dir = current_script_dir() or (mp.get_script_directory and mp.get_script_directory())
if scripts_dir then
    CONFIG_ROOT = scripts_dir:match('^(.*)[/\\][^/\\]+$')
end
if not CONFIG_ROOT then
    -- 回退：mpv 原生配置加载开启时的旧逻辑
    local mpv_conf_path = mp.find_config_file("scripts")
    if mpv_conf_path then
        CONFIG_ROOT = utils.split_path(mpv_conf_path)
    end
end
if not CONFIG_ROOT then
    CONFIG_ROOT = os.getenv('HOME') and (os.getenv('HOME') .. '/.config/mpv') or '.'
end
CONFIG_ROOT = CONFIG_ROOT:gsub('[/\\]+$', '')
local PCONFIG = CONFIG_ROOT .. '/persistent_config.json'

-- 读取 script-opts/persist_properties.conf（简单的 key = value 解析，忽略注释行）
local function read_script_conf(script_name)
    local path = CONFIG_ROOT .. '/script-opts/' .. script_name .. '.conf'
    local f = io.open(path, 'r')
    if not f then return {} end
    local result = {}
    for line in f:lines() do
        line = line:gsub('\r', '')
        local key, value = line:match('^%s*([%w_%-]+)%s*=%s*(.-)%s*$')
        if key and not line:match('^%s*[#;]') then
            result[key] = value
        end
    end
    f:close()
    return result
end

local file_opts = read_script_conf('persist_properties')
if file_opts.properties and file_opts.properties ~= '' then
    opts.properties = file_opts.properties
end

local function split(input)
    local ret = {}
    for str in string.gmatch(input, "([^,]+)") do
        table.insert(ret, str:match('^%s*(.-)%s*$'))
    end
    return ret
end
-- chronooptics 0.1.32：sid / secondary-sid 是当前文件的字幕轨道编号，不是
-- 跨文件偏好。旧做法会把这一集手动选的字幕写入 persistent_config.json，
-- 新一集在加载前又被脚本还原，导致下一集误用上一集的字幕。这里始终忽略
-- 这两个属性（即使用户的 persist_properties.conf 仍列着 sid）；旧配置文件中
-- 残留的 sid 在读取后也丢弃，下一次保存时自然清理。
local per_file_track_properties = {
    sid = true,
    ["secondary-sid"] = true,
}
local persisted_properties = {}
for _, property in ipairs(split(opts.properties)) do
    if per_file_track_properties[property] then
        msg.log("info", string.format("persist-properties: 忽略按文件变化的字幕轨道属性 %s", property))
    else
        table.insert(persisted_properties, property)
    end
end

local print = function(...)
    -- return msg.log("info", ...)
end

-- print("Config Root is "..CONFIG_ROOT)

local isInitialized = false

local properties

local function load_config(file)
    local f = io.open(file, "r")
    if f then
        local jsonString = f:read()
        f:close()

        if jsonString == nil then
            return {}
        end

        local props = utils.parse_json(jsonString)
        if props then
            return props
        end
    end
    return {}
end

local function save_config(file, properties)
    local serialized_props = utils.format_json(properties)

    local f = io.open(file, 'w+')
    if f then
        f:write(serialized_props)
        f:close()
    else
        msg.log("error", string.format("Couldn't open file: %s", file))
    end
end

local save_timer = nil
local got_unsaved_changed = false

local function onInitialLoad()
    properties = load_config(PCONFIG)
    for property, _ in pairs(per_file_track_properties) do
        properties[property] = nil
    end

    for i, property in ipairs(persisted_properties) do
        local name = property
        local value = properties[name]
        if value ~= nil then
            mp.set_property_native(name, value)
        end
    end

    for i, property in ipairs(persisted_properties) do
        local property_type = nil
        mp.observe_property(property, property_type, function(name)
            if isInitialized then
                local value = mp.get_property_native(name)
                -- print(string.format("%s changed to %s at %s", name, value,  os.time()))

                properties[name] = value

                if save_timer then
                    save_timer:kill()
                    save_timer:resume()
                    got_unsaved_changed = true
                else
                    save_timer = mp.add_timeout(5, function()
                        save_config(PCONFIG, properties)
                        got_unsaved_changed = false
                    end)
                end
            end
        end)
    end

    isInitialized = true
end

onInitialLoad()
mp.register_event("shutdown", function()
    if got_unsaved_changed then
        save_config(PCONFIG, properties)
    end
end)
