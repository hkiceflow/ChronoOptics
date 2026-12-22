-----------------------------------------------------------------------------
-- Pure Lua implementation of the LuaSocket 3.1.0 mime.core module.
--
-- The reference mime/core.dll is linked against lua51.dll and cannot be
-- loaded by ChronoOptics' embedded LuaJIT.  The functions below mirror the
-- documented LuaSocket mime.core API (they are incremental filters with
-- the signature "state, chunk, extra -> output, newstate").
-----------------------------------------------------------------------------

local string = require("string")
local table = require("table")
local math = require("math")

local _M = { _VERSION = "MIME 1.0.3" }

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64VAL = {}
for i = 1, #B64 do B64VAL[string.sub(B64, i, i)] = i - 1 end
B64VAL["="] = 0

local function b64encode_groups(data, out)
    local i = 1
    local n = #data
    while i + 2 <= n do
        local a, b, c = string.byte(data, i, i + 2)
        local v = a * 65536 + b * 256 + c
        out[#out + 1] = string.char(
            string.byte(B64, math.floor(v / 262144) % 64 + 1),
            string.byte(B64, math.floor(v / 4096) % 64 + 1),
            string.byte(B64, math.floor(v / 64) % 64 + 1),
            string.byte(B64, v % 64 + 1))
        i = i + 3
    end
    return i
end

local function b64pad(atom, out)
    local a, b = string.byte(atom, 1, 2)
    if a == nil then return end
    if b == nil then
        local v = a * 65536
        out[#out + 1] = string.char(
            string.byte(B64, math.floor(v / 262144) % 64 + 1),
            string.byte(B64, math.floor(v / 4096) % 64 + 1),
            61, 61)
    else
        local v = a * 65536 + b * 256
        out[#out + 1] = string.char(
            string.byte(B64, math.floor(v / 262144) % 64 + 1),
            string.byte(B64, math.floor(v / 4096) % 64 + 1),
            string.byte(B64, math.floor(v / 64) % 64 + 1),
            61)
    end
end

--- Base64 encoder.  With one argument it encodes and flushes the whole
-- string (used by http.lua/smtp.lua for credentials).  With two arguments it
-- behaves as the incremental ltn12 filter used by mime.lua.
function _M.b64(ctx, chunk, extra)
    if ctx == nil then return nil, nil end
    local out = {}
    local data = tostring(ctx)
    if chunk ~= nil then data = data .. tostring(chunk) end
    local pos = b64encode_groups(data, out)
    local atom = string.sub(data, pos)
    if chunk == nil then
        b64pad(atom, out)
        local result = table.concat(out)
        if result == "" then result = nil end
        return result, nil
    end
    return table.concat(out), atom
end

local function b64decode_groups(data, out)
    local i = 1
    local n = #data
    local atom = {}
    while i <= n do
        local c = string.sub(data, i, i)
        local v = B64VAL[c]
        if v ~= nil then
            atom[#atom + 1] = c
            if #atom == 4 then
                local a = B64VAL[atom[1]]
                local b = B64VAL[atom[2]]
                local cc = B64VAL[atom[3]]
                local d = B64VAL[atom[4]]
                local value = a * 262144 + b * 4096 + cc * 64 + d
                local valid = 3
                if atom[3] == "=" then valid = 1
                elseif atom[4] == "=" then valid = 2 end
                local bytes = {
                    math.floor(value / 65536) % 256,
                    math.floor(value / 256) % 256,
                    value % 256,
                }
                for k = 1, valid do out[#out + 1] = string.char(bytes[k]) end
                atom = {}
            end
        end
        i = i + 1
    end
    return table.concat(atom)
end

function _M.unb64(ctx, chunk, extra)
    if ctx == nil then return nil, nil end
    local out = {}
    local data = tostring(ctx)
    if chunk ~= nil then data = data .. tostring(chunk) end
    local atom = b64decode_groups(data, out)
    if chunk == nil then
        local result = table.concat(out)
        if result == "" then result = nil end
        return result, nil
    end
    return table.concat(out), atom
end

local QP_PLAIN, QP_QUOTED, QP_CR, QP_IF_LAST = 1, 2, 3, 4
local function qp_class(c)
    if c == 13 then return QP_CR end
    if c == 9 or c == 32 then return QP_IF_LAST end
    if (c >= 33 and c <= 60) or (c >= 62 and c <= 126) then return QP_PLAIN end
    return QP_QUOTED
end

local function qp_quote(c, out)
    out[#out + 1] = string.format("=%02X", c)
end

local function qp_encode(c, q, marker, out)
    q[#q + 1] = c
    while #q > 0 do
        local first = q[1]
        local cls = qp_class(first)
        if cls == QP_CR then
            if #q < 2 then return end
            if q[2] == 10 then
                out[#out + 1] = marker
                table.remove(q, 1); table.remove(q, 1)
            else
                qp_quote(first, out)
                table.remove(q, 1)
            end
        elseif cls == QP_IF_LAST then
            if #q < 3 then return end
            if q[2] == 13 and q[3] == 10 then
                qp_quote(first, out)
                out[#out + 1] = marker
                table.remove(q, 1); table.remove(q, 1); table.remove(q, 1)
            else
                out[#out + 1] = string.char(first)
                table.remove(q, 1)
            end
        elseif cls == QP_QUOTED then
            qp_quote(first, out)
            table.remove(q, 1)
        else
            out[#out + 1] = string.char(first)
            table.remove(q, 1)
        end
    end
end

local function qp_pad(q, out)
    for i = 1, #q do
        local c = q[i]
        if qp_class(c) == QP_PLAIN then
            out[#out + 1] = string.char(c)
        else
            qp_quote(c, out)
        end
    end
    if #q > 0 then out[#out + 1] = "=\r\n" end
end

function _M.qp(ctx, chunk, extra)
    if ctx == nil then return nil, nil end
    local marker = extra or "\r\n"
    local out = {}
    local q = {}
    local data = tostring(ctx)
    for i = 1, #data do qp_encode(string.byte(data, i), q, marker, out) end
    if chunk == nil then
        qp_pad(q, out)
        local result = table.concat(out)
        if result == "" then result = nil end
        return result, nil
    end
    local data2 = tostring(chunk)
    for i = 1, #data2 do qp_encode(string.byte(data2, i), q, marker, out) end
    local atom = {}
    for i = 1, #q do atom[i] = string.char(q[i]) end
    return table.concat(out), table.concat(atom)
end

local QPUNBASE = {}
for i = 0, 9 do QPUNBASE[48 + i] = i end
for i = 0, 5 do
    QPUNBASE[65 + i] = i + 10
    QPUNBASE[97 + i] = i + 10
end

local function unqp_decode(c, q, out)
    q[#q + 1] = c
    while #q > 0 do
        local first = q[1]
        if first == 61 then
            if #q < 3 then return end
            if q[2] == 13 and q[3] == 10 then
                table.remove(q, 1); table.remove(q, 1); table.remove(q, 1)
            else
                local hi = QPUNBASE[q[2]]
                local lo = QPUNBASE[q[3]]
                if hi == nil or lo == nil then
                    out[#out + 1] = "=" .. string.char(q[2]) .. string.char(q[3])
                else
                    out[#out + 1] = string.char(hi * 16 + lo)
                end
                table.remove(q, 1); table.remove(q, 1); table.remove(q, 1)
            end
        elseif first == 13 then
            if #q < 2 then return end
            if q[2] == 10 then
                out[#out + 1] = "\r\n"
                table.remove(q, 1); table.remove(q, 1)
            else
                table.remove(q, 1)
            end
        else
            if first == 9 or (first > 31 and first < 127) then
                out[#out + 1] = string.char(first)
            end
            table.remove(q, 1)
        end
    end
end

function _M.unqp(ctx, chunk, extra)
    if ctx == nil then return nil, nil end
    local out = {}
    local q = {}
    local data = tostring(ctx)
    for i = 1, #data do unqp_decode(string.byte(data, i), q, out) end
    if chunk == nil then
        local result = table.concat(out)
        if result == "" then result = nil end
        return result, nil
    end
    local data2 = tostring(chunk)
    for i = 1, #data2 do unqp_decode(string.byte(data2, i), q, out) end
    local atom = {}
    for i = 1, #q do atom[i] = string.char(q[i]) end
    return table.concat(out), table.concat(atom)
end

function _M.wrp(left, chunk, length)
    length = tonumber(length) or 76
    left = tonumber(left) or length
    if chunk == nil then
        if left < length then return "\r\n", length end
        return nil, length
    end
    local out = {}
    local data = tostring(chunk)
    for i = 1, #data do
        local c = string.byte(data, i)
        if c == 13 then
            -- ignore CR
        elseif c == 10 then
            out[#out + 1] = "\r\n"
            left = length
        else
            if left <= 0 then
                left = length
                out[#out + 1] = "\r\n"
            end
            out[#out + 1] = string.char(c)
            left = left - 1
        end
    end
    return table.concat(out), left
end

function _M.qpwrp(left, chunk, length)
    length = tonumber(length) or 76
    left = tonumber(left) or length
    if chunk == nil then
        if left < length then return "=\r\n", length end
        return nil, length
    end
    local out = {}
    local data = tostring(chunk)
    for i = 1, #data do
        local c = string.byte(data, i)
        if c == 13 then
            -- ignore CR
        elseif c == 10 then
            left = length
            out[#out + 1] = "\r\n"
        elseif c == 61 then
            if left <= 3 then
                left = length
                out[#out + 1] = "=\r\n"
            end
            out[#out + 1] = "="
            left = left - 1
        else
            if left <= 1 then
                left = length
                out[#out + 1] = "=\r\n"
            end
            out[#out + 1] = string.char(c)
            left = left - 1
        end
    end
    return table.concat(out), left
end

local function eol_candidate(c)
    return c == 13 or c == 10
end

function _M.eol(ctx, chunk, marker)
    local last = tonumber(ctx) or 0
    if chunk == nil then return nil, 0 end
    marker = marker or "\r\n"
    local out = {}
    local data = tostring(chunk)
    for i = 1, #data do
        local c = string.byte(data, i)
        if eol_candidate(c) then
            if eol_candidate(last) then
                if c == last then out[#out + 1] = marker end
                last = 0
            else
                out[#out + 1] = marker
                last = c
            end
        else
            out[#out + 1] = string.char(c)
            last = 0
        end
    end
    return table.concat(out), last
end

function _M.dot(state, chunk)
    state = tonumber(state) or 2
    if chunk == nil then return nil, 2 end
    local out = {}
    local data = tostring(chunk)
    for i = 1, #data do
        local c = string.byte(data, i)
        out[#out + 1] = string.char(c)
        if c == 13 then
            state = 1
        elseif c == 10 then
            if state == 1 then state = 2 else state = 0 end
        elseif c == 46 then
            if state == 2 then out[#out + 1] = "." end
            state = 0
        else
            state = 0
        end
    end
    return table.concat(out), state
end

return _M
