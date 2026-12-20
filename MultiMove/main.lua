-- MultiMove: select several items and move them all at once.
--   Q            select / unselect the item you look at (changeable, see keys.lua)
--   Shift + Q    the same for the first item behind a wall
--   G            move one selected item as usual, the other selected items follow
--   Right click  clear the selection
--   Hold X       on a selected item: one confirmation to sell the whole selection (sell.lua)
--
-- Parts: aiming, highlight, selection, fit check, red items, live preview,
--        stopping a placement, group move, hint, guide page, reset.
-- Other files: codex_page.lua is the MultiMove page in the Company menu, sell.lua sells a selection.

local selected, count = {}, 0   -- selected: actor name -> entry { actor, saved, x, y, z, yaw, box }
local moving = false            -- the group is being placed right now
local blocked_now = 0           -- selected items that do not fit at the spot you aim at
local notice, notice_until      -- a short message for the hint

local NOT_HERE = "Oops... you can't place this here"

-- DCT.valid (ModKit 0.8.0) also sees objects the engine has already destroyed; UE4SS' own
-- IsValid accepts them for up to a minute
local function valid(o)
  if o == nil then return false end
  if DCT.valid then
    local ok, r = pcall(DCT.valid, o)
    if ok and r ~= nil then return r == true end
  end
  local ok, r = pcall(function() return o:IsValid() end)
  return ok and r == true
end

-- A short message in the game's notification corner (ModKit 0.8.0)
local function toast(text, kind)
  if DCT.toast then pcall(DCT.toast, text, kind or "info") end
end

-- items of an array may arrive wrapped; plain objects are returned as they are
local function unwrap(v)
  local ok, inner = pcall(function() return v:get() end)
  return (ok and inner) or v
end

local function components(actor, class)
  local list, all = {}, actor:K2_GetComponentsByClass(DCT.object(class))
  for i = 1, #all do
    local c = unwrap(all[i])
    if valid(c) then list[#list + 1] = c end
  end
  return list
end

-- Aiming ---------------------------------------------------------------------

local managers = {}

local function is_placed_item(actor)
  if not valid(managers[1]) then managers = DCT.find_all("BaquBuildManager") end
  for _, manager in ipairs(managers) do
    if valid(manager) and manager:IsRegistered(actor) then return true end
  end
  return false
end

-- The placed item a thing belongs to: the thing itself, or the first of its parents
-- (the actor it is attached to or owned by) that the game registered as placed
local function placed_owner(actor)
  if DCT.placed_owner then
    local ok, owner = pcall(DCT.placed_owner, actor)
    if ok and (owner == nil or valid(owner)) then return owner end
  end
  local current = actor
  for _ = 1, 4 do
    if not valid(current) then return nil end
    if is_placed_item(current) then return current end
    local parent = current:GetAttachParentActor()
    if not valid(parent) then parent = current:GetOwner() end
    current = parent
  end
  return nil
end

local function hit_actor(hit)
  local actor = hit.HitObjectHandle.ReferenceObject:Get()
  if valid(actor) and actor:IsA("/Script/Engine.ActorComponent") then actor = actor:GetOwner() end
  return valid(actor) and actor or nil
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
  return hit_actor(hit)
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
  if not through then
    local settings = DCT.settings("DCTBuildActionSettings")
    local reach = settings and settings.LookReach or 500
    -- DCT.aim (ModKit 0.8.0) does the same trace with the reach of the game itself
    if DCT.aim then
      local ok, _, info = pcall(DCT.aim, {})
      if ok and info then
        if valid(info.placed) then return info.placed end
        -- the game's interaction channel: thin things the visibility trace misses
        local hit = rack_of(trace(2, reach, { pc.Pawn }))
        return placed_owner(hit)
      end
    end
    -- channel 0 = visibility (walls, structures), 2 = the game's interaction channel
    local seen = rack_of(trace(0, reach, { pc.Pawn }))
    local owner = seen and placed_owner(seen)
    if owner then return owner end
    return rack_of(trace(2, reach, { pc.Pawn }))
  end
  if DCT.aim then
    local ok, actor = pcall(DCT.aim, { through = true })
    if ok then return valid(actor) and actor or nil end
  end
  local ignore = { pc.Pawn }
  for i = 1, 12 do
    local hit = trace(0, 3000, ignore)
    if not hit then return nil end
    local owner = i > 1 and placed_owner(rack_of(hit))
    if owner then return owner end
    ignore[#ignore + 1] = hit
  end
  return nil
end

-- Highlight ------------------------------------------------------------------
-- Selected items get an outline and the game's green ghost material. The materials
-- they had are kept in `saved`, so unhighlight can put everything back.

local tint_material, tint_tried = nil, -10

local function tint()
  if valid(tint_material) then return tint_material end
  -- going through every material is slow: if it is not there, look again later
  if os.clock() - tint_tried < 5 then return nil end
  tint_tried = os.clock()
  for _, m in ipairs(DCT.find_all("Material")) do
    if m:GetFullName():find("M_BaquBuild_Ghost", 1, true) then
      tint_material = m
      return m
    end
  end
  return nil
end

local function highlight(actor, saved)
  local material = tint()
  local guide = DCT.settings("DCTGuideSettings")
  local stencil = guide and guide.TutorialOutlineStencil or 1
  for _, c in ipairs(components(actor, "/Script/Engine.PrimitiveComponent")) do
    local part = { c = c, depth = c.bRenderCustomDepth, stencil = c.CustomDepthStencilValue }
    saved[#saved + 1] = part
    c:SetCustomDepthStencilValue(stencil)
    c:SetRenderCustomDepth(true)
    if material and c:IsA("/Script/Engine.StaticMeshComponent") then
      part.materials = {}
      for m = 0, c:GetNumMaterials() - 1 do
        part.materials[m] = c:GetMaterial(m)
        c:SetMaterial(m, material)
      end
    end
  end
end

local function unhighlight(saved)
  for _, part in ipairs(saved) do
    if valid(part.c) then
      for m, material in pairs(part.materials or {}) do
        pcall(function() part.c:SetMaterial(m, valid(material) and material or nil) end)
      end
      part.c:SetRenderCustomDepth(part.depth)
      part.c:SetCustomDepthStencilValue(part.stencil)
    end
  end
end

-- Selection ------------------------------------------------------------------

local function clear()
  if count == 0 then return end
  for _, entry in pairs(selected) do unhighlight(entry.saved) end
  selected, count = {}, 0
  DCT.log("selection cleared")
end

local function tell(text)
  notice, notice_until = text, os.clock() + 4
end

local function actor_bounds(actor)
  for _, fourth_argument in ipairs({ true, false }) do -- the signature differs between engine builds
    local o, e = {}, {}
    local ok = pcall(function()
      if fourth_argument then actor:GetActorBounds(true, o, e, false) else actor:GetActorBounds(true, o, e) end
    end)
    if ok and o.X and e.X then return o, e end
  end
end

-- where the item is and the box it fills, relative to its own position
local function remember(entry)
  local l = entry.actor:K2_GetActorLocation()
  entry.x, entry.y, entry.z = l.X, l.Y, l.Z
  entry.yaw = entry.actor:K2_GetActorRotation().Yaw
  local o, e = actor_bounds(entry.actor)
  if o then
    entry.box = { dx = o.X - l.X, dy = o.Y - l.Y, dz = o.Z - l.Z, hx = e.X, hy = e.Y, hz = e.Z }
  end
end

-- 5 items at company level 1, one more for every level after that
local function select_limit()
  local level
  if DCT.level then -- ModKit 0.8.0
    local ok, l = pcall(DCT.level)
    if ok then level = tonumber(l) end
  end
  if not level then
    local ok, l = pcall(function() return DCT.game_state():GetProgression():GetLevel() end)
    level = ok and tonumber(l) or 1
  end
  return 5 + math.max(math.floor(level) - 1, 0)
end

local function toggle(aimed)
  if not valid(aimed) then DCT.log("nothing in reach") return end
  local actor = placed_owner(aimed)
  if not actor then
    tell("Can't select this: " .. aimed:GetClass():GetFName():ToString())
    DCT.log("not a placed item: %s", aimed:GetFullName())
    return
  end
  local id = actor:GetFullName()
  local entry = selected[id]
  if entry then
    unhighlight(entry.saved)
    selected[id], count = nil, count - 1
  elseif count >= select_limit() then
    local limit = select_limit()
    DCT.log("selection limit reached (%d)", limit)
    toast(("Selection limit reached (%d items)"):format(limit), "warning")
    return
  else
    entry = { actor = actor, saved = {} }
    remember(entry)
    selected[id], count = entry, count + 1
    local ok, err = pcall(highlight, actor, entry.saved)
    if not ok then DCT.log("highlight error: %s", tostring(err)) end
  end
  DCT.log("%d item(s) selected", count)
end

local function pick(through)
  if moving then return end
  local pc = DCT.player()
  if valid(pc) and valid(pc.Builder) and pc.Builder:IsMoveSession() then return end
  toggle(aimed_actor(through))
end

-- The select key (Q unless the player chose another one) lives in keys.lua
local keys = { label = function() return "Q" end, on_change = function() end,
  is_capturing = function() return false end, current = function() return "Q" end,
  is_candidate = function() return false end, capture = function() end,
  cancel_capture = function() end, reset = function() end, set_key = function() return false end }
do
  local ok, loaded = pcall(require, "keys")
  if ok and loaded then keys = loaded
  else DCT.warn("keys.lua not loaded: %s", tostring(loaded)) end
end

if keys.start then
  keys.start({ on_select = pick })
else
  -- keys.lua did not start: Q still selects
  local shift_at = -1
  DCT.key("Q", { "SHIFT" }, function()
    shift_at = os.clock()
    pick(true)
  end)
  DCT.key("Q", function()
    DCT.after(40, function()
      if os.clock() - shift_at > 0.2 then pick(false) end
    end)
  end)
end

DCT.key("RIGHT_MOUSE_BUTTON", clear)

-- Does everything fit? -------------------------------------------------------
-- The game only checks the item you hold. Every other item is checked here:
-- nothing may end up inside a wall or inside another item.

local SHRINK = 8 -- cm: touching a wall or a neighbour is fine, overlapping is not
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

-- What the checks ignore (the group itself) and the hardware that must be moved by hand.
-- Searching for hardware is slow, so this is made once per move, not on every check.
local function group_context()
  local all, loose = modules_by_rack()
  local ignore = { DCT.player().Pawn }
  for id, e in pairs(selected) do
    ignore[#ignore + 1] = e.actor
    for _, part in ipairs(all[id] or {}) do ignore[#ignore + 1] = part end
  end
  return { ignore = ignore, loose = loose }
end

-- where item `e` ends up when the lead goes from `lead` to `new`: x, y, z, yaw (degrees)
local function follower_pose(e, lead, new)
  local turn = new.yaw - lead.yaw
  local c, s = math.cos(math.rad(turn)), math.sin(math.rad(turn))
  local dx, dy = e.x - lead.x, e.y - lead.y
  return new.x + dx * c - dy * s, new.y + dx * s + dy * c, e.z + new.z - lead.z, e.yaw + turn
end

-- what is in the way of this item at its new place, or nil
local function blocker(e, lead, new, ignore)
  if not e.box then return nil end
  local x, y, z, yaw = follower_pose(e, lead, new)
  local c, s = math.cos(math.rad(yaw - e.yaw)), math.sin(math.rad(yaw - e.yaw))
  local b = e.box
  local center = { X = x + b.dx * c - b.dy * s, Y = y + b.dx * s + b.dy * c, Z = z + b.dz }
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
    local actor = hit_actor(hit)
    if not actor then return nil end
    if not ignorable(actor) then return actor:GetFullName() end
    skip[#skip + 1] = actor -- cables and the like do not count, look past them
  end
  return nil
end

-- the items that do not fit, for a lead moved from `lead` to `new`:
-- a list of "item <- what is in the way" and the set of the item names
local function blockers(lead_id, lead, new, context)
  local list, set = {}, {}
  for id, e in pairs(selected) do
    if id ~= lead_id and valid(e.actor) then
      local hit = blocker(e, lead, new, context.ignore)
      if hit then list[#list + 1] = id .. " <- " .. hit; set[id] = true end
    end
  end
  return list, set
end

-- Red items ------------------------------------------------------------------
-- Items that do not fit turn red: a copy of the game's ghost material with its colour
-- switched to red. The colour settings are read from the game's own placeholder;
-- if that fails, common names are tried.

local RED = { R = 1, G = 0.08, B = 0.08, A = 1 }
local FALLBACK_COLOURS = { "Color", "BaseColor", "Tint", "TintColor", "GhostColor", "Colour", "Emissive",
  "EmissiveColor", "Fresnel Color", "FresnelColor" }
local red_mid, red_error

local function parameter_names(material, field)
  local names = {}
  pcall(function()
    local list = material[field]
    for i = 1, #list do names[#names + 1] = list[i].ParameterInfo.Name:ToString() end
  end)
  return names
end

-- colour and number settings of the placeholder the game shows while you move something
local function ghost_parameters()
  local vectors, scalars = {}, {}
  pcall(function()
    for _, preview in ipairs(DCT.find_all("BaquBuildPreviewActor")) do
      for _, c in ipairs(components(preview, "/Script/Engine.StaticMeshComponent")) do
        if not c:GetFullName():find("SnapMarkers", 1, true) then
          local live = c:GetMaterial(0)
          for _, n in ipairs(parameter_names(live, "VectorParameterValues")) do vectors[n] = true end
          for _, n in ipairs(parameter_names(live, "ScalarParameterValues")) do scalars[n] = true end
        end
      end
    end
  end)
  return vectors, scalars
end

local function has_any(text, words)
  for _, word in ipairs(words) do
    if text:find(word, 1, true) then return true end
  end
  return false
end

local function create_red_copy(base)
  local lib = DCT.object("/Script/Engine.Default__KismetMaterialLibrary")
  local ok, mid = pcall(function()
    return lib:CreateDynamicMaterialInstance(DCT.player(), base, FName("MultiMove_Red"), 0)
  end)
  if ok and valid(mid) then return mid end
  return lib:CreateDynamicMaterialInstance(DCT.player(), base, FName("MultiMove_Red"))
end

local function red_material()
  if valid(red_mid) then return red_mid end
  if red_error then return nil end
  local base = tint()
  if not base then return nil end
  local ok, mid = pcall(create_red_copy, base)
  if not ok or not valid(mid) then
    red_error = true
    DCT.log("red material unavailable: %s", tostring(mid))
    return nil
  end
  local vectors, scalars = ghost_parameters()
  if next(vectors) == nil then
    for _, n in ipairs(FALLBACK_COLOURS) do vectors[n] = true end
  end
  local names = {}
  for n in pairs(vectors) do
    names[#names + 1] = n
    pcall(function() mid:SetVectorParameterValue(FName(n), RED) end)
  end
  for n in pairs(scalars) do
    local lower, value = n:lower(), nil
    if has_any(lower, { "invalid", "block", "error", "deny" }) then value = 1
    elseif has_any(lower, { "valid", "allow" }) then value = 0 end
    if value then pcall(function() mid:SetScalarParameterValue(FName(n), value) end) end
    names[#names + 1] = n .. "(scalar)"
  end
  DCT.log("red material ready, parameters: %s", table.concat(names, ", "))
  red_mid = mid
  return mid
end

-- the materials of the selected item's parts, all set to `material`
local function paint(e, material)
  for _, part in ipairs(e.saved or {}) do
    if part.materials and valid(part.c) then
      for m in pairs(part.materials) do pcall(function() part.c:SetMaterial(m, material) end) end
    end
  end
end

-- `set`: names of the items that do not fit; everything else gets the normal tint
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

-- Live preview ---------------------------------------------------------------
-- While a selected item is in your hand, the other selected items (still tinted) move
-- along with it. They go back to their places when the move is confirmed or cancelled;
-- the real move is then done by the game, see "Group move".

local moved = {}      -- actor name -> where it really is { actor, loc, rot, collision }
local holding         -- the selected item in your hand (its highlight is off: the game shows its own)
local hold_context    -- group_context() of the current hold
local last_pose       -- last aim, to move things only when it changed
local check_due, checked_at = false, 0

local function restore_preview()
  for _, m in pairs(moved) do
    if valid(m.actor) then
      -- separate calls: the item may be half torn down after a refused move
      pcall(function() m.actor:K2_SetActorLocationAndRotation(m.loc, m.rot, false, {}, true) end)
      pcall(function() m.actor:SetActorEnableCollision(m.collision) end)
    end
  end
  moved = {}
end

local function relight_holding()
  local e = holding
  holding = nil
  if e and not moving and selected[e.id] == e then pcall(highlight, e.actor, e.saved) end
end

local function start_moving(actor)
  local l, r = actor:K2_GetActorLocation(), actor:K2_GetActorRotation()
  moved[actor:GetFullName()] = { actor = actor,
    loc = { X = l.X, Y = l.Y, Z = l.Z },
    rot = { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll },
    collision = actor:GetActorEnableCollision() }
  local root = actor:K2_GetRootComponent()
  if valid(root) then root:SetMobility(2) end
  -- so the previewed items never block the aim or the placement
  actor:SetActorEnableCollision(false)
end

-- the selected item in your hand: its entry, its name and the builder; nil if there is none
local function held_item()
  if moving or count < 2 then return nil end
  local pc = DCT.player()
  if not (valid(pc) and valid(pc.Builder) and pc.Builder:IsMoveSession()) then return nil end
  local held = pc.Builder:GetHeldActor()
  if not valid(held) then return nil end
  local id = held:GetFullName()
  return selected[id], id, pc.Builder
end

local function begin_hold(lead, id)
  restore_preview()
  relight_holding()
  pcall(unhighlight, lead.saved)
  lead.saved, lead.id, holding = {}, id, lead
  hold_context = group_context()
  last_pose = nil
  for other, e in pairs(selected) do
    if other ~= id and valid(e.actor) then
      start_moving(e.actor)
      for _, part in ipairs(hold_context.loose[other] or {}) do start_moving(part) end
    end
  end
end

local function end_hold()
  blocked_now = 0
  pcall(unpaint_all)
  restore_preview()
  relight_holding()
end

local function update_preview()
  local lead, id, builder = held_item()
  if not lead then
    if holding or next(moved) or blocked_now > 0 then end_hold() end
    return
  end
  if holding ~= lead then begin_hold(lead, id) end

  local t = builder:GetPlacementState().Request.Transform
  local q, n = t.Rotation, t.Translation
  local yaw = math.deg(2 * math.atan(q.Z, q.W))
  local pose = string.format("%.1f %.1f %.1f %.3f %.3f", n.X, n.Y, n.Z, q.Z, q.W)
  if pose ~= last_pose then
    last_pose, check_due = pose, true
    local aim = { x = n.X, y = n.Y, z = n.Z, yaw = yaw }
    for _, m in pairs(moved) do
      if valid(m.actor) then
        local x, y, z, turned = follower_pose({ x = m.loc.X, y = m.loc.Y, z = m.loc.Z, yaw = m.rot.Yaw }, lead, aim)
        m.actor:K2_SetActorLocationAndRotation({ X = x, Y = y, Z = z },
          { Pitch = m.rot.Pitch, Yaw = turned, Roll = m.rot.Roll }, false, {}, true)
      end
    end
  end

  -- do the items fit? (a few times a second at most, and only after the aim changed)
  local now = os.clock()
  if check_due and now - checked_at > 0.12 then
    check_due, checked_at = false, now
    local list, set = blockers(id, lead, { x = n.X, y = n.Y, z = n.Z, yaw = yaw }, hold_context)
    blocked_now = #list
    local ok, err = pcall(paint_blocked, set)
    if not ok and not red_error then red_error = true DCT.log("red paint error: %s", tostring(err)) end
  end
end

local preview_error
DCT.every(30, function()
  local ok, err = pcall(update_preview)
  if not ok and not preview_error then
    preview_error = true
    DCT.log("preview error: %s", tostring(err))
  end
end)

-- Stopping a placement -------------------------------------------------------
-- The game decides in its placement state (Check.bAllowed) whether G may place. While
-- part of the group does not fit, that flag is forced to false (many times a second):
-- G then does nothing and you stay in move mode. The game's own placeholder turns red too.

local state_prop, state_failed

-- the property of the builder that holds the placement state (it has "Request" and "Check")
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

local function refuse_placement()
  local pc = DCT.player()
  if not valid(pc) or not valid(pc.Builder) or not pc.Builder:IsMoveSession() then return end
  local builder = pc.Builder
  if not state_prop then
    state_prop = find_state_prop(builder)
    if not state_prop then
      state_failed = true
      DCT.log("placement state not found: the held group is put back instead")
      return
    end
    DCT.log("placement state property: %s", state_prop)
  end
  local check = builder[state_prop].Check
  check.bAllowed = false
  check.Reason = FText(NOT_HERE)
end

-- ModKit 0.8.0: the game itself asks the mods before it places anything, and shows the
-- reason under the preview. The timer below stays as a fallback for older ModKit versions.
if DCT.on_can_place then
  DCT.on_can_place(function()
    if blocked_now > 0 then return NOT_HERE end
  end)
end

DCT.every(8, function()
  if blocked_now > 0 and not state_failed then pcall(refuse_placement) end
end)

-- pressing G on a group that does not fit
DCT.key("G", function()
  if blocked_now > 0 then tell(NOT_HERE) end
end)

-- Group move -----------------------------------------------------------------
-- The game moves the item you hold. Then the others are moved here, a few per frame so
-- that big groups do not freeze the game.

local function at(actor, x, y)
  local l = actor:K2_GetActorLocation()
  return math.abs(l.X - x) < 1 and math.abs(l.Y - y) < 1
end

-- close enough to the spot the group asked for: the game's own grid may shift an item by up to
-- half a cell (50 cm in the game)
local function near(actor, x, y)
  local ok, l = pcall(function() return actor:K2_GetActorLocation() end)
  if not ok or not l then return false end
  local dx, dy = l.X - x, l.Y - y
  return dx * dx + dy * dy <= 60 * 60
end

-- The plain request of the game. Used for the item in your hand (a held item is no longer
-- registered as placed, so DCT.move would not take it) and when the mode is neither grid nor free.
local function raw_move(actor, x, y, z, yaw, mode)
  local half = math.rad(yaw) / 2
  DCT.player().Builder:ServerRequestMove(actor, {
    Rotation = { X = 0, Y = 0, Z = math.sin(half), W = math.cos(half) },
    Translation = { X = x, Y = y, Z = z },
    Scale3D = { X = 1, Y = 1, Z = 1 } }, mode, nil)
end

-- Moves one follower through the game. DCT.move (ModKit 0.8.7) asks the game's own grid for the
-- place, reaches beyond the normal build distance and says why the game refused.
-- The held item was moved in grid mode (1) or free (0); anything else goes as the plain request.
-- Returns true when the item stands at its new place, else false and the reason.
local function request_move(actor, x, y, z, yaw, mode)
  local why
  local m = tonumber(mode)
  if m == 0 or m == 1 then
    local called, ok, reason = pcall(DCT.move, actor, { x = x, y = y, z = z, yaw = yaw },
      { grid = m == 1 })
    if not called then return false, tostring(ok) end
    if ok ~= true then why = reason end
  else
    raw_move(actor, x, y, z, yaw, mode)
  end
  -- the game's grid may shift an item a little, or move it even though it said no
  if valid(actor) and near(actor, x, y) then return true end
  return false, why or "the game did not take it"
end

-- every follower with the place it moves to, the ones in front first so they are out of the way
local function follower_jobs(lead_id, old, new)
  local jobs = {}
  for id, e in pairs(selected) do
    if id ~= lead_id and valid(e.actor) then
      local x, y, z, yaw = follower_pose(e, old, new)
      jobs[#jobs + 1] = { id = id, e = e, x = x, y = y, z = z, yaw = yaw }
    end
  end
  local mx, my = new.x - old.x, new.y - old.y
  table.sort(jobs, function(a, b) return a.e.x * mx + a.e.y * my > b.e.x * mx + b.e.y * my end)
  return jobs
end

local function group_done(done, failed)
  DCT.log("group move done: %d followed, %d blocked", done, #failed)
  for _, job in ipairs(failed) do
    DCT.log("not moved: %s (%s)", tostring(job.id), tostring(job.why or "the game did not take it"))
  end
  moving = false
  clear()
end

-- about 8 ms of work per frame; items that are blocked are tried again as long as something still moves
local function place_followers(jobs, mode)
  local index, failed, done, progress = 1, {}, 0, false
  DCT.every(16, function()
    local started = os.clock()
    local ok, err = pcall(function()
      while jobs[index] do
        local job = jobs[index]
        index = index + 1
        if valid(job.e.actor) then
          local moved, why = request_move(job.e.actor, job.x, job.y, job.z, job.yaw, mode)
          if moved then
            remember(job.e)
            done, progress = done + 1, true
          else
            job.why = why
            failed[#failed + 1] = job
          end
        end
        if os.clock() - started > 0.008 then return end
      end
    end)
    if ok and jobs[index] then return false end
    if ok and progress and #failed > 0 then
      jobs, index, failed, progress = failed, 1, {}, false
      return false
    end
    if not ok then DCT.log("group move error: %s", tostring(err)) end
    group_done(done, failed)
    return true
  end)
end

-- the held item is placed: put the others there too, all or nothing
local function settle(actor, id, lead, old, new, mode)
  if not valid(actor) or not at(actor, new.x, new.y) then
    DCT.log("the game rejected the move; the group stays where it is")
    moving = false
    -- the move session is over: put the previewed items back at once (a tick later
    -- they could be half torn down already) and drop the stale hold
    restore_preview()
    hold_context, last_pose, check_due, holding = nil, nil, false, nil
    pcall(unpaint_all)
    return
  end
  remember(lead)
  local list = blockers(id, old, new, group_context())
  if #list == 0 then return place_followers(follower_jobs(id, old, new), mode) end

  for _, line in ipairs(list) do DCT.log("blocked: %s", line) end
  -- (normally G is already refused, see "Stopping a placement"; this is the way back if it was not)
  -- the held item goes back, then it is in your hand again, with the red items still showing
  raw_move(actor, old.x, old.y, old.z, old.yaw, mode)
  remember(lead)
  tell(NOT_HERE)
  moving = false
  relight_holding()
  DCT.after(150, function()
    pcall(function() DCT.player().Builder:PickUp(actor) end)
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
    local move_mode = mode:get()
    moving = true
    restore_preview()
    DCT.after(30, function()
      local ok, err = pcall(settle, actor, id, lead, old, new, move_mode)
      if not ok then
        DCT.log("group move error: %s", tostring(err))
        moving = false
      end
    end)
  end)

-- Hint beside the crosshair --------------------------------------------------

local hint, hint_text, hint_shown, hint_cap, hint_cap_shown
local hint_names = 0

local function new_widget(class, outer)
  hint_names = hint_names + 1
  return StaticConstructObject(StaticFindObject("/Script/UMG." .. class), outer,
    FName("MultiMove_" .. class .. hint_names))
end

local function build_hint(pc)
  local widget = new_widget("UserWidget", pc)
  local tree = new_widget("WidgetTree", widget)
  widget.WidgetTree = tree
  local canvas = new_widget("CanvasPanel", tree)
  tree.RootWidget = canvas
  local white = { R = 0.888, G = 0.922, B = 1, A = 1 }
  local line = { R = 0.4, G = 0.5, B = 0.7, A = 1 }
  local dark = { R = 0.002, G = 0.006, B = 0.014, A = 0.94 }
  local panel = DCT.ui.box(tree, dark, line, 8, 1, { Left = 12, Top = 7, Right = 12, Bottom = 7 })
  local row = new_widget("HorizontalBox", tree)
  panel:SetContent(row)
  local cap = DCT.ui.box(tree, dark, line, 5, 1.5, { Left = 8, Top = 2, Right = 8, Bottom = 2 })
  hint_cap = DCT.ui.text(tree, keys.label(), 15, white, "SemiBold")
  cap:SetContent(hint_cap)
  row:AddChildToHorizontalBox(cap):SetVerticalAlignment(2)
  hint_text = DCT.ui.text(tree, "Multi select", 15, white, "Regular")
  local slot = row:AddChildToHorizontalBox(hint_text)
  slot:SetPadding({ Left = 10, Top = 0, Right = 0, Bottom = 0 })
  slot:SetVerticalAlignment(2)
  -- just below and to the right of the crosshair, where no panel of the game sits
  local place = canvas:AddChildToCanvas(panel)
  place:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
  place:SetAlignment({ X = 0, Y = 0 })
  place:SetAutoSize(true)
  place:SetPosition({ X = 36, Y = 28 })
  widget:SetVisibility(3)
  widget:AddToViewport(50)
  hint, hint_shown = widget, nil
end

-- what the hint says right now, or nil for nothing
local function hint_label(pc)
  if notice and os.clock() < notice_until then return notice end
  if pc.Builder:IsMoveSession() then
    if blocked_now > 0 then return "Does not fit: " .. blocked_now .. " item(s) in red" end
    return nil
  end
  if pc.bShowMouseCursor then return nil end
  local actor = placed_owner(aimed_actor())
  if not actor then return nil end
  local limit = select_limit()
  if selected[actor:GetFullName()] then return "Unselect  " .. count .. "/" .. limit end
  if count >= limit then return "Limit reached  " .. count .. "/" .. limit end
  return "Multi select  " .. count .. "/" .. limit
end

local function update_hint()
  local pc = DCT.player()
  local label = valid(pc) and valid(pc.Builder) and hint_label(pc) or nil
  if not label then
    if valid(hint) and hint_shown then hint:SetVisibility(2) hint_shown = nil end
    return
  end
  if not valid(hint) then build_hint(pc) end
  if valid(hint_cap) and hint_cap_shown ~= keys.label() then
    hint_cap_shown = keys.label()
    hint_cap:SetText(FText(hint_cap_shown))
  end
  if label ~= hint_shown then
    hint_text:SetText(FText(label))
    hint:SetVisibility(3)
    hint_shown = label
  end
end

local hint_error
DCT.every(150, function()
  local ok, err = pcall(update_hint)
  if not ok and not hint_error then
    hint_error = true
    DCT.log("hint error: %s", tostring(err))
  end
end)

-- Guide page in the Company menu --------------------------------------------

-- Parts with their own file: a failure in one of them is logged and the rest keeps working
local function start_part(name, api)
  local ok, err = pcall(function() require(name).start(api) end)
  if not ok then DCT.warn("%s not started: %s", name, tostring(err)) end
end

start_part("codex_page", { limit = select_limit, keys = keys })

start_part("sell", { entries = function() return selected end, count = function() return count end,
  clear = clear, tell = tell, valid = valid, toast = toast })

-- A new world destroys every widget and actor: forget them all ----------------

DCT.on("map_loaded", function()
  selected, count, moving, blocked_now, notice = {}, 0, false, 0, nil
  moved, holding, hold_context, last_pose, check_due = {}, nil, nil, nil, false
  hint, hint_shown, hint_cap, hint_cap_shown = nil, nil, nil, nil
  tint_material, tint_tried, red_mid, red_error, managers = nil, -10, nil, nil, {}
end)

DCT.log("ready: %s select, Shift + %s behind walls, G moves the group, right click clears",
  keys.label(), keys.label())
