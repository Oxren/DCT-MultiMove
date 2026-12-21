-- Selling the selected items with one confirmation.
--
-- The game sells one item when the player holds X on it (a request to the server: ServerRequestRemove).
-- Hardware inside a rack counts as the rack, so holding X on a part in a selected rack is caught too.
-- A rack that still holds hardware is sold by the game itself with its contents (ServerSellRackWithContents);
-- that request is caught as well.
-- When that item is part of a selection of two or more, the request is caught here:
--   1. the request is cancelled if the game allows it (its target is replaced by nothing),
--   2. a panel asks "Do you want to sell 4 x Cable shelf?",
--   3. on Confirm every selected item is sold through DCT.remove (ModKit 0.8.7): racks go with
--      their hardware (contents = true), everything else like the player would sell it, and the
--      game's own reason is kept when it refuses one.
-- Cancel (or Esc) sells nothing and keeps the selection.
-- The panel is a DCT.ui.menu, so it looks like the game's own and takes care of the mouse.
-- The result is also shown in the game's notification corner (ModKit 0.8.0).

local M = {}

local REMOVE = "/Script/BaquBuild.BaquBuilderComponent:ServerRequestRemove"
-- the game's own "Sell rack with its contents" (hold X on a full rack, after its confirmation)
local SELL_RACK = "/Script/AITycoon.DCTPlayerController:ServerSellRackWithContents"
local SUBTITLE = "This cannot be undone"

local function ink(color) return { SpecifiedColor = color, ColorUseRule = 0 } end

local function valid(o)
  if o == nil then return false end
  local ok, r = pcall(function() return o:IsValid() end)
  return ok and r == true
end

-- The first text widget in the tree (from `widget` down) that shows `value`, used to recolour a
-- line the menu built itself (the subtitle sits in the header, out of reach of build(m)).
local function find_text(widget, value)
  local queue, i = { widget }, 1
  while queue[i] and i <= 400 do
    local w = queue[i]
    i = i + 1
    local text
    pcall(function() text = w:GetText():ToString() end)
    if text == value then return w end
    local count = 0
    pcall(function() count = w:GetChildrenCount() end)
    for j = 0, count - 1 do
      local child
      pcall(function() child = w:GetChildAt(j) end)
      if child ~= nil then queue[#queue + 1] = child end
    end
  end
end

-- "BP_DCT_CableShelf_C" -> "Cable shelf"
local function humanize(class_name)
  local text = class_name:gsub("^BP_DCT_", ""):gsub("^BP_", ""):gsub("_C$", ""):gsub("_", " ")
  text = text:gsub("(%l)(%u)", "%1 %2"):gsub("(%a)(%d)", "%1 %2"):lower()
  return (text:gsub("^%l", string.upper))
end

-- The name the player knows: the game's own display name when the item shows it, else made from its class
local function display_name(actor)
  local ok, name = pcall(function() return actor.Definition.DisplayName:ToString() end)
  if ok and type(name) == "string" and name ~= "" then return name end
  local okc, cls = pcall(function() return actor:GetClass():GetFName():ToString() end)
  return okc and type(cls) == "string" and humanize(cls) or "item"
end
M.display_name = display_name

-- api: entries() -> the selection (item name -> { actor }), count(), clear(), tell(text), toast(text, kind), valid(object)
function M.start(api)
  local plan                -- what the open panel is about: { actors, groups, order, note }
  local selling = false     -- our own requests are running: let them through
  local menu

  local function headline()
    if #plan.order == 1 then
      return ("Do you want to sell %d x %s?"):format(#plan.actors, plan.order[1])
    end
    return ("Do you want to sell %d items?"):format(#plan.actors)
  end

  -- Sells one item through the game (DCT.remove, ModKit 0.8.7): a rack goes with the hardware in
  -- it (contents = true), the reach limit is lifted and a refusal keeps the game's own reason.
  -- Returns true when the game took it, else false and why.
  local function request_remove(actor)
    local called, ok, why = pcall(DCT.remove, actor, { contents = true })
    if not called then return false, tostring(ok) end
    if ok == true then return true end
    -- a refused remove may still have taken it (the game answers a moment later)
    if not api.valid(actor) then return true end
    return false, why or "the game did not take it"
  end

  -- about 8 ms of work per frame, so that a big group does not freeze the game
  local function sell_all(actors)
    selling = true
    local index, refused = 1, {}
    DCT.every(16, function()
      local started = os.clock()
      local ok, err = pcall(function()
        while actors[index] do
          local actor = actors[index]
          index = index + 1
          if api.valid(actor) then
            local taken, why = request_remove(actor)
            if not taken then
              refused[#refused + 1] = { name = display_name(actor), why = why }
            end
          end
          if os.clock() - started > 0.008 then return end
        end
      end)
      if ok and actors[index] then return false end
      if not ok then DCT.log("sell error: %s", tostring(err)) end
      selling = false
      api.clear()
      -- the game removes the items a moment later: count what is gone
      DCT.after(500, function()
        local left = 0
        for _, actor in ipairs(actors) do
          if api.valid(actor) then left = left + 1 end
        end
        for _, r in ipairs(refused) do
          DCT.log("not sold: %s (%s)", tostring(r.name), tostring(r.why))
        end
        local text = ("Sold %d of %d items"):format(#actors - left, #actors)
        api.tell(text)
        -- the game's own notification corner (ModKit 0.8.0)
        if api.toast then api.toast(text, left == 0 and "success" or "warning") end
        DCT.log("sold %d of %d items", #actors - left, #actors)
      end)
      return true
    end)
  end

  -- The panel is as tall as it needs to be: the menu takes a fixed height, so the text
  -- lines are counted here and the height grows with them (and shrinks for a single item).
  local function line_count()
    local n = 1            -- the headline
    if #plan.order > 1 then n = n + #plan.order end
    if plan.note then n = n + 1 end
    return n
  end
  local function menu_height()
    local style = DCT.ui.style()
    local line = math.floor((style.SmallSize or 15) * 1.6 * (DCT.ui.font_scale or 1) + 0.5)
    local header = math.floor(style.PageTitleSize or 24) + line + 16 -- title + subtitle + gap
    local footer = (style.ControlHeight or 44) + 16                   -- buttons
    local padding = 2 * (style.SpaceXL or 24) + 2 * (style.SpaceL or 16)
    return header + footer + padding + line_count() * line
  end

  -- The panel has Cancel for leaving, so the X button of the menu header is not needed
  -- (close_button = false, ModKit 0.8.0). Where the ModKit is older the X is collapsed here.
  -- The warning line under the title turns yellow.
  local function paint_frame(m)
    local style = DCT.ui.style()
    for _, c in ipairs(m.controls or {}) do
      local label
      pcall(function() label = c.text:GetText():ToString() end)
      if label == "X" then
        pcall(function() if valid(c.box) then c.box:SetVisibility(2) end end) -- collapsed: takes no space
        c.fn = nil                                                             -- and does nothing if clicked
        break
      end
    end
    local subtitle = find_text(m.tree and m.tree.RootWidget, SUBTITLE)
    if subtitle then pcall(function() subtitle:SetColorAndOpacity(ink(style.Warning)) end) end
  end

  menu = DCT.ui.menu({
    title = "Sell items", subtitle = SUBTITLE, width = 560, close_button = false,
    build = function(m)
      if not plan then return end
      pcall(paint_frame, m)
      m:text(headline())
      if #plan.order > 1 then
        for _, name in ipairs(plan.order) do m:text(("    %d x %s"):format(plan.groups[name], name)) end
      end
      if plan.note then m:text(plan.note) end
      m:button("Confirm", "Danger", function()
        local actors = plan.actors
        plan = nil
        menu:close()
        sell_all(actors)
      end)
      m:button("Cancel", "Secondary", function()
        plan = nil
        menu:close()
      end)
    end,
  })

  local function is_rack(actor)
    local ok, yes = pcall(function() return actor:IsA("/Script/AITycoon.DCTServerRack") end)
    return ok and yes == true
  end

  local function ask(lead_gone)
    local actors, groups, order, racks = {}, {}, {}, false
    for _, entry in pairs(api.entries()) do
      if api.valid(entry.actor) then
        actors[#actors + 1] = entry.actor
        if is_rack(entry.actor) then racks = true end
        local name = display_name(entry.actor)
        if not groups[name] then groups[name] = 0; order[#order + 1] = name end
        groups[name] = groups[name] + 1
      end
    end
    table.sort(order)
    if #actors == 0 then plan = nil return end
    local note = lead_gone and "The item you held was already sold by the game." or nil
    if racks then
      local extra = "Racks are sold with the hardware inside them."
      note = note and (note .. " " .. extra) or extra
    end
    plan = { actors = actors, groups = groups, order = order, note = note }
    menu.opts.height = menu_height()
    if not menu:open() then
      plan = nil
      api.tell("Could not open the sell panel, close other menus first")
    end
  end

  -- The item a sell request is about: hardware inside a rack counts as the rack (DCT.placed_owner,
  -- ModKit 0.8.0). Holding X on a part inside a selected rack must take over the whole selection,
  -- not sell that one part.
  local function owner_of(actor)
    if DCT.placed_owner then
      local ok, owner = pcall(DCT.placed_owner, actor)
      if ok and api.valid(owner) then return owner end
    end
    local ok, rack = pcall(function()
      if actor:IsA("/Script/AITycoon.DCTHardwareModule") then return actor:GetRack() end
    end)
    if ok and api.valid(rack) then return rack end
    return actor
  end

  -- a request for a selected item of a selection of two or more: show the panel instead
  -- `pawn`: the request is redirected to it, which the game refuses; where nil works it is used
  local function take_over(target, owner, pawn)
    plan = { actors = {}, order = {}, groups = {} } -- blocks a second panel until this one is asked
    local stopped = false
    if pawn then stopped = pcall(function() target:set(pawn) end) end
    if not stopped then pcall(function() target:set(nil) end) end -- stop the game from selling just this one
    DCT.after(100, function()
      local ok, err = pcall(ask, not api.valid(owner))
      if not ok then
        plan = nil
        DCT.log("sell panel error: %s", tostring(err))
      end
    end)
  end

  DCT.hook(REMOVE, function(_, target)
    if selling or plan then return end
    local actor = target:get()
    if not api.valid(actor) then return end
    local owner = owner_of(actor)
    if not api.entries()[owner:GetFullName()] or api.count() < 2 then return end
    take_over(target, owner)
  end)

  -- the game's own "Sell rack with its contents" (hold X on a rack that has hardware inside)
  local hooked, hook_err = pcall(DCT.hook, SELL_RACK, function(_, target)
    if selling or plan then return end
    local actor = target and target:get() or nil
    if not api.valid(actor) then return end
    local owner = owner_of(actor)
    if not api.entries()[owner:GetFullName()] or api.count() < 2 then return end
    local pawn = nil
    pcall(function() pawn = DCT.player().Pawn end)
    take_over(target, owner, pawn)
  end)
  if not hooked then DCT.warn("rack sell hook not set: %s", tostring(hook_err)) end

  -- Esc or the X button close the panel without a callback: forget the plan then
  DCT.every(200, function()
    if plan and #plan.actors > 0 and not menu:is_open() then plan = nil end
  end)

  DCT.on("map_loaded", function() plan, selling = nil, false end)
end

return M
