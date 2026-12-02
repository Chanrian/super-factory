local Information = {}
local Statistics = require("scripts.production-statistics")
local Numbers = require("scripts.gui-numbers")
local Mode = require("scripts.operating-mode")
local Modules = require("scripts.direct-modules")
local Ports = require("scripts.fluid-ports")
local Output = require("scripts.output-inventory")
local Scheduler = require("scripts.scheduler")
local frame_name = mod_prefix .. "information-panel"
local return_name = mod_prefix .. "information-return-frame"
local refresh_interval = 30
local normal_colour = {r=1, g=1, b=1}
local muted_colour = {r=0.76, g=0.76, b=0.72}
local ok_colour = {r=0.55, g=0.92, b=0.55}
local warning_colour = {r=1, g=0.72, b=0.3}
local shortage_colour = {r=1, g=140/255, b=60/255}

local function valid(entity) return entity and entity.valid end
local item_key = Mode.item_input_key
local function item_name(item)
  local source = item.type == "fluid" and prototypes.fluid or prototypes.item
  local prototype = source[item.name]
  local caption = prototype and prototype.localised_name or item.name
  if item.type ~= "fluid" and item.quality and item.quality ~= "normal" then
    local quality = prototypes.quality[item.quality]
    caption = {"", caption, " (", quality and quality.localised_name or item.quality, ")"}
  end
  if item.historical then return {"super-factory-panel.historical-product",caption} end
  if item.leftover then return {item.type == "fluid" and "super-factory-panel.leftover-fluid" or "super-factory-panel.leftover-item", caption} end
  return caption
end

local function building_tier(building)
  local name = building and valid(building.entity) and get_entity_name(building.entity)
  return (name and mod.container_name_to_tier[name]) or 1
end

local function building_size_key(tier)
  return ({"small", "medium", "large"})[tier] or "small"
end

local function building_location(entity)
  local planet = entity.surface.planet
  return planet and planet.valid and planet.prototype.localised_name or entity.surface.name
end

local function building_coords(entity)
  local pos = entity.position
  return string.format("(%d, %d)", math.floor(pos.x), math.floor(pos.y))
end

local function building_spec(building)
  local tier = building_tier(building)
  local size = {"super-factory-panel.size-" .. building_size_key(tier)}
  local cap = Buildings.fixed_input_capacity(building)
  if cap then return {"super-factory-panel.spec-fixed", size, cap} end
  return {"super-factory-panel.spec-auto", size}
end

local function plan_location_caption(factory)
  local loc = factory and factory.export and factory.export.space_location
  if not loc or loc == "" then return {"super-factory-panel.any-location"} end
  local sl = prototypes.space_location and prototypes.space_location[loc]
  if sl and sl.localised_name then return sl.localised_name end
  local sf = prototypes.surface and prototypes.surface[loc]
  if sf and sf.localised_name then return sf.localised_name end
  return loc
end

local function contains(root, element)
  while element and element.valid do
    if element == root then return true end
    element = element.parent
  end
  return false
end

local function index_of(list, value)
  for i, v in ipairs(list or {}) do
    if v == value then return i end
  end
end

-- A saved cycle already owns its exact rates, including historical fuel and byproduct adjustments.
-- Statistics combine temperatures of the same fluid and keep item qualities separate.
local function flow_rows(target, active, item_input_counts)
  local rows, by_key = {}, {}
  local function add(list, field)
    for _, item in ipairs(list) do
      local key = Statistics.key(item)
      local row = by_key[key]
      if not row then
        row = {key=key, type=item.type, name=item.name, quality=item.quality, source=item, count=0, target=0}
        by_key[key] = row
        rows[#rows+1] = row
      end
      local amount=item.rate*60
      if item_input_counts and field=="target" and item.type=="item" then
        amount=item_input_counts[item.key]*60/Crafter.unit_seconds
      end
      row[field] = row[field] + amount
      if item.target_rate then
        local part=field.."_product"
        row[part]=(row[part] or 0)+item.target_rate*60
      end
    end
  end
  if active then add(active, "count") end
  if target then add(target, "target") end
  if not active then
    for _, row in ipairs(rows) do row.count, row.count_product = row.target, row.target_product end
  end
  return rows, by_key
end

function Information.output_rows(building, target, cycle)
  local rows, by_key = flow_rows(target and target.outputs, cycle and cycle.outputs)
  local stats = building.production_statistics
  if stats and stats.factory_index == building.factory_index then
    -- An old fuel adjustment can have produced an item no longer present in any active flow.
    local historical = {}
    for key in pairs(stats.products) do
      if not by_key[key] then
        local fluid = key:match("^fluid/(.+)$")
        local name, quality = key:match("^item/(.+)/([^/]+)$")
        if fluid or name then
          local row = {key=key, type=fluid and "fluid" or "item", name=fluid or name, quality=quality,
            count=0, target=0, leftover=true, historical=true}
          historical[#historical+1] = row
          by_key[key] = row
        end
      end
    end
    table.sort(historical, function(a,b) return a.key < b.key end)
    for _, row in ipairs(historical) do rows[#rows+1] = row end
  end
  return rows, by_key
end

local function batch_caption(cycle)
  if cycle.parameters and cycle.parameters.output_multiplier then
    return Mode.caption(cycle.parameters)
  end
  return {"super-factory-mode.legacy-batch", Numbers.detail(cycle.duration)}
end

function Information.batch_note(building)
  local cycle=building.production and building.production.cycle
  return cycle and {"super-factory-mode.pending",batch_caption(cycle),Mode.caption(building.operating_parameters)}
    or {"super-factory-mode.help"}
end

function Information.status(building)
  if building.is_ghost then return "ghost" end
  if not storage.factories[building.factory_index] then return "unconfigured" end
  local state=building.production
  return state and (state.fault or (building.paused and "paused") or state.status) or "paused"
end
function Information.status_caption(building)
  local reason=building.production and building.production.reason
  local status=Information.status(building)
  if status=="unconfigured" and building.binding_issue then
    return {"super-factory-lifecycle."..building.binding_issue}
  end
  if (status=="invalid-plan" or status=="invalid-mode") and reason and reason[1] then return reason end
  if status=="working" and building.production.stop_after_cycle then
    return {"super-factory-panel.finishing"}
  end
  if status=="missing-equipment" and reason and reason.actual and reason.required then
    return {"",item_name(reason)," · ",{"super-factory-panel.equipment-shortage",
      Numbers.detail(reason.actual),Numbers.detail(reason.required)}}
  end
  return {"super-factory-panel.status-"..status,reason and not reason[1] and item_name(reason) or ""}
end

function Information.snapshot(building, summary_only)
  if not building or not valid(building.entity) or building.is_ghost then return nil end
  local factory=storage.factories[building.factory_index]
  local state=building.production
  local cycle=state and state.cycle
  local target_scale=Mode.multiplier(building.operating_parameters)
  local equipment_scale=cycle and (cycle.equipment_scale or Mode.multiplier(cycle.parameters)) or target_scale
  local cycle_duration=cycle and cycle.duration or Crafter.unit_seconds
  local progress=(cycle and cycle.duration and cycle.duration>0) and math.max(0,math.min(1,cycle.work/cycle.duration)) or 0
  local work_seconds=cycle and cycle.work or 0
  local tier=building_tier(building)
  local target=factory and Mode.projected_work(building,factory)
  local result={
    configured=factory~=nil,
    building_index=building.index,
    factory_index=building.factory_index,
    plan_revision=factory and factory.revision or nil,
    location=building_location(building.entity),
    coords=building_coords(building.entity),
    tier=tier,
    fixed_capacity=Buildings.fixed_input_capacity(building),
    equipment={},ingredients={},products={},
    progress=progress,work_seconds=work_seconds,cycle_duration=cycle_duration,
    batches=Statistics.batches(building),
    status=Information.status(building),
    mode_caption=Mode.caption(building.operating_parameters),
    mode_help=Information.batch_note(building),
    module_reason=Modules.blocked_reason(building,factory),
    cycle_effects=cycle and cycle.module_effects,
    target_effects=target and target.module_effects,
    has_target=target~=nil,
    has_cycle=cycle~=nil,
    pending_change=cycle and (not cycle.parameters or not cycle.parameters.output_multiplier or equipment_scale~=target_scale),
    power=0,target_power=0,highlights={},reason=state and state.reason,
  }
  if not factory then return result end
  local export=factory.export
  result.name=export.name
  result.target_power=target and target.power or 0
  result.power=cycle and cycle.power or result.target_power
  if summary_only then return result end
  local base=Crafter.prepared(factory)
  local contents={}
  for _, item in ipairs(building.inventory.get_contents()) do contents[item_key(item)]=item.count end
  for _, item in ipairs(base.equipment) do
    local row={key=Statistics.key(item),type="item",name=item.name,quality=item.quality,
      count=item.count*equipment_scale,target=item.count*target_scale,current=contents[item_key(item)] or 0}
    row.needed=row.count;row.satisfied=math.min(row.needed,row.current)
    result.equipment[#result.equipment+1]=row
  end
  local sources
  local item_input_counts
  if cycle then item_input_counts=cycle.item_input_counts
  elseif target then item_input_counts=target.item_input_counts end
  for _, row in ipairs(flow_rows(target and target.inputs,cycle and cycle.inputs,target and target.item_input_counts)) do
    row.per_batch=row.count*cycle_duration/60
    if row.type=="fluid" then
      sources=sources or Crafter.fluid_sources(building)
      row.current,row.unusable,row.buffered=Crafter.fluid_stock(building,row.source,sources)
      row.stock_kind="fluid-input"
    else
      local key=item_key(row)
      local whole_count=item_input_counts and item_input_counts[key]
      local stock,credit=Crafter.item_input_stock(building,row,base.buildings_map,contents[key] or 0,equipment_scale,whole_count~=nil)
      row.per_batch=whole_count or Mode.legacy_item_batch_amount(row.per_batch)
      if whole_count then row.count=whole_count*60/cycle_duration end
      row.current,row.buffered=stock+credit,credit
      row.shortfall=cycle and cycle.ready and 0 or Crafter.input_gap(row.per_batch,stock,credit)
      row.settled=cycle and cycle.ready
    end
    result.ingredients[#result.ingredients+1]=row
  end
  local stocks,pending,stock_rows={},{},{}
  if building.output_inventory and building.output_inventory.valid then
    for _, item in ipairs(building.output_inventory.get_contents()) do
      local key=Statistics.key(item);stocks[key]=item.count
      stock_rows[key]={key=key,type="item",name=item.name,quality=item.quality,count=0,leftover=true}
    end
  end
  local extra={}
  local products,seen=Information.output_rows(building,target,cycle)
  for _,row in ipairs(products) do
    row.per_batch=row.count/60*cycle_duration
  end
  for _, group in ipairs({{type="item",map=building.item_output_buffer},{type="fluid",map=building.fluid_output_buffer}}) do
    for _, value in pairs(group.map) do
      if type(value)=="table" and value.count>0 then
        local row={type=group.type,name=value.name,quality=value.quality or "normal",count=0,leftover=true}
        row.key=Statistics.key(row);pending[row.key]=(pending[row.key] or 0)+value.count
        if not seen[row.key] then extra[#extra+1]=row;seen[row.key]=true end
      end
    end
  end
  for key,row in pairs(stock_rows) do if not seen[key] then extra[#extra+1]=row;seen[key]=true end end
  table.sort(extra,function(a,b) return a.key<b.key end)
  for _, row in ipairs(extra) do row.per_batch=0;row.target=0;products[#products+1]=row end
  for _, row in ipairs(products) do
    row.total=Statistics.total(building,row)
    row.pending=pending[row.key] or 0
    row.current=row.type=="fluid" and row.pending or (stocks[row.key] or 0)
    if row.type=="fluid" then row.stock_kind="fluid-output" end
    result.products[#result.products+1]=row
  end
  result.blocked=result.status~="working"
  if result.reason and result.reason.name then result.highlights[Statistics.key(result.reason)]=true end
  return result
end

local function views() return storage.information_views or {} end
local function sync_timer()
  script.on_nth_tick(refresh_interval, next(views()) and Information.on_nth_tick or nil)
end

function Information.register_building(building)
  storage.information_targets = storage.information_targets or {}
  if building.is_ghost then return end
  storage.information_targets[building.index] = building.index
  building.information_child_ids = {}
  for _, name in ipairs({"crafter_b", "eei", "input", "output"}) do
    local child = building.children[name]
    if valid(child) and child.unit_number then
      storage.information_targets[child.unit_number] = building.index
      building.information_child_ids[#building.information_child_ids+1] = child.unit_number
    end
  end
end

local function resolve(entity)
  if not valid(entity) then return nil end
  local index = (storage.information_targets or {})[entity.unit_number] or entity.unit_number
  local building = storage.buildings[index]
  return building and not building.is_ghost and building or nil
end

function Information.unregister_building(building)
  local targets = storage.information_targets or {}
  targets[building.index] = nil
  for _, index in ipairs(building.information_child_ids or {}) do targets[index] = nil end
  building.information_child_ids = nil
end

local function format_progress_seconds(work, duration)
  return string.format("%.1f", work), Numbers.decimal(duration)
end

local function format_elapsed_time(seconds)
  if seconds >= 3600 then
    return string.format("%dh %02dm", math.floor(seconds / 3600), math.floor(seconds / 60) % 60)
  end
  if seconds >= 60 then
    return string.format("%dm %02ds", math.floor(seconds / 60), math.floor(seconds) % 60)
  end
  return Numbers.decimal(seconds) .. "s"
end

-- Current draw from EEI buffer fill; max is the factory plan demand (watts).
local function read_power_draw(building,max_watts)
  local state=building.production
  return not building.paused and state and state.last_power or 0,max_watts or 0
end

local COL_GAP = 10

local function table_widths(body_inner)
  -- Reserve the same three numeric columns even when the table only uses two.
  local num_w = math.max(85, math.floor((body_inner * 0.6 - 3 * COL_GAP) / 3))
  return body_inner - 3 * (num_w + COL_GAP), num_w
end

local function panel_dimensions(player)
  local res = player.display_resolution
  local scale = player.display_scale or 1
  local avail_w = math.floor(res.width / scale)
  local avail_h = math.floor(res.height / scale)
  local width = math.min(620, math.max(460, avail_w - 40))
  return width, avail_h
end

local function update_body_height(view, player)
  local _, avail_h = panel_dimensions(player)
  local reserved = 190
    + (view.binding_flow and view.binding_flow.visible and 164 or 0)
    + (view.binding_feedback and view.binding_feedback.visible and 24 or 0)
    + (view.metrics_flow and view.metrics_flow.visible and 72 or 0)
    + (view.filter_bar and view.filter_bar.visible and 34 or 0)
  view.body.style.maximal_height = math.max(96, math.min(400, avail_h - reserved))
  view.frame.style.maximal_height = math.max(260, avail_h - 24)
end

local function caption_fingerprint(caption)
  if type(caption) ~= "table" then return tostring(caption) end
  -- Include nested tooltip arguments so changes remain visible at the same stock level.
  local parts = {}
  for i, part in ipairs(caption) do
    parts[i] = caption_fingerprint(part)
  end
  return "[" .. table.concat(parts, "|") .. "]"
end

local function set_number_label(label, cache, key, value, colour, tooltip, shortage)
  if cache[key] ~= value or cache[key .. "/shortage"] ~= shortage then
    cache[key] = value
    cache[key .. "/shortage"] = shortage
    label.caption = (shortage and "[img=utility/warning_icon] " or "") .. Numbers.compact(value)
  end
  local tip_fp = caption_fingerprint(tooltip)
  if cache[key .. "/tip"] ~= tip_fp then
    cache[key .. "/tip"] = tip_fp
    label.tooltip = tooltip
  end
  if colour and cache[key .. "/color"] ~= colour then
    cache[key .. "/color"] = colour
    label.style.font_color = colour
  end
end

local function set_caption_if_changed(element, cache, key, caption)
  local fingerprint = caption_fingerprint(caption)
  if cache[key] == fingerprint then return false end
  cache[key] = fingerprint
  element.caption = caption
  return true
end

local function make_label(parent, caption)
  return parent.add{type="label", caption=caption}
end

local function add_compact_button(parent, spec)
  spec.type = "button"
  spec.style = spec.style or "super_factory_panel_action"
  local button = parent.add(spec)
  button.style.minimal_width = 0
  return button
end

local function make_metric(parent, width, caption, right_width, bar_color)
  local card = parent.add{type="frame", style="inside_shallow_frame_with_padding", direction="vertical"}
  card.style.padding = 8
  card.style.width = width
  card.style.horizontally_stretchable = true
  card.style.vertically_stretchable = true

  local header = card.add{type="flow", direction="horizontal"}
  header.style.horizontally_stretchable = true
  header.style.vertical_align = "center"
  header.style.horizontal_spacing = 4
  local left = make_label(header, caption)
  left.style.font = "default-small"
  left.style.single_line = false
  left.style.maximal_width = width - 22 - right_width
  local spacer = header.add{type="empty-widget"}
  spacer.style.horizontally_stretchable = true
  local right = make_label(header, "")
  right.style.font = "default-small"
  right.style.font_color = muted_colour
  right.style.horizontal_align = "right"
  right.style.single_line = false
  right.style.maximal_width = right_width

  local filler = card.add{type="empty-widget"}
  filler.style.vertically_stretchable = true
  local bar = card.add{type="progressbar", style="progressbar", value=0}
  bar.style.width = width - 16
  bar.style.height = 12
  bar.style.bar_width = 12
  bar.style.top_margin = 6
  if bar_color then bar.style.color = bar_color end
  return left, right, bar
end

local function set_numeric_column(label, width)
  label.style.minimal_width = width
  label.style.maximal_width = width
  label.style.horizontal_align = "right"
  label.style.vertical_align = "center"
end

local function counter(parent, value, width, tooltip)
  local label = parent.add{type="label", caption=Numbers.compact(value), tooltip=tooltip or Numbers.detail(value)}
  set_numeric_column(label, width)
  return label
end

local function section_heading(parent, caption)
  local label = parent.add{type="label", caption=caption, style="caption_label"}
  label.style.top_margin = 8
  label.style.bottom_margin = 2
end

local function make_table(parent, body_inner, heading_caption, columns)
  section_heading(parent, heading_caption)
  local table_gui = parent.add{type="table", column_count=#columns, draw_horizontal_lines=true}
  table_gui.style.horizontal_spacing = COL_GAP
  table_gui.style.vertical_spacing = 2
  local name_w, num_w = table_widths(body_inner)
  table_gui.style.width = name_w + (#columns - 1) * (num_w + COL_GAP)
  for index, caption in ipairs(columns) do
    table_gui.style.column_alignments[index] = index == 1 and "left" or "right"
    local header = make_label(table_gui, {"super-factory-panel." .. caption})
    if index == 1 then
      header.style.width = name_w
    else
      set_numeric_column(header, num_w)
    end
    header.style.font = "default-semibold"
    header.style.font_color = {r=0.88, g=0.88, b=0.84}
  end
  return table_gui, name_w, num_w
end

local function sort_priority_rows(rows, snapshot, kind)
  local sorted = {}
  for i, row in ipairs(rows) do
    local urgent = snapshot.highlights[row.key] == true
    if kind == "equipment" and row.satisfied < row.needed then urgent = true end
    sorted[i] = {row = row, urgent = urgent, order = i}
  end
  table.sort(sorted, function(a, b)
    if a.urgent ~= b.urgent then return a.urgent end
    return a.order < b.order
  end)
  local result = {}
  for i, entry in ipairs(sorted) do result[i] = entry.row end
  return result
end

local function rate_tooltip(row, cycle_duration)
  local tip={"super-factory-panel.rate-tooltip", Numbers.detail(row.count), Numbers.detail(row.per_batch),
    Numbers.detail(cycle_duration), Numbers.detail(row.target)}
  if row.count_product then
    local scale=cycle_duration/60
    return {"",tip,"\n",{"super-factory-panel.output-parts", Numbers.detail(row.count_product*scale),
      Numbers.detail(math.max(0,row.count-row.count_product)*scale)}}
  end
  return tip
end

local function item_sprite(row)
  local kind = row.type or "item"
  local prototype = (kind == "fluid" and prototypes.fluid or prototypes.item)[row.name]
  local quality = kind == "item" and row.quality or nil
  if prototype and (not quality or prototypes.quality[quality]) then
    return kind .. "/" .. row.name, quality
  end
end

local function mode_text(key, ...)
  return {"super-factory-mode."..key, ...}
end

local function named_icon(row)
  local sprite=item_sprite(row)
  local temperature=""
  if row.temperature then temperature=" · "..Numbers.detail(row.temperature).." °C"
  elseif row.minimum_temperature and row.maximum_temperature then
    temperature=" · "..Numbers.detail(row.minimum_temperature).."–"..Numbers.detail(row.maximum_temperature).." °C"
  end
  return {"", sprite and "[img="..sprite.."] " or "", item_name(row),temperature}
end

local function equipment_quantity(have, need)
  return {have<need and "super-factory-panel.equipment-shortage" or "super-factory-panel.equipment-ready",
    Numbers.detail(have),Numbers.detail(need)}
end

local function clear_multiplier_preview(editor, reason)
  editor.approved_value=nil
  editor.apply.enabled=false
  editor.rows.clear()
  editor.note.caption=reason
  editor.note.style.font_color=warning_colour
end

local function editable_plan(building)
  local factory=storage.factories[building.factory_index]
  if not factory then return nil,mode_text("invalid-plan") end
  if factory.force_index~=building.entity.force.index then return nil,{"super-factory-plan.wrong-force"} end
  if not Factories.allowed_on_surface(factory,building.entity.surface) then return nil,{"super-factory-ui.wrong-location"} end
  if factory.validation_error then return nil,factory.validation_error end
  return factory
end

function Information.check_multiplier_editor(editor, building)
  if not editor or not valid(editor.field) then return false end
  if editor.target~=building.index or editor.plan~=building.factory_index or editor.source~=building.operating_parameters
    or editor.module_revision~=building.module_revision then
    if not editor.stale then
      clear_multiplier_preview(editor,editor.module_revision~=building.module_revision
        and {"super-factory-panel.modules-settings-changed"} or mode_text("changed"))
      editor.preview.enabled=false
      editor.stale=true
    end
    return false
  end
  return not editor.stale
end

local function preview_group(editor, title, rows, quantity)
  if #rows==0 then return end
  section_heading(editor.rows,title)
  local grid=editor.rows.add{type="table",column_count=2}
  grid.style.horizontal_spacing=8
  grid.style.column_alignments[2]="right"
  local name_width=math.floor((editor.width-8)*0.48)
  for _,row in ipairs(rows) do
    local name=make_label(grid,named_icon(row))
    name.style.width=name_width;name.style.single_line=false
    local caption,shortage=quantity(row)
    local number=make_label(grid,caption)
    number.style.width=editor.width-name_width-8;number.style.single_line=false
    number.style.horizontal_align="right"
    if shortage then number.style.font_color=shortage_colour end
  end
end

-- This potentially large preview is built only when the player asks for it. Apply repeats the
-- server-side capacity check because the inventory bars may have moved since the preview.
local function preview_multiplier(editor,building)
  if not Information.check_multiplier_editor(editor,building) then return end
  local value=editor.field.text:match("^%d+$") and tonumber(editor.field.text)
  local p,reason
  if value then p,reason=Mode.validate({output_multiplier=value}) end
  if not p then clear_multiplier_preview(editor,reason or mode_text("invalid-parameters"));return end
  local factory,plan_error=editable_plan(building)
  if not factory then clear_multiplier_preview(editor,plan_error);return end
  local work, layout=Mode.prepare_for_building(building,factory,p)
  if not work then clear_multiplier_preview(editor,layout);return end

  editor.approved_value=value
  editor.apply.enabled=value~=Mode.multiplier(building.operating_parameters)
  editor.note.caption=mode_text("preview",value,Numbers.power(work.power),Numbers.detail(work.pollution*60),
    Numbers.detail(layout.required_slots),Numbers.detail(layout.input_limit),
    Numbers.detail(layout.output_slots),Numbers.detail(layout.output_limit))
  editor.note.style.font_color=normal_colour
  editor.rows.clear()
  local contents={}
  if not building.is_ghost then
    for _,item in ipairs(building.inventory.get_contents()) do contents[item_key(item)]=item.count end
  end
  local missing=false
  preview_group(editor,{"super-factory-panel.equipment"},Crafter.prepared(factory).equipment,function(row)
    local need=row.count*value
    if building.is_ghost then return mode_text("required",Numbers.detail(need)) end
    local have=contents[item_key(row)] or 0
    if have<need then missing=true end
    return equipment_quantity(have,need),have<need
  end)
  if missing then editor.note.caption={"",editor.note.caption,"\n",mode_text("wait-equipment")} end
  preview_group(editor,mode_text("inputs-per-batch"),work.inputs,function(row)
    return Numbers.detail(work.item_input_counts[row.key] or row.rate*work.duration)
  end)
  preview_group(editor,mode_text("outputs-per-batch"),work.outputs,function(row)
    return Numbers.detail(row.rate*work.duration)
  end)
end

function Information.multiplier_draft(editor)
  if editor and valid(editor.field) then
    return {target=editor.target,plan=editor.plan,source=editor.source,module_revision=editor.module_revision,text=editor.field.text}
  end
end

function Information.create_multiplier_editor(parent,width,building,draft)
  local editor={width=width,target=building.index,plan=building.factory_index,source=building.operating_parameters,module_revision=building.module_revision}
  local line=parent.add{type="flow",direction="horizontal"}
  line.style.vertical_align="center"
  make_label(line,mode_text("target"))
  editor.field=line.add{type="textfield",text=string.format("%.0f",Mode.multiplier(building.operating_parameters)),
    numeric=true,allow_decimal=false,allow_negative=false,tags={action=mod_prefix.."multiplier-field"}}
  editor.field.style.width=94
  local actions=parent.add{type="flow",direction="horizontal"}
  actions.style.horizontal_spacing=4
  editor.preview=add_compact_button(actions,{caption=mode_text("preview-button"),tags={action=mod_prefix.."multiplier-preview"}})
  editor.apply=add_compact_button(actions,{caption=mode_text("apply"),style="super_factory_panel_green",tags={action=mod_prefix.."multiplier-apply"}})
  editor.reload=add_compact_button(actions,{caption=mode_text("reload"),tags={action=mod_prefix.."multiplier-reload"}})
  editor.note=make_label(parent,"")
  editor.note.style.width=width;editor.note.style.single_line=false
  editor.rows=parent.add{type="flow",direction="vertical"}
  if draft and draft.target==building.index then
    editor.plan=draft.plan;editor.source=draft.source;editor.module_revision=draft.module_revision;editor.field.text=draft.text
  end
  preview_multiplier(editor,building)
  return editor
end

function Information.multiplier_edited(editor,element,building)
  if not editor or element~=editor.field or not Information.check_multiplier_editor(editor,building) then return end
  clear_multiplier_preview(editor,mode_text("preview-help"))
end

function Information.click_multiplier(editor,element,building)
  if not editor or not valid(editor.field) or editor.target~=building.index then return false end
  if element==editor.reload then
    editor.target=building.index;editor.plan=building.factory_index;editor.source=building.operating_parameters
    editor.module_revision=building.module_revision
    editor.stale=nil;editor.preview.enabled=true
    editor.field.text=string.format("%.0f",Mode.multiplier(building.operating_parameters))
    preview_multiplier(editor,building)
  elseif element==editor.preview then
    preview_multiplier(editor,building)
  elseif element==editor.apply then
    if not Information.check_multiplier_editor(editor,building) then return true end
    if not editor.approved_value or tonumber(editor.field.text)~=editor.approved_value then
      clear_multiplier_preview(editor,mode_text("preview-help"));return true
    end
    local factory,plan_error=editable_plan(building)
    if not factory then clear_multiplier_preview(editor,plan_error);return true end
    local ok,reason=Buildings.set_operating_parameters(building,{output_multiplier=editor.approved_value})
    if ok then
      editor.source=building.operating_parameters;editor.stale=nil;editor.preview.enabled=true
      preview_multiplier(editor,building)
      editor.note.caption={"",mode_text("applied"),"\n",editor.note.caption}
    else
      clear_multiplier_preview(editor,reason or mode_text("invalid-plan"))
    end
  else return false end
  return true
end

local function make_rows(view, parent, rows, kind, name_w, num_w, cycle_duration)
  for _, row in ipairs(rows) do
    local cell = parent.add{type="flow", direction="horizontal"}
    cell.style.width = name_w
    cell.style.vertical_align = "center"
    cell.style.horizontal_spacing = 6
    local sprite, quality = item_sprite(row)
    local icon = cell.add{type="sprite-button", sprite=sprite or "utility/warning_icon",
      quality=quality, style="slot_button", ignored_by_interaction=true,
      elem_tooltip=sprite and {type=row.type, name=row.name, quality=quality} or nil}
    icon.style.width, icon.style.height = 24, 24
    local name = item_name(row)
    local label = cell.add{type="label", caption=name, tooltip=name}
    label.style.maximal_width = name_w - (row.stock_kind and 72 or 30)
    label.style.single_line = true
    if row.stock_kind then
      local marker = cell.add{type="label", caption={"super-factory-panel." .. row.stock_kind .. "-marker"},
        tooltip={"super-factory-panel." .. row.stock_kind .. "-source"}}
      marker.style.font = "default-small"
      marker.style.font_color = muted_colour
    end
    local widgets = {row=row, label=label, kind=kind, cache={}}
    if kind == "ingredients" then
      counter(parent, row.count, num_w,
        {"super-factory-panel.input-rate-tooltip", Numbers.detail(cycle_duration), Numbers.detail(row.per_batch), Numbers.detail(row.target)})
      widgets.current = counter(parent, 0, num_w)
    else
      local planned = counter(parent, row.count, num_w,
        not row.leftover and rate_tooltip(row, cycle_duration) or nil)
      if row.leftover then planned.caption="—";planned.tooltip={"super-factory-panel.no-planned-output"} end
      widgets.current = counter(parent, 0, num_w)
      widgets.total = counter(parent, 0, num_w)
    end
    view.rows[#view.rows+1] = widgets
  end
end

local function make_equipment_rows(view, rows, width)
  section_heading(view.body, {"super-factory-panel.equipment"})
  local grid = view.body.add{type="table", column_count=2}
  local name_width = math.floor((width-8)*0.48)
  grid.style.horizontal_spacing = 8
  grid.style.column_alignments[2] = "right"
  for _, row in ipairs(rows) do
    local name = make_label(grid,named_icon(row))
    name.style.width = name_width;name.style.single_line = false
    local amount = make_label(grid,"")
    amount.style.width = width-name_width-8;amount.style.single_line = false
    amount.style.horizontal_align = "right"
    view.rows[#view.rows+1] = {row=row, kind="equipment", equipment_amount=amount, cache={}}
  end
end

local function update_equipment_amount(widgets, row)
  local cache, amount = widgets.cache, widgets.equipment_amount
  if cache.current ~= row.current or cache.needed ~= row.needed or cache.target ~= row.target then
    cache.current,cache.needed,cache.target = row.current,row.needed,row.target
    amount.caption = equipment_quantity(row.current,row.needed)
    amount.style.font_color = row.current<row.needed and shortage_colour or normal_colour
    amount.tooltip = mode_text("next-equipment",Numbers.detail(row.target))
  end
end

local function build_fluid_controls(view, building)
  local body_w = view.body_inner_w or 540
  local layout=Ports.layout(building)
  local factory=storage.factories[building.factory_index]
  local requirements=view.fluid_requirements
  if not requirements or requirements.base~=(factory and factory.crafting)
    or requirements.parameters~=building.operating_parameters or requirements.module_revision~=building.module_revision then
    local work,reason
    if factory then work,reason=Mode.projected_work(building,factory) end
    requirements={base=factory and factory.crafting,parameters=building.operating_parameters,
      module_revision=building.module_revision,reason=reason}
    if work then requirements.inputs,requirements.outputs=Ports.requirements(work) end
    view.fluid_requirements=requirements
  end
  local inputs,outputs=requirements.inputs,requirements.outputs
  local inlets=Ports.capacities(building)
  local caption=requirements.reason or Ports.capacity_caption(building,inputs,outputs)
  local shortage=inputs and Ports.check_capacity(building,inputs,outputs)
  local summary=make_label(view.body,caption)
  summary.style.single_line=false;summary.style.maximal_width=body_w - 8
  if shortage then make_label(view.body,shortage).style.font_color=warning_colour end
  local help=make_label(view.body,Ports.help(building))
  help.style.single_line=false;help.style.maximal_width=body_w - 8
  local available=Ports.available(building)
  local names={}
  for name in pairs(available) do names[name]=true end
  for _,name in pairs(building.fluid_outputs or {}) do names[name]=true end
  view.fluid_names={}
  for name in pairs(names) do view.fluid_names[#view.fluid_names+1]=name end
  table.sort(view.fluid_names)
  local choices={{inlets and "super-factory-fluid-ports.unassigned-outlet" or "super-factory-fluid-ports.input"}}
  for _,name in ipairs(view.fluid_names) do
    local proto=prototypes.fluid[name]
    choices[#choices+1]=proto and {"","[fluid="..name.."] ",proto.localised_name}
      or {"super-factory-fluid-ports.missing",name}
  end
  view.fluid_revision=building.fluid_port_revision or 0
  view.fluid_fields={}
  local grid=view.body.add{type="table",column_count=3,draw_horizontal_lines=true}
  grid.style.horizontal_spacing = 6
  grid.style.vertical_spacing = 4
  grid.style.top_margin = 4
  local sel_w = math.min(200, math.max(150, body_w - 300))
  local status_w = math.max(100, body_w - 125 - sel_w - 24)
  for _, col in ipairs({{"fluid-col-port", 115}, {"fluid-col-fluid", sel_w}, {"fluid-col-status", status_w}}) do
    local header = make_label(grid, {"super-factory-panel." .. col[1]})
    header.style.font = "default-semibold"
    header.style.font_color = {r=0.88, g=0.88, b=0.84}
    header.style.width = col[2]
  end
  local ordered={}
  for i,port in ipairs(layout) do ordered[i]=port end
  table.sort(ordered,function(a,b)
    if a.side~=b.side then return defines.direction[a.side]<defines.direction[b.side] end
    return a.lane<b.lane
  end)
  for _,port in ipairs(ordered) do
    local locate=add_compact_button(grid, {
      caption={"super-factory-fluid-ports.port",port.index,{"super-factory-fluid-ports."..port.side},port.lane},
      tooltip={"super-factory-fluid-ports.locate"},tags={action=mod_prefix.."information-locate-port",port=port.index}})
    locate.style.width=115
    local selector
    if port.role=="input" then
      make_label(grid,{"super-factory-fluid-ports.fixed-inlet"}).style.width=sel_w
    else
      local selected=1
      local assigned=(building.fluid_outputs or {})[tostring(port.index)]
      for index,name in ipairs(view.fluid_names) do if name==assigned then selected=index+1;break end end
      selector=grid.add{type="drop-down",items=choices,selected_index=selected,
        tags={action=mod_prefix.."information-fluid-port",port=port.index}}
      selector.style.width=sel_w
    end
    local status=make_label(grid,"")
    status.style.maximal_width=status_w;status.style.single_line=false
    view.fluid_fields[port.index]={selector=selector,status=status,locate=locate}
  end
  view.port_markers=Ports.draw_markers(building,view.player_index)
end

local function module_text(key, ...)
  return {"super-factory-panel.modules-"..key, ...}
end

local function effect_caption(effects)
  local function percent(key)
    local n=(effects and effects[key] or 0)*100
    return (n>0 and "+" or "")..Numbers.decimal(n).."%"
  end
  return module_text("effects",percent("speed"),percent("consumption"),percent("productivity"))
end

local function build_module_slots(view, snapshot, building, choice)
  local width=view.body_inner_w-8
  local capacity=Modules.capacity(building)
  section_heading(view.body,module_text("title",capacity))
  local controls=view.body.add{type="flow",direction="horizontal"}
  controls.style.vertical_align="center"
  make_label(controls,module_text("selector"))
  view.module_selector=controls.add{type="choose-elem-button",elem_type="item-with-quality",
    elem_filters={{filter="type",type="module"}},tooltip=module_text("choose")}
  view.module_selector.enabled=snapshot.module_reason==nil
  if choice and prototypes.item[choice.name] and prototypes.quality[choice.quality or "normal"] then
    view.module_selector.elem_value=choice
  end
  local spacer=controls.add{type="empty-widget"}
  spacer.style.width=8
  view.module_buttons={}
  view.module_revision=building.module_revision
  for index=1,capacity do
    local item=building.module_slots and building.module_slots[index]
    local sprite,quality
    if item then sprite,quality=item_sprite(item) end
    view.module_buttons[index]=controls.add{type="sprite-button",style="slot_button",sprite=sprite,
      quality=quality,enabled=item~=nil or snapshot.module_reason==nil,
      tooltip=item and module_text("remove",item_name(item)) or module_text(snapshot.module_reason or "insert"),
      tags={action=mod_prefix.."information-module-slot",slot=index}}
  end
  local function note(caption,colour)
    local label=make_label(view.body,caption)
    label.style.single_line=false
    label.style.maximal_width=width
    label.style.font_color=colour
  end
  note(module_text(snapshot.module_reason or "help"),snapshot.module_reason and warning_colour or muted_colour)
  if snapshot.has_cycle then note(module_text("current",effect_caption(snapshot.cycle_effects)),normal_colour) end
  if snapshot.has_target and not snapshot.module_reason then
    note(module_text("next",effect_caption(snapshot.target_effects)),normal_colour)
  end
end

local function build_contents(view, snapshot, building)
  local body_w = view.body_inner_w or 540
  local choice=view.module_choice
  if valid(view.module_selector) then choice=view.module_selector.elem_value end
  view.module_choice,view.module_selector,view.module_buttons=choice,nil,nil
  view.body.clear()
  Ports.clear_markers(view.port_markers);view.port_markers=nil;view.fluid_fields=nil
  view.rows = {}
  view.cache = {}
  view.factory_index = snapshot.factory_index
  view.multiplier_editor=nil
  if view.editing_multiplier then
    view.multiplier_editor=Information.create_multiplier_editor(view.body,body_w-8,building,view.multiplier_draft)
    view.multiplier_draft=nil
    return
  end
  if view.editing_fluid_ports then build_fluid_controls(view,building);return end
  local tab = view.active_tab or "all"
  if tab=="all" or tab=="equipment" or not snapshot.configured then
    build_module_slots(view,snapshot,building,choice)
  end
  if not snapshot.configured then
    local empty_hint = make_label(view.body, {"super-factory-panel.unconfigured-help"})
    empty_hint.style.single_line = false
    empty_hint.style.maximal_width = body_w - 8
    empty_hint.style.font_color = muted_colour
    return
  end

  local sections = {}
  if tab == "all" then
    if snapshot.status == "missing-equipment" or snapshot.status == "equipment-slot-blocked" then
      sections = {"equipment", "products", "ingredients"}
    else
      sections = {"products", "ingredients", "equipment"}
    end
  else
    sections = {tab}
  end

  local any_rows = false
  for _, section in ipairs(sections) do
    if section == "products" and #snapshot.products > 0 then
      any_rows = true
      local rows = sort_priority_rows(snapshot.products, snapshot, "products")
      local stock_column = rows[1].type == "fluid" and "fluid-output-label" or "output-stock"
      for _, row in ipairs(rows) do
        if row.type ~= rows[1].type then
          stock_column = "stock"
          break
        end
      end
      local t, nw, vw = make_table(view.body, body_w, {"super-factory-panel.products-heading", #rows}, {"name", "per-batch", stock_column, "total"})
      make_rows(view, t, rows, "products", nw, vw, snapshot.cycle_duration)
    elseif section == "ingredients" and #snapshot.ingredients > 0 then
      any_rows = true
      local rows = sort_priority_rows(snapshot.ingredients, snapshot, "ingredients")
      local t, nw, vw = make_table(view.body, body_w, {"super-factory-panel.ingredients-heading", #rows}, {"name", "input-per-minute", "input-stock"})
      make_rows(view, t, rows, "ingredients", nw, vw, snapshot.cycle_duration)
    elseif section == "equipment" and #snapshot.equipment > 0 then
      any_rows = true
      local rows = sort_priority_rows(snapshot.equipment, snapshot, "equipment")
      make_equipment_rows(view, rows, body_w)
    end
  end

  if not any_rows then
    local empty = make_label(view.body, {"super-factory-panel.section-empty"})
    empty.style.font_color = muted_colour
  end
end

local function layout_key(view, snapshot, building)
  if view.editing_multiplier then return "multiplier/"..building.index end
  local equip_urgent = (snapshot.status == "missing-equipment" or snapshot.status == "equipment-slot-blocked") and "1" or "0"
  local parts = {
    "layout-12",
    tostring(snapshot.factory_index),
    tostring(view.active_tab or "all"),
    tostring(view.editing_fluid_ports == true),
    tostring(view.editing_fluid_ports and (building.fluid_port_revision or 0) or 0),
    tostring(snapshot.tier),
    tostring(building.module_revision or 0),
    tostring(snapshot.module_reason),
    tostring(snapshot.has_cycle),
    tostring(snapshot.has_target),
    tostring(snapshot.cycle_effects and snapshot.cycle_effects.speed),
    tostring(snapshot.cycle_effects and snapshot.cycle_effects.consumption),
    tostring(snapshot.cycle_effects and snapshot.cycle_effects.productivity),
    equip_urgent,
    tostring(snapshot.cycle_duration),
  }
  for group_index, rows in ipairs({snapshot.equipment, snapshot.ingredients, snapshot.products}) do
    for _, row in ipairs(rows) do
      parts[#parts+1] = group_index .. ":" .. row.key .. ":" .. tostring(row.count) .. ":" .. tostring(row.target)
        .. ":" .. tostring(row.leftover) .. ":" .. tostring(row.stock_kind or "")
    end
  end
  return table.concat(parts, "|")
end

local function default_plan_choice(building, plan_ids)
  if building.factory_index then
    for _, id in ipairs(plan_ids) do
      if id == building.factory_index then return id end
    end
  end
  for _, id in ipairs(plan_ids) do
    local f = storage.factories[id]
    if f and not f.validation_error and Factories.allowed_on_surface(f, building.entity.surface) then
      return id
    end
  end
  return plan_ids[1]
end

local function sync_plan_dropdown(view, building, player)
  local rev = storage.management_revision or 0
  local bound_id = building.factory_index
  local query = view.plan_search.text
  if view.plan_revision == rev and view.plan_bound_id == bound_id and view.plan_query == query then
    return
  end
  local searching = query:find("%S") ~= nil
  local plan_ids = Management.plan_ids(player, query)
  local items = {}
  for _, id in ipairs(plan_ids) do
    local f = storage.factories[id]
    local key = id == bound_id and "super-factory-panel.plan-option-current" or "super-factory-panel.plan-option"
    items[#items+1] = {key, f.index, f.revision, f.export.name, plan_location_caption(f)}
  end
  local selected_index = index_of(plan_ids, view.selected_plan_id)
  if #plan_ids == 0 then
    items[1] = {searching and "super-factory-management.no-matching-plans" or "super-factory-panel.no-plans-option"}
  elseif not selected_index then
    if not searching then
      selected_index = index_of(plan_ids, default_plan_choice(building, plan_ids))
    elseif #plan_ids == 1 then
      selected_index = 1
    else
      table.insert(plan_ids, 1, false)
      table.insert(items, 1, {"super-factory-management.choose-plan"})
    end
  end

  view.plan_dropdown.items = items
  view.plan_dropdown.selected_index = selected_index or 1
  view.plan_dropdown.enabled = #plan_ids > 0
  view.plan_ids = plan_ids
  view.selected_plan_id = plan_ids[view.plan_dropdown.selected_index] or nil
  view.plan_query = query
  view.plan_searching = searching
  view.plan_revision = rev
  view.plan_bound_id = bound_id
end

local function update_binding_feedback(view)
  if not valid(view.binding_feedback) then return end
  if view.feedback_text then
    view.binding_feedback.visible = true
    view.binding_feedback.caption = view.feedback_text
    view.binding_feedback.style.font_color = view.feedback_ok and ok_colour or warning_colour
  else
    view.binding_feedback.visible = false
  end
end

local function primary_output_caption(definition, work)
  local product = definition.products[1] or definition.byproducts[1]
  if not product then return "—", "—" end
  local key = Statistics.key(product)
  local rate = 0
  for _, output in ipairs(work.outputs) do
    if Statistics.key(output) == key then
      rate = rate + (definition.products[1] and output.target_rate or output.rate)
    end
  end
  local icon = "[img=" .. product.type .. "/" .. product.name .. "] "
  return {"", icon, Numbers.compact(rate * 60)}, {"", icon, Numbers.detail(rate * 60)}
end

-- Only stock and production state need frequent updates. Keep the candidate's
-- formatted batch preview until the plan, target layout, parameters or bar changes.
local function binding_preview(view,building,candidate)
  local bar,slots=Mode.input_bar(building)
  local output_inventory=not building.is_ghost and building.output_inventory
  local output_bar=valid(output_inventory) and output_inventory.get_bar()
  local output_slots=valid(output_inventory) and #output_inventory
  local cache=view.binding_preview_cache
  if cache and cache.building_id==building.index and cache.plan_id==candidate.index and cache.base==candidate.crafting
    and cache.bound==building.factory_index and cache.source==building.operating_parameters
    and cache.module_revision==building.module_revision
    and cache.reference==building.binding_reference and cache.factory_new==building.factory_new
    and cache.bar==bar and cache.slots==slots and cache.output_bar==output_bar and cache.output_slots==output_slots
    and cache.kind==building.fluid_port_layout and cache.compact==building.compact_fluid_ports then
    return cache
  end
  local parameters=Buildings.parameters_for_binding(building,candidate)
  local work,layout,inputs,outputs=Mode.prepare_for_building(building,candidate,parameters)
  cache={building_id=building.index,plan_id=candidate.index,base=candidate.crafting,
    bound=building.factory_index,source=building.operating_parameters,reference=building.binding_reference,
    module_revision=building.module_revision,
    factory_new=building.factory_new,bar=bar,slots=slots,
    output_bar=output_bar,output_slots=output_slots,kind=building.fluid_port_layout,compact=building.compact_fluid_ports}
  if not work then
    cache.reason=layout
    if inputs then cache.tooltip=Ports.capacity_caption(building,inputs,outputs) end
  else
    local slot_text={"super-factory-panel.slots-fixed",layout.required_slots,layout.input_limit}
    local output_slots_text={"super-factory-panel.slots-fixed",layout.output_slots,layout.output_limit}
    local output,detailed_output=primary_output_caption(candidate.definition,work)
    local ports=Ports.capacity_caption(building,inputs,outputs)
    local function summary(rate,power)
      return {"",{"super-factory-panel.preview-ok",candidate.index,candidate.revision,
        rate,slot_text,output_slots_text,power,Mode.multiplier(parameters)},"\n",ports}
    end
    cache.caption=summary(output,Numbers.power(work.power))
    cache.tooltip=summary(detailed_output,Numbers.detail(work.power).." W")
  end
  view.binding_preview_cache=cache
  return cache
end

function Information.remember_binding(view,building)
  view.binding_snapshot={target=building.index,plan=building.factory_index,source=building.operating_parameters,
    module_revision=building.module_revision}
end

function Information.binding_changed(view,building)
  local snapshot=view.binding_snapshot
  local changed=not snapshot or snapshot.target~=building.index or snapshot.plan~=building.factory_index
    or snapshot.source~=building.operating_parameters or snapshot.module_revision~=building.module_revision
  if changed then Information.remember_binding(view,building) end
  return changed
end

function Information.show_binding_preview(view,building,candidate,button,empty_caption)
  local label=view.plan_preview
  if not candidate then
    label.caption=empty_caption
    label.tooltip=""
    label.style.font_color=warning_colour
    button.enabled=false
    return
  end
  local current=candidate.index==building.factory_index and not building.factory_new
  local reason=candidate.validation_error
  if not reason and candidate.force_index~=building.entity.force.index then
    reason={"super-factory-plan.wrong-force"}
  elseif not reason and not Factories.allowed_on_surface(candidate,building.entity.surface) then
    reason={"super-factory-ui.wrong-location"}
  end
  local preview
  if not reason then
    preview=binding_preview(view,building,candidate)
    reason=preview.reason
  end
  label.tooltip=preview and preview.tooltip or ""
  if reason then
    local key=current and "super-factory-panel.preview-bound-warning" or "super-factory-panel.preview-invalid"
    label.caption={key,candidate.index,candidate.revision,reason}
    label.style.font_color=warning_colour
    button.enabled=current
  elseif not current and not building.is_ghost and not Crafter.can_change_plan(building) then
    label.caption={"",preview.caption,"\n",{"super-factory-panel.preview-busy-note"}}
    label.style.font_color=warning_colour
    button.enabled=false
  else
    label.caption=preview.caption
    label.style.font_color=muted_colour
    button.enabled=true
  end
end

local function update_binding_preview(view, building)
  update_binding_feedback(view)
  if not valid(view.binding_flow) or not view.binding_flow.visible then return end
  local is_bound=building.factory_index~=nil
  view.bind_button.caption={is_bound and "super-factory-panel.apply-rebind" or "super-factory-panel.apply-bind"}
  view.unbind_button.visible=is_bound
  view.manage_plans_button.visible=not view.plan_searching and #view.plan_ids==0
  local candidate=view.selected_plan_id and storage.factories[view.selected_plan_id]
  local empty=view.plan_searching and "" or {"super-factory-panel.no-plans-hint"}
  Information.show_binding_preview(view,building,candidate,view.bind_button,empty)
end

local function update_filter_bar(view, snapshot)
  if not valid(view.filter_bar) then return end
  local fluid_mode = view.editing_fluid_ports == true
  local fluid_caption = {fluid_mode and "super-factory-fluid-ports.back" or "super-factory-fluid-ports.title"}
  local fluid_warn = snapshot.status == "fluid-port-unconfigured" or snapshot.status == "fluid-disconnected"
    or snapshot.status == "fluid-output-full" or snapshot.status == "fluid-output-conflict"
    or snapshot.status == "fluid-port-ambiguous"
  view.fluid_button.caption = fluid_warn and {"", "[img=utility/warning_icon] ", fluid_caption} or fluid_caption
  view.fluid_button.toggled = fluid_mode

  view.filter_bar.visible = snapshot.configured and not view.editing_multiplier
  if not view.filter_bar.visible then return end

  local equip_ready = 0
  for _, row in ipairs(snapshot.equipment) do
    if row.satisfied >= row.needed then equip_ready = equip_ready + 1 end
  end
  local equip_total = #snapshot.equipment
  local tab = view.active_tab or "all"

  view.tab_buttons.all.toggled = (not fluid_mode) and tab == "all"
  view.tab_buttons.products.toggled = (not fluid_mode) and tab == "products"
  view.tab_buttons.ingredients.toggled = (not fluid_mode) and tab == "ingredients"
  view.tab_buttons.equipment.toggled = (not fluid_mode) and tab == "equipment"

  view.tab_buttons.products.caption = {"super-factory-panel.tab-products", #snapshot.products}
  view.tab_buttons.ingredients.caption = {"super-factory-panel.tab-ingredients", #snapshot.ingredients}
  view.tab_buttons.equipment.caption = {
    equip_ready < equip_total and "super-factory-panel.tab-equipment-warn" or "super-factory-panel.tab-equipment",
    equip_ready, equip_total,
  }
end

local function input_shortfall(row, snapshot)
  if row.stock_kind ~= "fluid-input" then
    return row.shortfall
  end
  -- A small pipe network can refill while the cycle runs. Use the production
  -- blocker and count the fluid already withdrawn at an eligible temperature.
  if snapshot.highlights[row.key]
    and (snapshot.status == "missing-ingredient" or snapshot.status == "fluid-temperature") then
    return Crafter.input_gap(row.per_batch,row.current,row.buffered)
  end
  return 0
end

local function update(view, building)
  local player = game.get_player(view.player_index)
  if not player then return false end
  if not valid(view.multiplier_toggle) or not valid(view.info) then
    Information.on_display_changed{player_index=view.player_index}
    return true
  end
  local snapshot = Information.snapshot(building,view.editing_multiplier)
  if not snapshot then return false end

  if view.observed_factory_index ~= building.factory_index then
    view.observed_factory_index = building.factory_index
    if building.factory_index then
      view.selected_plan_id = building.factory_index
    end
  end
  if not snapshot.configured then view.editing_multiplier=false end

  local key = layout_key(view, snapshot, building)
  local requirements=view.editing_fluid_ports and view.fluid_requirements
  local factory=requirements and storage.factories[building.factory_index]
  if not view.rows or view.layout_key~=key or requirements and
    (requirements.parameters~=building.operating_parameters or requirements.base~=(factory and factory.crafting)) then
    build_contents(view, snapshot, building)
    view.layout_key = key
  end
  if view.editing_multiplier then Information.check_multiplier_editor(view.multiplier_editor,building) end

  local cache = view.cache or {}
  if cache.engine_revision~=6 then cache={engine_revision=6} end
  view.cache = cache

  if view.fluid_fields then
    local available=Ports.available(building)
    local connections=Ports.connections(building,view.fluid_names)
    for index,field in pairs(view.fluid_fields) do
      local name=(building.fluid_outputs or {})[tostring(index)]
      local status=name and (not available[name] and "unused" or connections.errors[name] or "connected")
      field.status.caption=status and {"super-factory-fluid-ports."..status} or ""
      field.status.style.font_color=status=="connected" and normal_colour or warning_colour
    end
  end

  local factory = storage.factories[building.factory_index]
  if snapshot.name then
    local caption = snapshot.name
    if type(caption) ~= "string" or not caption:match("^%s*%[[%a%-]+=") then
      local product = Factories.primary_product(factory)
      local sprite = product and item_sprite(product) or "item/blueprint"
      caption = {"", "[img=" .. sprite .. "] ", caption}
    end
    set_caption_if_changed(view.plan, cache, "plan", caption)
    view.plan.tooltip = {"super-factory-panel.plan-bound", snapshot.name, snapshot.factory_index, snapshot.plan_revision or 1}
    view.plan.style.font_color = normal_colour
  else
    set_caption_if_changed(view.plan, cache, "plan", {"super-factory-panel.plan-unbound"})
    view.plan.tooltip = ""
    view.plan.style.font_color = warning_colour
  end

  if factory and factory.validation_error then
    view.plan_warning.caption = factory.validation_error
    view.plan_warning.visible = true
  else
    view.plan_warning.caption = ""
    view.plan_warning.visible = false
  end

  local identity_caption = {
    "super-factory-panel.identity-line",
    snapshot.building_index,
    snapshot.location,
    snapshot.coords,
    building_spec(building),
    snapshot.mode_caption,
  }
  local info_tip = {"", identity_caption, "\n", snapshot.mode_help}
  local info_key = caption_fingerprint(info_tip)
  if cache.info ~= info_key then
    cache.info = info_key
    view.info.tooltip = info_tip
  end

  local status_caption=Information.status_caption(building)
  local status_key = snapshot.status .. "/" .. caption_fingerprint(status_caption)
  if cache.status_key ~= status_key then
    cache.status_key = status_key
    local status_icon = snapshot.status == "working" and "status_working"
      or (snapshot.status == "paused" and "status_inactive"
      or ((snapshot.status == "no-power" or snapshot.status == "invalid-plan" or snapshot.status == "invalid-mode")
        and "status_not_working" or "status_yellow"))
    view.status.caption = {"", "[img=utility/" .. status_icon .. "] ", status_caption}
    view.status.style.font_color = snapshot.status == "working" and ok_colour
      or (snapshot.status == "paused" and muted_colour or warning_colour)
  end

  if view.pause_button and view.pause_button.valid then
    local paused = building.paused and true or false
    if cache.paused ~= paused or cache.configured ~= snapshot.configured then
      cache.paused = paused
      cache.configured = snapshot.configured
      view.pause_button.caption = paused and {"super-factory-panel.resume"} or {"super-factory-panel.pause"}
      view.pause_button.enabled = snapshot.configured
      view.pause_button.style = (paused and snapshot.configured) and "super_factory_panel_green" or "super_factory_panel_action"
      view.pause_button.style.minimal_width = 0
      view.pause_button.tooltip = paused and {"super-factory-panel.resume-tooltip"} or {"super-factory-panel.pause-tooltip"}
    end
  end

  if view.stop_button and view.stop_button.valid then
    local finishing = building.production and building.production.stop_after_cycle == true
    view.stop_button.visible = snapshot.configured and not building.paused
    view.stop_button.enabled = snapshot.configured and not finishing
    view.stop_button.caption = {finishing and "super-factory-panel.finishing-short" or "super-factory-panel.finish-stop"}
  end
  view.multiplier_toggle.visible=snapshot.configured
  view.multiplier_toggle.caption=snapshot.mode_caption
  view.multiplier_toggle.toggled=view.editing_multiplier==true
  view.batch_note.visible=snapshot.pending_change==true
  if view.batch_note.visible then
    set_caption_if_changed(view.batch_note,cache,"batch-note",snapshot.mode_help)
  end

  if view.settle_button and view.settle_description then
    local settlement=Crafter.settlement(building)
    if not Crafter.same_settlement(view.confirm_settle,settlement) then view.confirm_settle=nil end
    view.settle_button.visible=settlement~=nil
    view.settle_button.caption={view.confirm_settle and "super-factory-panel.confirm-settle"
      or "super-factory-panel.settle-unavailable"}
    view.settle_description.visible=view.confirm_settle~=nil
    if view.confirm_settle then
      local work=settlement.cycle and settlement.cycle.work or 0
      set_caption_if_changed(view.settle_description,cache,"settlement",
        {"super-factory-panel.settle-description",building.index,settlement.plan or "—",
          settlement.revision or "—",string.format("%.3f",work),
          {"super-factory-panel.settle-"..settlement.action},settlement.detail or "",
          #settlement.balances})
    end
  end

  local show_binding = (not snapshot.configured) or (view.binding_open == true)
  local prev_binding_vis = view.binding_flow.visible
  local prev_feedback_vis = view.binding_feedback.visible
  local prev_metrics_vis = view.metrics_flow.visible
  local prev_filter_vis = view.filter_bar.visible

  view.toggle_bind_button.visible = snapshot.configured
  view.toggle_bind_button.caption = {view.binding_open and "super-factory-panel.collapse-bind" or "super-factory-panel.change-plan"}
  view.binding_flow.visible = show_binding
  if show_binding then
    sync_plan_dropdown(view, building, player)
  end
  update_binding_preview(view, building)

  view.metrics_flow.visible = snapshot.configured and not view.editing_fluid_ports and not view.editing_multiplier
  update_filter_bar(view, snapshot)

  if prev_binding_vis ~= view.binding_flow.visible
    or prev_feedback_vis ~= view.binding_feedback.visible
    or prev_metrics_vis ~= view.metrics_flow.visible
    or prev_filter_vis ~= view.filter_bar.visible then
    update_body_height(view, player)
    if not view.switching and valid(view.frame) then view.frame.force_auto_center() end
  end

  if cache.progress ~= snapshot.progress then
    cache.progress = snapshot.progress
    view.progress.value = snapshot.progress
  end
  if cache.work_sec ~= snapshot.work_seconds or cache.cycle_dur ~= snapshot.cycle_duration then
    cache.work_sec = snapshot.work_seconds
    cache.cycle_dur = snapshot.cycle_duration
    local work, duration = format_progress_seconds(snapshot.work_seconds, snapshot.cycle_duration)
    view.progress_text.caption = {"super-factory-panel.progress", work, duration}
    local tip = {"super-factory-panel.progress-tooltip", Numbers.detail(snapshot.work_seconds), Numbers.detail(snapshot.cycle_duration)}
    view.progress_text.tooltip = tip
    view.progress.tooltip = tip
  end
  if cache.batches ~= snapshot.batches then
    cache.batches = snapshot.batches
    view.batches.caption = {"super-factory-panel.batches", format_elapsed_time(snapshot.batches)}
    view.batches.tooltip = {"super-factory-panel.batches-tooltip", Numbers.detail(snapshot.batches)}
  end

  local power_current, power_max = read_power_draw(building, snapshot.power)
  if view.power_bar and view.power_bar.valid then
    local bar_value = power_max > 0 and math.min(1, power_current / power_max) or 0
    if cache.power_bar ~= bar_value then
      cache.power_bar = bar_value
      view.power_bar.value = bar_value
    end
    local power_low = power_max > 0 and not building.paused and bar_value < 0.99
    if cache.power_low ~= power_low then
      cache.power_low = power_low
      view.power_bar.style.color = power_low and warning_colour or {r=0.35, g=0.78, b=0.95}
    end
    if cache.power_cur ~= power_current or cache.power_max ~= power_max or cache.target_power~=snapshot.target_power then
      cache.power_cur = power_current
      cache.power_max = power_max
      cache.target_power = snapshot.target_power
      local power_text = Numbers.power_pair(power_current, power_max)
      view.power_value.caption = power_text
      local tip = {"super-factory-panel.power-tooltip", power_text, snapshot.has_target and Numbers.power(snapshot.target_power) or "—"}
      view.power_bar.tooltip = tip
      view.power_label.tooltip = tip
      view.power_value.tooltip = tip
    end
  end

  -- Map snapshot rows once; widgets keep a stable kind so we do not rebuild keys each pass.
  local by_key = {}
  for _, row in ipairs(snapshot.equipment) do by_key[row.key .. "/equipment"] = row end
  for _, row in ipairs(snapshot.ingredients) do by_key[row.key .. "/ingredients"] = row end
  for _, row in ipairs(snapshot.products) do by_key[row.key .. "/products"] = row end

  for _, widgets in ipairs(view.rows) do
    local kind = widgets.kind
    local row = by_key[widgets.row.key .. "/" .. kind]
    if row and widgets.equipment_amount then
      update_equipment_amount(widgets, row)
    elseif row then
      local colour = snapshot.highlights[row.key] and warning_colour or normal_colour
      local wcache = widgets.cache
      if wcache.colour ~= colour then
        wcache.colour = colour
        widgets.label.style.font_color = colour
      end
      if widgets.current then
        local tip
        if row.stock_kind=="fluid-input" then
          tip={"super-factory-panel.fluid-input-stock",Numbers.detail(row.current),Numbers.detail(row.unusable),Numbers.detail(row.buffered)}
        elseif row.stock_kind=="fluid-output" then
          tip={"super-factory-panel.fluid-output-tooltip",Numbers.detail(row.pending)}
        elseif kind == "products" then
          tip = {"super-factory-panel.output-stock-tooltip", Numbers.detail(row.current)}
          if row.pending>0 then
            tip={"",tip,"\n",{"super-factory-panel.pending",Numbers.detail(row.pending)}}
          end
        else
          tip = {"super-factory-panel.item-batch-stock",Numbers.detail(row.per_batch),
            Numbers.detail(row.current),Numbers.detail(row.buffered),Numbers.detail(row.shortfall)}
          if row.settled then tip={"",tip,"\n",{"super-factory-panel.item-batch-settled"}} end
        end
        local gap = kind == "ingredients" and input_shortfall(row, snapshot) or 0
        local shortage = gap > 0
        if shortage and row.stock_kind == "fluid-input" then
          tip = {"", tip, "\n", {"super-factory-panel.fluid-input-shortage", Numbers.detail(gap)}}
        end
        set_number_label(widgets.current, wcache, "current", row.current, shortage and shortage_colour or colour, tip, shortage)
      end
      if widgets.total then
        set_number_label(widgets.total, wcache, "total", row.total, nil,
          {"super-factory-panel.total-tooltip", Numbers.detail(row.total)})
      end
    end
  end
  return true
end

function Information.close(player_index)
  local view = views()[player_index]
  if not view then return end
  storage.information_views[player_index] = nil
  Ports.clear_markers(view.port_markers)
  if valid(view.frame) then view.frame.destroy() end
  if valid(view.return_frame) then view.return_frame.destroy() end
  sync_timer()
end

function Information.show(player, building, preserve)
  if not valid(building.entity) or building.entity.force.index~=player.force.index then return end
  if Management then Management.close(player.index) end
  Buildings.clear_fulfilled_requests(building)
  Buildings.localise_labels(building)
  Output.ensure_marker(building)
  Information.close(player.index)
  storage.information_views = storage.information_views or {}

  local width = panel_dimensions(player)
  local inner_w = width - 24
  local body_inner_w = inner_w - 28
  local half_w = math.floor((inner_w - 8) / 2)

  local frame = player.gui.screen.add{type="frame", name=frame_name, direction="vertical"}
  frame.auto_center = true
  frame.style.width = width
  frame.style.padding = 10

  local view = {
    building_index = building.index,
    player_index = player.index,
    mode = "panel",
    frame = frame,
    switching = true,
    inner_w = inner_w,
    body_inner_w = body_inner_w,
    binding_open = preserve and preserve.binding_open or false,
    selected_plan_id = preserve and preserve.selected_plan_id or building.factory_index,
    active_tab = preserve and preserve.active_tab or "all",
    editing_fluid_ports = preserve and preserve.editing_fluid_ports or false,
    editing_multiplier = preserve and preserve.editing_multiplier or false,
    multiplier_draft = preserve and preserve.multiplier_draft,
    module_choice = preserve and preserve.module_choice,
    feedback_ok = preserve and preserve.feedback_ok or nil,
    feedback_text = preserve and preserve.feedback_text or nil,
    observed_factory_index = building.factory_index,
  }
  storage.information_views[player.index] = view
  if preserve and preserve.binding_snapshot and preserve.binding_snapshot.target==building.index then
    view.binding_snapshot=preserve.binding_snapshot
  else
    Information.remember_binding(view,building)
  end

  -- Titlebar: identifies the exact map building #ID with quick jump to Overview and close button.
  local titlebar = frame.add{type="flow", direction="horizontal"}
  titlebar.style.vertical_align = "center"
  titlebar.style.horizontally_stretchable = true
  titlebar.add{type="label", caption={"super-factory-panel.window-title", building.index}, style="frame_title", ignored_by_interaction=true}
  local drag = titlebar.add{type="empty-widget", style="draggable_space_header"}
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  drag.drag_target = frame
  add_compact_button(titlebar, {
    caption={"super-factory-panel.open-overview"}, tooltip={"super-factory-panel.open-overview-tip"},
    tags={action=mod_prefix .. "information-management"}})
  view.info = titlebar.add{type="sprite", sprite="info"}
  view.info.style.left_margin = 4
  view.info.style.right_margin = 4
  titlebar.add{type="sprite-button", sprite="utility/close", style="frame_action_button",
    tooltip={"super-factory-panel.close"}, tags={action=mod_prefix .. "information-close"}}

  local summary = frame.add{type="frame", style="inside_shallow_frame_with_padding", direction="vertical"}
  summary.style.padding = 8
  summary.style.top_margin = 4
  summary.style.horizontally_stretchable = true

  local status_row = summary.add{type="flow", direction="horizontal"}
  status_row.style.vertical_align = "center"
  status_row.style.horizontally_stretchable = true
  status_row.style.horizontal_spacing = 4
  view.status = make_label(status_row, "")
  view.status.style.font = "default-semibold"
  view.status.style.maximal_width = inner_w - 218
  view.status.style.single_line = false
  local status_spacer = status_row.add{type="empty-widget"}
  status_spacer.style.horizontally_stretchable = true
  view.pause_button = add_compact_button(status_row, {
    caption=building.paused and {"super-factory-panel.resume"} or {"super-factory-panel.pause"},
    tooltip=building.paused and {"super-factory-panel.resume-tooltip"} or {"super-factory-panel.pause-tooltip"},
    tags={action=mod_prefix .. "information-toggle-pause"},
  })
  view.stop_button = add_compact_button(status_row, {
    caption={"super-factory-panel.finish-stop"},
    tooltip={"super-factory-panel.finish-stop-help"},
    tags={action=mod_prefix .. "information-finish-stop"},
  })
  local divider = summary.add{type="line", direction="horizontal"}
  divider.style.horizontally_stretchable = true
  divider.style.top_margin = 4
  divider.style.bottom_margin = 4

  local plan_header = summary.add{type="flow", direction="horizontal"}
  plan_header.style.vertical_align = "center"
  plan_header.style.horizontally_stretchable = true
  plan_header.style.horizontal_spacing = 4
  view.plan = make_label(plan_header, "")
  view.plan.style.font = "default-bold"
  view.plan.style.maximal_width = inner_w - 236
  view.plan.style.single_line = true
  local plan_spacer = plan_header.add{type="empty-widget"}
  plan_spacer.style.horizontally_stretchable = true
  view.multiplier_toggle = add_compact_button(plan_header, {
    caption=Mode.caption(building.operating_parameters),
    tooltip=mode_text("edit"),
    tags={action=mod_prefix .. "information-toggle-multiplier"},
  })
  view.toggle_bind_button = add_compact_button(plan_header, {
    caption={"super-factory-panel.change-plan"},
    tags={action=mod_prefix .. "information-toggle-bind"},
  })
  view.plan_warning = make_label(summary, "")
  view.plan_warning.style.maximal_width = inner_w - 16
  view.plan_warning.style.single_line = false
  view.plan_warning.style.font_color = warning_colour
  view.plan_warning.visible = false
  view.batch_note = make_label(summary,"")
  view.batch_note.style.single_line=false
  view.batch_note.style.maximal_width=inner_w-16
  view.batch_note.style.font_color=muted_colour
  view.batch_note.visible=false

  view.settle_button = add_compact_button(frame, {
    caption={"super-factory-panel.settle-unavailable"},
    visible=false,
    tooltip={"super-factory-panel.settle-help"},
    tags={action=mod_prefix .. "information-settle"},
  })
  view.settle_button.style.top_margin = 4
  view.settle_description=make_label(frame,"")
  view.settle_description.style.single_line=false
  view.settle_description.style.maximal_width=inner_w-16
  view.settle_description.visible=false

  view.binding_flow = frame.add{type="frame", style="inside_shallow_frame_with_padding", direction="vertical"}
  view.binding_flow.style.padding = 8
  view.binding_flow.style.top_margin = 6
  view.binding_flow.style.horizontally_stretchable = true
  local binding_inner = view.binding_flow.add{type="flow", direction="vertical"}
  binding_inner.style.vertical_spacing = 6
  binding_inner.style.horizontally_stretchable = true
  view.plan_search = Management.plan_search_field(binding_inner, inner_w - 20, preserve and preserve.plan_query)
  view.plan_dropdown = binding_inner.add{
    type="drop-down",
    items={""},
    selected_index=1,
    tags={action=mod_prefix .. "information-plan-select"},
  }
  view.plan_dropdown.style.width = inner_w - 20
  view.plan_preview = make_label(binding_inner, "")
  view.plan_preview.style.font = "default-small"
  view.plan_preview.style.maximal_width = inner_w - 20
  view.plan_preview.style.single_line = false

  local bind_actions = binding_inner.add{type="flow", direction="horizontal"}
  bind_actions.style.horizontal_spacing = 6
  bind_actions.style.vertical_align = "center"
  view.bind_button = add_compact_button(bind_actions, {
    style="super_factory_panel_green",
    caption={"super-factory-panel.apply-bind"},
    tags={action=mod_prefix .. "information-bind"},
  })
  view.unbind_button = add_compact_button(bind_actions, {
    caption={"super-factory-panel.unbind"},
    tags={action=mod_prefix .. "information-unbind"},
  })
  view.manage_plans_button = add_compact_button(bind_actions, {
    caption={"super-factory-panel.open-plan-library"},
    visible=false,
    tags={action=mod_prefix .. "information-plans"},
  })
  view.binding_feedback = make_label(frame, "")
  view.binding_feedback.style.top_margin = 4
  view.binding_feedback.style.maximal_width = inner_w - 20
  view.binding_feedback.style.single_line = false
  view.binding_feedback.visible = false

  view.metrics_flow = frame.add{type="flow", direction="horizontal"}
  view.metrics_flow.style.horizontal_spacing = 8
  view.metrics_flow.style.top_margin = 6
  view.metrics_flow.style.horizontally_stretchable = true

  view.progress_text, view.batches, view.progress = make_metric(view.metrics_flow, half_w, "", 96, ok_colour)
  view.power_label, view.power_value, view.power_bar =
    make_metric(view.metrics_flow, half_w, {"super-factory-panel.power-label"}, 126, {r=0.35, g=0.78, b=0.95})

  -- Category filter bar above the scrollable table area.
  view.filter_bar = frame.add{type="flow", direction="horizontal"}
  view.filter_bar.style.horizontal_spacing = 4
  view.filter_bar.style.top_margin = 8
  view.filter_bar.style.vertical_align = "center"
  view.filter_bar.style.horizontally_stretchable = true
  view.tab_buttons = {
    all = add_compact_button(view.filter_bar, {
      style="super_factory_panel_filter",
      caption={"super-factory-panel.tab-all"}, tags={action=mod_prefix .. "information-tab", tab="all"}}),
    products = add_compact_button(view.filter_bar, {
      style="super_factory_panel_filter",
      caption={"super-factory-panel.tab-products", 0}, tags={action=mod_prefix .. "information-tab", tab="products"}}),
    ingredients = add_compact_button(view.filter_bar, {
      style="super_factory_panel_filter",
      caption={"super-factory-panel.tab-ingredients", 0}, tags={action=mod_prefix .. "information-tab", tab="ingredients"}}),
    equipment = add_compact_button(view.filter_bar, {
      style="super_factory_panel_filter",
      caption={"super-factory-panel.tab-equipment", 0, 0}, tags={action=mod_prefix .. "information-tab", tab="equipment"}}),
  }

  local body_frame = frame.add{type="frame", style="inside_deep_frame", direction="vertical"}
  body_frame.style.top_margin = 6
  body_frame.style.horizontally_stretchable = true
  view.body = body_frame.add{type="scroll-pane", style="naked_scroll_pane",
    horizontal_scroll_policy="never", vertical_scroll_policy="auto"}
  view.body.style.width = inner_w
  view.body.style.padding = 6

  -- Keep inventory and fluid port actions visible while scrolling the lists.
  local footer = frame.add{type="flow", direction="horizontal"}
  footer.style.horizontally_stretchable = true
  footer.style.top_margin = 8
  footer.style.horizontal_spacing = 6
  footer.style.vertical_align = "center"
  add_compact_button(footer, {
    caption={"super-factory-panel.open-inventory"},
    tooltip={"super-factory-panel.open-inventory-tooltip"},
    tags={action=mod_prefix .. "information-inventory"}})
  add_compact_button(footer, {
    caption={"super-factory-panel.open-output-inventory"},
    tooltip={"super-factory-panel.open-output-inventory-tooltip"},
    tags={action=mod_prefix .. "information-output-inventory"}})
  local footer_spacer = footer.add{type="empty-widget"}
  footer_spacer.style.horizontally_stretchable = true
  view.fluid_button = add_compact_button(footer, {
    caption={"super-factory-fluid-ports.title"},
    tags={action=mod_prefix .. "information-fluid-ports"}})

  view.cache = {}
  update_body_height(view, player)
  update(view, building)
  frame.force_auto_center()
  player.opened = frame
  view.switching = false
  sync_timer()
end

function Information.on_gui_opened(event)
  local view = views()[event.player_index]
  if view and (view.switching or view.mode == "inventory" and resolve(event.entity) == storage.buildings[view.building_index]) then return end
  local building = resolve(event.entity)
  if building then Information.show(game.get_player(event.player_index), building) end
end

function Information.on_gui_closed(event)
  local view = views()[event.player_index]
  if not view or view.switching then return end
  if event.element == view.frame or (view.mode == "inventory" and resolve(event.entity) == storage.buildings[view.building_index]) then
    Information.close(event.player_index)
  end
end

function Information.on_gui_click(event)
  -- A previous handler may have rebuilt the original factory list and destroyed this element.
  if not valid(event.element) then return end
  local action = event.element.tags.action
  if type(action)~="string" or (action:sub(1, #(mod_prefix .. "information-")) ~= (mod_prefix .. "information-")
    and action:sub(1,#(mod_prefix.."multiplier-"))~=(mod_prefix.."multiplier-")) then return end
  local view = views()[event.player_index]
  if not view or not valid(view.frame) or not contains(view.frame, event.element) then
    if not view or action ~= mod_prefix .. "information-return" then return end
  end
  local player = game.get_player(event.player_index)
  local building = storage.buildings[view.building_index]
  if not building or not valid(building.entity) or building.entity.force.index~=player.force.index then Information.close(player.index);return end
  if view.editing_multiplier and Information.click_multiplier(view.multiplier_editor,event.element,building) then return end

  if action==mod_prefix.."information-module-slot" then
    local index=event.element.tags.slot
    if event.button~=defines.mouse_button_type.left or view.mode~="panel" or player.opened~=view.frame
      or not view.module_buttons or view.module_buttons[index]~=event.element then return end
    local ok,reason=Modules.change(building,player,index,view.module_revision,view.factory_index,view.module_selector.elem_value)
    if ok then
      if not (building.production and building.production.cycle) then
        local factory=storage.factories[building.factory_index]
        if factory and not factory.validation_error then Buildings.restore_layout(building) end
        Scheduler.cancel_start(building.index)
        Scheduler.wake(building)
      end
      Information.refresh_building(building)
    else
      player.print(module_text(reason))
      update(view,building)
    end
    return
  elseif action==mod_prefix.."information-management" then
    Management.show(player,"buildings",building.index)
    return
  elseif action==mod_prefix.."information-plans" then
    Management.show(player,"plans")
    return
  elseif action==mod_prefix.."information-toggle-multiplier" and event.element==view.multiplier_toggle then
    view.editing_multiplier=not view.editing_multiplier
    if view.editing_multiplier then view.editing_fluid_ports=false;view.binding_open=false;view.feedback_text=nil end
    update(view,building)
    return
  elseif action==mod_prefix.."information-toggle-bind" then
    view.binding_open = not view.binding_open
    if view.binding_open then
      view.editing_multiplier=false
      Information.remember_binding(view,building)
      view.selected_plan_id = building.factory_index
      if view.plan_search then view.plan_search.text = "" end
      view.plan_revision = nil
      view.feedback_text = nil
    end
    update(view, building)
    return
  elseif (action==mod_prefix.."information-bind" or action==mod_prefix.."information-unbind")
    and Information.binding_changed(view,building) then
    view.feedback_ok=false
    view.feedback_text={"super-factory-panel.binding-stale"}
    update(view,building)
    return
  elseif action==mod_prefix.."information-bind" then
    local target_plan_id = view.selected_plan_id
    local cand = target_plan_id and storage.factories[target_plan_id]
    if not cand or cand.force_index ~= player.force.index then
      view.feedback_ok = false
      view.feedback_text = {"super-factory-management.not-owned"}
    elseif building.factory_index == target_plan_id and not building.factory_new then
      view.feedback_ok = true
      view.feedback_text = {"super-factory-panel.already-bound", building.index, cand.index, cand.revision}
      view.binding_open = false
    else
      local ok, reason = Buildings.set_factory_index(building, target_plan_id)
      if ok then
        Information.remember_binding(view,building)
        view.feedback_ok = true
        view.feedback_text = {"super-factory-panel.bind-success", building.index, cand.export.name, cand.index, cand.revision}
        view.binding_open = false
        view.layout_key = nil
      else
        view.feedback_ok = false
        view.feedback_text = reason or {"super-factory-management.binding-failed"}
        view.binding_open = true
      end
    end
    update(view, building)
    Information.refresh_building(building)
    return
  elseif action==mod_prefix.."information-unbind" then
    local ok, reason = Buildings.set_factory_index(building, nil)
    if ok then
      Information.remember_binding(view,building)
      view.feedback_ok = true
      view.feedback_text = {"super-factory-panel.unbind-success", building.index}
      view.binding_open = true
      view.layout_key = nil
    else
      view.feedback_ok = false
      view.feedback_text = reason or {"super-factory-management.binding-failed"}
    end
    update(view, building)
    Information.refresh_building(building)
    return
  elseif action==mod_prefix.."information-tab" then
    local tab = event.element.tags.tab
    if tab then
      view.active_tab = tab
      view.editing_fluid_ports = false
      view.layout_key = nil
      update(view, building)
    end
    return
  elseif action==mod_prefix.."information-locate-port" then
    local index=event.element.tags.port
    local field=view.fluid_fields and view.fluid_fields[index]
    local port=field and Ports.port(building,index)
    if port and field.locate==event.element then
      view.switching=true
      player.opened=nil
      Information.close(player.index)
      Ports.locate(building,port,player)
    end
    return
  elseif action==mod_prefix.."information-fluid-ports" then
    view.editing_multiplier=false
    view.editing_fluid_ports=not view.editing_fluid_ports
    view.layout_key = nil
    update(view,building)
    return
  elseif action == mod_prefix .. "information-inventory" or action == mod_prefix .. "information-output-inventory" then
    local target=action == mod_prefix .. "information-inventory" and building.entity or building.children.output
    if not valid(target) then player.print{"super-factory-ui.output-unavailable"};return end
    view.switching = true
    view.mode = "inventory"
    view.inventory_entity = target
    Ports.clear_markers(view.port_markers);view.port_markers=nil
    player.opened = target
    if valid(view.frame) then view.frame.destroy() end
    view.frame = nil
    local names={}
    for _,name in ipairs(mod.container_names_list) do names[#names+1]=name end
    for _,name in ipairs(mod.output_names_list) do names[#names+1]=name end
    view.return_frame = player.gui.relative.add{type="frame", name=return_name, direction="vertical", anchor={
      gui=defines.relative_gui_type.container_gui, position=defines.relative_gui_position.right, names=names}}
    view.return_frame.add{type="button", caption={"super-factory-panel.return-panel"}, tags={action=mod_prefix .. "information-return"}}
    Factories.on_gui_opened{player_index=player.index, entity=target}
    view.switching = false
  elseif action == mod_prefix .. "information-toggle-pause" then
    Buildings.toggle_paused(building)
    if view.mode == "panel" then update(view, building) end
  elseif action == mod_prefix .. "information-finish-stop" then
    Buildings.finish_then_pause(building)
    if view.mode == "panel" then update(view,building) end
  elseif action==mod_prefix.."information-settle" and event.element==view.settle_button and view.settle_description then
    if type(view.confirm_settle)=="table" then
      if Crafter.apply_settlement(building,view.confirm_settle) then Scheduler.wake(building) end
      view.confirm_settle=nil
    else
      view.confirm_settle=Crafter.settlement(building)
    end
    update(view,building)
  elseif action == mod_prefix .. "information-return" then
    view.switching=true
    Information.show(player, building)
  elseif action == mod_prefix .. "information-close" then
    view.switching=true
    player.opened=nil
    Information.close(player.index)
  end
end

function Information.on_multiplier_changed(event)
  local view=views()[event.player_index]
  if not view or not view.editing_multiplier or not valid(view.frame) then return end
  local player=game.get_player(event.player_index)
  local building=storage.buildings[view.building_index]
  if player and building and valid(building.entity) and building.entity.force.index==player.force.index then
    Information.multiplier_edited(view.multiplier_editor,event.element,building)
  end
end

function Information.on_plan_search(event)
  local view = views()[event.player_index]
  if not view or event.element ~= view.plan_search or not view.binding_flow.visible then return end
  local player = game.get_player(event.player_index)
  local building = storage.buildings[view.building_index]
  if not player or not building or not valid(building.entity) or building.entity.force.index ~= player.force.index then return end
  view.feedback_text = nil
  sync_plan_dropdown(view, building, player)
  update_binding_preview(view, building)
end

function Information.on_selection(event)
  local element=event.element
  if not valid(element) then return end
  local view=views()[event.player_index]
  local player=game.get_player(event.player_index)
  local building=view and storage.buildings[view.building_index]
  if not building or not valid(building.entity) or not player or player.force.index~=building.entity.force.index then return end
  if not valid(view.frame) or not contains(view.frame, element) then return end

  if element.tags.action==mod_prefix.."information-plan-select" and element==view.plan_dropdown then
    Information.remember_binding(view,building)
    view.selected_plan_id = view.plan_ids and view.plan_ids[element.selected_index] or nil
    view.feedback_text = nil
    update_binding_preview(view, building)
    return
  end

  if element.tags.action~=mod_prefix.."information-fluid-port" then return end
  local index=element.tags.port
  local field=view.fluid_fields and view.fluid_fields[index]
  if not field or field.selector~=element then return end
  local name=view.fluid_names[element.selected_index-1]
  local ok,reason=Ports.set(building,index,name,view.fluid_revision)
  if not ok then player.print(reason) end
  view.layout_key=nil
  Information.refresh_building(building)
end

function Information.on_display_changed(event)
  local view=views()[event.player_index]
  local player=game.get_player(event.player_index)
  if not view or not player then return end
  local building=storage.buildings[view.building_index]
  if not building or not valid(building.entity) or building.entity.force.index~=player.force.index then
    Information.close(player.index)
    return
  end
  if view.mode=="panel" and valid(view.frame) then
    local choice=view.module_choice
    if valid(view.module_selector) then choice=view.module_selector.elem_value end
    Information.show(player, building, {
      binding_open = view.binding_open,
      binding_snapshot = view.binding_snapshot,
      selected_plan_id = view.selected_plan_id,
      plan_query = view.plan_search and view.plan_search.text,
      active_tab = view.active_tab,
      editing_fluid_ports = view.editing_fluid_ports,
      editing_multiplier = view.editing_multiplier,
      multiplier_draft = Information.multiplier_draft(view.multiplier_editor),
      module_choice = choice,
      feedback_ok = view.feedback_ok,
      feedback_text = view.feedback_text,
    })
  end
end

function Information.refresh_building(building)
  if not building then return end
  for player_index, view in pairs(views()) do
    if view.building_index == building.index and view.mode == "panel" and valid(view.frame) then
      local player=game.get_player(player_index)
      if not player or not valid(building.entity) or player.force.index~=building.entity.force.index
        or not update(view, building) then Information.close(player_index) end
    end
  end
end

function Information.on_nth_tick()
  -- Only open views are registered; closed panels unregister the timer via sync_timer.
  for player_index, view in pairs(views()) do
    local player = game.get_player(player_index)
    local building = storage.buildings[view.building_index]
    local expected = view.mode == "panel" and view.frame or view.inventory_entity
    if not player or player.connected == false or not building or not valid(building.entity)
      or building.entity.force.index~=player.force.index or player.opened ~= expected then
      Information.close(player_index)
    else
      Buildings.clear_fulfilled_requests(building)
      Buildings.localise_labels(building)
      -- Inventory mode keeps the view alive but skips caption/GUI rebuilds.
      if view.mode == "panel" and not update(view, building) then Information.close(player_index) end
    end
  end
end

function Information.on_load()
  -- Read-only during on_load; only conditional event registration is restored.
  sync_timer()
end

function Information.initialize()
  for player_index in pairs(views()) do Information.close(player_index) end
  storage.information_views = {}
  storage.information_targets = {}
  for _, building in pairs(storage.buildings) do Information.register_building(building) end
  sync_timer()
end

return Information
