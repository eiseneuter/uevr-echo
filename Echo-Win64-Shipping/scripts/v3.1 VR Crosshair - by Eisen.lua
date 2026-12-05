local api = uevr.api

VRCrosshair = VRCrosshair or {}
local X = VRCrosshair
if X.visible == nil then X.visible = true end
X.config = X.config or {}
X.status = "waiting"

local DEFAULTS = {
    angle = 0.007,
    core_color = { 12.0, 12.0, 12.0, 1.0 },
    rim_color = { 0.0, 0.0, 0.0, 0.7 },
    rim_pad = 0.4,
    on_top = true,
    responsive_aa = true,
    depth_deadband = 0.08,
    near_rate = 12.0,
    aim_source = "control",
    min_dist = 60.0,
    max_dist = 30000.0,
    far_dist = 4000.0,
    far_rate = 6.0,
    pullback = 0.04,
    channels = { 0, 1 },
    object_types = { 2, 3, 5 },
    hide_keywords = { "crosshair", "reticle", "reticule" },
    host = "auto",
}
for k, v in pairs(DEFAULTS) do
    if X.config[k] == nil then X.config[k] = v end
end
local C = X.config

local SETTINGS_FILE = "vr_crosshair.json"
X.user = X.user or {}
local U = X.user
if U.enabled == nil then U.enabled = true end
if U.hide_game == nil then U.hide_game = true end
U.shape = U.shape or 1
U.size = U.size or 1.0
U.brightness = U.brightness or 1.0
U.color = U.color or 0.0
local LIMITS = { size = { 0.1, 2.5 }, brightness = { 0.05, 4.0 }, color = { 0, 8 } }
if json and json.load_file then
    local ok, data = pcall(json.load_file, SETTINGS_FILE)
    if ok and type(data) == "table" then
        if type(data.enabled) == "boolean" then U.enabled = data.enabled end
        if type(data.hide_game) == "boolean" then U.hide_game = data.hide_game end
        if type(data.shape) == "number" then U.shape = math.floor(data.shape + 0.5) end
        if type(data.size) == "number" then U.size = data.size end
        if type(data.brightness) == "number" then U.brightness = data.brightness end
        if type(data.color) == "number" then U.color = data.color end
    end
end

local function clamp_setting(v, lim)
    if type(v) ~= "number" or v ~= v then return lim[1] end
    return math.max(lim[1], math.min(lim[2], v))
end
U.size = clamp_setting(U.size, LIMITS.size)
U.brightness = clamp_setting(U.brightness, LIMITS.brightness)
if type(U.color) ~= "number" or U.color > LIMITS.color[2] or U.color < LIMITS.color[1] then U.color = 0 end

local function save_user()
    if json and json.dump_file then pcall(json.dump_file, SETTINGS_FILE, { enabled = U.enabled, hide_game = U.hide_game, shape = U.shape, size = U.size, brightness = U.brightness, color = U.color }, 4) end
end

local H = { list = {}, next_scan = 0.0, next_apply = 0.0, count = 0, active = false }

local function bars(with_top)
    local t = {
        { x = -1.7, y = 0.0, w = 1.6, h = 0.35 },
        { x = 1.7, y = 0.0, w = 1.6, h = 0.35 },
        { x = 0.0, y = -1.7, w = 0.35, h = 1.6 },
    }
    if with_top then t[#t + 1] = { x = 0.0, y = 1.7, w = 0.35, h = 1.6 } end
    return t
end

local function ring(radius, count, thick)
    local t = {}
    local len = 2.0 * math.pi * radius / count * 1.25
    for i = 0, count - 1 do
        local a = (i + 0.5) / count * 2.0 * math.pi
        t[#t + 1] = { x = math.cos(a) * radius, y = math.sin(a) * radius, w = len, h = thick, roll = -(math.deg(a) + 90.0) }
    end
    return t
end

local function with_dot(t, size)
    t[#t + 1] = { x = 0.0, y = 0.0, w = size, h = size }
    return t
end

local SHAPES = {
    { name = "Dot", parts = { { x = 0.0, y = 0.0, w = 1.0, h = 1.0 } } },
    { name = "Cross", parts = bars(true) },
    { name = "Cross + Dot", parts = with_dot(bars(true), 0.6) },
    { name = "T-Cross + Dot", parts = with_dot(bars(false), 0.6) },
    { name = "Circle", parts = ring(1.9, 12, 0.3) },
    { name = "Circle + Dot", parts = with_dot(ring(1.9, 12, 0.3), 0.6) },
    { name = "Circle + Cross", parts = (function()
        local t = ring(2.6, 14, 0.3)
        for _, b in ipairs(bars(true)) do t[#t + 1] = { x = b.x * 0.75, y = b.y * 0.75, w = b.w * 0.75 + (b.w < 1.0 and 0.09 or 0.0), h = b.h * 0.75 + (b.h < 1.0 and 0.09 or 0.0) } end
        return t
    end)() },
}

local R = { ready = false, next_init = 0.0, t = 0.0, owner = nil, parts = nil, built_shape = nil, shown = nil, depth = nil, obj_ok = true, mat_name = "none", mesh_name = "none", mesh_unit = 100.0, host_kind = "none", next_build = 0.0, next_log = 0.0 }

local DEBUG_FILE = "vr_crosshair_debug.json"
local LOG = { lines = {}, dirty = false, next_dump = 0.0 }

local function log(msg)
    msg = tostring(msg)
    LOG.lines[#LOG.lines + 1] = string.format("%.1f %s", R.t, msg)
    if #LOG.lines > 40 then table.remove(LOG.lines, 1) end
    LOG.dirty = true
    pcall(function() uevr.params.functions.log_info("[VR Crosshair] " .. (msg:gsub("%%", "%%%%"))) end)
end

local function dump_debug()
    if not (json and json.dump_file) then return end
    LOG.dirty = false
    pcall(json.dump_file, DEBUG_FILE, {
        version = "3.1", time = R.t, status = X.status, material = R.mat_name, mesh = R.mesh_name, mesh_unit = R.mesh_unit,
        host = R.host_kind, no_depth_test = R.on_top or false, responsive_aa = R.raa or false, ready = R.ready,
        detail = R.dbg or {}, log = LOG.lines,
    }, 4)
end

local function exists(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:get_address() end)
    return ok and v ~= nil and v ~= 0
end

local function cdo(path)
    local c = api:find_uobject(path)
    if not c then return nil end
    return c:get_class_default_object()
end

local function mesh_score(n)
    if n:find("sky", 1, true) or n:find("collision", 1, true) or n:find("inv", 1, true) or n:find("inner", 1, true) then return -1 end
    if n == "sphere" or n == "sm_sphere" or n == "s_sphere" then return 5 end
    if n:find("sphere", 1, true) then return 3 end
    if n == "cube" or n == "sm_cube" or n == "box" or n == "sm_box" then return 2 end
    if n:find("cube", 1, true) or n:find("box", 1, true) then return 1 end
    return -1
end

local function find_mesh()
    for _, path in ipairs({
        "StaticMesh /Engine/BasicShapes/Sphere.Sphere",
        "StaticMesh /Engine/EngineMeshes/Sphere.Sphere",
        "StaticMesh /Engine/BasicShapes/Cube.Cube",
        "StaticMesh /Engine/EngineMeshes/Cube.Cube",
    }) do
        local m = api:find_uobject(path)
        if m then return m, path:match("([^/]+)$") end
    end
    local cls = api:find_uobject("Class /Script/Engine.StaticMesh")
    local list = cls and UEVR_UObjectHook.get_objects_by_class(cls, false) or nil
    if not list then return nil, "none" end
    local best, best_name, best_score = nil, "none", 0
    for _, o in ipairs(list) do
        local ok, n = pcall(function() return o:get_fname():to_string():lower() end)
        if ok and n then
            local sc = mesh_score(n)
            if sc > best_score then best, best_name, best_score = o, n, sc end
        end
    end
    return best, best_name
end

local function mesh_size(m)
    local ok, b = pcall(function() return m:GetBounds() end)
    if ok and b then
        local ok2, sz = pcall(function() return 2.0 * math.max(b.BoxExtent.Y, b.BoxExtent.Z) end)
        if ok2 and sz and sz > 0.5 and sz < 100000.0 then return sz end
    end
    local ok3, box = pcall(function() return m:GetBoundingBox() end)
    if ok3 and box then
        local ok4, sz = pcall(function() return math.max(box.Max.Y - box.Min.Y, box.Max.Z - box.Min.Z) end)
        if ok4 and sz and sz > 0.5 and sz < 100000.0 then return sz end
    end
    return 100.0
end

local function set_flag(m, name, value)
    local ok = pcall(function() m[name] = value end)
    local ok2, v = pcall(function() return m[name] end)
    return ok and ok2 and v == value
end

local function find_material()
    local m = api:find_uobject("Material /Engine/EngineMaterials/PhAT_JointLimitMaterial.PhAT_JointLimitMaterial")
    local name = "PhAT_JointLimitMaterial"
    if not m then
        m = api:find_uobject("Material /Engine/EngineDebugMaterials/DebugMeshMaterial.DebugMeshMaterial")
        name = "DebugMeshMaterial"
        if not m then
            local ok, em = pcall(function() return api:get_engine().DebugMeshMaterial end)
            if ok and exists(em) then m = em end
        end
    end
    if not m then
        m = api:find_uobject("Material /Engine/EngineDebugMaterials/M_SimpleUnlitTranslucent.M_SimpleUnlitTranslucent")
        name = "M_SimpleUnlitTranslucent"
    end
    if not m then return nil, "none (default material)" end

    R.on_top = C.on_top and set_flag(m, "bDisableDepthTest", true) or false
    R.raa = C.responsive_aa and set_flag(m, "bEnableResponsiveAA", true) or false
    local tags = {}
    tags[#tags + 1] = R.on_top and "no depth test" or "depth tested"
    if R.raa then tags[#tags + 1] = "responsive AA" end
    return m, name .. " (" .. table.concat(tags, ", ") .. ")"
end

local function init()
    R.ksl = cdo("Class /Script/Engine.KismetSystemLibrary")
    R.cls_smc = api:find_uobject("Class /Script/Engine.StaticMeshComponent")
    R.mesh, R.mesh_name = find_mesh()
    if R.mesh then R.mesh_unit = mesh_size(R.mesh) end
    R.mat, R.mat_name = find_material()
    local ksl_str = cdo("Class /Script/Engine.KismetStringLibrary")
    if ksl_str then
        local ok, n = pcall(function() return ksl_str:Conv_StringToName("Color") end)
        if ok and n ~= nil then R.color_name = n end
        local ok2, n2 = pcall(function() return ksl_str:Conv_StringToName("") end)
        if ok2 and n2 ~= nil then R.none_name = n2 end
    end
    local vs = api:find_uobject("ScriptStruct /Script/CoreUObject.Vector")
    local hr = api:find_uobject("ScriptStruct /Script/Engine.HitResult")
    local lc = api:find_uobject("ScriptStruct /Script/CoreUObject.LinearColor")
    local rs = api:find_uobject("ScriptStruct /Script/CoreUObject.Rotator")
    if not (R.ksl and R.cls_smc and R.mesh and vs and hr and lc and rs) then
        X.status = string.format("init failed (missing engine objects: %s%s%s%s)", R.ksl and "" or "KismetSystemLibrary ",
            R.cls_smc and "" or "StaticMeshComponent ", R.mesh and "" or "mesh ", (vs and hr and lc and rs) and "" or "structs")
        log(X.status)
        return false
    end
    log(string.format("mesh %s (%.1f cm), material %s", R.mesh_name, R.mesh_unit, R.mat_name))
    R.a = StructObject.new(vs)
    R.b = StructObject.new(vs)
    R.p = StructObject.new(vs)
    R.sc = StructObject.new(vs)
    R.hit = StructObject.new(hr)
    R.hit2 = StructObject.new(hr)
    R.col = StructObject.new(lc)
    R.rot = StructObject.new(rs)
    R.ready = true
    return true
end

local function set_shown(v)
    if R.shown == v then return end
    R.shown = v
    if not v then R.depth = nil end
    if not R.parts then return end
    for _, part in ipairs(R.parts) do
        if exists(part.core) then part.core:SetVisibility(v, false) end
        if exists(part.rim) then part.rim:SetVisibility(v, false) end
    end
end

local COLORS = {
    [0] = { name = "White",  c = { 12.0, 12.0, 12.0 } },
    { name = "Red",    c = { 4.0, 0.08, 0.08 } },
    { name = "Orange", c = { 4.0, 1.0, 0.0 } },
    { name = "Yellow", c = { 3.5, 3.0, 0.0 } },
    { name = "Green",  c = { 0.1, 3.5, 0.1 } },
    { name = "Cyan",   c = { 0.0, 3.0, 3.5 } },
    { name = "Blue",   c = { 0.15, 0.4, 4.0 } },
    { name = "Purple", c = { 2.0, 0.1, 4.0 } },
    { name = "Pink",   c = { 4.0, 0.6, 2.0 } },
}

local function color_index()
    local i = math.floor((U.color or 0) + 0.5)
    if COLORS[i] == nil then i = 0 end
    return i
end

local function core_color()
    local c = COLORS[color_index()].c
    return { c[1], c[2], c[3], C.core_color[4] }
end

local function set_color(mi, color, gain)
    if not exists(mi) then return end
    R.col.R, R.col.G, R.col.B, R.col.A = color[1] * gain, color[2] * gain, color[3] * gain, color[4]
    pcall(function() mi:SetVectorParameterValue(R.color_name or "Color", R.col) end)
end

local function spawn_mesh_actor(p)
    local gs = cdo("Class /Script/Engine.GameplayStatics")
    local acls = api:find_uobject("Class /Script/Engine.StaticMeshActor")
    local ts = api:find_uobject("ScriptStruct /Script/CoreUObject.Transform")
    if not (gs and acls and ts) then return nil end
    local ok, a = pcall(function()
        local world = api:get_engine().GameViewport.World
        local t = StructObject.new(ts)
        if not pcall(function() t.Rotation.X, t.Rotation.Y, t.Rotation.Z, t.Rotation.W = 0.0, 0.0, 0.0, 1.0 end) then
            t.Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 }
        end
        if not pcall(function() t.Scale3D.X, t.Scale3D.Y, t.Scale3D.Z = 1.0, 1.0, 1.0 end) then
            t.Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 }
        end
        pcall(function()
            local l = p:K2_GetActorLocation()
            t.Translation.X, t.Translation.Y, t.Translation.Z = l.X, l.Y, l.Z
        end)
        local actor = gs:BeginDeferredActorSpawnFromClass(world, acls, t, 1, nil)
        if actor == nil then return nil end
        gs:FinishSpawningActor(actor, t)
        pcall(function() actor:SetActorEnableCollision(false) end)
        pcall(function() p.CapsuleComponent:IgnoreActorWhenMoving(actor, true) end)
        return actor
    end)
    if ok and exists(a) then return a end
    return nil
end

local function make_part(p, color, gain, priority)
    local c = nil
    pcall(function() c = api:add_component_by_class(p, R.cls_smc, false) end)
    local actor = nil
    if not exists(c) then
        actor = spawn_mesh_actor(p)
        if not actor then return nil end
        c = actor.StaticMeshComponent
        if not exists(c) then pcall(function() actor:K2_DestroyActor() end) return nil end
        pcall(function() c:SetMobility(2) end)
        pcall(function() if c.Mobility ~= 2 then c.Mobility = 2 end end)
        R.actor_parts = R.actor_parts or {}
        R.actor_parts[#R.actor_parts + 1] = actor
        if not R.logged_actor_parts then
            R.logged_actor_parts = true
            log("components cannot be added in this game: crosshair parts are own actors")
        end
    end
    c:SetStaticMesh(R.mesh)
    c:SetCollisionEnabled(0)
    c:SetCastShadow(false)
    c:SetAbsolute(true, true, true)
    pcall(function() c:SetTranslucentSortPriority(priority) end)
    local mi = nil
    if R.mat then
        local ok_m, res = pcall(function() return c:CreateDynamicMaterialInstance(0, R.mat, R.none_name) end)
        if ok_m then mi = res else c:SetMaterial(0, R.mat) end
        set_color(mi, color, gain)
    end
    c:SetVisibility(false, false)
    return c, mi
end

local function destroy_parts()
    if R.actor_parts then
        for _, a in ipairs(R.actor_parts) do
            if exists(a) then pcall(function() a:K2_DestroyActor() end) end
        end
        R.actor_parts = nil
    end
    if not R.parts then return end
    for _, part in ipairs(R.parts) do
        for _, c in ipairs({ part.core, part.rim }) do
            if exists(c) then pcall(function() c:K2_DestroyComponent(c) end) end
        end
    end
    R.parts = nil
end

local function build_parts(p)
    destroy_parts()
    local shape = SHAPES[U.shape] or SHAPES[1]
    local parts = {}
    for _, def in ipairs(shape.parts) do
        local rim = make_part(p, C.rim_color, 1.0, 100)
        local core, mi = make_part(p, core_color(), U.brightness, 101)
        if not core then return false end
        parts[#parts + 1] = { def = def, core = core, rim = rim, mid = mi }
    end
    R.parts = parts
    R.built_shape = U.shape
    R.shown = false
    return true
end

local function apply_brightness()
    if not R.parts then return end
    for _, part in ipairs(R.parts) do set_color(part.mid, core_color(), U.brightness) end
end

local function spawn_host(p)
    local gs = cdo("Class /Script/Engine.GameplayStatics")
    local acls = api:find_uobject("Class /Script/Engine.Actor")
    local ts = api:find_uobject("ScriptStruct /Script/CoreUObject.Transform")
    if not (gs and acls and ts) then return nil end
    local ok, a = pcall(function()
        local world = api:get_engine().GameViewport.World
        local t = StructObject.new(ts)
        if not pcall(function() t.Rotation.X, t.Rotation.Y, t.Rotation.Z, t.Rotation.W = 0.0, 0.0, 0.0, 1.0 end) then
            t.Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 }
        end
        if not pcall(function() t.Scale3D.X, t.Scale3D.Y, t.Scale3D.Z = 1.0, 1.0, 1.0 end) then
            t.Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 }
        end
        pcall(function()
            local l = p:K2_GetActorLocation()
            t.Translation.X, t.Translation.Y, t.Translation.Z = l.X, l.Y, l.Z
        end)
        local actor = gs:BeginDeferredActorSpawnFromClass(world, acls, t, 1, nil)
        if actor == nil then return nil end
        gs:FinishSpawningActor(actor, t)
        return actor
    end)
    if ok and exists(a) then return a end
    log("spawning an own host actor failed: " .. tostring(a))
    return nil
end

local function pawn_hidden(p)
    local ok, v = pcall(function() return p.bHidden end)
    return ok and v == true
end

local function pick_host(p)
    local want_spawn = C.host == "spawn" or (C.host ~= "pawn" and (R.pawn_failed or pawn_hidden(p)))
    if want_spawn and not R.spawn_failed then
        if not exists(R.host) then R.host = spawn_host(p) end
        if exists(R.host) then
            R.host_kind = "own actor"
            return R.host
        end
        R.spawn_failed = true
    end
    R.host_kind = pawn_hidden(p) and "pawn (hidden!)" or "pawn"
    return p
end

local function dir_from(pitch, yaw)
    local pr, yr = math.rad(pitch), math.rad(yaw)
    local cp = math.cos(pr)
    return cp * math.cos(yr), cp * math.sin(yr), math.sin(pr)
end

local function default_aim(p, pc)
    local cm = pc.PlayerCameraManager
    if not exists(cm) then return nil end
    local l = cm:GetCameraLocation()
    local r = (C.aim_source == "camera") and cm:GetCameraRotation() or pc:GetControlRotation()
    local dx, dy, dz = dir_from(r.Pitch, r.Yaw)
    return l.X, l.Y, l.Z, dx, dy, dz
end

local function hit_distance(sx, sy, sz)
    if not R.hit.bBlockingHit then return nil end
    local l = R.hit.Location
    return math.sqrt((l.X - sx) ^ 2 + (l.Y - sy) ^ 2 + (l.Z - sz) ^ 2)
end

local function hide_restore()
    for _, o in ipairs(H.list) do
        if exists(o) then pcall(function() o:SetRenderOpacity(1.0) end) end
    end
    H.list, H.count, H.active = {}, 0, false
end

local function hide_scan()
    R.cls_uw = R.cls_uw or api:find_uobject("Class /Script/UMG.UserWidget")
    R.cls_img = R.cls_img or api:find_uobject("Class /Script/UMG.Image")
    local found = {}
    for _, cls in ipairs({ R.cls_uw, R.cls_img }) do
        local list = cls and UEVR_UObjectHook.get_objects_by_class(cls, false) or nil
        if list then
            for _, o in ipairs(list) do
                local ok, name = pcall(function()
                    return (o:get_class():get_fname():to_string() .. " " .. o:get_fname():to_string()):lower()
                end)
                if ok and name and not name:find("default__", 1, true) then
                    for _, w in ipairs(C.hide_keywords) do
                        if name:find(w, 1, true) then
                            if pcall(function() o:SetRenderOpacity(0.0) end) then found[#found + 1] = o end
                            break
                        end
                    end
                end
            end
        end
    end
    H.list, H.count, H.active = found, #found, true
end

local function hide_tick()
    if U.hide_game then
        if R.t >= H.next_scan then
            H.next_scan = R.t + ((H.count > 0) and 30.0 or 6.0)
            H.next_apply = R.t + 1.0
            hide_scan()
        elseif R.t >= H.next_apply then
            H.next_apply = R.t + 1.0
            for _, o in ipairs(H.list) do
                if exists(o) then pcall(function() o:SetRenderOpacity(0.0) end) end
            end
        end
    elseif H.active then
        hide_restore()
    end
end

local function first_hit(p, sx, sy, sz, tx, ty, tz)
    if not R.ready then return nil end
    R.a.X, R.a.Y, R.a.Z = sx, sy, sz
    R.b.X, R.b.Y, R.b.Z = tx, ty, tz
    local best = nil

    if R.trace_fn == nil then
        R.trace_fn = false
        local variants = {
            { "LineTraceSingle", true }, { "LineTraceSingle", false },
            { "LineTraceSingle_NEW", true }, { "LineTraceSingle_NEW", false },
        }
        for _, v in ipairs(variants) do
            local ok = pcall(function()
                if v[2] then
                    return R.ksl[v[1]](R.ksl, p, R.a, R.b, C.channels[1], false, {}, 0, R.hit, true, R.col, R.col, 0.0)
                end
                return R.ksl[v[1]](R.ksl, p, R.a, R.b, C.channels[1], false, {}, 0, R.hit, true)
            end)
            if ok then R.trace_fn = v break end
        end
        log("line trace: " .. (R.trace_fn and (R.trace_fn[1] .. (R.trace_fn[2] and " (with colours)" or " (short)")) or "not available, fixed distance"))
    end
    if R.trace_fn then
        local name, long = R.trace_fn[1], R.trace_fn[2]
        for _, ch in ipairs(C.channels) do
            local ok, res = pcall(function()
                if long then return R.ksl[name](R.ksl, p, R.a, R.b, ch, false, {}, 0, R.hit, true, R.col, R.col, 0.0) end
                return R.ksl[name](R.ksl, p, R.a, R.b, ch, false, {}, 0, R.hit, true)
            end)
            if ok and res then
                local d = hit_distance(sx, sy, sz)
                if d and (best == nil or d < best) then best = d end
            end
        end
    end
    if R.obj_ok and C.object_types and #C.object_types > 0 then
        local ok, res = pcall(function()
            return R.ksl:LineTraceSingleForObjects(p, R.a, R.b, C.object_types, false, {}, 0, R.hit, true, R.col, R.col, 0.0)
        end)
        if not ok then
            R.obj_ok = false
        elseif res then
            local d = hit_distance(sx, sy, sz)
            if d and (best == nil or d < best) then best = d end
        end
    end
    return best
end

function X.trace(p, sx, sy, sz, dx, dy, dz, min_d, max_d)
    min_d, max_d = min_d or 0.0, max_d or C.max_dist
    local d = first_hit(p, sx + dx * min_d, sy + dy * min_d, sz + dz * min_d, sx + dx * max_d, sy + dy * max_d, sz + dz * max_d)
    return d and (d + min_d) or nil
end

local function tick(dt)
    if not R.ready then
        if R.t < R.next_init then return end
        R.next_init = R.t + 2.0
        if not init() then return end
    end
    if not U.enabled then
        set_shown(false)
        X.status = "switched off"
        return
    end
    if not X.visible then
        set_shown(false)
        X.status = "hidden"
        return
    end
    local p = api:get_local_pawn(0)
    local pc = api:get_player_controller(0)
    local dbg = R.dbg or {}
    R.dbg = dbg
    if exists(p) then
        local pa = p:get_address()
        if R.dbg_pawn_addr ~= pa then
            local okn, nm = pcall(function() return p:get_full_name() end)
            R.dbg_pawn_addr, R.dbg_pawn_name = pa, okn and nm or "?"
        end
        dbg.pawn = R.dbg_pawn_name
    else
        dbg.pawn = "none"
    end
    dbg.controller = exists(pc) and "ok" or "none"
    if not (exists(p) and exists(pc)) then
        X.status = "no pawn"
        return
    end
    dbg.camera_manager = exists(pc.PlayerCameraManager) and "ok" or "none"
    dbg.pawn_hidden = pawn_hidden(p)
    local ex, ey, ez, dx, dy, dz = (X.aim_provider or default_aim)(p, pc)
    dbg.eye = ex and { ex, ey, ez } or "none"
    dbg.dir = dx and { dx, dy, dz } or "none"
    if not (ex and dx) then
        set_shown(false)
        X.status = "hidden (no aim)"
        return
    end
    local host = pick_host(p)
    local addr = host:get_address()

    local world_addr = nil
    pcall(function() world_addr = api:get_engine().GameViewport.World:get_address() end)
    local parts_dead = false
    if R.parts then
        local ok_v, valid = pcall(function()
            local ksys = cdo("Class /Script/Engine.KismetSystemLibrary")
            for _, part in ipairs(R.parts) do
                if not ksys:IsValid(part.core) then return false end
            end
            return true
        end)
        if not ok_v or not valid then parts_dead = true end
    end
    if world_addr ~= R.world_addr or parts_dead then
        if R.world_addr ~= nil or parts_dead then
            log(parts_dead and "crosshair parts are gone (reload / respawn): rebuilding" or "new level: rebuilding the crosshair")
        end
        R.world_addr = world_addr
        R.parts, R.actor_parts, R.owner, R.host = nil, nil, nil, nil
        R.pawn_failed, R.spawn_failed, R.depth = nil, nil, nil
        R.next_build = R.t + 0.3

        R.ready = false
        R.next_init = 0.0
        R.trace_fn = nil
        return
    end
    if addr ~= R.owner or R.parts == nil or R.built_shape ~= U.shape or not exists(R.parts[1].core) then
        if R.t < R.next_build then return end
        if addr ~= R.owner then R.parts = nil end
        R.owner = addr
        if not build_parts(host) then
            if host == p then R.pawn_failed = true else R.host = nil R.spawn_failed = true end
            R.next_build = R.t + 2.0
            X.status = "marker creation failed on " .. R.host_kind
            return
        end
        log(string.format("markers built on %s", R.host_kind))
    end
    local s0 = C.min_dist
    local d = first_hit(p, ex + dx * s0, ey + dy * s0, ez + dz * s0, ex + dx * C.max_dist, ey + dy * C.max_dist, ez + dz * C.max_dist)
    d = d and (d + s0) or C.far_dist
    local dist
    if R.on_top then

        if R.depth == nil then
            R.depth = d
        elseif math.abs(d - R.depth) > R.depth * C.depth_deadband then
            local rate = (d < R.depth) and C.near_rate or C.far_rate
            R.depth = R.depth + (d - R.depth) * (1.0 - math.exp(-dt * rate))
        end
        dist = math.max(R.depth, s0 * 0.5)
    else
        if R.depth == nil or d < R.depth then
            R.depth = d
        else
            R.depth = R.depth + (d - R.depth) * (1.0 - math.exp(-dt * C.far_rate))
        end
        dist = R.depth * (1.0 - C.pullback)
        local u0 = math.max(dist * C.angle * U.size, 0.1)
        dist = math.max(dist - u0 * 3.0, s0 * 0.5)
    end
    local unit = math.max(dist * C.angle * U.size, 0.03)
    local cx, cy, cz = ex + dx * dist, ey + dy * dist, ez + dz * dist
    dbg.trace_hit = d
    dbg.dist = dist
    dbg.unit_cm = unit
    dbg.marker = { cx, cy, cz }
    dbg.parts = R.parts and #R.parts or 0
    dbg.shown = R.shown
    if R.t >= (R.dbg_core_next or 0.0) and R.parts and R.parts[1] and exists(R.parts[1].core) then
        R.dbg_core_next = R.t + 1.0
        local c = R.parts[1].core
        pcall(function()
            dbg.core_visible = c:IsVisible()
            dbg.core_registered = c:IsRegistered()
            local l = c:K2_GetComponentLocation()
            dbg.core_location = { l.X, l.Y, l.Z }
            local sc = c:K2_GetComponentScale()
            dbg.core_scale = { sc.X, sc.Y, sc.Z }
            dbg.core_mesh = c.StaticMesh and c.StaticMesh:get_fname():to_string() or "none"
            local m = c:GetMaterial(0)
            dbg.core_material = m and m:get_full_name() or "none"
        end)
    end
    local pitch = math.asin(math.max(-1.0, math.min(1.0, dz)))
    local yaw = math.atan(dy, dx)
    local sp, cp, sy, cyw = math.sin(pitch), math.cos(pitch), math.sin(yaw), math.cos(yaw)
    local rx, ry = -sy, cyw
    local ux, uy, uz = -sp * cyw, -sp * sy, cp
    R.rot.Pitch, R.rot.Yaw = math.deg(pitch), math.deg(yaw)
    local k = unit / R.mesh_unit
    local pad = C.rim_pad * k
    local ok_place, err_place = pcall(function()
    for _, part in ipairs(R.parts) do
        local d = part.def
        local ox, oy = d.x * unit, d.y * unit
        R.p.X, R.p.Y, R.p.Z = cx + rx * ox + ux * oy, cy + ry * ox + uy * oy, cz + uz * oy
        R.rot.Roll = d.roll or 0.0
        local depth = math.min(d.w, d.h) * k
        part.core:K2_SetWorldLocationAndRotation(R.p, R.rot, false, R.hit2, false)
        R.sc.X, R.sc.Y, R.sc.Z = depth, d.w * k, d.h * k
        part.core:SetWorldScale3D(R.sc)
        if exists(part.rim) then
            part.rim:K2_SetWorldLocationAndRotation(R.p, R.rot, false, R.hit2, false)
            R.sc.X, R.sc.Y, R.sc.Z = depth + pad, d.w * k + pad, d.h * k + pad
            part.rim:SetWorldScale3D(R.sc)
        end
    end
    end)
    if not ok_place then
        log("placing the crosshair failed (" .. tostring(err_place):sub(1, 80) .. "): rebuilding")
        R.parts, R.actor_parts, R.owner, R.host, R.depth = nil, nil, nil, nil, nil
        R.next_build = R.t + 1.0
        return
    end
    set_shown(true)
    X.status = string.format("active (%.1f m)", R.depth / 100.0)
end

uevr.sdk.callbacks.on_pre_engine_tick(function(engine, delta)
    local dt = math.min(delta or 0.016, 0.1)
    R.t = R.t + dt
    local ok, err = pcall(tick, dt)
    if not ok then X.status = "error: " .. tostring(err):sub(1, 90) end
    if X.status ~= R.logged_status and R.t >= R.next_log then
        R.logged_status, R.next_log = X.status, R.t + 1.0
        log("status: " .. X.status)
    end
    if (LOG.dirty and R.t >= LOG.next_dump) or R.t >= (LOG.force or 0.0) then
        LOG.next_dump, LOG.force = R.t + 3.0, R.t + 30.0
        dump_debug()
    end
    pcall(hide_tick)
    if R.save_at and R.t >= R.save_at then
        R.save_at = nil
        save_user()
    end
end)

uevr.sdk.callbacks.on_draw_ui(function()
    imgui.text("VR Crosshair  |  Version 3.1  |  Author: Eisen / youtube.com/@VR.Injektor")
    local checkbox = imgui.checkbox or imgui.Checkbox
    if checkbox then
        local ok, changed, value = pcall(checkbox, "Show 3D crosshair", U.enabled)
        if ok and changed then U.enabled = value save_user() end
        local ok2, changed2, value2 = pcall(checkbox, "Hide the 2D crosshair of the game (works sometimes)", U.hide_game)
        if ok2 and changed2 then U.hide_game = value2 H.next_scan = 0.0 save_user() end
    end
    imgui.text("")
    local slider = imgui.slider_float or imgui.SliderFloat
    if slider then
        local ok, changed, value = pcall(slider, "Shape: " .. (SHAPES[U.shape] or SHAPES[1]).name .. "###vrch_shape", U.shape, 1, #SHAPES)
        if ok and changed then
            local n = math.max(1, math.min(#SHAPES, math.floor(value + 0.5)))
            if n ~= U.shape then U.shape = n R.save_at = R.t + 1.0 end
        end
        local ok2, changed2, value2 = pcall(slider, "Size", U.size, LIMITS.size[1], LIMITS.size[2])
        if ok2 and changed2 then U.size = clamp_setting(value2, LIMITS.size) R.save_at = R.t + 1.0 end
        local ok3, changed3, value3 = pcall(slider, "Brightness", U.brightness, LIMITS.brightness[1], LIMITS.brightness[2])
        if ok3 and changed3 then U.brightness = clamp_setting(value3, LIMITS.brightness) apply_brightness() R.save_at = R.t + 1.0 end
        local ok4, changed4, value4 = pcall(slider, "Color: " .. COLORS[color_index()].name .. "###vrch_color", U.color, LIMITS.color[1], LIMITS.color[2])
        if ok4 and changed4 then
            local n = math.max(LIMITS.color[1], math.min(LIMITS.color[2], math.floor(value4 + 0.5)))
            if n ~= color_index() then U.color = n apply_brightness() R.save_at = R.t + 1.0 else U.color = value4 end
        end
    end
end)
