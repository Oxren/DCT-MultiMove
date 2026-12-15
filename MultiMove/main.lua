-- MultiMove 1.0.4 UI diagnostic
--   Q            select / unselect the item you are looking at
--   Shift+Q      the same for the item behind a wall
--   Right click  clear the selection
--   G            move ONE selected item as usual; the other selected items follow

local selected, count = {}, 0
local moving = false

local function valid(o)
  if o == nil then return false end
  local ok, r = pcall(function() return o:IsValid() end)
  return ok and r == true
end

-- Item under the crosshair ---------------------------------------------------

local managers = {}

local function is_placed_item(actor)
  if not valid(managers[1]) then managers = DCT.find_all("BaquBuildManager") end
  for _, manager in ipairs(managers) do
    if valid(manager) and manager:IsRegistered(actor) then return true end
  end
  return false
end

-- first actor hit on a trace channel, skipping the actors in `ignore`
local function trace(channel, reach, ignore)
  local pc = DCT.player()
  if not valid(pc) or not valid(pc.Pawn) then return nil end
  local ksl = DCT.object("/Script/Engine.Default__KismetSystemLibrary")
  local kml = DCT.object("/Script/Engine.Default__KismetMathLibrary")
  local cam = pc.PlayerCameraManager
  local from = cam:GetCameraLocation()
  local dir = kml:GetForwardVector(cam:GetCameraRotation())
  local to = { X = from.X + dir.X * reach, Y = from.Y + dir.Y * reach, Z = from.Z + dir.Z * reach }
  local hit, none = {}, { R = 0, G = 0, B = 0, A = 0 }
  if not ksl:LineTraceSingle(pc.Pawn, from, to, channel, false, ignore, 0, hit, true, none, none, 0) then
    return nil
  end
  local actor = hit.HitObjectHandle.ReferenceObject:Get()
  if valid(actor) and actor:IsA("/Script/Engine.ActorComponent") then actor = actor:GetOwner() end
  return valid(actor) and actor or nil
end

-- hardware inside a rack counts as the rack
local function rack_of(actor)
  if actor and actor:IsA("/Script/AITycoon.DCTHardwareModule") then actor = actor:GetRack() end
  return valid(actor) and actor or nil
end

-- through = true: the first placed item BEHIND whatever is in front of you
local function aimed_actor(through)
  local pc = DCT.player()
  if not valid(pc) or not valid(pc.Pawn) then return nil end
  local settings = DCT.settings("DCTBuildActionSettings")
  local reach = settings and settings.LookReach or 500
  if not through then
    -- 0 = visibility (walls, structures), 2 = the game's interaction channel
    local seen = rack_of(trace(0, reach, { pc.Pawn }))
    if seen and is_placed_item(seen) then return seen end
    return rack_of(trace(2, reach, { pc.Pawn }))
  end
  local ignore = { pc.Pawn }
  for i = 1, 12 do
    local hit = trace(0, 3000, ignore)
    if not hit then return nil end
    local item = rack_of(hit)
    if i > 1 and item and is_placed_item(item) then return item end
    ignore[#ignore + 1] = hit
  end
  return nil
end

-- Highlight ------------------------------------------------------------------

local tint_material

local function tint()
  if valid(tint_material) then return tint_material end
  for _, m in ipairs(DCT.find_all("Material")) do
    if m:GetFullName():find("M_BaquBuild_Ghost", 1, true) then tint_material = m return m end
  end
  return nil
end

local function highlight(actor, saved)
  local material = tint()
  local guide = DCT.settings("DCTGuideSettings")
  local stencil = guide and guide.TutorialOutlineStencil or 1
  local comps = actor:K2_GetComponentsByClass(DCT.object("/Script/Engine.PrimitiveComponent"))
  for i = 1, #comps do
    local c = comps[i]
    if type(c) == "userdata" and c.get then
      local ok, inner = pcall(function() return c:get() end)
      if ok and inner then c = inner end
    end
    if valid(c) then
      saved[#saved + 1] = { c = c, depth = c.bRenderCustomDepth, stencil = c.CustomDepthStencilValue }
      c:SetCustomDepthStencilValue(stencil)
      c:SetRenderCustomDepth(true)
      if material and c:IsA("/Script/Engine.StaticMeshComponent") then
        local s = saved[#saved]
        s.materials = {}
        for m = 0, c:GetNumMaterials() - 1 do
          s.materials[m] = c:GetMaterial(m)
          c:SetMaterial(m, material)
        end
      end
    end
  end
end

local function unhighlight(saved)
  for _, s in ipairs(saved) do
    if valid(s.c) then
      for m, mat in pairs(s.materials or {}) do
        pcall(function() s.c:SetMaterial(m, valid(mat) and mat or nil) end)
      end
      s.c:SetRenderCustomDepth(s.depth)
      s.c:SetCustomDepthStencilValue(s.stencil)
    end
  end
end

local function clear()
  if count == 0 then return end
  for _, entry in pairs(selected) do unhighlight(entry.saved) end
  selected, count = {}, 0
  DCT.log("selection cleared")
end

local function actor_bounds(actor)
  local o, e = {}, {}
  local ok = pcall(function() actor:GetActorBounds(true, o, e, false) end)
  if not (ok and o.X and e.X) then
    o, e = {}, {}
    ok = pcall(function() actor:GetActorBounds(true, o, e) end)
  end
  if ok and o.X and e.X then return o, e end
end

local function remember(entry)
  local l = entry.actor:K2_GetActorLocation()
  entry.x, entry.y, entry.z = l.X, l.Y, l.Z
  entry.yaw = entry.actor:K2_GetActorRotation().Yaw
  -- the box the item fills, relative to its own position
  local o, e = actor_bounds(entry.actor)
  if o then
    entry.box = { dx = o.X - l.X, dy = o.Y - l.Y, dz = o.Z - l.Z, hx = e.X, hy = e.Y, hz = e.Z }
  end
end

-- 5 items at company level 1, one more for every level after that
local function select_limit()
  local ok, level = pcall(function() return DCT.game_state():GetProgression():GetLevel() end)
  level = ok and tonumber(level) or 1
  return 5 + math.max(level - 1, 0)
end

local function toggle(actor)
  if not valid(actor) then DCT.log("nothing in reach") return end
  local id = actor:GetFullName()
  if selected[id] then
    unhighlight(selected[id].saved)
    selected[id], count = nil, count - 1
  elseif count >= select_limit() then
    DCT.log("selection limit reached (%d)", select_limit())
    return
  elseif is_placed_item(actor) then
    local entry = { actor = actor }
    remember(entry)
    entry.saved = {}
    selected[id], count = entry, count + 1
    local ok, err = pcall(highlight, actor, entry.saved)
    if not ok then DCT.log("highlight error: %s", tostring(err)) end
  else
    DCT.log("not a placed item: %s", id)
    return
  end
  DCT.log("%d item(s) selected", count)
end

local function pick(through)
  if moving then return end
  local pc = DCT.player()
  if valid(pc) and valid(pc.Builder) and pc.Builder:IsMoveSession() then return end
  toggle(aimed_actor(through))
end

local shift_at = -1
DCT.key("Q", { "SHIFT" }, function()
  shift_at = os.clock()
  pick(true)
end)
-- wait a moment so Shift+Q is never also handled as Q
DCT.key("Q", function()
  DCT.after(40, function()
    if os.clock() - shift_at > 0.2 then pick(false) end
  end)
end)

DCT.key("RIGHT_MOUSE_BUTTON", clear)
DCT.on("map_loaded", function() selected, count, moving = {}, 0, false end)

-- Does everything fit? -------------------------------------------------------
-- The game only checks the item you hold. Every other item is checked here:
-- nothing may end up inside a wall or inside another item.

local blocked_now, notice, notice_until = 0, nil, 0
local SHRINK = 8 -- cm; touching a wall or a neighbour is fine, overlapping is not
local IGNORE = { "cable", "pipe", "wire", "decal", "light", "volume", "trigger", "spline",
  "niagara", "sound", "audio", "fog", "camera", "marker", "snap", "navmesh", "postprocess" }
local fit_error

local function ignorable(actor)
  local name = (actor:GetClass():GetFullName() .. " " .. actor:GetFullName()):lower()
  for _, word in ipairs(IGNORE) do
    if name:find(word, 1, true) then return true end
  end
  return false
end

-- rack name -> all its hardware, and the part of it that is not attached to the rack
local function modules_by_rack()
  local all, loose = {}, {}
  for _, part in ipairs(DCT.find_all("DCTHardwareModule")) do
    local rack = part:GetRack()
    if valid(rack) then
      local id, parent = rack:GetFullName(), part:GetAttachParentActor()
      all[id] = all[id] or {}
      table.insert(all[id], part)
      if not (valid(parent) and parent:GetFullName() == id) then
        loose[id] = loose[id] or {}
        table.insert(loose[id], part)
      end
    end
  end
  return all, loose
end

-- what is in the way of this item at its new place, or nil
local function blocker(e, lead, new, turn, ignore)
  if not e.box then return nil end
  local c, s = math.cos(math.rad(turn)), math.sin(math.rad(turn))
  local ox = new.x + (e.x - lead.x) * c - (e.y - lead.y) * s
  local oy = new.y + (e.x - lead.x) * s + (e.y - lead.y) * c
  local oz = e.z + new.z - lead.z
  local b = e.box
  local center = { X = ox + b.dx * c - b.dy * s, Y = oy + b.dx * s + b.dy * c, Z = oz + b.dz }
  local extent = {
    X = math.max(math.abs(c) * b.hx + math.abs(s) * b.hy - SHRINK, 1),
    Y = math.max(math.abs(s) * b.hx + math.abs(c) * b.hy - SHRINK, 1),
    Z = math.max(b.hz - SHRINK, 1) }
  -- a zero-length box trace reports whatever the box already overlaps
  local ksl = DCT.object("/Script/Engine.Default__KismetSystemLibrary")
  local none = { R = 0, G = 0, B = 0, A = 0 }
  local skip = {}
  for i = 1, #ignore do skip[i] = ignore[i] end
  for _ = 1, 6 do
    local hit = {}
    local ok, found = pcall(function()
      return ksl:BoxTraceSingle(DCT.player(), center, center, extent, { Pitch = 0, Yaw = 0, Roll = 0 },
        0, false, skip, 0, hit, true, none, none, 0)
    end)
    if not ok then
      if not fit_error then fit_error = true DCT.log("fit check unavailable: %s", tostring(found)) end
      return nil
    end
    if not found then return nil end
    local actor = hit.HitObjectHandle.ReferenceObject:Get()
    if valid(actor) and actor:IsA("/Script/Engine.ActorComponent") then actor = actor:GetOwner() end
    if not valid(actor) then return nil end
    if not ignorable(actor) then return actor:GetFullName() end
    skip[#skip + 1] = actor -- cables and the like do not count, look past them
  end
  return nil
end

local function ignore_list(all)
  local pc = DCT.player()
  local list = { pc.Pawn }
  for id, e in pairs(selected) do
    list[#list + 1] = e.actor
    for _, part in ipairs(all[id] or {}) do list[#list + 1] = part end
  end
  return list
end

-- names of everything that blocks the group, for a lead moved from `lead` to `new`
local function blockers(lead_id, lead, new)
  local all = modules_by_rack()
  local ignore = ignore_list(all)
  local turn = new.yaw - lead.yaw
  local list, set = {}, {}
  for id, e in pairs(selected) do
    if id ~= lead_id and valid(e.actor) then
      local hit = blocker(e, lead, new, turn, ignore)
      if hit then list[#list + 1] = id .. " <- " .. hit; set[id] = true end
    end
  end
  return list, set
end

-- Red for the items that do not fit ------------------------------------------
-- A copy of the game's ghost material with its colour switched to red. The colour
-- parameter names are read from the game's own placeholder; if that fails, common
-- names are tried.

local RED = { R = 1, G = 0.08, B = 0.08, A = 1 }
local red_mid, red_error

local function material_param_names(material, field)
  local names = {}
  pcall(function()
    local list = material[field]
    for i = 1, #list do
      local n = list[i].ParameterInfo.Name:ToString()
      names[#names + 1] = n
    end
  end)
  return names
end

local function red_material()
  if valid(red_mid) then return red_mid end
  if red_error then return nil end
  local base = tint()
  if not base then return nil end
  local ok, mid = pcall(function()
    local lib = DCT.object("/Script/Engine.Default__KismetMaterialLibrary")
    local ok4, m = pcall(function()
      return lib:CreateDynamicMaterialInstance(DCT.player(), base, FName("MultiMove_Red"), 0)
    end)
    if ok4 and valid(m) then return m end
    return lib:CreateDynamicMaterialInstance(DCT.player(), base, FName("MultiMove_Red"))
  end)
  if not ok or not valid(mid) then
    red_error = true
    DCT.log("red material unavailable: %s", tostring(mid))
    return nil
  end
  local vectors, scalars = {}, {}
  pcall(function()
    for _, preview in ipairs(DCT.find_all("BaquBuildPreviewActor")) do
      local comps = preview:K2_GetComponentsByClass(DCT.object("/Script/Engine.StaticMeshComponent"))
      for i = 1, #comps do
        local c = comps[i]
        pcall(function() c = c:get() end)
        if valid(c) and not c:GetFullName():find("SnapMarkers", 1, true) then
          local live = c:GetMaterial(0)
          for _, n in ipairs(material_param_names(live, "VectorParameterValues")) do vectors[n] = true end
          for _, n in ipairs(material_param_names(live, "ScalarParameterValues")) do scalars[n] = true end
        end
      end
    end
  end)
  local found = next(vectors) ~= nil
  if not found then
    for _, n in ipairs({ "Color", "BaseColor", "Tint", "TintColor", "GhostColor", "Colour", "Emissive",
      "EmissiveColor", "Fresnel Color", "FresnelColor" }) do vectors[n] = true end
  end
  local list = {}
  for n in pairs(vectors) do
    list[#list + 1] = n
    pcall(function() mid:SetVectorParameterValue(FName(n), RED) end)
  end
  for n in pairs(scalars) do
    local l = n:lower()
    local value
    if l:find("invalid", 1, true) or l:find("block", 1, true) or l:find("error", 1, true)
      or l:find("deny", 1, true) or l:find("denied", 1, true) then value = 1
    elseif l:find("valid", 1, true) or l:find("allow", 1, true) then value = 0 end
    if value then pcall(function() mid:SetScalarParameterValue(FName(n), value) end) end
    list[#list + 1] = n .. "(scalar)"
  end
  DCT.log("red material ready, parameters: %s", table.concat(list, ", "))
  red_mid = mid
  return mid
end

local function paint(e, material)
  for _, part in ipairs(e.saved or {}) do
    if part.materials and valid(part.c) then
      for m in pairs(part.materials) do pcall(function() part.c:SetMaterial(m, material) end) end
    end
  end
end

-- `set`: ids of the items that do not fit; everything else gets the normal tint
local function paint_blocked(set)
  local red, normal = red_material(), tint()
  if not (red and normal) then return end
  for id, e in pairs(selected) do
    local want = set[id] and "red" or "tint"
    if e.painted ~= want then
      paint(e, want == "red" and red or normal)
      e.painted = want
    end
  end
end

local function unpaint_all()
  local normal = tint()
  for _, e in pairs(selected) do
    if e.painted == "red" and normal then paint(e, normal) end
    e.painted = nil
  end
end

local NOT_HERE = "Oops... you can't place this here"

local function tell(text)
  notice, notice_until = text, os.clock() + 4
end

-- Live preview ---------------------------------------------------------------
-- While a selected item is held, the other selected items (still tinted) move
-- along with it. They go back to their places when the move is confirmed or
-- cancelled; the real move is then done by the game, below.

local moved, lead_dimmed, last_pose, checked_at = {}, nil, nil, nil -- moved: actor name -> where it really is

local function restore_preview()
  for _, m in pairs(moved) do
    if valid(m.actor) then
      pcall(function()
        m.actor:K2_SetActorLocationAndRotation(m.loc, m.rot, false, {}, true)
        m.actor:SetActorEnableCollision(m.collision)
      end)
    end
  end
  moved = {}
end

local function relight_lead()
  local e = lead_dimmed
  lead_dimmed = nil
  if e and not moving and selected[e.id] == e then pcall(highlight, e.actor, e.saved) end
end

-- rack name -> hardware that does not follow the rack by itself
local function loose_hardware()
  local _, loose = modules_by_rack()
  return loose
end

local function start_moving(actor)
  local l, r = actor:K2_GetActorLocation(), actor:K2_GetActorRotation()
  local m = { actor = actor, loc = { X = l.X, Y = l.Y, Z = l.Z },
    rot = { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll },
    collision = actor:GetActorEnableCollision() }
  local root = actor:K2_GetRootComponent()
  if valid(root) then root:SetMobility(2) end
  -- so the previewed items never block the aim or the placement
  actor:SetActorEnableCollision(false)
  moved[actor:GetFullName()] = m
end

local function update_preview()
  local pc = DCT.player()
  local held, id
  if not moving and count > 1 and valid(pc) and valid(pc.Builder) and pc.Builder:IsMoveSession() then
    held = pc.Builder:GetHeldActor()
    id = valid(held) and held:GetFullName()
  end
  local lead = id and selected[id]
  if not lead then
    blocked_now = 0
    pcall(unpaint_all)
    restore_preview()
    return relight_lead()
  end
  if lead_dimmed ~= lead then
    restore_preview()
    relight_lead()
    -- the game shows its own placeholder for the held item
    pcall(unhighlight, lead.saved)
    lead.saved, lead.id, lead_dimmed = {}, id, lead
    last_pose = nil
    local hardware = loose_hardware()
    for other, e in pairs(selected) do
      if other ~= id and valid(e.actor) then
        start_moving(e.actor)
        for _, part in ipairs(hardware[other] or {}) do start_moving(part) end
      end
    end
  end
  local t = pc.Builder:GetPlacementState().Request.Transform
  local q, n = t.Rotation, t.Translation
  local now = os.clock()
  if now - (checked_at or 0) > 0.12 then
    checked_at = now
    local list, set = blockers(id, lead, { x = n.X, y = n.Y, z = n.Z,
      yaw = math.deg(2 * math.atan(q.Z, q.W)) })
    blocked_now = #list
    local ok, err = pcall(paint_blocked, set)
    if not ok and not red_error then red_error = true DCT.log("red paint error: %s", tostring(err)) end
  end
  local pose = string.format("%.1f %.1f %.1f %.3f %.3f", n.X, n.Y, n.Z, q.Z, q.W)
  if pose == last_pose then return end
  last_pose = pose
  local turn = math.deg(2 * math.atan(q.Z, q.W)) - lead.yaw
  local c, s = math.cos(math.rad(turn)), math.sin(math.rad(turn))
  for _, m in pairs(moved) do
    if valid(m.actor) then
      local dx, dy = m.loc.X - lead.x, m.loc.Y - lead.y
      m.actor:K2_SetActorLocationAndRotation(
        { X = n.X + dx * c - dy * s, Y = n.Y + dx * s + dy * c, Z = m.loc.Z + n.Z - lead.z },
        { Pitch = m.rot.Pitch, Yaw = m.rot.Yaw + turn, Roll = m.rot.Roll }, false, {}, true)
    end
  end
end

local reported = false
DCT.every(30, function()
  local ok, err = pcall(update_preview)
  if not ok and not reported then
    reported = true
    DCT.log("preview error: %s", tostring(err))
  end
end)
DCT.on("map_loaded", function() moved, lead_dimmed = {}, nil end)

-- Stop the placement itself -------------------------------------------------
-- The game decides in its placement state (Check.bAllowed) whether G may place. While
-- part of the group does not fit, that flag is forced to false (many times a second),
-- so G does nothing and you stay in move mode. The game's own placeholder turns red too.

local state_prop, state_checked

local function find_state_prop(builder)
  local found
  local cls = builder:GetClass()
  while valid(cls) and not found and cls:GetFName():ToString() ~= "ActorComponent" do
    cls:ForEachProperty(function(p)
      if found then return end
      pcall(function()
        if p:GetClass():GetFName():ToString() ~= "StructProperty" then return end
        local request, check
        p:GetStruct():ForEachProperty(function(q)
          local n = q:GetFName():ToString()
          if n == "Request" then request = true elseif n == "Check" then check = true end
        end)
        if request and check then found = p:GetFName():ToString() end
      end)
    end)
    cls = cls:GetSuperStruct()
  end
  return found
end

DCT.every(8, function()
  if blocked_now == 0 or state_checked == "failed" then return end
  local pc = DCT.player()
  if not valid(pc) or not valid(pc.Builder) or not pc.Builder:IsMoveSession() then return end
  local builder = pc.Builder
  if not state_prop then
    state_prop = find_state_prop(builder)
    if not state_prop then
      state_checked = "failed"
      DCT.log("placement state not found: the held group is put back instead")
      return
    end
    DCT.log("placement state property: %s", state_prop)
  end
  pcall(function()
    local check = builder[state_prop].Check
    check.bAllowed = false
    check.Reason = FText(NOT_HERE)
  end)
end)

-- pressing G on a group that does not fit
DCT.key("G", function()
  if blocked_now > 0 then tell(NOT_HERE) end
end)

-- Group move -----------------------------------------------------------------

local function at(actor, x, y)
  local l = actor:K2_GetActorLocation()
  return math.abs(l.X - x) < 1 and math.abs(l.Y - y) < 1
end

local function move_others(lead_id, old, new, mode)
  local turn = new.yaw - old.yaw
  local c, s = math.cos(math.rad(turn)), math.sin(math.rad(turn))
  local queue = {}
  for id, e in pairs(selected) do
    if id ~= lead_id and valid(e.actor) then
      local dx, dy = e.x - old.x, e.y - old.y
      local half = math.rad(e.yaw + turn) / 2
      queue[#queue + 1] = { e = e,
        x = new.x + dx * c - dy * s, y = new.y + dx * s + dy * c, z = e.z + new.z - old.z,
        qz = math.sin(half), qw = math.cos(half) }
    end
  end
  -- front items first, so they are out of the way of the ones behind
  local mx, my = new.x - old.x, new.y - old.y
  table.sort(queue, function(a, b) return a.e.x * mx + a.e.y * my > b.e.x * mx + b.e.y * my end)

  -- spread over frames (about 8 ms of work each) so big groups do not freeze the game;
  -- blocked items are retried as long as something still moves
  local i, failed, done, progress = 1, {}, 0, false
  DCT.every(16, function()
    local start = os.clock()
    local ok, err = pcall(function()
      local pc = DCT.player()
      repeat
        local job = queue[i]
        if not job then return end
        i = i + 1
        if valid(job.e.actor) then
          pc.Builder:ServerRequestMove(job.e.actor, {
            Rotation = { X = 0, Y = 0, Z = job.qz, W = job.qw },
            Translation = { X = job.x, Y = job.y, Z = job.z },
            Scale3D = { X = 1, Y = 1, Z = 1 } }, mode, nil)
          if at(job.e.actor, job.x, job.y) then
            remember(job.e); done, progress = done + 1, true
          else
            failed[#failed + 1] = job
          end
        end
      until os.clock() - start > 0.008
    end)
    if ok and queue[i] then return false end
    if ok and progress and #failed > 0 then
      queue, i, failed, progress = failed, 1, {}, false
      return false
    end
    if not ok then DCT.log("group move error: %s", tostring(err)) end
    DCT.log("group move done: %d followed, %d blocked", done, #failed)
    moving = false
    clear()
    return true
  end)
end

DCT.hook("/Script/BaquBuild.BaquBuilderComponent:ServerRequestMove",
  function(_, target, transform, mode)
    if moving then return end
    local actor = target:get()
    if not valid(actor) then return end
    local id = actor:GetFullName()
    local lead = selected[id]
    if not lead then return end
    local t = transform:get()
    local q = t.Rotation
    local new = { x = t.Translation.X, y = t.Translation.Y, z = t.Translation.Z,
      yaw = math.deg(2 * math.atan(q.Z, q.W)) }
    local old = { x = lead.x, y = lead.y, z = lead.z, yaw = lead.yaw }
    local m = mode:get()
    moving = true
    restore_preview()
    DCT.after(30, function()
      if not valid(actor) or not at(actor, new.x, new.y) then
        DCT.log("the game rejected the move; group stays where it is")
        moving = false
        return
      end
      remember(lead)
      local ok, err = pcall(function()
        local list = blockers(id, old, new)
        if #list == 0 then return move_others(id, old, new, m) end
        for _, line in ipairs(list) do DCT.log("blocked: %s", line) end
        -- the group is placed together or not at all: the held item goes back, then
        -- you get it in your hand again, with the red items still showing
        local half = math.rad(old.yaw) / 2
        DCT.player().Builder:ServerRequestMove(actor, {
          Rotation = { X = 0, Y = 0, Z = math.sin(half), W = math.cos(half) },
          Translation = { X = old.x, Y = old.y, Z = old.z },
          Scale3D = { X = 1, Y = 1, Z = 1 } }, m, nil)
        remember(lead)
        tell(NOT_HERE)
        moving = false
        relight_lead()
        DCT.after(150, function()
          pcall(function() DCT.player().Builder:PickUp(actor) end)
        end)
      end)
      if not ok then DCT.log("group move error: %s", tostring(err)) moving = false end
    end)
  end)

DCT.log("ready: Q select, right click clear, G moves the group")


-- Hint beside the crosshair --------------------------------------------------

local hint, hint_text, hint_shown, hint_error
local made = 0

local function new(class, outer)
  made = made + 1
  return StaticConstructObject(StaticFindObject("/Script/UMG." .. class), outer,
    FName("MultiMove_" .. class .. made))
end

local function build_hint(pc)
  local widget = new("UserWidget", pc)
  local tree = new("WidgetTree", widget)
  widget.WidgetTree = tree
  local canvas = new("CanvasPanel", tree)
  tree.RootWidget = canvas
  local white = { R = 0.888, G = 0.922, B = 1, A = 1 }
  local line = { R = 0.4, G = 0.5, B = 0.7, A = 1 }
  local dark = { R = 0.002, G = 0.006, B = 0.014, A = 0.94 }
  local panel = DCT.ui.box(tree, dark, line, 8, 1, { Left = 12, Top = 7, Right = 12, Bottom = 7 })
  local row = new("HorizontalBox", tree)
  panel:SetContent(row)
  local cap = DCT.ui.box(tree, dark, line, 5, 1.5, { Left = 8, Top = 2, Right = 8, Bottom = 2 })
  cap:SetContent(DCT.ui.text(tree, "Q", 15, white, "SemiBold"))
  row:AddChildToHorizontalBox(cap):SetVerticalAlignment(2)
  hint_text = DCT.ui.text(tree, "Multi select", 15, white, "Regular")
  local slot = row:AddChildToHorizontalBox(hint_text)
  slot:SetPadding({ Left = 10, Top = 0, Right = 0, Bottom = 0 })
  slot:SetVerticalAlignment(2)
  local place = canvas:AddChildToCanvas(panel)
  place:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
  place:SetAlignment({ X = 0, Y = 0 })
  place:SetAutoSize(true)
  place:SetPosition({ X = 36, Y = 28 })
  widget:SetVisibility(3)
  widget:AddToViewport(50)
  hint, hint_shown = widget, nil
end

local function update_hint()
  local pc = DCT.player()
  local label
  if valid(pc) and not pc.bShowMouseCursor and valid(pc.Builder) and not pc.Builder:IsMoveSession() then
    local actor = aimed_actor()
    if actor and is_placed_item(actor) then
      local limit = select_limit()
      if selected[actor:GetFullName()] then
        label = "Unselect  " .. count .. "/" .. limit
      elseif count >= limit then
        label = "Limit reached  " .. count .. "/" .. limit
      else
        label = "Multi select  " .. count .. "/" .. limit
      end
    end
  end
  if valid(pc) and valid(pc.Builder) and pc.Builder:IsMoveSession() and blocked_now > 0 then
    label = "Does not fit: " .. blocked_now .. " item(s) in red"
  end
  if notice and os.clock() < notice_until then label = notice end
  if not label then
    if valid(hint) and hint_shown then hint:SetVisibility(2); hint_shown = nil end
    return
  end
  if not valid(hint) then build_hint(pc) end
  if label ~= hint_shown then
    hint_text:SetText(FText(label))
    hint:SetVisibility(3)
    hint_shown = label
  end
end

DCT.every(150, function()
  local ok, err = pcall(update_hint)
  if not ok and not hint_error then
    hint_error = true
    DCT.log("hint error: %s", tostring(err))
  end
end)
-- Temporary UI diagnostic: press F10 while the native hover card is visible.
-- This reports active widget classes and visible text so native hover integration
-- can target the actual game widget instead of guessing from screen coordinates.
local function dump_hover_ui()
  DCT.log("MultiMove UI diagnostic: begin")
  local function visible(o)
    local ok, v = pcall(function() return o:IsVisible() end)
    return not ok or v == true
  end
  local widgets_ok, widgets = pcall(function() return DCT.find_all("UserWidget") end)
  if widgets_ok then
    local n = 0
    for _, w in ipairs(widgets or {}) do
      if valid(w) and visible(w) and n < 150 then
        n = n + 1
        local name, cls, root = "?", "?", "?"
        pcall(function() name = w:GetFullName() end)
        pcall(function() cls = w:GetClass():GetFullName() end)
        pcall(function() root = w.WidgetTree.RootWidget:GetClass():GetFullName() end)
        DCT.log("UI widget: %s | %s | root=%s", name, cls, root)
      end
    end
    DCT.log("UI diagnostic: %d visible UserWidget(s) listed", n)
  else
    DCT.log("UI diagnostic: UserWidget scan failed: %s", tostring(widgets))
  end
  local texts_ok, texts = pcall(function() return DCT.find_all("TextBlock") end)
  if texts_ok then
    local n = 0
    for _, t in ipairs(texts or {}) do
      if valid(t) and visible(t) and n < 250 then
        local ok, text = pcall(function() return t:GetText():ToString() end)
        if ok and text and text ~= "" then
          local name, cls, outer = "?", "?", "?"
          pcall(function() name = t:GetFullName() end)
          pcall(function() cls = t:GetClass():GetFullName() end)
          pcall(function() outer = t:GetOuter():GetFullName() end)
          n = n + 1
          DCT.log("UI text: %s | %s | outer=%s | %s", name, cls, outer, text)
        end
      end
    end
    DCT.log("UI diagnostic: %d visible text widget(s) listed", n)
  else
    DCT.log("UI diagnostic: TextBlock scan failed: %s", tostring(texts))
  end
  DCT.log("MultiMove UI diagnostic: end")
end
DCT.key("F10", dump_hover_ui)

DCT.on("map_loaded", function() hint, hint_shown, tint_material = nil, nil, nil end)
