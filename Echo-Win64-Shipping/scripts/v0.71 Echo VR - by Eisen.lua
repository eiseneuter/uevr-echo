local api = uevr.api

local SCRIPT_NAME, SCRIPT_VERSION, SCRIPT_AUTHOR = "Echo VR", "0.71", "Eisen / youtube.com/@VR.Injektor"
local SETTINGS_FILE = "echo_vr.json"
local DEBUG_FILE = "echo_vr_debug.json"

local DEFAULTS = { first_person = true, turn_speed = 120.0, stick_deadzone = 0.2,
                   turn_anim_speed = 3.0,  hud_steady = true,  head_bob = false }
local SHADOW_SIZE, SHADOW_UP = 15.5, 0.0
local DIGITS = { [0] = "abcdef", "bc", "abdeg", "abcdg", "bcfg", "acdfg", "acdefg", "abc", "abcdefg", "abcdfg" }
local SEGMENTS = "abcdefg"
local MARKER_REACHED = 200.0
local OWN_TAG = 1.000123
local MARKER_SIZE, MARKER_LINE, MARKER_COLOR, MARKER_MAX = 0.0153, 0.07, { 0.1, 1.2, 3.0, 1.0 }, 6
local MENU_FWD, MENU_RIGHT, MENU_UP, MENU_TURN = 4.913000106811523, -64.25, 3.125, -113.625
local CAM_FORWARD, CAM_RIGHT, CAM_UP = 24.249000549316406, 2.0, 20.874000549316406
local AIM_PITCH_DOWN, AIM_YAW_OFFSET, AIM_TURN_LIMIT, AIM_SMOOTH = 65.0, -15.0, 60.0, 0.1
local HOLO = { size = 0.8809999823570251, cells_size = 1.4320000410079956, fwd = 5.000999927520752, up = -42.21200180053711,
               depth = 19.033000946044922, turn = -36.0, inter_side = 14.085000038146973, inter_up = 0.0,
               aim_cells_depth = 0.0, aim_cells_up = 0.0, aim_cells_turn = 0.0, aim_cells_size = 1.8930000066757202 }
local HOLO_ORIG = { ring = { s = 1.0, ry = 0.0 }, inter = { s = 0.6489999890327454, ry = 1.6880035400390625 },
                    cells = { s = 0.4212009906768799, ry = 3.3759613037109375 } }

local U = {}
for k, v in pairs(DEFAULTS) do U[k] = v end
pcall(function()
    local data = json.load_file(SETTINGS_FILE)
    if type(data) == "table" then
        for k, v in pairs(DEFAULTS) do
            if type(data[k]) == type(v) then U[k] = data[k] end
        end
    end
end)
local function save_user()
    pcall(json.dump_file, SETTINGS_FILE, U, 4)
end

local R = { t = 0.0, log = {}, names = {}, classes = {}, status = "waiting", next_dump = 0.0 }

local function log(msg)
    R.log[#R.log + 1] = string.format("%.1f %s", R.t, tostring(msg))
    if #R.log > 80 then table.remove(R.log, 1) end
end

local function log_once(key, msg)
    R.once = R.once or {}
    if R.once[key] ~= msg then R.once[key] = msg log(msg) end
end

local function exists(o)
    if o == nil then return false end
    local ok, v = pcall(function() return UEVR_UObjectHook.exists(o) end)
    return ok and v == true
end

local function alive(o)
    if not exists(o) then return false end
    local ok, v = pcall(function()
        if R.ksys == nil then
            local c = api:find_uobject("Class /Script/Engine.KismetSystemLibrary")
            R.ksys = c and c:get_class_default_object() or false
        end
        if not R.ksys then return true end
        return R.ksys:IsValid(o)
    end)
    return ok and v == true
end

local function settled()
    return R.t >= (R.settle or 0.0)
end

local function forget_world(why)
    R.mk, R.mk_seen, R.mk_targets, R.mk_done = {}, {}, {}, {}
    R.mk_mesh, R.mk_mat, R.sphere = nil, nil, nil
    R.shadow_actor, R.shadow_comp, R.shadow_scale, R.shadow_on = nil, nil, nil, nil
    for _, st in pairs(R.huds or {}) do st.list, st.next = {}, 0.0 end
    R.gm_hidden, R.gm_game, R.gm_set = nil, nil, nil
    R.char_pawn, R.head_hidden, R.turn_orig, R.anim_rate = nil, nil, nil, nil
    R.active = false
    for k in pairs(R.classes) do
        if not k:find("^Class /Script/") and not k:find("^ScriptStruct /Script/") then R.classes[k] = nil end
    end
    R.orphans_done = nil
    R.vt_addr, R.mont_addr, R.mont_name, R.mk_cache = nil, nil, nil, {}
    R.settle = R.t + 3.0
    R.forgets = (R.forgets or 0) + 1
    if R.forgets <= 40 then log(why .. ": references dropped untouched, own objects are rebuilt in 3 s") end
end

local function world_guard(p)
    local wa, pa = 0, 0
    pcall(function() wa = api:get_engine().GameViewport.World:get_address() end)
    pcall(function() if p ~= nil then pa = p:get_address() end end)
    if R.world_addr == nil then
        R.world_addr, R.pawn_addr = wa, pa
        return
    end
    if wa ~= R.world_addr then
        R.world_addr, R.pawn_addr = wa, pa
        forget_world("new level")
    elseif pa ~= R.pawn_addr then
        R.pawn_addr = pa
        forget_world("new character")
    end
end

local function find_class(path)
    local native = path:find("^Class /Script/") ~= nil or path:find("^ScriptStruct /Script/") ~= nil
    local e = R.classes[path]
    if e ~= nil and e.obj and native then return e.obj end
    if e ~= nil and R.t < e.retry then return e.obj or nil end
    local obj = api:find_uobject(path)
    if e ~= nil and e.obj and (obj == nil or obj:get_address() ~= e.obj:get_address()) then
        R.class_reloads = (R.class_reloads or 0) + 1
        if R.class_reloads <= 20 then log("blueprint class reloaded by the game, looked up again: " .. path:match("[^%.]+$")) end
    end
    R.classes[path] = { obj = obj or false, retry = R.t + (native and 60.0 or (obj and 5.0 or 1.0)) }
    return obj
end

local function fname(s)
    if R.names[s] ~= nil then return R.names[s] or nil end
    if not R.ksl then
        local c = find_class("Class /Script/Engine.KismetStringLibrary")
        R.ksl = c and c:get_class_default_object() or nil
    end
    local ok, n = pcall(function() return R.ksl:Conv_StringToName(s) end)
    R.names[s] = (ok and n ~= nil) and n or false
    return R.names[s] or nil
end

local function class_name(o)
    local n = ""
    pcall(function() n = o:get_class():get_fname():to_string() end)
    return n
end

local function set_mod(name, value)
    R.mods = R.mods or {}
    local e = R.mods[name]
    if e and e[1] == value and R.t < e[2] then return end
    R.mods[name] = { value, R.t + 1.0 }
    pcall(function() uevr.params.vr.set_mod_value(name, value) end)
end

local function set_forward_offset(v, right, up)
    right, up = right or 0.0, up or 0.0
    local key = string.format("%.2f/%.2f/%.2f", v, right, up)
    if R.fwd_offset == key then return end
    R.fwd_offset = key
    set_mod("VR_CameraForwardOffset", string.format("%.6f", v))
    set_mod("VR_CameraRightOffset", string.format("%.6f", right))
    set_mod("VR_CameraUpOffset", string.format("%.6f", up))
    log("camera offset forward / right / up " .. key)
end

local function set_head_hidden(mesh, hide)
    local ok, n = pcall(function() return mesh:GetNumBones() end)
    if not ok or type(n) ~= "number" or n == 0 then return false end
    local done = {}
    for i = 0, n - 1 do
        local okn, name = pcall(function() return mesh:GetBoneName(i):to_string() end)
        if okn and name and name:lower():find("neck", 1, true) then
            R.neck_bone = name
        end
        if okn and name and name:lower() == "head" then
            R.head_bone = name
            local fn = fname(name)
            local okh = fn and pcall(function()
                if hide then mesh:HideBoneByName(fn, 0) else mesh:UnHideBoneByName(fn) end
            end)
            if okh then done[#done + 1] = name end
        end
    end
    log((hide and "hidden" or "shown") .. " bones: " .. (#done > 0 and table.concat(done, ", ") or "none") .. string.format(" (of %d), neck bone %s", n, tostring(R.neck_bone)))
    return #done > 0
end

local HEAD_PARTS = { "HelmetUp", "HelmetDown" }

local function set_head_parts_hidden(p, hide)
    local done = {}
    for _, n in ipairs(HEAD_PARTS) do
        pcall(function()
            local c = p[n]
            if exists(c) then
                pcall(function() c.bCastHiddenShadow = true end)
                c:SetHiddenInGame(hide, true)
                done[#done + 1] = n
            end
        end)
    end
    log((hide and "hidden" or "shown") .. " head parts: " .. (#done > 0 and table.concat(done, ", ") or "none"))
end

local restore_extra = nil

local function restore_character()
    local p = R.char_pawn
    local cur = api:get_local_pawn(0)
    local same = alive(p) and alive(cur) and cur:get_address() == p:get_address()
    if not same then
        R.char_pawn, R.head_hidden, R.turn_orig, R.anim_rate = nil, nil, nil, nil
        R.shadow_actor, R.shadow_comp, R.shadow_scale, R.shadow_on = nil, nil, nil, nil
        log("character gone (level change): references dropped, nothing touched")
        return
    end
    if restore_extra then pcall(restore_extra, p) end
    if alive(p) then
        pcall(function()
            local mesh = p.Mesh
            if exists(mesh) and R.head_hidden then set_head_hidden(mesh, false) end
            set_head_parts_hidden(p, false)
        end)
    end
    R.head_hidden = nil
end

local function video_on_screen()
    if R.t < (R.video_next or 0.0) then return R.video_on == true end
    R.video_next = R.t + 0.1
    local on = false
    local cls = find_class("WidgetBlueprintGeneratedClass /Game/Movies/CutsceneWidget.CutsceneWidget_C")
    for _, w in ipairs(cls and UEVR_UObjectHook.get_objects_by_class(cls, false) or {}) do
        local n = ""
        pcall(function() n = w:get_fname():to_string() end)
        if not n:find("Default__", 1, true) and alive(w) then
            pcall(function() if w:IsInViewport() == true then on = true end end)
        end
    end
    R.video_on = on
    return on
end

local function menu_black(p, on)
    if R.menu_black == on then return end
    R.menu_black = on
    pcall(function()
        local pc = api:get_player_controller(0)
        local cm = pc.PlayerCameraManager
        if on then
            if not R.black_col then R.black_col = StructObject.new(find_class("ScriptStruct /Script/CoreUObject.LinearColor")) end
            R.black_col.R, R.black_col.G, R.black_col.B, R.black_col.A = 0.0, 0.0, 0.0, 1.0
            cm:SetManualCameraFade(1.0, R.black_col, false)
        else
            cm:StopCameraFade()
        end
    end)
    for _, n in ipairs({ "EyeballSkeletalMesh", "Sphere", "MainMenuLight", "SettingsLight", "QuitLight" }) do
        pcall(function()
            local c = p[n]
            if alive(c) then c:SetHiddenInGame(on, true) end
        end)
    end
    log(on and "video: menu hidden, picture black" or "video: menu shown again")
end

local function menu_tick(p)
    menu_black(p, video_on_screen())
    set_forward_offset(0.0, 0.0, 0.0)
    set_mod("VR_AimMethod", "0")
    set_mod("VR_AimModifyPlayerControlRotation", "false")
    if true then
        pcall(function()
            local cube = p.WhiteLightCube
            if exists(cube) and R.cube_hidden ~= cube:get_address() then
                cube:SetHiddenInGame(true, true)
                cube:SetVisibility(false, true)
                R.cube_hidden = cube:get_address()
                log("menu: white background cube hidden")
            end
        end)
    elseif R.cube_hidden then
        pcall(function()
            local cube = p.WhiteLightCube
            if exists(cube) then
                cube:SetHiddenInGame(false, true)
                cube:SetVisibility(true, true)
            end
        end)
        R.cube_hidden = nil
    end
end

local function release_reason(p, pc)
    if not exists(p) or not exists(pc) then return "no character" end
    local paused = false
    pcall(function()
        R.gs = R.gs or find_class("Class /Script/Engine.GameplayStatics"):get_class_default_object()
        paused = R.gs:IsGamePaused(p) == true
    end)
    if paused then return "paused" end
    local reason = nil
    pcall(function()
        local vt = pc:GetViewTarget()
        if vt == nil then return end
        local va = vt:get_address()
        if va == p:get_address() then return end
        if R.vt_addr ~= va then R.vt_addr, R.vt_cam = va, class_name(vt):find("CameraManager", 1, true) ~= nil end
        if not R.vt_cam then
            reason = "cutscene camera " .. vt:get_fname():to_string()
        end
    end)
    if reason then return reason end
    if not U.first_person then return "first person off" end
    return nil
end

local function device_dir(index, aim)
    local vr = uevr.params.vr
    local pos, q = UEVR_Vector3f.new(), UEVR_Quaternionf.new()
    if aim and vr.get_aim_pose then
        vr.get_aim_pose(index, pos, q)
    else
        vr.get_pose(index, pos, q)
    end
    local qx, qy, qz, qw = q.x, q.y, q.z, q.w
    local ux, uy, uz = 0.0, 0.0, -1.0
    local tx, ty, tz = 2.0 * (qy * uz - qz * uy), 2.0 * (qz * ux - qx * uz), 2.0 * (qx * uy - qy * ux)
    local vx = ux + qw * tx + (qy * tz - qz * ty)
    local vy = uy + qw * ty + (qz * tx - qx * tz)
    local vz = uz + qw * tz + (qx * ty - qy * tx)
    local yaw = math.deg(math.atan(vx, -vz))
    local pitch = math.deg(math.asin(math.max(-1.0, math.min(1.0, vy))))
    return yaw, pitch
end

local function controller_aim(pc)
    if not R.final_yaw then return end
    local ok, err = pcall(function()
        local vr = uevr.params.vr
        local hy = device_dir(vr.get_hmd_index(), false)
        local cy, cp = device_dir(vr.get_right_controller_index(), true)
        R.hmd_yaw, R.right_yaw, R.right_pitch = hy, cy, cp
        local abs_yaw = R.final_yaw + cy - hy + AIM_YAW_OFFSET
        local raw_pitch = math.max(-89.0, math.min(89.0, cp - AIM_PITCH_DOWN))
        local k = 1.0
        if AIM_SMOOTH > 0.0 then k = 1.0 - math.exp(-(R.dt or 0.016) / AIM_SMOOTH) end
        if R.aim_abs == nil or not R.aiming then R.aim_abs, R.aim_p = abs_yaw, raw_pitch end
        R.aim_abs = R.aim_abs + ((((abs_yaw - R.aim_abs) + 180.0) % 360.0) - 180.0) * k
        R.aim_p = R.aim_p + (raw_pitch - R.aim_p) * k
        local rel = ((((R.aim_abs - R.final_yaw) + 180.0) % 360.0) - 180.0)
        rel = math.max(-AIM_TURN_LIMIT, math.min(AIM_TURN_LIMIT, rel))
        local yaw, pitch = R.final_yaw + rel, R.aim_p
        R.aiming = (R.trigger_t or -10.0) > R.t - 0.25
        if not R.aiming then yaw, pitch = R.final_yaw, R.final_pitch or 0.0 end
        if not R.rot then R.rot = StructObject.new(find_class("ScriptStruct /Script/CoreUObject.Rotator")) end
        R.rot.Pitch, R.rot.Yaw, R.rot.Roll = pitch, yaw, 0.0
        pc:SetControlRotation(R.rot)
        R.aim_yaw, R.aim_pitch = yaw, pitch
        R.ctrl_writes = (R.ctrl_writes or 0) + 1
    end)
    if not ok then log_once("aim", "controller aim error: " .. tostring(err):sub(1, 160)) end
end

local function plain_movement(p)
    local plain, turning = false, false
    pcall(function()
        local m = p.CharacterMovement.MovementMode
        if type(m) ~= "number" then m = tonumber(m) or -1 end
        local rm = false
        pcall(function() rm = p:IsPlayingRootMotion() == true end)
        local speed = 0.0
        pcall(function()
            local v = p:GetVelocity()
            speed = math.sqrt(v.X * v.X + v.Y * v.Y)
        end)
        local mont = ""
        local okm = pcall(function()
            local mo = p.Mesh:GetAnimInstance():GetCurrentActiveMontage()
            if mo == nil then
                R.mont_addr, R.mont_name = nil, ""
                return
            end
            local ad = mo:get_address()
            if ad ~= R.mont_addr then R.mont_addr, R.mont_name = ad, mo:get_fname():to_string() end
        end)
        if not okm then R.mont_addr, R.mont_name = nil, "" end
        mont = R.mont_name or ""
        R.move_mode, R.root_motion, R.speed, R.montage = m, rm, speed, mont
        local turn_mont = mont:lower():find("turn", 1, true) ~= nil
        local yaw_rate = 0.0
        pcall(function()
            local y = p:K2_GetActorRotation().Yaw
            if R.last_actor_yaw then
                local dy = ((y - R.last_actor_yaw + 180.0) % 360.0) - 180.0
                R.yaw_rate = (R.yaw_rate or 0.0) * 0.8 + math.abs(dy) * 0.2
            end
            R.last_actor_yaw = y
            yaw_rate = R.yaw_rate or 0.0
        end)
        turning = rm and m == 1 and (turn_mont or (mont == "" and speed < 60.0 and yaw_rate > 0.3))
        plain = (m == 1 or m == 2 or m == 3) and (not rm or mont == "" or turn_mont)
    end)
    R.turning = turning
    return plain, turning
end

local function set_turn_speed(p, turning)
    local want = turning and U.turn_anim_speed or 1.0
    if R.anim_rate == want then return end
    pcall(function()
        p.Mesh.GlobalAnimRateScale = want
        R.anim_rate = want
        R.turn_count = (R.turn_count or 0) + (turning and 1 or 0)
        if (R.turn_count or 0) <= 20 then
            log(string.format("turn on the spot %s (animation speed %.1f, montage %s)", turning and "started" or "ended", want, tostring(R.montage)))
        end
    end)
end

local function set_body_turn(p, on)
    pcall(function()
        local cm = p.CharacterMovement
        if R.turn_orig == nil then
            R.turn_orig = { p.bUseControllerRotationYaw, exists(cm) and cm.bOrientRotationToMovement or false }
            log(string.format("body rotation flags of the game: controller yaw %s, orient to movement %s", tostring(R.turn_orig[1]), tostring(R.turn_orig[2])))
        end
        local want_yaw = on or R.turn_orig[1]
        local want_orient = (not on) and R.turn_orig[2]
        if p.bUseControllerRotationYaw ~= want_yaw then p.bUseControllerRotationYaw = want_yaw end
        if exists(cm) and cm.bOrientRotationToMovement ~= want_orient then cm.bOrientRotationToMovement = want_orient end
        R.body_turn_on = on
    end)
end

local function find_class_path(paths)
    for _, path in ipairs(paths) do
        local c = find_class(path)
        if c then return c end
    end
    return nil
end

local function sphere_mesh()
    if R.sphere and not alive(R.sphere) then
        log("head shadow: sphere mesh of the previous level is gone, looking it up again")
        R.sphere = nil
    end
    if R.sphere ~= nil then return R.sphere or nil end
    R.sphere = false
    for _, n in ipairs({ "StaticMesh /Engine/BasicShapes/Sphere.Sphere", "StaticMesh /Engine/EngineMeshes/Sphere.Sphere" }) do
        local m = api:find_uobject(n)
        if m and alive(m) then
            local d = 100.0
            pcall(function() local bnd = m:GetBounds() d = 2.0 * bnd.BoxExtent.Z end)
            if type(d) ~= "number" or d < 1.0 then d = 100.0 end
            R.sphere, R.sphere_d = m, d
            log(string.format("head shadow: sphere %s, diameter %.0f", n, d))
            break
        end
    end
    if not R.sphere then
        R.sphere = nil
        log_once("sphere", "head shadow: no sphere mesh loaded yet")
    end
    return R.sphere or nil
end

local function shadow_cast(on)
    if R.shadow_actor == nil or R.shadow_on == on then return end
    R.shadow_on = on
    pcall(function()
        if alive(R.shadow_actor) and alive(R.shadow_comp) then R.shadow_comp:SetCastShadow(on) end
    end)
    log("head shadow sphere " .. (on and "on" or "off"))
end

local function make_shadow_sphere(p)
    local sm = sphere_mesh()
    if not sm then return false end
    local ok, err = pcall(function()
        local gs = find_class("Class /Script/Engine.GameplayStatics"):get_class_default_object()
        local acls = find_class("Class /Script/Engine.StaticMeshActor")
        local t = StructObject.new(find_class("ScriptStruct /Script/CoreUObject.Transform"))
        if not pcall(function() t.Rotation.W = 1.0 end) then t.Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 } end
        if not pcall(function() t.Scale3D.X, t.Scale3D.Y, t.Scale3D.Z = 1.0, 1.0, 1.0 end) then t.Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 } end
        pcall(function() local l = p:K2_GetActorLocation() t.Translation.X, t.Translation.Y, t.Translation.Z = l.X, l.Y, l.Z end)
        local world = api:get_engine().GameViewport.World
        local actor = gs:BeginDeferredActorSpawnFromClass(world, acls, t, 1, nil)
        if actor == nil then error("spawn returned nil") end
        gs:FinishSpawningActor(actor, t)
        pcall(function() actor.CustomTimeDilation = OWN_TAG end)
        local c = actor.StaticMeshComponent
        pcall(function() actor:SetMobility(2) end)
        pcall(function() c:SetMobility(2) end)
        pcall(function() if c.Mobility ~= 2 then c.Mobility = 2 end end)
        c:SetStaticMesh(sm)
        pcall(function() actor:SetActorEnableCollision(false) end)
        pcall(function() c:SetCollisionEnabled(0) end)
        pcall(function() c:SetCollisionProfileName(fname("NoCollision")) end)
        pcall(function() c:SetCollisionResponseToAllChannels(0) end)
        pcall(function() c.bGenerateOverlapEvents = false end)
        pcall(function() p.CapsuleComponent:IgnoreActorWhenMoving(actor, true) end)
        pcall(function() p.Mesh:IgnoreActorWhenMoving(actor, true) end)
        c.bCastHiddenShadow = true
        pcall(function() c.bCastDynamicShadow = true end)
        pcall(function() c.bCastInsetShadow = true end)
        c:SetHiddenInGame(true, false)
        c:SetCastShadow(false)
        c:SetCastShadow(true)
        R.shadow_actor, R.shadow_comp, R.shadow_on = actor, c, true
    end)
    if not ok then log_once("shadow", "head shadow sphere failed: " .. tostring(err):sub(1, 160)) return false end
    log("head shadow sphere created")
    return true
end

local function update_shadow(p, mesh)
    if not (true and R.head_hidden) then shadow_cast(false) return end
    if not settled() then return end
    if R.shadow_actor ~= nil and R.t >= (R.shadow_chk or 0.0) then
        R.shadow_chk = R.t + 0.5
        if not alive(R.shadow_actor) then R.shadow_actor = nil end
    end
    if R.shadow_actor == nil then
        if R.t < (R.shadow_retry or 0.0) then return end
        R.shadow_retry = R.t + 5.0
        if not make_shadow_sphere(p) then return end
    end
    shadow_cast(true)
    local ok, err = pcall(function()
        if not R.vec then
            local vs = find_class("ScriptStruct /Script/CoreUObject.Vector")
            R.vec, R.vec2 = StructObject.new(vs), StructObject.new(vs)
            R.hit = StructObject.new(find_class("ScriptStruct /Script/Engine.HitResult"))
        end
        local hx, hy, hz
        if R.head_loc and R.head_loc_t == R.t then
            hx, hy, hz = R.head_loc[1], R.head_loc[2], R.head_loc[3]
        else
            local l = mesh:GetSocketLocation(fname(R.head_bone or "head"))
            hx, hy, hz = l.X, l.Y, l.Z
        end
        R.vec.X, R.vec.Y, R.vec.Z = hx, hy, hz + SHADOW_UP
        R.shadow_actor:K2_SetActorLocation(R.vec, false, R.hit, true)
        if R.shadow_scale ~= SHADOW_SIZE then
            local f = SHADOW_SIZE / (R.sphere_d or 100.0)
            R.vec2.X, R.vec2.Y, R.vec2.Z = f, f, f
            R.shadow_actor:SetActorScale3D(R.vec2)
            R.shadow_scale = SHADOW_SIZE
        end
    end)
    if not ok then log_once("shadowmove", "head shadow sphere update failed: " .. tostring(err):sub(1, 140)) end
end

local function trace()
    if R.t < (R.next_trace or 0.0) then return end
    R.next_trace = R.t + 0.5
    R.traces = R.traces or {}
    R.traces[#R.traces + 1] = string.format("%.1f view %.1f final %.1f hmd %.1f ctrl %.1f aim %.1f/%.1f control %.1f speed %.0f turning %s",
        R.t, R.view_yaw or -999, R.final_yaw or -999, R.hmd_yaw or -999, R.right_yaw or -999,
        R.aim_yaw or -999, R.aim_pitch or -999, R.ctrl_yaw or -999, R.speed or -1, tostring(R.turning))
    if #R.traces > 30 then table.remove(R.traces, 1) end
end

local function crosshair_control()
    if VRCrosshair == nil then return end
    local show = (R.mode == "first person" or R.third == true) and (R.lt_t or -10.0) > R.t - 0.25
    VRCrosshair.visible = show
    if not R.ch_provider then
        R.ch_provider = true
        VRCrosshair.aim_provider = function(pawn, pc)
            local ok, ex, ey, ez, yr, pr = pcall(function()
                local cm = pc.PlayerCameraManager
                local l = cm:GetCameraLocation()
                local r = cm:GetCameraRotation()
                return l.X, l.Y, l.Z, math.rad(r.Yaw), math.rad(r.Pitch)
            end)
            if not ok or not ex then
                local h = R.head_pos
                if not (h and R.aim_yaw) then return nil end
                ex, ey, ez = h[1], h[2], h[3]
                yr, pr = math.rad(R.aim_yaw), math.rad(R.aim_pitch or 0.0)
            end
            return ex, ey, ez, math.cos(pr) * math.cos(yr), math.cos(pr) * math.sin(yr), math.sin(pr)
        end
        log("crosshair found: shown while LT is held, placed on the game camera aim line (where the shots go)")
    end
end

local HUD_ACTORS = {
    { key = "ring", path = "BlueprintGeneratedClass /Game/Blueprints/HolographicHUD/ACTOR_HUD.ACTOR_HUD_C", label = "interaction display" },
    { key = "inter", path = "BlueprintGeneratedClass /Game/Blueprints/HolographicHUD/ACTOR_HUDDisplayer.ACTOR_HUDDisplayer_C", label = "display holder" },
    { key = "cells", path = "BlueprintGeneratedClass /Game/Blueprints/HolographicHUD/ACTOR_EnergyCellHolder_Blueprint.ACTOR_EnergyCellHolder_Blueprint_C", label = "energy cells", follow_parent = true },
}

local function controlled_parent(o)
    local found = nil
    pcall(function()
        local par = o:GetAttachParentActor()
        if par == nil then return end
        local pa = par:get_address()
        for _, other in pairs(R.huds) do
            for _, x in ipairs(other.list or {}) do
                if x.addr == pa then found = x end
            end
        end
    end)
    return found
end

local function hud_scan(e, st)
    if R.t < (st.next or 0.0) then return end
    st.next = R.t + 2.0
    local cls = find_class(e.path)
    local list = {}
    for _, o in ipairs(cls and UEVR_UObjectHook.get_objects_by_class(cls, false) or {}) do
        local n = ""
        pcall(function() n = o:get_fname():to_string() end)
        if not n:find("Default__", 1, true) and alive(o) then
            local a = o:get_address()
            local keep = nil
            for _, x in ipairs(st.list or {}) do
                if x.addr == a then keep = x end
            end
            list[#list + 1] = keep or { obj = o, addr = a, orig = HOLO_ORIG[e.key] }
        end
    end
    if #list ~= #(st.list or {}) then
        log(string.format("holographic %s: %d in the world, all placed in front of the camera", e.label, #list))
    end
    st.list = list
end

local function place_one(e, x, p, cam, yaw_deg, aiming)
    local o = x.obj
    local cells_aim = aiming and e.key == "cells"
    local size = x.orig.s * HOLO.size * (e.key == "cells" and HOLO.cells_size or 1.0) * (cells_aim and HOLO.aim_cells_size or 1.0)
    R.hud_sc.X, R.hud_sc.Y, R.hud_sc.Z = size, size, size
    local par = controlled_parent(o)
    if e.follow_parent and par then
        if x.mode ~= "parent" then x.mode = "parent" log("holographic " .. e.label .. ": attached to the hologram, follows it") end
        o:SetActorScale3D(R.hud_sc)
        return
    end
    if e.follow_parent and x.mode ~= "own" then
        x.mode = "own"
        log("holographic " .. e.label .. ": on its own (attached to the camera), placed in front of the camera")
    end
    local r = o:K2_GetActorRotation()
    local turn = HOLO.turn + (cells_aim and HOLO.aim_cells_turn or 0.0)
    local fwd = HOLO.fwd + (e.key ~= "cells" and HOLO.depth or 0.0) + (cells_aim and HOLO.aim_cells_depth or 0.0)
    local up = HOLO.up + (cells_aim and HOLO.aim_cells_up or 0.0) + (e.key ~= "cells" and HOLO.inter_up or 0.0)
    local side = (e.key ~= "cells") and HOLO.inter_side or 0.0
    local oy = math.rad(yaw_deg + turn)
    R.hud_vec.X = cam[1] + fwd * math.cos(oy) - side * math.sin(oy)
    R.hud_vec.Y = cam[2] + fwd * math.sin(oy) + side * math.cos(oy)
    R.hud_vec.Z = cam[3] + up
    R.hud_rot.Pitch, R.hud_rot.Yaw, R.hud_rot.Roll = r.Pitch, yaw_deg + turn + x.orig.ry, r.Roll
    o:K2_SetActorLocationAndRotation(R.hud_vec, R.hud_rot, false, R.hud_hit, true)
    o:SetActorScale3D(R.hud_sc)
    if R.t >= (x.next_check or 0.0) then
        x.next_check = R.t + 2.0
        pcall(function()
            local l = o:K2_GetActorLocation()
            local rr = o:K2_GetActorRotation()
            local sc = o:GetActorScale3D()
            local cy = math.rad(yaw_deg)
            local dx, dy, dz = l.X - cam[1], l.Y - cam[2], l.Z - cam[3]
            R.holo_check = R.holo_check or {}
            R.holo_check[e.key] = string.format("%s: forward %.2f right %.2f up %.2f cm, yaw to body %.2f, scale %.4f%s", aiming and "aiming" or "normal",
                dx * math.cos(cy) + dy * math.sin(cy), -dx * math.sin(cy) + dy * math.cos(cy), dz,
                ((((rr.Yaw - yaw_deg) + 180.0) % 360.0) - 180.0), sc.X, x.mode and (", " .. x.mode) or "")
        end)
    end
end

local function place_hud(e, p, cam, yaw_deg, aiming)
    local st = R.huds[e.key]
    hud_scan(e, st)
    local lost = false
    for _, x in ipairs(st.list or {}) do
        if alive(x.obj) then
            local ok, err = pcall(place_one, e, x, p, cam, yaw_deg, aiming)
            if not ok then log_once("hud" .. e.key, "holographic " .. e.label .. " error: " .. tostring(err):sub(1, 140)) end
        else
            lost = true
        end
    end
    if lost then st.next = 0.0 end
end

local function marker_assets()
    if R.mk_mesh and not alive(R.mk_mesh) then R.mk_mesh = nil end
    if R.mk_mat and not alive(R.mk_mat) then R.mk_mat = nil end
    if not R.mk_mesh then
        if not R.mk_mesh_list then
            R.mk_mesh_list = true
            pcall(function()
                local names = {}
                for _, m in ipairs(UEVR_UObjectHook.get_objects_by_class(find_class("Class /Script/Engine.StaticMesh"), false) or {}) do
                    local fn = ""
                    pcall(function() fn = m:get_full_name() end)
                    if fn:find("/Engine/", 1, true) and #names < 30 then names[#names + 1] = fn end
                end
                log("engine meshes loaded: " .. table.concat(names, ", "):sub(1, 900))
            end)
        end
        for _, n in ipairs({ "StaticMesh /Engine/BasicShapes/Cube.Cube", "StaticMesh /Engine/EngineMeshes/Cube.Cube", "StaticMesh /Engine/BasicShapes/Sphere.Sphere" }) do
            local m = api:find_uobject(n)
            if m and alive(m) then
                local u = 100.0
                pcall(function() u = 2.0 * m:GetBounds().BoxExtent.Z end)
                if type(u) ~= "number" or u < 1.0 then u = 100.0 end
                R.mk_mesh, R.mk_unit, R.mk_cone, R.mk_cube = m, u, n:find("Cone", 1, true) ~= nil, n:find("Cube", 1, true) ~= nil
                log(string.format("objective markers: mesh %s (%.0f cm)", n, u))
                break
            end
        end
    end
    if not R.mk_mat then
        local m = api:find_uobject("Material /Engine/EngineDebugMaterials/DebugMeshMaterial.DebugMeshMaterial")
        if m and alive(m) then
            pcall(function() m.bDisableDepthTest = true end)
            R.mk_mat = m
        end
    end
    return R.mk_mesh ~= nil
end

local function spawn_plain(path, l)
    local gs = find_class("Class /Script/Engine.GameplayStatics"):get_class_default_object()
    local acls = find_class(path)
    local t = StructObject.new(find_class("ScriptStruct /Script/CoreUObject.Transform"))
    if not pcall(function() t.Rotation.W = 1.0 end) then t.Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 } end
    if not pcall(function() t.Scale3D.X, t.Scale3D.Y, t.Scale3D.Z = 1.0, 1.0, 1.0 end) then t.Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 } end
    pcall(function() t.Translation.X, t.Translation.Y, t.Translation.Z = l.X, l.Y, l.Z end)
    local world = api:get_engine().GameViewport.World
    local actor = gs:BeginDeferredActorSpawnFromClass(world, acls, t, 1, nil)
    if actor == nil then error("spawn returned nil") end
    gs:FinishSpawningActor(actor, t)
    pcall(function() actor.CustomTimeDilation = OWN_TAG end)
    pcall(function() actor:SetActorEnableCollision(false) end)
    return actor
end

local function make_bar(p)
    local a = spawn_plain("Class /Script/Engine.StaticMeshActor", p:K2_GetActorLocation())
    local c = a.StaticMeshComponent
    pcall(function() c:SetMobility(2) end)
    pcall(function() if c.Mobility ~= 2 then c.Mobility = 2 end end)
    c:SetStaticMesh(R.mk_mesh)
    pcall(function() c:SetCollisionEnabled(0) end)
    pcall(function() c:SetCastShadow(false) end)
    pcall(function() p.CapsuleComponent:IgnoreActorWhenMoving(a, true) end)
    if R.mk_mat then
        local ok, mi = pcall(function() return c:CreateDynamicMaterialInstance(0, R.mk_mat, fname("None")) end)
        if ok and mi then
            if not R.mk_col then R.mk_col = StructObject.new(find_class("ScriptStruct /Script/CoreUObject.LinearColor")) end
            R.mk_col.R, R.mk_col.G, R.mk_col.B, R.mk_col.A = MARKER_COLOR[1], MARKER_COLOR[2], MARKER_COLOR[3], MARKER_COLOR[4]
            pcall(function() mi:SetVectorParameterValue(fname("Color"), R.mk_col) end)
        else
            pcall(function() c:SetMaterial(0, R.mk_mat) end)
        end
    end
    pcall(function() a:SetActorHiddenInGame(true) end)
    return a
end

local function make_marker(p)
    local m = { bars = {}, segs = {}, all = {}, on = false }
    for i = 1, 3 do
        m.bars[i] = make_bar(p)
        m.all[#m.all + 1] = m.bars[i]
    end
    for d = 1, 4 do
        m.segs[d] = {}
        for k = 1, 7 do
            local e = { a = make_bar(p), on = false }
            m.segs[d][SEGMENTS:sub(k, k)] = e
            m.all[#m.all + 1] = e.a
        end
    end
    return m
end

local function marker_alive(m)
    for _, b in ipairs(m.all) do
        if not alive(b) then return false end
    end
    return true
end

local function marker_destroy(m)
    for _, b in ipairs(m.all) do
        pcall(function() if alive(b) then b:K2_DestroyActor() end end)
    end
end

local function seg_show(e, on)
    if e.on == on then return end
    e.on = on
    pcall(function() if alive(e.a) then e.a:SetActorHiddenInGame(not on) end end)
end

local function marker_show(m, on)
    if m.on == on then return end
    m.on = on
    for _, b in ipairs(m.bars) do
        pcall(function() if alive(b) then b:SetActorHiddenInGame(not on) end end)
    end
    if not on then
        for _, dg in ipairs(m.segs) do
            for _, e in pairs(dg) do seg_show(e, false) end
        end
    end
end

local function markers_hide()
    for _, m in ipairs(R.mk or {}) do marker_show(m, false) end
end

local function game_markers_hidden(hide)
    local h = api:get_player_controller(0).MyHUD
    if h == nil or not alive(h) then return end
    local v = h.shouldRenderObjectives
    if v == nil then
        log_once("hudobj", "game objective markers: switch not found in " .. h:get_fname():to_string())
        return
    end
    if R.gm_game == nil or (R.gm_set ~= nil and v ~= R.gm_set) then R.gm_game = v end
    local want = false
    if not hide then want = R.gm_game ~= false end
    if v ~= want then h.shouldRenderObjectives = want end
    R.gm_set = want
    if R.gm_hidden ~= hide then
        R.gm_hidden = hide
        R.gm_logs = (R.gm_logs or 0) + 1
        if R.gm_logs <= 30 then log(hide and "game objective markers hidden" or "game objective markers released, no goal registered") end
    end
end

local function game_goal_count()
    local n = 0
    pcall(function()
        local h = api:get_player_controller(0).MyHUD
        if h ~= nil and alive(h) then n = #(h.ObjectivesAvailable or {}) end
    end)
    return n
end

local function display_assist()
    local cls = find_class("BlueprintGeneratedClass /Game/Blueprints/HolographicHUD/ACTOR_ObjectiveIndicator.ACTOR_ObjectiveIndicator_C")
    local state = "none"
    for _, o in ipairs(cls and UEVR_UObjectHook.get_objects_by_class(cls, false) or {}) do
        local n = ""
        pcall(function() n = o:get_fname():to_string() end)
        if not n:find("Default__", 1, true) and alive(o) then
            pcall(function()
                local cur = o.CurrentObjectiveMarker
                local busy = cur ~= nil and alive(cur)
                if o.Done ~= true then
                    o.Done = true
                    R.ind_fix = (R.ind_fix or 0) + 1
                    if R.ind_fix <= 10 then log("objective display of the game: first registration sped up") end
                end
                state = busy and "registering" or "idle"
            end)
        end
    end
    R.ind_state = state
end

local function semantic_goal(e, show_keys)
    local want = false
    pcall(function()
        local own = e.own
        local it = own.COMP_Interaction
        if it == nil or not alive(it) or it.Enabled ~= true then return end
        if e.kind == "keyhole" then
            want = own["Manually Trigger Objective"] ~= true
        else
            want = show_keys and own.Collected ~= true
        end
    end)
    return want
end

local function marker_targets()
    if R.t < (R.mk_scan or 0.0) then return end
    R.mk_scan = R.t + 0.5
    pcall(display_assist)
    local mc = find_class("Class /Script/Echo.COMP_ObjectiveMarker")
    local found, info = {}, {}
    R.mk_done = R.mk_done or {}
    local pl = nil
    pcall(function()
        local pw = api:get_local_pawn(0)
        if alive(pw) then pl = pw:K2_GetActorLocation() end
    end)
    local in_hud = {}
    pcall(function()
        local h = api:get_player_controller(0).MyHUD
        if h == nil or not alive(h) then return end
        for _, c in ipairs(h.ObjectivesAvailable or {}) do
            pcall(function() if c ~= nil then in_hud[c:get_address()] = true end end)
        end
    end)
    local show_keys = true
    pcall(function() show_keys = api:get_engine().GameInstance.ShowKeyObjectives ~= false end)
    local game_n, idle = 0, 0
    for _, c in ipairs(mc and UEVR_UObjectHook.get_objects_by_class(mc, true) or {}) do
        if alive(c) then
            pcall(function()
                local own = c:GetOwner()
                if own == nil then return end
                local ad, oa = c:get_address(), own:get_address()
                R.mk_cache = R.mk_cache or {}
                local e = R.mk_cache[ad]
                if e == nil or e.oa ~= oa then
                    if not alive(own) then return end
                    local on0 = own:get_fname():to_string()
                    local cn = class_name(own)
                    e = { oa = oa, own = own, on = on0, skip = on0:find("Default__", 1, true) ~= nil, type = tostring(c.objectiveType) }
                    if cn:find("^ACTOR_Keyhole") then e.kind = "keyhole" elseif cn:find("^ACTOR_Key_C") then e.kind = "key" end
                    R.mk_cache[ad] = e
                end
                if e.skip then return end
                local on = e.on
                local rg, hd = c.Registered == true, in_hud[ad] == true
                local sem = e.kind ~= nil and semantic_goal(e, show_keys)
                if rg or hd then game_n = game_n + 1 end
                if not (rg or hd or sem) then
                    idle = idle + 1
                    R.mk_done[ad] = nil
                    return
                end
                info[#info + 1] = string.format("%s type %s%s%s%s", on, e.type, rg and " registered" or "", hd and " in game list" or "", sem and " by state" or "")
                if not R.mk_done[ad] then
                    local reached = false
                    if pl then
                        local l = c:K2_GetComponentLocation()
                        reached = math.sqrt((l.X - pl.X) ^ 2 + (l.Y - pl.Y) ^ 2) < MARKER_REACHED
                    end
                    if reached then
                        R.mk_done[ad] = true
                        if R.mk_seen then R.mk_seen[ad] = nil end
                        log("objective marker reached (" .. on .. "), removed")
                    else
                        found[#found + 1] = c
                    end
                end
            end)
        end
    end
    R.mk_game_n = game_n
    info[#info + 1] = string.format("%d without goal", idle)
    local sig = table.concat(info, " | ")
    if sig ~= R.mk_sig then
        R.mk_sig = sig
        R.mk_sig_n = (R.mk_sig_n or 0) + 1
        if R.mk_sig_n <= 60 then log("objective goals: " .. sig:sub(1, 600)) end
    end
    R.mk_info = info
    R.mk_seen = R.mk_seen or {}
    for _, c in ipairs(found) do R.mk_seen[c:get_address()] = { c = c, t = R.t } end
    local list = {}
    for k, e in pairs(R.mk_seen) do
        if R.t - e.t > 1.5 or not alive(e.c) then R.mk_seen[k] = nil else list[#list + 1] = e end
    end
    table.sort(list, function(x, y) return x.c:get_address() < y.c:get_address() end)
    local out = {}
    for i = 1, math.min(#list, MARKER_MAX) do out[i] = list[i].c end
    if #out ~= #(R.mk_targets or {}) then log(string.format("objective markers: %d shown", #out)) end
    R.mk_targets = out
end

local function bar_rotation(fx, fy, ux, uy, uz)
    local ok, rot = pcall(function()
        if not R.kml then R.kml = find_class("Class /Script/Engine.KismetMathLibrary"):get_class_default_object() end
        R.mk_vx.X, R.mk_vx.Y, R.mk_vx.Z = fx, fy, 0.0
        R.mk_vy.X, R.mk_vy.Y, R.mk_vy.Z = ux, uy, uz
        local r = R.kml:MakeRotFromXY(R.mk_vx, R.mk_vy)
        local _ = r.Yaw + r.Roll
        return r
    end)
    if ok and rot then
        R.mk_rot.Pitch, R.mk_rot.Yaw, R.mk_rot.Roll = rot.Pitch, rot.Yaw, rot.Roll
    else
        if not R.mk_rot_warn then R.mk_rot_warn = true log("objective markers: line rotation fallback") end
        local side = ux * -fy + uy * fx
        R.mk_rot.Pitch, R.mk_rot.Yaw, R.mk_rot.Roll = 0.0, math.deg(math.atan(fy, fx)), math.deg(math.atan(uz, side))
    end
    return R.mk_rot
end

local function place_bar(a, x, y, z, ux, uy, uz, len, th, fx, fy)
    R.mk_vec.X, R.mk_vec.Y, R.mk_vec.Z = x, y, z
    local rot = bar_rotation(fx, fy, ux, uy, uz)
    a:K2_SetActorLocationAndRotation(R.mk_vec, rot, false, R.mk_hit, true)
    R.mk_sc.X, R.mk_sc.Y, R.mk_sc.Z = th / R.mk_unit, (len + th) / R.mk_unit, th / R.mk_unit
    a:SetActorScale3D(R.mk_sc)
end

local function marker_number(m, num, cx, cy, base, side, fx, fy)
    local str = tostring(math.max(0, math.min(num, 9999)))
    local n = #str
    local hd = side * 0.346
    local wd = hd * 0.55
    local th = side * MARKER_LINE * 0.66
    local step_w = wd + hd * 0.32
    local vx, vy = fy, -fx
    local x0 = -(n - 1) * step_w * 0.5
    local pos = {
        a = { 0.0, hd, true }, b = { 0.5, hd * 0.75, false }, c = { 0.5, hd * 0.25, false }, d = { 0.0, 0.0, true },
        e = { -0.5, hd * 0.25, false }, f = { -0.5, hd * 0.75, false }, g = { 0.0, hd * 0.5, true },
    }
    for d = 1, 4 do
        local lit = d <= n and DIGITS[tonumber(str:sub(d, d))] or ""
        local off = x0 + (d - 1) * step_w
        for sg, e in pairs(m.segs[d]) do
            local on = lit:find(sg, 1, true) ~= nil
            if on then
                local p = pos[sg]
                local o = off + p[1] * wd
                local x, y, z = cx + vx * o, cy + vy * o, base + p[2]
                if p[3] then
                    place_bar(e.a, x, y, z, vx, vy, 0.0, wd, th, fx, fy)
                else
                    place_bar(e.a, x, y, z, 0.0, 0.0, 1.0, hd * 0.5, th, fx, fy)
                end
            end
            seg_show(e, on)
        end
    end
end

local function remove_orphans()
    if R.orphans_done then return end
    R.orphans_done = true
    local own = {}
    for i = 1, MARKER_MAX do
        local m = R.mk and R.mk[i]
        if m then for _, b in ipairs(m.all) do pcall(function() own[b:get_address()] = true end) end end
    end
    pcall(function() if R.shadow_actor then own[R.shadow_actor:get_address()] = true end end)
    local n = 0
    local cls = find_class("Class /Script/Engine.StaticMeshActor")
    for _, a in ipairs(cls and UEVR_UObjectHook.get_objects_by_class(cls, false) or {}) do
        if alive(a) and not own[a:get_address()] then
            pcall(function()
                local v = a.CustomTimeDilation
                if type(v) == "number" and math.abs(v - OWN_TAG) < 0.000001 then
                    a:K2_DestroyActor()
                    n = n + 1
                end
            end)
        end
    end
    log(string.format("left-over parts of an earlier script run removed: %d", n))
end

local function markers_update(p)
    if not settled() then return end
    pcall(remove_orphans)
    marker_targets()
    local okg, errg = pcall(game_markers_hidden, (R.mk_game_n or 0) > 0 or game_goal_count() > 0)
    if not okg then log_once("gmhide", "game objective markers: " .. tostring(errg):sub(1, 140)) end
    if not marker_assets() then return end
    local E = R.eye_pos
    if not E or R.t - (R.eye_t or -10.0) > 0.5 then
        local L = api:get_player_controller(0).PlayerCameraManager:GetCameraLocation()
        E = { L.X, L.Y, L.Z }
    end
    if not R.mk_vec then
        local vs = find_class("ScriptStruct /Script/CoreUObject.Vector")
        R.mk_vec, R.mk_sc, R.mk_vx, R.mk_vy = StructObject.new(vs), StructObject.new(vs), StructObject.new(vs), StructObject.new(vs)
        R.mk_rot = StructObject.new(find_class("ScriptStruct /Script/CoreUObject.Rotator"))
        R.mk_hit = StructObject.new(find_class("ScriptStruct /Script/Engine.HitResult"))
    end
    R.mk = R.mk or {}
    local targets = R.mk_targets or {}
    for i = 1, MARKER_MAX do
        local tg = targets[i]
        local m = R.mk[i]
        if m and R.t >= (m.chk or 0.0) then
            m.chk = R.t + 0.5
            if not marker_alive(m) then
                marker_destroy(m)
                m = nil
                R.mk[i] = nil
            end
        end
        if tg and alive(tg) then
            if not m then
                local ok, res = pcall(make_marker, p)
                if not ok then log_once("mkmake", "objective marker could not be created: " .. tostring(res):sub(1, 140)) return end
                m = res
                R.mk[i] = m
                log("objective marker " .. i .. " created")
            end
            local l = tg:K2_GetComponentLocation()
            local dx, dy, dz = l.X - E[1], l.Y - E[2], l.Z - E[3]
            local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
            local num = math.floor(dist / 100.0 + 0.5)
            local tol = math.max(1.0, dist * 0.005)
            local q = m.last
            local same = m.on and q ~= nil and q[7] == num
                and math.abs(E[1] - q[1]) < tol and math.abs(E[2] - q[2]) < tol and math.abs(E[3] - q[3]) < tol
                and math.abs(l.X - q[4]) < 1.0 and math.abs(l.Y - q[5]) < 1.0 and math.abs(l.Z - q[6]) < 1.0
            if not same and not alive(m.bars[1]) then
                m.chk = 0.0
                same = true
            end
            if not same then
            m.last = { E[1], E[2], E[3], l.X, l.Y, l.Z, num }
            local fl = math.sqrt(dx * dx + dy * dy)
            local fx, fy = 1.0, 0.0
            if fl > 1.0 then fx, fy = -dx / fl, -dy / fl end
            local rx, ry = -fy, fx
            local side = math.max(dist, 150.0) * MARKER_SIZE
            local h = side * 0.8660254
            local h1, h2 = h / 3.0, h * 2.0 / 3.0
            local cx, cy, cz = l.X, l.Y, l.Z + h2 + side * 0.15
            local V = {
                { cx - rx * side * 0.5, cy - ry * side * 0.5, cz + h1 },
                { cx + rx * side * 0.5, cy + ry * side * 0.5, cz + h1 },
                { cx, cy, cz - h2 },
            }
            local th = side * MARKER_LINE / R.mk_unit
            local pairs3 = { { 1, 2 }, { 1, 3 }, { 2, 3 } }
            for j, pr in ipairs(pairs3) do
                local A, B = V[pr[1]], V[pr[2]]
                local ux, uy, uz = (B[1] - A[1]) / side, (B[2] - A[2]) / side, (B[3] - A[3]) / side
                R.mk_vec.X, R.mk_vec.Y, R.mk_vec.Z = (A[1] + B[1]) * 0.5, (A[2] + B[2]) * 0.5, (A[3] + B[3]) * 0.5
                local rot = bar_rotation(fx, fy, ux, uy, uz)
                m.bars[j]:K2_SetActorLocationAndRotation(R.mk_vec, rot, false, R.mk_hit, true)
                R.mk_sc.X, R.mk_sc.Y, R.mk_sc.Z = th, (side + side * MARKER_LINE) / R.mk_unit, th
                m.bars[j]:SetActorScale3D(R.mk_sc)
            end
            marker_show(m, true)
            local okn, errn = pcall(marker_number, m, num, cx, cy, cz + h1 + side * 0.3, side, fx, fy)
            if not okn then log_once("mknum", "objective marker distance: " .. tostring(errn):sub(1, 140)) end
            end
        elseif m then
            marker_show(m, false)
        end
    end
end

local function hud_tick(p, dt, cam_override)
    if not U.hud_steady then return end
    local cam = cam_override or R.head_pos
    if not cam then return end
    local yaw = p:K2_GetActorRotation().Yaw
    if not R.hud_vec then
        local vs = find_class("ScriptStruct /Script/CoreUObject.Vector")
        R.hud_vec, R.hud_sc = StructObject.new(vs), StructObject.new(vs)
        R.hud_rot = StructObject.new(find_class("ScriptStruct /Script/CoreUObject.Rotator"))
        R.hud_hit = StructObject.new(find_class("ScriptStruct /Script/Engine.HitResult"))
    end
    R.huds = R.huds or { ring = {}, inter = {}, cells = {} }
    local aiming = (R.lt_t or -10.0) > R.t - 0.25
    for _, e in ipairs(HUD_ACTORS) do
        local ok, err = pcall(place_hud, e, p, cam, yaw, aiming)
        if not ok then log_once("hud" .. e.key, "holographic " .. e.label .. " error: " .. tostring(err):sub(1, 140)) end
    end
end

local function third_person_hud(p, dt)
    local ok, err = pcall(function()
        local mesh = p.Mesh
        if not alive(mesh) then return end
        if R.head_bone == nil or R.neck_bone == nil then
            local n = mesh:GetNumBones()
            for i = 0, n - 1 do
                local name = mesh:GetBoneName(i):to_string()
                local low = name:lower()
                if low == "head" then R.head_bone = name end
                if low:find("neck", 1, true) then R.neck_bone = name end
            end
        end
        local l = mesh:GetSocketLocation(fname(R.head_bone or "head"))
        local hx, hy, hz = l.X, l.Y, l.Z
        if R.neck_bone then
            local nl = mesh:GetSocketLocation(fname(R.neck_bone))
            hx, hy = nl.X, nl.Y
        end
        local f = p:GetActorForwardVector()
        local fl = math.sqrt(f.X * f.X + f.Y * f.Y)
        local fx, fy = 1.0, 0.0
        if fl > 0.001 then fx, fy = f.X / fl, f.Y / fl end
        local a = p:K2_GetActorLocation()
        local dx, dy = hx - a.X, hy - a.Y
        local bf, br, bz = dx * fx + dy * fy, -dx * fy + dy * fx, hz - a.Z
        local k = 1.0 - math.exp(-dt / 0.6)
        local h = R.hb3
        if h == nil then h = { bf, br, bz } else
            h[1], h[2], h[3] = h[1] + (bf - h[1]) * k, h[2] + (br - h[2]) * k, h[3] + (bz - h[3]) * k
        end
        R.hb3 = h
        local sx, sy, sz = a.X + h[1] * fx - h[2] * fy, a.Y + h[1] * fy + h[2] * fx, a.Z + h[3]
        local cam = { sx + fx * CAM_FORWARD - fy * CAM_RIGHT, sy + fy * CAM_FORWARD + fx * CAM_RIGHT, sz + CAM_UP }
        hud_tick(p, dt, cam)
    end)
    if not ok then log_once("hud3", "third person hologram error: " .. tostring(err):sub(1, 160)) end
end

local function third_person_aim(p, pc, dt)
    local aiming = (R.lt_t or -10.0) > R.t - 0.25
    if not aiming then
        if R.tp then log("third person aiming ended") end
        R.tp = nil
        return
    end
    if not R.tp then
        if not (R.tp_in_yaw and R.tp_in_pos) then return end
        local a = p:K2_GetActorLocation()
        R.tp = { yaw = R.tp_in_yaw, off = { R.tp_in_pos[1] - a.X, R.tp_in_pos[2] - a.Y, R.tp_in_pos[3] - a.Z } }
        log(string.format("third person aiming: view held at yaw %.1f, aiming with the controller", R.tp.yaw))
    end
    local a = p:K2_GetActorLocation()
    R.tp.pos = { a.X + R.tp.off[1], a.Y + R.tp.off[2], a.Z + R.tp.off[3] }
    if not R.tp_final then return end
    local ok, err = pcall(function()
        local vr = uevr.params.vr
        local hy = device_dir(vr.get_hmd_index(), false)
        local cy, cp = device_dir(vr.get_right_controller_index(), true)
        local abs_yaw = R.tp_final + cy - hy + AIM_YAW_OFFSET
        local raw_pitch = math.max(-89.0, math.min(89.0, cp - AIM_PITCH_DOWN))
        local k = 1.0 - math.exp(-(dt or 0.016) / AIM_SMOOTH)
        if R.tp.ay == nil then R.tp.ay, R.tp.ap = abs_yaw, raw_pitch end
        R.tp.ay = R.tp.ay + ((((abs_yaw - R.tp.ay) + 180.0) % 360.0) - 180.0) * k
        R.tp.ap = R.tp.ap + (raw_pitch - R.tp.ap) * k
        if not R.rot then R.rot = StructObject.new(find_class("ScriptStruct /Script/CoreUObject.Rotator")) end
        R.rot.Pitch, R.rot.Yaw, R.rot.Roll = R.tp.ap, R.tp.ay, 0.0
        pc:SetControlRotation(R.rot)
    end)
    if not ok then log_once("tpaim", "third person aiming error: " .. tostring(err):sub(1, 160)) end
end

local function gameplay_tick(p, pc, dt)
    if R.char_pawn == nil or not exists(R.char_pawn) or R.char_pawn:get_address() ~= p:get_address() then
        R.char_pawn = p
        R.head_hidden = nil
        R.view_yaw = nil
        log("character: " .. class_name(p))
    end
    local mesh = nil
    pcall(function() mesh = p.Mesh end)
    if not exists(mesh) then log_once("mesh", "character has no mesh") return end
    if R.head_hidden ~= true then
        if true then
            if set_head_hidden(mesh, true) then set_head_parts_hidden(p, true) R.head_hidden = true end
        else
            set_head_hidden(mesh, false)
            set_head_parts_hidden(p, false)
            R.head_hidden = false
        end
    end
    pcall(function()
        local cy = pc.PlayerCameraManager:GetCameraRotation().Yaw
        R.game_cam_yaw = cy
        if R.view_yaw == nil then
            R.view_yaw = cy
            pcall(function() R.view_yaw = pc:GetControlRotation().Yaw end)
        end
    end)
    local rx = R.frame_rx or 0.0
    R.frame_rx = 0.0
    if R.view_yaw and math.abs(rx) > U.stick_deadzone then
        R.view_yaw = (R.view_yaw + rx * U.turn_speed * dt) % 360.0
    end
    local ok = pcall(function()
        local l = mesh:GetSocketLocation(fname(R.head_bone or "head"))
        local head_x, head_y, head_z = l.X, l.Y, l.Z
        R.head_loc, R.head_loc_t = { head_x, head_y, head_z }, R.t
        if R.neck_bone then
            local nl = mesh:GetSocketLocation(fname(R.neck_bone))
            l = { X = nl.X, Y = nl.Y, Z = l.Z }
        end
        local f = p:GetActorForwardVector()
        local fl = math.sqrt(f.X * f.X + f.Y * f.Y)
        local fx, fy = 1.0, 0.0
        if fl > 0.001 then fx, fy = f.X / fl, f.Y / fl end
        local hx, hy, hz = l.X, l.Y, l.Z
        local a = p:K2_GetActorLocation()
        local function to_body(x, y, z) local dx, dy = x - a.X, y - a.Y return dx * fx + dy * fy, -dx * fy + dy * fx, z - a.Z end
        local function from_body(f1, r1, z1) return a.X + f1 * fx - r1 * fy, a.Y + f1 * fy + r1 * fx, a.Z + z1 end
        local k = 1.0 - math.exp(-dt / 0.6)
        local function smooth(key, v1, v2, v3)
            local h = R[key]
            if h == nil then h = { v1, v2, v3 } else
                h[1], h[2], h[3] = h[1] + (v1 - h[1]) * k, h[2] + (v2 - h[2]) * k, h[3] + (v3 - h[3]) * k
            end
            R[key] = h
            return h
        end
        local af, ar, az = to_body(hx, hy, hz)
        local sa = smooth("hb", af, ar, az)
        local rf, rr, rz = af - sa[1], ar - sa[2], az - sa[3]
        local bf, br, bz = to_body(head_x, head_y, head_z)
        local sh = smooth("hh", bf, br, bz)
        local bobf, bobr, bobz = bf - sh[1], br - sh[2], bz - sh[3]
        local dbg = R.t >= (R.dbg_next or 0.0)
        if dbg then
            R.dbg_next = R.t + 1.0
            R.bob_dbg = string.format("head bob %.1f / %.1f / %.1f cm (forward / right / up)", bobf, bobr, bobz)
        end
        if U.head_bob then
            hx, hy, hz = from_body(sa[1] + bobf, sa[2] + bobr, sa[3] + bobz)
        else
            hx, hy, hz = from_body(sa[1], sa[2], sa[3])
        end
        local cx, cy, cz = hx + fx * CAM_FORWARD - fy * CAM_RIGHT, hy + fy * CAM_FORWARD + fx * CAM_RIGHT, hz + CAM_UP
        local a2 = a
        R.cam_hist = R.cam_hist or {}
        if not R.aiming and not R.aim_hold then
            table.insert(R.cam_hist, { R.t, cx - a2.X, cy - a2.Y, cz - a2.Z })
            while #R.cam_hist > 2 and R.cam_hist[2][1] < R.t - 0.35 do table.remove(R.cam_hist, 1) end
        end
        if R.aiming then
            if R.aim_hold == nil then
                local h = R.cam_hist[1]
                for _, e in ipairs(R.cam_hist) do
                    if e[1] <= R.t - 0.2 then h = e end
                end
                if h then R.aim_hold = { h[2], h[3], h[4] } else R.aim_hold = { cx - a2.X, cy - a2.Y, cz - a2.Z } end
                R.cam_hist = {}
            end
            R.aim_blend = 1.0
        else
            R.aim_blend = math.max(0.0, (R.aim_blend or 0.0) - dt / 0.35)
            if R.aim_blend <= 0.0 then R.aim_hold = nil end
        end
        if R.aim_hold then
            local w = R.aim_blend
            local hxp, hyp, hzp = a2.X + R.aim_hold[1], a2.Y + R.aim_hold[2], a2.Z + R.aim_hold[3]
            cx, cy, cz = cx + (hxp - cx) * w, cy + (hyp - cy) * w, cz + (hzp - cz) * w
        end
        R.head_pos = { cx, cy, cz }
        if dbg then pcall(function()
            local dx, dy = head_x - a2.X, head_y - a2.Y
            local ex, ey = cx - a2.X, cy - a2.Y
            R.anchor_dbg = string.format("head fwd %.1f right %.1f | camera fwd %.1f right %.1f | neck bone %s", dx * fx + dy * fy, -dx * fy + dy * fx, ex * fx + ey * fy, -ex * fy + ey * fx, tostring(R.neck_bone))
        end) end
    end)
    if not ok then R.head_pos = nil log_once("head", "head bone position not available") end
    set_mod("VR_AimMethod", "0")
    set_mod("VR_AimModifyPlayerControlRotation", "false")
    set_mod("VR_MovementOrientation", "0")
    controller_aim(pc)
    local plain, turning = plain_movement(p)
    set_body_turn(p, true and plain)
    set_turn_speed(p, true and turning)
    update_shadow(p, mesh)
    local oko, erro = pcall(markers_update, p)
    if not oko then log_once("markers", "objective markers error: " .. tostring(erro):sub(1, 160)) end
    local okh, errh = pcall(hud_tick, p, dt)
    if not okh then log_once("hud", "holographic HUD error: " .. tostring(errh):sub(1, 160)) end
    pcall(function() R.ctrl_yaw = pc:GetControlRotation().Yaw end)
    trace()
end

restore_extra = function(p)
    shadow_cast(false)
    if exists(p) and R.anim_rate and R.anim_rate ~= 1.0 then pcall(function() p.Mesh.GlobalAnimRateScale = 1.0 end) end
    R.anim_rate = nil
    if exists(p) and R.turn_orig then
        pcall(function()
            p.bUseControllerRotationYaw = R.turn_orig[1]
            local cm = p.CharacterMovement
            if exists(cm) then cm.bOrientRotationToMovement = R.turn_orig[2] end
        end)
    end
    R.turn_orig = nil
end

local function tick(dt)
    R.dt = dt
    pcall(crosshair_control)
    local p = api:get_local_pawn(0)
    local pc = api:get_player_controller(0)
    world_guard(p)
    if not (alive(p) and alive(pc)) then
        if R.active then restore_character() R.active = false end
        R.mode, R.status = "released", "released: no character"
        R.head_pos, R.view_yaw, R.final_yaw, R.hb, R.aim_hold = nil, nil, nil, nil, nil
        return
    end
    pcall(function() UEVR_UObjectHook.set_disabled(true) end)
    if exists(p) and class_name(p):find("EyeBall", 1, true) then
        if R.active then restore_character() R.active = false end
        if R.mode ~= "menu" then
            R.menu_hmd = nil
            pcall(function() R.menu_hmd = device_dir(uevr.params.vr.get_hmd_index(), false) end)
            R.menu_entry_pos = nil
            pcall(function()
                local vr = uevr.params.vr
                local pos, q = UEVR_Vector3f.new(), UEVR_Quaternionf.new()
                vr.get_pose(vr.get_hmd_index(), pos, q)
                local o = UEVR_Vector4f.new()
                vr.get_standing_origin(o)
                R.menu_entry_pos = { -(pos.z - o.z), pos.x - o.x }
            end)
            R.menu_entries = (R.menu_entries or 0) + 1
            R.menu_hmd_log = string.format("entry %d: head yaw %.1f", R.menu_entries, R.menu_hmd or 0.0)
            log("eye menu: view aligned to the head direction (" .. R.menu_hmd_log .. ")")
        end
        R.mode = "menu"
        R.status = "eye menu"
        pcall(markers_hide)
        menu_tick(p)
        return
    end
    set_forward_offset(0.0)
    R.cube_hidden = nil
    if R.menu_black then R.menu_black = nil pcall(function() api:get_player_controller(0).PlayerCameraManager:StopCameraFade() end) end
    local reason = release_reason(p, pc)
    if reason then
        if R.active then
            restore_character()
            R.active = false
            log("view released: " .. reason)
        end
        R.mode, R.status = "released", "released: " .. reason
        R.head_pos = nil
        R.view_yaw = nil
        R.final_yaw = nil
        R.hb, R.hh = nil, nil
        R.third = reason == "first person off"
        if R.third then
            third_person_hud(p, dt)
            third_person_aim(p, pc, dt)
            local okm, errm = pcall(markers_update, p)
            if not okm then log_once("markers", "objective markers error: " .. tostring(errm):sub(1, 160)) end
        else
            R.hb3, R.tp = nil, nil
            pcall(markers_hide)
        end
        return
    end
    if not R.active then
        R.active = true
        log("first person on " .. class_name(p))
    end
    R.mode, R.status = "first person", "first person"
    R.third, R.hb3 = false, nil
    gameplay_tick(p, pc, dt)
end

local function dump_debug()
    pcall(json.dump_file, DEBUG_FILE, {
        version = SCRIPT_VERSION, time = R.t, objective_goals = R.mk_info, objective_display = R.ind_state, menu_head = R.menu_hmd_log, hologram_check = R.holo_check, status = R.status, mode = R.mode, settings = U, view_yaw = R.view_yaw,
        final_yaw = R.final_yaw, final_pitch = R.final_pitch, game_cam_yaw = R.game_cam_yaw, control_yaw = R.ctrl_yaw, view_yaw_from_game = R.pre_in_yaw, hmd_yaw = R.hmd_yaw, right_controller_yaw = R.right_yaw, anchor = R.anchor_dbg, bob = R.bob_dbg, aim_yaw = R.aim_yaw, aim_pitch = R.aim_pitch, aim_pose_api = (uevr.params.vr.get_aim_pose ~= nil), controller_pitch_raw = R.right_pitch, aiming = R.aiming, move_mode = R.move_mode, root_motion = R.root_motion, speed = R.speed, montage = R.montage, turning = R.turning, body_turn = R.body_turn_on, head_shadow_sphere = exists(R.shadow_actor), trace = R.traces, aim_method = (function() local m = nil pcall(function() m = uevr.params.vr.get_aim_method() end) return m end)(), head_pos = R.head_pos,
        rot_fields = R.rot_fields, view_writes = R.view_writes, control_writes = R.ctrl_writes, stick_max = R.stick_max,
        forward_offset = R.fwd_offset, log = R.log,
    }, 4)
end

uevr.sdk.callbacks.on_post_engine_tick(function(engine, delta)
    local dt = math.min(delta or 0.016, 0.1)
    R.t = R.t + dt
    local ok, err = pcall(tick, dt)
    if not ok then
        R.status = "error: " .. tostring(err):sub(1, 160)
        log_once("tick", R.status)
    end
    if R.t >= R.next_dump then
        R.next_dump = R.t + 3.0
        local last = R.log[#R.log]
        if last ~= R.dump_last or R.t >= (R.dump_force or 0.0) then
            R.dump_last, R.dump_force = last, R.t + 30.0
            dump_debug()
        end
    end
end)

uevr.sdk.callbacks.on_pre_calculate_stereo_view_offset(function(device, view_index, world_to_meters, position, rotation, is_double)
    if R.mode == "menu" and R.menu_hmd and rotation then
        pcall(function()
            local pyr = pcall(function() local _ = rotation.yaw + 0.0 end)
            local g = pyr and rotation.yaw or rotation.y
            local b = g - R.menu_hmd + MENU_TURN
            if pyr then rotation.yaw = b else rotation.y = b end
            if position then
                local gr, br = math.rad(g), math.rad(b)
                local ox = MENU_FWD * math.cos(gr) - MENU_RIGHT * math.sin(gr)
                local oy = MENU_FWD * math.sin(gr) + MENU_RIGHT * math.cos(gr)
                local hx, hy = 0.0, 0.0
                local e = R.menu_entry_pos
                if e then
                    local wm = world_to_meters or 100.0
                    hx = (e[1] * math.cos(br) - e[2] * math.sin(br)) * wm
                    hy = (e[1] * math.sin(br) + e[2] * math.cos(br)) * wm
                end
                position.x = position.x + ox - hx
                position.y = position.y + oy - hy
                position.z = position.z + MENU_UP
            end
        end)
        return
    end
    if R.third and rotation and position then
        local pyr = pcall(function() local _ = rotation.yaw + 0.0 end)
        if R.tp and R.tp.pos then
            pcall(function()
                position.x, position.y, position.z = R.tp.pos[1], R.tp.pos[2], R.tp.pos[3]
                if pyr then rotation.yaw = R.tp.yaw else rotation.y = R.tp.yaw end
            end)
        else
            pcall(function()
                R.tp_in_yaw = pyr and rotation.yaw or rotation.y
                R.tp_in_pos = { position.x, position.y, position.z }
            end)
        end
        return
    end
    if R.mode ~= "first person" then return end
    local h = R.head_pos
    if h and position then
        pcall(function() position.x, position.y, position.z = h[1], h[2], h[3] end)
    end
    if R.view_yaw and rotation then
        if R.rot_fields == nil then
            if pcall(function() local _ = rotation.yaw + 0.0 end) then R.rot_fields = "pyr"
            elseif pcall(function() local _ = rotation.y + 0.0 end) then R.rot_fields = "xyz"
            else R.rot_fields = "none" end
        end
        pcall(function()
            R.pre_in_yaw = (R.rot_fields == "pyr") and rotation.yaw or rotation.y
            if R.rot_fields == "pyr" then
                rotation.pitch, rotation.yaw, rotation.roll = 0.0, R.view_yaw, 0.0
            elseif R.rot_fields == "xyz" then
                rotation.x, rotation.y, rotation.z = 0.0, R.view_yaw, 0.0
            end
            R.view_writes = (R.view_writes or 0) + 1
        end)
    end
end)

uevr.sdk.callbacks.on_post_calculate_stereo_view_offset(function(device, view_index, world_to_meters, position, rotation, is_double)
    if position then
        pcall(function()
            R.eyes = R.eyes or {}
            local e = R.eyes[view_index]
            if e == nil then
                e = { 0.0, 0.0, 0.0 }
                R.eyes[view_index] = e
            end
            e[1], e[2], e[3] = position.x, position.y, position.z
            local a, b = R.eyes[0], R.eyes[1]
            if a and b then
                local m = R.eye_mid
                if m == nil then
                    m = { 0.0, 0.0, 0.0 }
                    R.eye_mid = m
                end
                m[1], m[2], m[3] = (a[1] + b[1]) * 0.5, (a[2] + b[2]) * 0.5, (a[3] + b[3]) * 0.5
                R.eye_pos = m
            else
                R.eye_pos = a or b
            end
            R.eye_t = R.t
        end)
    end
    if R.third and R.tp and rotation then
        pcall(function()
            if pcall(function() local _ = rotation.yaw + 0.0 end) then R.tp_final = rotation.yaw else R.tp_final = rotation.y end
        end)
        return
    end
    if R.mode ~= "first person" or not rotation then return end
    pcall(function()
        if R.rot_fields == "pyr" then
            R.final_yaw, R.final_pitch = rotation.yaw, rotation.pitch
        else
            R.final_yaw, R.final_pitch = rotation.y, rotation.x
        end
    end)
end)

uevr.sdk.callbacks.on_xinput_get_state(function(retval, user_index, state)
    pcall(function()
        local buttons = state.Gamepad.wButtons
        if (buttons & 0x0080) ~= 0 then
            R.r3_any = R.t
            if R.r3_since == nil then R.r3_since = R.t end
            if not R.r3_fired and R.t - R.r3_since >= 1.0 then
                R.r3_fired = true
                U.first_person = not U.first_person
                save_user()
                log("right stick held: " .. (U.first_person and "first person" or "third person"))
            end
        elseif R.r3_since ~= nil and R.t - (R.r3_any or 0.0) > 0.15 then
            R.r3_since, R.r3_fired = nil, nil
        end
    end)
    pcall(function()
        local gp = state.Gamepad
        if gp.bLeftTrigger >= 60 then R.lt_t = R.t end
    end)
    if R.mode ~= "first person" then return end
    pcall(function()
        local gp = state.Gamepad
        local rx = gp.sThumbRX / 32767.0
        if math.abs(rx) > math.abs(R.frame_rx or 0.0) then R.frame_rx = rx end
        if math.abs(rx) > (R.stick_max or 0.0) then R.stick_max = math.abs(rx) end
        if gp.bLeftTrigger >= 15 or gp.bRightTrigger >= 15 then R.trigger_t = R.t end
        if gp.bLeftTrigger >= 60 then R.lt_t = R.t end
        gp.sThumbRX = 0
        gp.sThumbRY = 0
        if R.final_yaw and R.ctrl_yaw then
            local lx, ly = gp.sThumbLX, gp.sThumbLY
            if lx ~= 0 or ly ~= 0 then
                local a = math.rad(R.final_yaw - R.ctrl_yaw)
                local ca, sa = math.cos(a), math.sin(a)
                local nx, ny = lx * ca + ly * sa, -lx * sa + ly * ca
                gp.sThumbLX = math.max(-32767, math.min(32767, math.floor(nx + 0.5)))
                gp.sThumbLY = math.max(-32767, math.min(32767, math.floor(ny + 0.5)))
            end
        end
    end)
end)

uevr.sdk.callbacks.on_draw_ui(function()
    imgui.text(SCRIPT_NAME .. "  |  Version " .. SCRIPT_VERSION .. "  |  Author: " .. SCRIPT_AUTHOR)
    local checkbox = imgui.checkbox or imgui.Checkbox
    if not checkbox then return end
    local ok1, ch1, v1 = pcall(checkbox, "First Person", U.first_person)
    if ok1 and ch1 then U.first_person = v1 save_user() end
    imgui.text("Press RStick for 1 second to switch between first and third person view")
    imgui.text("")
    local ok14, ch14, v14 = pcall(checkbox, "Head Bobbing", U.head_bob)
    if ok14 and ch14 then U.head_bob = v14 save_user() end
    imgui.text("Camera follows the head movement of the walk animation")
    imgui.text("")
    local slider = imgui.slider_float or imgui.SliderFloat
    if slider then
        local ok7, ch7, v7 = pcall(slider, "Turn speed RStick", U.turn_speed, 30.0, 300.0)
        if ok7 and ch7 then U.turn_speed = v7 save_user() end
    end
end)
