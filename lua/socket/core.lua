-----------------------------------------------------------------------------
-- LuaJIT FFI implementation of the LuaSocket 3.1.0 C core.
--
-- ChronoOptics embeds LuaJIT inside libmpv.  The reference LuaSocket
-- core.dll builds are linked against lua51.dll, which is neither present nor
-- exported by libmpv, so they cannot be loaded.  This file provides the
-- subset of socket.core used by the bundled LuaSocket modules (TCP client
-- and server sockets, DNS, select, timeouts, socket options, LTN12
-- source/sink support) directly on top of LuaJIT FFI and Winsock.
--
-- This is a clean-room reimplementation in Lua; the socket API follows the
-- LuaSocket 3.1.0 documentation.  It does not require lua51.dll.
-----------------------------------------------------------------------------

local ffi = require("ffi")

-----------------------------------------------------------------------------
-- Winsock / kernel32 declarations
-----------------------------------------------------------------------------
local cdef = [[
typedef uint64_t co_socket_t;

struct co_in_addr { uint32_t s_addr; };
struct co_in6_addr { uint8_t s6_addr[16]; };
struct co_sockaddr { uint16_t sa_family; char sa_data[14]; };
struct co_sockaddr_in {
    uint16_t sin_family;
    uint16_t sin_port;
    struct co_in_addr sin_addr;
    char sin_zero[8];
};
struct co_sockaddr_in6 {
    uint16_t sin6_family;
    uint16_t sin6_port;
    uint32_t sin6_flowinfo;
    struct co_in6_addr sin6_addr;
    uint32_t sin6_scope_id;
};
struct co_WSADATA {
    uint16_t wVersion;
    uint16_t wHighVersion;
    uint16_t iMaxSockets;
    uint16_t iMaxUdpDg;
    char *lpVendorInfo;
    char szDescription[257];
    char szSystemStatus[129];
};
struct co_addrinfo {
    int ai_flags;
    int ai_family;
    int ai_socktype;
    int ai_protocol;
    size_t ai_addrlen;
    char *ai_canonname;
    struct co_sockaddr *ai_addr;
    struct co_addrinfo *ai_next;
};
struct co_timeval { int32_t tv_sec; int32_t tv_usec; };
struct co_fd_set { uint32_t fd_count; uint64_t fd_array[64]; };

int WSAStartup(uint16_t wVersionRequested, struct co_WSADATA *lpWSAData);
int WSACleanup(void);
int WSAGetLastError(void);
int getaddrinfo(const char *nodename, const char *servname,
    const struct co_addrinfo *hints, struct co_addrinfo **res);
void freeaddrinfo(struct co_addrinfo *res);
co_socket_t socket(int af, int type, int protocol);
int connect(co_socket_t s, const struct co_sockaddr *name, int namelen);
int bind(co_socket_t s, const struct co_sockaddr *name, int namelen);
int listen(co_socket_t s, int backlog);
co_socket_t accept(co_socket_t s, struct co_sockaddr *addr, int *addrlen);
int send(co_socket_t s, const char *buf, int len, int flags);
int recv(co_socket_t s, char *buf, int len, int flags);
int closesocket(co_socket_t s);
int setsockopt(co_socket_t s, int level, int optname, const void *optval,
    int optlen);
int getsockopt(co_socket_t s, int level, int optname, void *optval,
    int *optlen);
int ioctlsocket(co_socket_t s, uint32_t cmd, uint32_t *argp);
int select(int nfds, struct co_fd_set *readfds, struct co_fd_set *writefds,
    struct co_fd_set *exceptfds, const struct co_timeval *timeout);
int shutdown(co_socket_t s, int how);
int getpeername(co_socket_t s, struct co_sockaddr *name, int *namelen);
int getsockname(co_socket_t s, struct co_sockaddr *name, int *namelen);
int gethostname(char *name, int namelen);
const char *inet_ntop(int af, const void *src, char *dst, size_t size);
uint16_t htons(uint16_t hostshort);
uint16_t ntohs(uint16_t netshort);

int QueryPerformanceCounter(int64_t *lpPerformanceCount);
int QueryPerformanceFrequency(int64_t *lpFrequency);
void Sleep(uint32_t dwMilliseconds);
]]

local ok_cdef, cdef_err = pcall(ffi.cdef, cdef)
if not ok_cdef then
    error("socket.core: unable to declare Win32 APIs: " .. tostring(cdef_err))
end

local ws
local k32
do
    local ok, lib = pcall(ffi.load, "ws2_32")
    if not ok then
        error("socket.core: unable to load ws2_32.dll: " .. tostring(lib))
    end
    ws = lib
    local ok2, lib2 = pcall(ffi.load, "kernel32")
    if not ok2 then
        error("socket.core: unable to load kernel32.dll: " .. tostring(lib2))
    end
    k32 = lib2
end

-----------------------------------------------------------------------------
-- Constants
-----------------------------------------------------------------------------
local AF_UNSPEC, AF_INET, AF_INET6 = 0, 2, 23
local SOCK_STREAM = 1
local IPPROTO_TCP = 6
local IPPROTO_IPV6 = 41
local SOL_SOCKET = 0xffff
local SO_REUSEADDR, SO_KEEPALIVE, SO_LINGER = 4, 8, 0x80
local SO_SNDBUF, SO_RCVBUF, SO_ERROR = 0x1001, 0x1002, 0x1007
local IPV6_V6ONLY = 27
local TCP_NODELAY = 1
local FIONBIO = 0x8004667e
local AI_PASSIVE = 1

local WSAEWOULDBLOCK = 10035
local WSAEINPROGRESS = 10036
local WSAECONNABORTED = 10053
local WSAECONNRESET = 10054
local WSAETIMEDOUT = 10060
local WSAECONNREFUSED = 10061

local INVALID_SOCKET = ffi.cast("co_socket_t", -1)
local NULL_ADDRINFO = ffi.cast("struct co_addrinfo *", 0)

local function ptr_null(p)
    return ffi.cast("uintptr_t", p) == 0
end

-----------------------------------------------------------------------------
-- Error strings (match LuaSocket's platform independent messages)
-----------------------------------------------------------------------------
local function wsa_strerror(err)
    if err == nil or err <= 0 then return "unknown error" end
    if err == WSAETIMEDOUT then return "timeout" end
    if err == WSAECONNREFUSED then return "connection refused" end
    if err == WSAECONNABORTED or err == WSAECONNRESET then return "closed" end
    if err == WSAEWOULDBLOCK then return "Resource temporarily unavailable" end
    if err == 10048 then return "address already in use" end
    if err == 10056 then return "already connected" end
    if err == 10013 then return "permission denied" end
    if err == 10047 or err == 10049 then return "Cannot assign requested address" end
    if err == 10050 then return "Network is down" end
    if err == 10051 then return "Network is unreachable" end
    if err == 10052 then return "Network dropped connection on reset" end
    if err == 10053 then return "closed" end
    if err == 10055 then return "No buffer space available" end
    if err == 10057 then return "Socket is not connected" end
    if err == 10058 then return "Cannot send after socket shutdown" end
    if err == 10064 then return "Host is down" end
    if err == 10065 then return "No route to host" end
    if err == 10093 then return "Successful WSAStartup not yet performed" end
    if err == 11001 then return "host not found" end
    if err == 11002 then return "Nonauthoritative host not found" end
    if err == 11003 then return "non-recoverable failure in name resolution" end
    if err == 11004 then return "Valid name, no data record of requested type" end
    return "Unknown error"
end

local function gai_strerror(err)
    if err == 11001 then return "host not found" end
    if err == 11002 then return "temporary failure in name resolution" end
    if err == 11003 then return "non-recoverable failure in name resolution" end
    if err == 11004 then return "host or service not provided, or not known" end
    if err == 10091 then return "Network subsystem is unavailable" end
    if err == 10092 then return "Winsock.dll version out of range" end
    if err == 10093 then return "Successful WSAStartup not yet performed" end
    if err == 10102 then return "service not supported for socket type" end
    return "Unknown error"
end

-----------------------------------------------------------------------------
-- Time
-----------------------------------------------------------------------------
local qpf = nil
local qpc_base = nil
local time_base = nil
local function gettime()
    if not qpf then
        local f = ffi.new("int64_t[1]")
        if k32.QueryPerformanceFrequency(f) ~= 0 and f[0] > 0 then
            qpf = tonumber(f[0])
            local t = ffi.new("int64_t[1]")
            if k32.QueryPerformanceCounter(t) ~= 0 then
                qpc_base = tonumber(t[0])
                time_base = os.time()
            end
        end
    end
    if qpf and qpc_base then
        local t = ffi.new("int64_t[1]")
        if k32.QueryPerformanceCounter(t) ~= 0 then
            return time_base + (tonumber(t[0]) - qpc_base) / qpf
        end
    end
    return os.time() + os.clock()
end

local function sleep(seconds)
    local ms = math.floor((tonumber(seconds) or 0) * 1000 + 0.5)
    if ms > 0 then k32.Sleep(ms) end
end

-----------------------------------------------------------------------------
-- WSA initialization
-----------------------------------------------------------------------------
local wsa_ready = false
local function ensure_wsa()
    if wsa_ready then return true end
    local data = ffi.new("struct co_WSADATA")
    local rc = ws.WSAStartup(0x0202, data)
    if rc ~= 0 then
        return nil, "unable to initialize library (" .. wsa_strerror(rc) .. ")"
    end
    wsa_ready = true
    return true
end

-----------------------------------------------------------------------------
-- Address handling
-----------------------------------------------------------------------------
local function sockaddr_ip(sa, family)
    local buf = ffi.new("char[64]")
    local p
    if family == AF_INET6 then
        p = ffi.cast("const uint8_t *", sa) + 8
        ws.inet_ntop(AF_INET6, p, buf, 64)
    else
        p = ffi.cast("const uint8_t *", sa) + 4
        ws.inet_ntop(AF_INET, p, buf, 64)
    end
    local ip = ffi.string(buf)
    local port
    if family == AF_INET6 then
        local s6 = ffi.cast("struct co_sockaddr_in6 *", sa)
        port = tonumber(ws.ntohs(s6.sin6_port))
    else
        local s4 = ffi.cast("struct co_sockaddr_in *", sa)
        port = tonumber(ws.ntohs(s4.sin_port))
    end
    return ip, port
end

--- Resolve name/port into a Lua list of candidate addresses.
-- Each entry keeps the copied binary sockaddr alive in `buf`.
local function resolve_addrs(host, port, family, socktype, protocol, passive)
    local ok, err = ensure_wsa()
    if not ok then return nil, err end
    local hints = ffi.new("struct co_addrinfo")
    hints.ai_family = family or AF_UNSPEC
    hints.ai_socktype = socktype or SOCK_STREAM
    hints.ai_protocol = protocol or 0
    hints.ai_flags = passive and AI_PASSIVE or 0
    local res = ffi.new("struct co_addrinfo *[1]")
    local portstr = nil
    if port ~= nil then portstr = tostring(port) end
    local hoststr = host
    if hoststr == "*" then hoststr = nil end
    local rc = ws.getaddrinfo(hoststr, portstr, hints, res)
    if rc ~= 0 then
        return nil, gai_strerror(rc)
    end
    local list = {}
    local p = res[0]
    while not ptr_null(p) do
        local len = tonumber(p.ai_addrlen)
        local raw = ffi.string(p.ai_addr, len)
        local buf = ffi.new("char[?]", len)
        ffi.copy(buf, raw, len)
        list[#list + 1] = {
            family = p.ai_family,
            socktype = p.ai_socktype,
            protocol = p.ai_protocol,
            addrlen = len,
            sa = ffi.cast("struct co_sockaddr *", buf),
            buf = buf,
        }
        p = p.ai_next
    end
    ws.freeaddrinfo(res[0])
    return list
end

local family_name = {
    [AF_INET] = "inet",
    [AF_INET6] = "inet6",
    [AF_UNSPEC] = "unspec",
}

local function create_socket(family, socktype, protocol)
    local ok, err = ensure_wsa()
    if not ok then return nil, err end
    local s = ws.socket(family, socktype or SOCK_STREAM, protocol or 0)
    if s == INVALID_SOCKET then
        return nil, wsa_strerror(ws.WSAGetLastError())
    end
    local fd = tonumber(s)
    local arg = ffi.new("uint32_t[1]", 1)
    if ws.ioctlsocket(fd, FIONBIO, arg) ~= 0 then
        local e = wsa_strerror(ws.WSAGetLastError())
        ws.closesocket(fd)
        return nil, e
    end
    return fd
end

local function close_fd(fd)
    if fd ~= nil then ws.closesocket(fd) end
end

local function socket_error(fd)
    local err = ffi.new("int[1]")
    local len = ffi.new("int[1]", 4)
    if ws.getsockopt(fd, SOL_SOCKET, SO_ERROR, err, len) ~= 0 then
        return ws.WSAGetLastError()
    end
    return err[0]
end

-----------------------------------------------------------------------------
-- select helpers
-----------------------------------------------------------------------------
local function make_timeval(seconds)
    local tv = ffi.new("struct co_timeval")
    if seconds ~= nil then
        if seconds < 0 then seconds = 0 end
        local sec = math.floor(seconds)
        tv.tv_sec = sec
        tv.tv_usec = math.floor((seconds - sec) * 1000000 + 0.5)
    end
    return tv
end

-- Wait for one socket.  `seconds` nil means block forever.
-- Returns true when ready, false on timeout, or nil, err.
local function wait_fd(fd, write, seconds)
    if seconds == 0 then return false end
    local fds = ffi.new("struct co_fd_set")
    fds.fd_count = 1
    fds.fd_array[0] = fd
    local tv = make_timeval(seconds)
    local tvp = nil
    if seconds ~= nil then tvp = tv end
    local ret
    if write then
        ret = ws.select(0, nil, fds, nil, tvp)
    else
        ret = ws.select(0, fds, nil, nil, tvp)
    end
    if ret > 0 then return true end
    if ret == 0 then return false end
    return nil, wsa_strerror(ws.WSAGetLastError())
end

local function wait_connect(fd, seconds)
    if seconds == 0 then return false end
    local wfds = ffi.new("struct co_fd_set")
    local efds = ffi.new("struct co_fd_set")
    wfds.fd_count = 1
    wfds.fd_array[0] = fd
    efds.fd_count = 1
    efds.fd_array[0] = fd
    local tv = make_timeval(seconds)
    local tvp = nil
    if seconds ~= nil then tvp = tv end
    local ret = ws.select(0, nil, wfds, efds, tvp)
    if ret > 0 then return true end
    if ret == 0 then return false end
    return nil, wsa_strerror(ws.WSAGetLastError())
end

-----------------------------------------------------------------------------
-- Socket objects
-----------------------------------------------------------------------------
local master = {}
master.__index = master

local function new_master(fd, family)
    return setmetatable({
        _fd = fd,
        _family = family,
        _type = SOCK_STREAM,
        _timeout = nil,
        _buf = "",
        _sent = 0,
        _received = 0,
        _birthday = gettime(),
        _connected = false,
        _bound = false,
    }, master)
end

master.__tostring = function(self)
    return "tcp{client}: " .. tostring(self._fd)
end

function master.__gc(self)
    if self._fd ~= nil then
        close_fd(self._fd)
        self._fd = nil
        self._connected = false
    end
end

function master:getfd()
    if self._fd == nil then return -1 end
    return self._fd
end

function master:setfd(fd)
    self._fd = fd
end

function master:dirty()
    return #self._buf > 0
end

function master:getstats()
    return self._received, self._sent, gettime() - self._birthday
end

function master:setstats(recv, sent, age)
    self._received = recv or self._received
    self._sent = sent or self._sent
    if age then self._birthday = gettime() - age end
    return 1
end

function master:gettimeout()
    return self._timeout
end

function master:settimeout(t)
    if t ~= nil then
        t = tonumber(t)
        if t ~= nil then
            if t < 0 then self._timeout = nil else self._timeout = t end
        end
    else
        self._timeout = nil
    end
    return 1
end

function master:getfamily()
    if self._family == AF_INET6 then return "inet6" end
    return "inet4"
end

function master:setoption(name, value)
    if self._fd == nil then return nil, "closed" end
    local level, optname, size
    if name == "keepalive" then
        level, optname = SOL_SOCKET, SO_KEEPALIVE
    elseif name == "reuseaddr" or name == "reuseport" then
        level, optname = SOL_SOCKET, SO_REUSEADDR
    elseif name == "tcp-nodelay" then
        level, optname = IPPROTO_TCP, TCP_NODELAY
    elseif name == "recv-buffer-size" then
        level, optname, size = SOL_SOCKET, SO_RCVBUF, true
    elseif name == "send-buffer-size" then
        level, optname, size = SOL_SOCKET, SO_SNDBUF, true
    elseif name == "ipv6-v6only" then
        if self._family ~= AF_INET6 then return nil, "invalid argument" end
        level, optname = IPPROTO_IPV6, IPV6_V6ONLY
    elseif name == "linger" then
        if type(value) ~= "table" then return nil, "invalid argument" end
        local linger = ffi.new("uint16_t[2]")
        linger[0] = value.on and 1 or 0
        linger[1] = tonumber(value.timeout) or 0
        local rc = ws.setsockopt(self._fd, SOL_SOCKET, SO_LINGER, linger,
            ffi.sizeof(linger))
        if rc ~= 0 then return nil, wsa_strerror(ws.WSAGetLastError()) end
        return 1
    elseif name == "error" then
        return nil, "invalid argument"
    else
        return nil, "invalid option '" .. tostring(name) .. "'"
    end
    if size then
        local v = ffi.new("int[1]", math.floor(tonumber(value) or 0))
        local rc = ws.setsockopt(self._fd, level, optname, v, 4)
        if rc ~= 0 then return nil, wsa_strerror(ws.WSAGetLastError()) end
        return 1
    end
    local v = ffi.new("int[1]", value and 1 or 0)
    local rc = ws.setsockopt(self._fd, level, optname, v, 4)
    if rc ~= 0 then return nil, wsa_strerror(ws.WSAGetLastError()) end
    return 1
end

function master:getoption(name)
    if self._fd == nil then return nil, "closed" end
    local level, optname, flag
    if name == "keepalive" then
        level, optname, flag = SOL_SOCKET, SO_KEEPALIVE, true
    elseif name == "reuseaddr" or name == "reuseport" then
        level, optname, flag = SOL_SOCKET, SO_REUSEADDR, true
    elseif name == "tcp-nodelay" then
        level, optname, flag = IPPROTO_TCP, TCP_NODELAY, true
    elseif name == "error" then
        local e = socket_error(self._fd)
        if e == 0 then return nil else return wsa_strerror(e) end
    elseif name == "recv-buffer-size" then
        level, optname = SOL_SOCKET, SO_RCVBUF
    elseif name == "send-buffer-size" then
        level, optname = SOL_SOCKET, SO_SNDBUF
    elseif name == "linger" then
        local l = ffi.new("uint16_t[2]")
        local len = ffi.new("int[1]", 4)
        local rc = ws.getsockopt(self._fd, SOL_SOCKET, SO_LINGER, l, len)
        if rc ~= 0 then return nil, wsa_strerror(ws.WSAGetLastError()) end
        return { on = l[0] ~= 0, timeout = tonumber(l[1]) }
    else
        return nil, "invalid option '" .. tostring(name) .. "'"
    end
    if flag then
        local v = ffi.new("int[1]")
        local len = ffi.new("int[1]", 4)
        local rc = ws.getsockopt(self._fd, level, optname, v, len)
        if rc ~= 0 then return nil, wsa_strerror(ws.WSAGetLastError()) end
        return v[0] ~= 0
    else
        local v = ffi.new("int[1]")
        local len = ffi.new("int[1]", 4)
        local rc = ws.getsockopt(self._fd, level, optname, v, len)
        if rc ~= 0 then return nil, wsa_strerror(ws.WSAGetLastError()) end
        return v[0]
    end
end

function master:close()
    if self._fd ~= nil then
        close_fd(self._fd)
        self._fd = nil
    end
    self._connected = false
    self._bound = false
    self._buf = ""
    return 1
end

function master:shutdown(how)
    if self._fd == nil then return nil, "closed" end
    local modes = { receive = 0, send = 1, both = 2 }
    local code = modes[how or "both"]
    if code == nil then
        return nil, "invalid shutdown mode"
    end
    ws.shutdown(self._fd, code)
    return 1
end

function master:connect(address, port)
    if address == nil or port == nil then
        return nil, "invalid argument"
    end
    local list, rerr = resolve_addrs(tostring(address), tostring(port),
        self._family, SOCK_STREAM, IPPROTO_TCP, false)
    if not list then return nil, rerr end
    local last_err = "connection failed"
    local success = false
    for _, ai in ipairs(list) do
        local fd
        local reuse = false
        if self._fd ~= nil and self._family == ai.family then
            fd = self._fd
            reuse = true
        else
            if self._fd ~= nil then
                close_fd(self._fd)
                self._fd = nil
            end
            fd = create_socket(ai.family, ai.socktype, ai.protocol)
            if not fd then
                last_err = "connection failed"
            else
                self._fd = fd
                self._family = ai.family
            end
        end
        if fd then
            local times = self._timeout
            local deadline = nil
            if times ~= nil then deadline = gettime() + times end
            local rc = ws.connect(fd, ai.sa, ai.addrlen)
            if rc == 0 then
                success = true
            else
                local e = ws.WSAGetLastError()
                if e == WSAEWOULDBLOCK or e == WSAEINPROGRESS then
                    local rem = nil
                    if deadline ~= nil then
                        rem = deadline - gettime()
                        if rem < 0 then rem = 0 end
                    end
                    local ready, werr = wait_connect(fd, rem)
                    if ready then
                        local soerr = socket_error(fd)
                        if soerr == 0 then
                            success = true
                        else
                            last_err = wsa_strerror(soerr)
                        end
                    elseif werr then
                        last_err = werr
                    else
                        last_err = "timeout"
                    end
                else
                    last_err = wsa_strerror(e)
                end
            end
            if success then
                self._family = ai.family
                break
            end
            if not reuse and not self._bound then
                close_fd(fd)
                self._fd = nil
            elseif self._bound then
                -- keep the socket bound to its local address
            else
                close_fd(fd)
                self._fd = nil
            end
            if self._timeout == 0 and last_err == "timeout" then
                break
            end
        end
    end
    if success then
        self._connected = true
        return 1
    end
    if self._fd ~= nil and not self._bound then
        close_fd(self._fd)
        self._fd = nil
    end
    return nil, last_err
end

function master:bind(address, port)
    local host = address
    if host == nil or host == "*" then host = nil end
    port = port or "0"
    local list, rerr = resolve_addrs(host, port, self._family or AF_UNSPEC,
        SOCK_STREAM, IPPROTO_TCP, true)
    if not list then return nil, rerr end
    local last_err = "bind failed"
    for _, ai in ipairs(list) do
        local fd
        if self._fd ~= nil and self._family == ai.family then
            fd = self._fd
        else
            if self._fd ~= nil then
                close_fd(self._fd)
                self._fd = nil
            end
            fd = create_socket(ai.family, ai.socktype, ai.protocol)
            if fd then
                self._fd = fd
                self._family = ai.family
            end
        end
        if fd then
            if ws.bind(fd, ai.sa, ai.addrlen) == 0 then
                self._family = ai.family
                self._bound = true
                return 1
            else
                last_err = wsa_strerror(ws.WSAGetLastError())
                if not self._bound then
                    close_fd(fd)
                    self._fd = nil
                end
            end
        end
    end
    return nil, last_err
end

function master:listen(backlog)
    if self._fd == nil then return nil, "closed" end
    local rc = ws.listen(self._fd, tonumber(backlog) or 32)
    if rc ~= 0 then return nil, wsa_strerror(ws.WSAGetLastError()) end
    return 1
end

function master:accept()
    if self._fd == nil then return nil, "closed" end
    local deadline = nil
    if self._timeout ~= nil then deadline = gettime() + self._timeout end
    while true do
        local s = ws.accept(self._fd, nil, nil)
        if s ~= INVALID_SOCKET then
            local fd = tonumber(s)
            local arg = ffi.new("uint32_t[1]", 1)
            ws.ioctlsocket(fd, FIONBIO, arg)
            return new_master(fd, self._family)
        end
        local e = ws.WSAGetLastError()
        if e ~= WSAEWOULDBLOCK and e ~= WSAECONNABORTED then
            return nil, wsa_strerror(e)
        end
        local rem = nil
        if deadline ~= nil then
            rem = deadline - gettime()
            if rem < 0 then rem = 0 end
        end
        local ready, werr = wait_fd(self._fd, false, rem)
        if werr then return nil, werr end
        if not ready then return nil, "timeout" end
    end
end

function master:send(data, i, j)
    if self._fd == nil then return nil, "closed" end
    if type(data) ~= "string" then return nil, "invalid argument" end
    local size = #data
    local start = tonumber(i) or 1
    local finish = tonumber(j) or size
    if start < 0 then start = size + start + 1 end
    if finish < 0 then finish = size + finish + 1 end
    if start < 1 then start = 1 end
    if finish > size then finish = size end
    if start > finish then return start - 1 end
    local deadline = nil
    if self._timeout ~= nil then deadline = gettime() + self._timeout end
    local total = 0
    local base = ffi.cast("const char *", data)
    local count = finish - start + 1
    while total < count do
        local n = ws.send(self._fd, base + (start - 1) + total, count - total, 0)
        if n > 0 then
            total = total + n
        else
            local e = ws.WSAGetLastError()
            if e ~= WSAEWOULDBLOCK then
                self._sent = self._sent + total
                return nil, wsa_strerror(e), start - 1 + total
            end
            local rem = nil
            if deadline ~= nil then
                rem = deadline - gettime()
                if rem < 0 then rem = 0 end
            end
            local ready, werr = wait_fd(self._fd, true, rem)
            if werr then
                self._sent = self._sent + total
                return nil, werr, start - 1 + total
            end
            if not ready then
                self._sent = self._sent + total
                return nil, "timeout", start - 1 + total
            end
        end
    end
    self._sent = self._sent + total
    return start - 1 + total
end

-- Read more bytes from the socket into self._buf.
-- Returns true, or nil, error ("timeout", "closed", ...).
local function fill_buffer(self, deadline)
    local buf = ffi.new("char[8192]")
    while true do
        local n = ws.recv(self._fd, buf, 8192, 0)
        if n > 0 then
            self._buf = self._buf .. ffi.string(buf, n)
            return true
        elseif n == 0 then
            return nil, "closed"
        end
        local e = ws.WSAGetLastError()
        if e ~= WSAEWOULDBLOCK then
            return nil, wsa_strerror(e)
        end
        local rem = nil
        if deadline ~= nil then
            rem = deadline - gettime()
            if rem < 0 then rem = 0 end
        end
        local ready, werr = wait_fd(self._fd, false, rem)
        if werr then return nil, werr end
        if not ready then return nil, "timeout" end
    end
end

function master:receive(pattern, prefix)
    if self._fd == nil then return nil, "closed" end
    prefix = prefix or ""
    if pattern == nil then pattern = "*l" end
    local deadline = nil
    if self._timeout ~= nil then deadline = gettime() + self._timeout end
    local function consume(n)
        local out = self._buf:sub(1, n)
        self._buf = self._buf:sub(n + 1)
        self._received = self._received + n
        return out
    end
    if type(pattern) == "number" then
        local wanted = pattern
        if wanted < 0 then error("invalid receive pattern", 2) end
        local result = prefix
        while #result < wanted do
            if #self._buf == 0 then
                local ok, err = fill_buffer(self, deadline)
                if not ok then
                    return nil, err, result
                end
            end
            local need = wanted - #result
            if #self._buf < need then need = #self._buf end
            result = result .. consume(need)
        end
        if #prefix > wanted then result = prefix end
        return result
    end
    if pattern == "*l" then
        local result = prefix
        while true do
            local pos = string.find(self._buf, "\n", 1, true)
            if pos then
                local line = self._buf:sub(1, pos - 1)
                self._buf = self._buf:sub(pos + 1)
                self._received = self._received + pos
                line = string.gsub(line, "\r", "")
                return result .. line
            end
            if #self._buf > 0 then
                result = result .. string.gsub(self._buf, "\r", "")
                self._received = self._received + #self._buf
                self._buf = ""
            end
            local ok, err = fill_buffer(self, deadline)
            if not ok then
                return nil, err, result
            end
        end
    end
    if pattern == "*a" then
        local result = prefix
        local got = 0
        while true do
            if #self._buf > 0 then
                local chunk = consume(#self._buf)
                result = result .. chunk
                got = got + #chunk
            end
            local ok, err = fill_buffer(self, deadline)
            if not ok then
                if err == "closed" then
                    if got > 0 then return result end
                    return nil, "closed", result
                end
                return nil, err, result
            end
        end
    end
    error("invalid receive pattern", 2)
end

function master:getpeername()
    if self._fd == nil then return nil, "closed" end
    local buf = ffi.new("char[128]")
    local len = ffi.new("int[1]", 128)
    if ws.getpeername(self._fd, ffi.cast("struct co_sockaddr *", buf), len) ~= 0 then
        return nil, wsa_strerror(ws.WSAGetLastError())
    end
    local ip, port = sockaddr_ip(buf, self._family or AF_INET)
    return ip, port, family_name[self._family] or "unspec"
end

function master:getsockname()
    if self._fd == nil then return nil, "closed" end
    local buf = ffi.new("char[128]")
    local len = ffi.new("int[1]", 128)
    if ws.getsockname(self._fd, ffi.cast("struct co_sockaddr *", buf), len) ~= 0 then
        return nil, wsa_strerror(ws.WSAGetLastError())
    end
    local ip, port = sockaddr_ip(buf, self._family or AF_INET)
    return ip, tostring(port), family_name[self._family] or "unspec"
end

function master:setpeername(address, port)
    return self:connect(address, port)
end

function master:setsockname(address, port)
    return self:bind(address, port)
end

-----------------------------------------------------------------------------
-- Namespace functions
-----------------------------------------------------------------------------
local _M = {}

_M._VERSION = "LuaSocket 3.1.0"

function _M.tcp()
    return new_master(nil, AF_UNSPEC)
end

function _M.tcp4()
    local fd, err = create_socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    if not fd then return nil, err end
    return new_master(fd, AF_INET)
end

function _M.tcp6()
    local fd, err = create_socket(AF_INET6, SOCK_STREAM, IPPROTO_TCP)
    if not fd then return nil, err end
    return new_master(fd, AF_INET6)
end

function _M.connect(address, port, laddress, lport, family)
    local fam = AF_UNSPEC
    if family == "inet" then fam = AF_INET
    elseif family == "inet6" then fam = AF_INET6 end
    local sock = new_master(nil, fam)
    if laddress then
        local ok, err = sock:bind(laddress, lport or "0")
        if not ok then return nil, err end
    end
    local ok, err = sock:connect(address, port)
    if not ok then
        sock:close()
        return nil, err
    end
    return sock
end

function _M.skip(amount, ...)
    local n = select("#", ...)
    if amount >= n then return end
    return select(amount + 1, ...)
end

local ExceptionMT = {}
local function throw(err)
    return setmetatable({ err }, ExceptionMT)
end

function _M.newtry(finalizer)
    return function(...)
        local first = select(1, ...)
        if not first then
            if finalizer then finalizer() end
            error(throw(select(2, ...)), 0)
        end
        return ...
    end
end

function _M.protect(f)
    local function pack(...)
        return { n = select("#", ...), ... }
    end
    return function(...)
        local r = pack(pcall(f, ...))
        if r[1] then
            return unpack(r, 2, r.n)
        end
        local err = r[2]
        if type(err) == "table" and getmetatable(err) == ExceptionMT then
            return nil, err[1]
        end
        return nil, err
    end
end

function _M.gettime()
    return gettime()
end

function _M.sleep(seconds)
    sleep(seconds)
end

local dns = {}
_M.dns = dns

function dns.getaddrinfo(hostname)
    local list, err = resolve_addrs(hostname, nil, AF_UNSPEC, SOCK_STREAM, 0, false)
    if not list then return nil, err end
    local out = {}
    for i, ai in ipairs(list) do
        local ip = sockaddr_ip(ai.sa, ai.family)
        out[i] = {
            family = family_name[ai.family] or "unknown",
            addr = ip,
        }
    end
    return out
end

function dns.toip(address)
    local list, err = resolve_addrs(address, nil, AF_INET, SOCK_STREAM, 0, false)
    if not list then return nil, err end
    local ips = {}
    for _, ai in ipairs(list) do
        ips[#ips + 1] = sockaddr_ip(ai.sa, ai.family)
    end
    return ips[1], { name = address, ip = ips, alias = {} }
end

function dns.gethostname()
    local buf = ffi.new("char[257]")
    if ws.gethostname(buf, 256) ~= 0 then
        return nil, wsa_strerror(ws.WSAGetLastError())
    end
    return ffi.string(buf)
end

function _M.select(recvt, sendt, timeout)
    recvt = recvt or {}
    sendt = sendt or {}
    if #recvt == 0 and #sendt == 0 then
        if timeout and timeout > 0 then sleep(timeout) end
        return {}, {}
    end
    if #recvt > 64 or #sendt > 64 then
        return nil, "too many sockets"
    end
    local rfds, wfds
    if #recvt > 0 then
        rfds = ffi.new("struct co_fd_set")
        rfds.fd_count = #recvt
        for i, sock in ipairs(recvt) do
            rfds.fd_array[i - 1] = sock:getfd()
        end
    end
    if #sendt > 0 then
        wfds = ffi.new("struct co_fd_set")
        wfds.fd_count = #sendt
        for i, sock in ipairs(sendt) do
            wfds.fd_array[i - 1] = sock:getfd()
        end
    end
    local tv = make_timeval(timeout)
    local tvp = nil
    if timeout ~= nil then tvp = tv end
    local ret = ws.select(0, rfds, wfds, nil, tvp)
    if ret < 0 then
        return nil, wsa_strerror(ws.WSAGetLastError())
    end
    local rout, sout = {}, {}
    if rfds then
        for i = 0, rfds.fd_count - 1 do
            local fd = rfds.fd_array[i]
            for _, sock in ipairs(recvt) do
                if sock:getfd() == fd then rout[#rout + 1] = sock end
            end
        end
    end
    if wfds then
        for i = 0, wfds.fd_count - 1 do
            local fd = wfds.fd_array[i]
            for _, sock in ipairs(sendt) do
                if sock:getfd() == fd then sout[#sout + 1] = sock end
            end
        end
    end
    return rout, sout
end

return _M
