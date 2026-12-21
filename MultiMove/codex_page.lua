-- A "MultiMove" page in the Company menu, right below the Codex, that teaches the mode.
-- It is built from the game's own widgets in the look of the game (DCT.ui).
-- The page is looks only: a failure is logged once, and the rest of the mod keeps working.
--
--   require("codex_page").start({ limit = function() return 16 end })
--
-- How it fits into the game's menu (see docs/ui.md section 7 of DCT ModKit):
--   the Company menu has a list on the left (Rail.ItemBox) and a switcher with the pages (Pages).
--   We add one entry to the list and one page to the switcher, and put everything back when the
--   player leaves our page, closes the menu or loads a save.

local M = {}

local COLLAPSED = 1                    -- ESlateVisibility: takes no space and shows nothing
local FILL = { SizeRule = 1, Value = 1 }  -- a slot that takes the free space

-- Colours of the game's rail on the left (measured in the game)
local RAIL = { R = 0.002, G = 0.006, B = 0.018, A = 1 }
local RAIL_ACTIVE = { R = 0.004, G = 0.033, B = 0.105, A = 1 }
local CLEAR = { R = 0, G = 0, B = 0, A = 0 }
local HEADING_SIZE = 22 -- the game's heading size; DCT.ui.style() does not list it

local TEXTS = {
  entry = "MultiMove",
  title = "MultiMove",
  subtitle = "Select several items and move them all at once",
  -- { key = true } rows carry the select key (Q unless the player chose another one)
  steps = {
    { key = "{K}", text = "Look at a rack, a shelf or a wall shelf and press {K} to select it. It turns green. Press {K} on it again to unselect it.", select = true },
    { key = "Shift + {K}", text = "Looking at a wall? Shift + {K} selects the first item behind it.", select = true },
    { key = "G", text = "Press G on one of the selected items to pick it up. All the other selected items come with it." },
    { key = "R  T", text = "Aim and rotate as usual. The whole group moves and turns together." },
    { key = "G", text = "Put it down. The group lands together and the selection clears." },
    { key = "Hold X", text = "On a selected item: one panel asks if you want to sell the whole selection. Confirm sells everything, Cancel keeps everything. A rack is sold together with the hardware inside it." },
    { key = "Red", text = "Items in red do not fit. G does nothing until everything fits, so nothing is ever lost." },
    { key = "Right click", text = "Clears the selection." },
  },
}

-- The texts with the select key filled in ("{K}" is the key's name, e.g. Q)
local function filled(step, label)
  return (step.key:gsub("{K}", label)), (step.text:gsub("{K}", label))
end

-- Helpers ---------------------------------------------------------------------------------------

local function try(fn, ...)
  local ok, value = pcall(fn, ...)
  if ok then return value end
end

local function valid(w)
  return w ~= nil and try(function() return w:IsValid() end) == true
end

local function same(a, b)
  return valid(a) and valid(b) and (a == b or a:GetAddress() == b:GetAddress())
end

local function pad(l, t, r, b) return { Left = l, Top = t, Right = r, Bottom = b } end
local function ink(color) return { SpecifiedColor = color, ColorUseRule = 0 } end

local function copy_color(c)
  return { R = c.R, G = c.G, B = c.B, A = c.A }
end

local function new(class, tree)
  local widget = StaticConstructObject(StaticFindObject("/Script/UMG." .. class), tree)
  assert(valid(widget), "cannot create " .. class)
  return widget
end

-- Menu and frame --------------------------------------------------------------------------------

-- The Company menu while the player has it open, else nil
local function company_menu()
  local pc = DCT.player()
  if not valid(pc) then return nil end
  local hud = try(function() return pc.MyHUD end)
  if not valid(hud) then hud = try(function() return pc:GetHUD() end) end
  if not valid(hud) then return nil end
  local menu = hud.CompanyMenuWidget
  if not valid(menu) then return nil end
  local open = try(function() return hud:IsCompanyMenuOpen() end)
  if open == true or (open == nil and menu:IsVisible()) then return menu end
end

-- The widget with the list on the left and the page switcher: a short breadth-first search
local function find_frame(menu)
  local queue, seen, i = { menu }, {}, 1
  while queue[i] and i <= 180 do
    local w = queue[i]
    i = i + 1
    if valid(w) and not seen[w:GetAddress()] then
      seen[w:GetAddress()] = true
      if try(function() return valid(w.Rail) and valid(w.Rail.ItemBox) and valid(w.Pages) end) then
        return w
      end
      local root = try(function() return w.WidgetTree.RootWidget end)
      if valid(root) then queue[#queue + 1] = root end
      for j = 0, (try(function() return w:GetChildrenCount() end) or 0) - 1 do
        queue[#queue + 1] = w:GetChildAt(j)
      end
    end
  end
end

-- The entries of the game's own list (they have a Button), to copy their look and to deselect them
local function stock_items(rail)
  local items = {}
  try(function()
    rail.Items:ForEach(function(_, entry)
      local item = entry:get()
      if valid(item) and valid(item.Button) then items[#items + 1] = item end
    end)
  end)
  if #items == 0 then
    local box = rail.ItemBox
    for i = 0, box:GetChildrenCount() - 1 do
      local item = box:GetChildAt(i)
      if valid(item) and try(function() return valid(item.Button) end) then items[#items + 1] = item end
    end
  end
  return items
end

-- The page ----------------------------------------------------------------------------------------

local function refresh_keys(parts, edit, keys)
  local label = keys.label()
  local function show(widget, value)
    if valid(widget) then widget:SetText(FText(value)) end
  end
  for _, part in ipairs(parts or {}) do
    local key_text, body_text = filled(part.step, label)
    show(part.cap, key_text)
    show(part.body, body_text)
  end
  if edit then
    local waiting = keys.is_capturing()
    show(edit.key_cap, waiting and "..." or label)
    show(edit.button_label, waiting and "Waiting for a key" or "Change key")
    show(edit.state, waiting and "Press the key you want for selecting. Esc cancels."
      or ("Select key now: " .. label))
  end
end

local function build_page(tree, style, limit, label)
  local card = style.panels[1] or { fill = RAIL_ACTIVE, outline = style.InputOutline, width = 1 }
  local function text(value, size, color, face) return DCT.ui.text(tree, value, size, color, face) end

  local function add(box, child, padding)
    local slot = box:AddChildToVerticalBox(child)
    if padding then slot:SetPadding(padding) end
    return slot
  end

  local function boxed(content)
    local b = DCT.ui.box(tree, card.fill, card.outline, style.CornerRadius, card.width or 1, pad(20, 16, 20, 16))
    b:SetContent(content)
    return b
  end

  local function wrapped(value, size, color)
    local t = text(value, size, color, "Regular")
    t:SetAutoWrapText(true)
    return t
  end

  local body = new("VerticalBox", tree)

  -- title card
  local head = new("VerticalBox", tree)
  add(head, text(TEXTS.title, style.PageTitleSize, style.Text, "SemiBold"))
  add(head, text(TEXTS.subtitle, style.SmallSize, style.TextSubtle, "Regular"), pad(0, 4, 0, 0))
  add(body, boxed(head))

  -- how it works: one row per step, a key cap on the left and the text next to it
  local steps = new("VerticalBox", tree)
  add(steps, text("How it works", HEADING_SIZE, style.Text, "SemiBold"), pad(0, 0, 0, 6))
  local key_parts = {} -- { text = TextBlock, select = true } of the rows that show the select key
  for _, step in ipairs(TEXTS.steps) do
    local key_text, body_text = filled(step, label())
    local row = new("HorizontalBox", tree)
    local cap = DCT.ui.box(tree, CLEAR, style.TextSubtle, 5, 1.5, pad(10, 2, 10, 2))
    local cap_text = text(key_text, style.SmallSize, style.Text, "SemiBold")
    cap:SetContent(cap_text)
    local column = new("SizeBox", tree)
    column:SetWidthOverride(150)
    local cap_slot = column:SetContent(cap)
    if valid(cap_slot) then cap_slot:SetHorizontalAlignment(1) end
    row:AddChildToHorizontalBox(column):SetVerticalAlignment(1)
    local body_text_widget = wrapped(body_text, style.BodySize, style.Text)
    local slot = row:AddChildToHorizontalBox(body_text_widget)
    slot:SetSize(FILL)
    slot:SetVerticalAlignment(2)
    add(steps, row, pad(0, 8, 0, 0))
    if step.select then
      key_parts[#key_parts + 1] = { cap = cap_text, body = body_text_widget, step = step }
    end
  end
  add(body, boxed(steps), pad(0, 16, 0, 0))

  -- good to know: the limit changes with the level, so those lines are refreshed on every visit
  local notes = new("VerticalBox", tree)
  add(notes, text("Good to know", HEADING_SIZE, style.Text, "SemiBold"), pad(0, 0, 0, 6))
  local lines = {}
  for i, line in ipairs(M.notes(limit)) do
    lines[i] = wrapped(line, style.BodySize, style.TextSubtle)
    add(notes, lines[i], pad(0, 6, 0, 0))
  end
  add(body, boxed(notes), pad(0, 16, 0, 0))

  -- the select key: what it is now and a button to choose another one
  local edit = new("VerticalBox", tree)
  add(edit, text("Select key", HEADING_SIZE, style.Text, "SemiBold"), pad(0, 0, 0, 6))
  local edit_row = new("HorizontalBox", tree)
  local key_cap_box = DCT.ui.box(tree, card.fill, card.outline, style.CornerRadius, card.width or 1, pad(12, 6, 12, 6))
  local key_cap_widget = text(label(), style.BodySize, style.Text, "SemiBold")
  key_cap_box:SetContent(key_cap_widget)
  edit_row:AddChildToHorizontalBox(key_cap_box):SetVerticalAlignment(1)

  local button = DCT.ui.box(tree, card.fill, style.AccentBright or card.outline, style.CornerRadius,
    card.width or 1.5, pad(14, 6, 14, 6))
  local button_label = text("Change key", style.BodySize, style.Text, "SemiBold")
  button:SetContent(button_label)
  button:SetVisibility(0) -- the box takes the mouse, IsHovered asks for it
  local button_slot = edit_row:AddChildToHorizontalBox(button)
  button_slot:SetPadding(pad(14, 0, 0, 0))
  button_slot:SetVerticalAlignment(1)

  local key_state = wrapped("Select key now: " .. label(), style.BodySize, style.TextSubtle)
  local key_state_slot = edit_row:AddChildToHorizontalBox(key_state)
  key_state_slot:SetPadding(pad(14, 0, 0, 0))
  key_state_slot:SetSize(FILL)
  key_state_slot:SetVerticalAlignment(1)

  add(edit, edit_row, pad(0, 4, 0, 0))
  add(body, boxed(edit), pad(0, 16, 0, 0))

  local page = new("VerticalBox", tree)
  local scroll = new("ScrollBox", tree)
  scroll:AddChild(body)
  local slot = page:AddChildToVerticalBox(scroll)
  slot:SetSize(FILL)
  slot:SetPadding(pad(32, 20, 24, 20))
  local edit_widgets = { key_cap = key_cap_widget, button = button, button_label = button_label, state = key_state }
  return page, lines, key_parts, edit_widgets
end

function M.notes(limit)
  return {
    ("You can select 5 items at company level 1, and one more for every level. Your limit now: %d."):format(math.floor(limit())),
    "Only things the game lets you move with G can be selected.",
    ("MultiMove %s by Oxren."):format(DCT.mod.version),
  }
end

-- The entry in the list on the left -----------------------------------------------------------------

local function build_tab(tree, style, items)
  local caption = DCT.ui.text(tree, TEXTS.entry, style.SmallSize, style.TextSubtle, "SemiBold")
  -- same font as the game's own entries
  for _, item in ipairs(items) do
    local copied = try(function()
      local from = item.LabelText.Font
      caption.Font.FontObject = from.FontObject
      caption.Font.TypefaceFontName = from.TypefaceFontName
      caption.Font.Size = from.Size
      return true
    end)
    if copied then break end
  end
  -- the box takes the mouse, the text lets it through
  local body = DCT.ui.box(tree, RAIL, CLEAR, 0, 0, pad(45, 10, 8, 10))
  body:SetContent(caption)
  body:SetVisibility(0)
  -- the thin bar on the left shows the active entry
  local accent = DCT.ui.box(tree, RAIL, CLEAR, 0, 0, pad(3, 0, 0, 0))
  accent:SetContent(body)
  return { body = body, accent = accent, caption = caption }
end

local function paint_tab(tab, style, selected)
  local hovered = not selected and try(function() return tab.body:IsHovered() end) == true
  local state = selected and 2 or hovered and 1 or 0
  if tab.state == state then return end
  tab.state = state
  tab.body:SetBrushColor(state > 0 and RAIL_ACTIVE or RAIL)
  tab.accent:SetBrushColor(selected and style.AccentBright or RAIL)
  tab.caption:SetColorAndOpacity(ink(selected and style.Warning or hovered and style.Text or style.TextSubtle))
end

-- Putting the page in and out of the menu -------------------------------------------------------------

-- Put our entry right below the Codex. If the game does not allow it, it stays at the end of the list
-- under its own small heading.
local function place_below_codex(s)
  try(function()
    for i = 0, s.items:GetChildrenCount() - 1 do
      local label = try(function() return s.items:GetChildAt(i).LabelText:GetText():ToString() end)
      if label == "Codex" then
        s.items:ShiftChild(i + 1, s.entry)
        if s.items:GetChildIndex(s.entry) == i + 1 then s.heading:SetVisibility(COLLAPSED) end
        return
      end
    end
  end)
end

local function mount(menu, frame, style, limit, keys)
  local tree = menu.WidgetTree
  local s = { menu = menu, pages = frame.Pages, rail = frame.Rail, items = frame.Rail.ItemBox,
    header = try(function() return valid(frame.Header) and frame.Header or nil end) or menu.Header,
    stands = {} }
  s.stock = stock_items(s.rail)
  s.keys = keys
  s.page, s.lines, s.key_parts, s.key_edit = build_page(tree, style, limit, keys.label)
  s.tab = build_tab(tree, style, s.stock)
  s.heading = DCT.ui.text(tree, "MULTIMOVE", style.CaptionSize, style.TextSubtle, "SemiBold")
  s.entry = new("VerticalBox", tree)
  s.entry:AddChildToVerticalBox(s.heading):SetPadding(pad(12, 10, 12, 10))
  s.entry:AddChildToVerticalBox(s.tab.accent)

  local ok, err = pcall(function()
    s.pages:AddChild(s.page)
    assert(s.pages:GetChildIndex(s.page) >= 0, "the page was rejected")
    s.items:AddChild(s.entry)
    assert(s.items:GetChildIndex(s.entry) >= 0, "the list entry was rejected")
  end)
  if not ok then
    try(function() s.entry:RemoveFromParent() end)
    try(function() s.page:RemoveFromParent() end)
    error(err, 0)
  end
  place_below_codex(s)
  return s
end

-- The text that is shown in a field of the page header (the title may sit inside TitleBox)
local function header_text(header, field)
  if field == "TitleText" then
    local inner = try(function() return header.TitleBox:GetContent() end)
    if valid(inner) and try(function() return inner:GetText() end) then return inner end
  end
  return header[field]
end

-- While our page is open the game keeps writing the title of its own last page. Those writes go to a
-- spare text, and the latest one is given back when we leave.
local function take_header(s)
  s.parts, s.hidden = {}, {}
  if not valid(s.header) then return end
  for field, key in pairs({ TitleText = "title", SubtitleText = "subtitle" }) do
    local widget = header_text(s.header, field)
    if valid(widget) then
      local part = { widget = widget, field = field, old = widget:GetText():ToString(), mine = TEXTS[key] }
      s.parts[#s.parts + 1] = part
      if same(widget, s.header[field]) then
        local stand = s.stands[field]
        if not valid(stand) then
          stand = new("TextBlock", s.menu.WidgetTree)
          s.stands[field] = stand
        end
        stand:SetText(widget:GetText())
        part.stand = stand
        try(function() s.header[field] = stand end)
      end
      widget:SetText(FText(TEXTS[key]))
    end
  end
  -- buttons and tiles of the previous page do not belong to ours
  for _, field in ipairs({ "ActionStack", "TileBox" }) do
    local widget = s.header[field]
    if valid(widget) then
      s.hidden[#s.hidden + 1] = { widget = widget, visibility = widget:GetVisibility() }
      widget:SetVisibility(COLLAPSED)
    end
  end
end

local function give_header_back(s)
  for _, part in ipairs(s.parts or {}) do
    if valid(part.widget) then
      if part.stand and valid(s.header) and same(s.header[part.field], part.stand) then
        s.header[part.field] = part.widget
        part.widget:SetText(part.stand:GetText())
      elseif part.widget:GetText():ToString() == part.mine then
        part.widget:SetText(FText(part.old))
      end
    end
  end
  for _, h in ipairs(s.hidden or {}) do
    if valid(h.widget) then h.widget:SetVisibility(h.visibility) end
  end
  s.parts, s.hidden = nil, nil
end

-- The game's own entry for the page we leave would stay highlighted: switch it off, remember how it looked
local function deselect_stock(s, style)
  s.deselected = {}
  for _, item in ipairs(s.stock) do
    if valid(item) and try(function() return item.Button:IsSelected() end) then
      local saved = { item = item }
      try(function() saved.label = copy_color(item.LabelText.ColorAndOpacity.SpecifiedColor) end)
      try(function() saved.icon = copy_color(item.IconGlyph.ColorAndOpacity.SpecifiedColor) end)
      try(function() saved.bar = item.SelectedBar:GetRenderOpacity() end)
      s.deselected[#s.deselected + 1] = saved
      item.Button:SetSelected(false)
      try(function() item.LabelText:SetColorAndOpacity(ink(style.TextSubtle)) end)
      try(function() item.IconGlyph:SetColorAndOpacity(ink(style.TextSubtle)) end)
      try(function() item.SelectedBar:SetRenderOpacity(0) end)
    end
  end
end

local function reselect_stock(s)
  for _, saved in ipairs(s.deselected or {}) do
    local item = saved.item
    if valid(item) then
      try(function() item.Button:SetSelected(true) end)
      if saved.label then try(function() item.LabelText:SetColorAndOpacity(ink(saved.label)) end) end
      if saved.icon then try(function() item.IconGlyph:SetColorAndOpacity(ink(saved.icon)) end) end
      if saved.bar then try(function() item.SelectedBar:SetRenderOpacity(saved.bar) end) end
    end
  end
  s.deselected = nil
end

local function open_page(s, style, limit, keys)
  if s.open then return end
  s.open = true
  s.previous = s.pages:GetActiveWidget()
  for i, line in ipairs(M.notes(limit)) do
    if s.lines[i] then s.lines[i]:SetText(FText(line)) end
  end
  refresh_keys(s.key_parts, s.key_edit, keys)
  take_header(s)
  s.pages:SetActiveWidget(s.page)
  deselect_stock(s, style)
end

local function close_page(s)
  if not s.open then return end
  s.open = false
  -- never leave the page waiting for a key while the player looks somewhere else
  if s.keys and s.keys.is_capturing and s.keys.is_capturing() then s.keys.cancel_capture() end
  -- if the player chose another page of the game, that page is already showing
  local moved = valid(s.pages) and not same(s.pages:GetActiveWidget(), s.page)
  if not moved and valid(s.pages) and valid(s.previous) then s.pages:SetActiveWidget(s.previous) end
  give_header_back(s)
  if not moved then reselect_stock(s) end
  s.deselected = nil
  s.tab.state = nil
end

local function unmount(s)
  try(close_page, s)
  try(function() s.entry:RemoveFromParent() end)
  try(function() s.page:RemoveFromParent() end)
end

-- Start ----------------------------------------------------------------------------------------------------

function M.start(options)
  local limit = options.limit
  -- keys.lua of the mod, unless a caller passes its own
  local keys = options.keys
  if not keys then
    local ok, loaded = pcall(require, "keys")
    if ok and loaded then keys = loaded end
  end
  if not keys then
    local name = "Q"
    keys = { label = function() return name end, is_capturing = function() return false end }
  end
  local state, wait, menu_open = nil, 0, false
  local warned = {}

  local function warn(err)
    local message = tostring(err):gsub("0x%x+", "<address>")
    if not warned[message] then
      warned[message] = true
      DCT.warn("MultiMove page: %s", message)
    end
  end

  local function tick()
    local menu = company_menu()
    menu_open = menu ~= nil
    if not menu then
      if state then close_page(state) end
      if keys.is_capturing and keys.is_capturing() then keys.cancel_capture() end
      return
    end
    local style = DCT.ui.style()
    if state and not (same(menu, state.menu) and valid(state.pages) and valid(state.entry)) then
      unmount(state)
      state = nil
    end
    if not state then
      if wait > 0 then wait = wait - 1 return end
      wait = 20 -- when the menu is not ready yet, try again in half a second
      local frame = find_frame(menu)
      assert(valid(frame), "list and page switcher of the Company menu not found")
      state = mount(menu, frame, style, limit, keys)
      DCT.log("MultiMove page added to the Company menu")
    end
    if state.open and not same(state.pages:GetActiveWidget(), state.page) then close_page(state) end
    if state.open then
      local label = keys.label()
      if state.shown_label ~= label or state.shown_waiting ~= keys.is_capturing() then
        state.shown_label = label
        state.shown_waiting = keys.is_capturing()
        refresh_keys(state.key_parts, state.key_edit, keys)
      end
    end
    paint_tab(state.tab, style, state.open)
  end

  -- The widgets only take a mouse press through IsHovered, so ask what is under the mouse
  local function click()
    if not state or not same(company_menu(), state.menu) then return end
    local style = DCT.ui.style()
    local function hovered(widget)
      return valid(widget) and try(function() return widget:IsHovered() end) == true
    end
    if hovered(state.tab.body) then
      open_page(state, style, limit, keys)
    elseif state.open and hovered(state.rail) then
      close_page(state)
    elseif state.open and hovered(state.key_edit and state.key_edit.button) then
      if keys.is_capturing() then
        keys.cancel_capture()
      elseif keys.capture then
        keys.capture(function()
          -- the page is still open: show the new key at once
          if state then
            refresh_keys(state.key_parts, state.key_edit, keys)
            state.shown_label, state.shown_waiting = keys.label(), keys.is_capturing()
          end
        end)
      end
    end
  end

  DCT.key("LEFT_MOUSE_BUTTON", function()
    local ok, err = pcall(click)
    if not ok then warn(err) end
  end)

  local idle = 0
  DCT.every(25, function()
    if not menu_open then -- nobody is looking at the menu: ask only every 200 ms
      idle = (idle + 1) % 8
      if idle ~= 0 then return end
    end
    local ok, err = pcall(tick)
    if not ok then warn(err) end
  end)

  -- A new world destroys the menu: forget our widgets without touching them
  DCT.on("map_loaded", function() state, wait, menu_open = nil, 0, false end)
end

return M
