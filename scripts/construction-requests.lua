local Requests = {}
local interval, batch_limit, sample_limit = 60, 64, 16

local function required(building)
  local factory = storage.factories[building.factory_index]
  if not factory or factory.validation_error then return nil end
  local prepared = factory.crafting or Crafter.prepare_factory(factory)
  if prepared.invalid then return nil end
  return prepared.buildings_map, factory.export, building.applied_equipment_scale or 1
end
local function key(item) return (item.quality or "normal") .. " " .. item.name end
local function set_blocked_item(building, item)
  local previous=building.construction_blocked_item
  if previous == item then return end
  building.construction_blocked_item=item
  if (previous or item) and Buildings and Buildings.set_status
    and building.entity and building.entity.valid
    and building.line_3 and building.line_3.valid ~= false
    and building.line_4 and building.line_4.valid ~= false then
    Buildings.set_status(building, {"super-factory-ui.missing-equipment"})
  end
end

local function inventory_count(inventory, item)
  if not inventory then return 0 end
  if not item.quality or item.quality == "normal" then return inventory.get_item_count(item.name) end
  return inventory.get_item_count{name=item.name, quality=item.quality}
end

local function slot_space(inventory, slot, item, stack_size)
  local stack = inventory and inventory[slot]
  if not stack or not stack.valid_for_read then return stack_size end
  local name, quality = stack.name, stack.quality.name
  if name == item.name and quality == (item.quality or "normal") then return math.max(0, stack_size - stack.count) end
  return 0, name, quality
end

-- Save adjacent identical capacities as a range. An empty 50,000-slot request
-- for one machine therefore needs only one range to monitor slot rearrangements.
local function observe_slot(watch, slot, item, stack_size, space)
  local ranges = watch.ranges
  local last = ranges[#ranges]
  if last and last.last + 1 == slot and last.item == item and last.space == space then
    last.last = slot
  else
    ranges[#ranges+1] = {first=slot, last=slot, item=item, stack_size=stack_size, space=space}
  end
  watch.slots = watch.slots + 1
end

-- These are the zero-based chest ranges assigned to equipment, in the same
-- order as the input filters. The same module may also have a separate raw-material range.
local function reservation_layout(building, requirements, export, scale)
  local layout = building.construction_request_layout
  if layout and layout.requirements == requirements and layout.export == export and layout.scale == scale then return layout end
  if not export then return nil end
  layout = {requirements=requirements, export=export, scale=scale, ordered={}, by_item={}}
  local offset = 0
  for _, group in ipairs({export.entities, export.modules}) do
    for _, item in ipairs(group) do
      if item.type == "item" then
        local id, stack_size = key(item), prototypes.item[item.name].stack_size
        local last = offset + math.ceil(item.count * scale / stack_size)
        if last > offset then
          local range = {id=id, first=offset, last=last-1, stack_size=stack_size}
          layout.ordered[#layout.ordered+1] = range
          local ranges = layout.by_item[id] or {}
          layout.by_item[id] = ranges
          ranges[#ranges+1] = range
        end
        offset = last
      end
    end
  end
  return layout
end

local function allocate(building, requirements, export, scale)
  local inventory = building.inventory
  local layout = reservation_layout(building, requirements, export, scale)
  local watch = {requirements=requirements, layout=layout, inventory=inventory,
    size=inventory and #inventory, stock={}, obstructions={}, requested={}, ranges={}, slots=0}
  local plan, entries, missing = {}, {}, {}
  for id, item in pairs(requirements) do
    watch.stock[id] = inventory_count(inventory, item)
    missing[id] = math.max(0, item.count * scale - watch.stock[id])
  end

  for _, range in ipairs(layout.ordered) do
    local id, stack_size = range.id, range.stack_size
    local item = requirements[id]
    for slot = range.first + 1, math.min(range.last + 1, watch.size or range.last + 1) do
      if missing[id] <= 0 then break end
      local space, other_name, other_quality = slot_space(inventory, slot, item, stack_size)
      if inventory then observe_slot(watch, slot, item, stack_size, space) end
      if other_name then
        local other_id = other_quality .. " " .. other_name
        if not requirements[other_id] and not watch.obstructions[other_id] then
          local other = {name=other_name, quality=other_quality}
          other.count = inventory_count(inventory, other)
          watch.obstructions[other_id] = other
        end
      end
      local amount = math.min(missing[id], space)
      if amount > 0 then
        if not entries[id] then
          entries[id] = {id={name=item.name, quality=item.quality or "normal"}, items={in_inventory={}}}
          plan[#plan+1] = entries[id]
        end
        local positions = entries[id].items.in_inventory
        positions[#positions+1] = {inventory=defines.inventory.chest, stack=slot-1, count=amount}
        missing[id] = missing[id] - amount
      end
    end
  end
  local blocked_id
  for id, remaining in pairs(missing) do
    local assigned = requirements[id].count * scale - watch.stock[id] - remaining
    if assigned > 0 then watch.requested[id] = assigned end
    if remaining > 0 and (not blocked_id or id < blocked_id) then blocked_id=id end
  end
  return plan, blocked_id ~= nil, blocked_id and requirements[blocked_id], watch
end

function Requests.plan(building)
  local requirements, export, scale = required(building)
  if not requirements then return {} end
  return allocate(building, requirements, export, scale)
end

local function queue()
  storage.construction_requests = storage.construction_requests or {ids={}, positions={}, cursor=0}
  return storage.construction_requests
end
local function sync_timer()
  local q = storage.construction_requests
  script.on_nth_tick(interval, q and #q.ids > 0 and Requests.process or nil)
end

function Requests.unregister(building)
  set_blocked_item(building, nil)
  building.awaiting_request_slots=nil
  building.construction_request_proxy=nil
  building.construction_request_layout=nil
  building.construction_request_watch=nil
  building.construction_deferred_proxy=nil
  building.construction_deferred_counts=nil
  building.construction_deferred_removal=nil
  local q = storage.construction_requests
  local position = q and q.positions[building.index]
  if not position then return end
  local last = q.ids[#q.ids]
  q.ids[position] = last
  q.positions[last] = position
  q.ids[#q.ids] = nil
  q.positions[building.index] = nil
  if position <= q.cursor then q.cursor=math.max(0,q.cursor-1) end
  sync_timer()
end

local function enqueue(building)
  local q = queue()
  if not q.positions[building.index] then
    q.ids[#q.ids+1] = building.index
    q.positions[building.index] = #q.ids
    sync_timer()
  end
end

function Requests.register(building, proxy, blocked_item, watch)
  if building.is_ghost or (not blocked_item and not (proxy and proxy.valid)) then return end
  building.construction_request_proxy = proxy
  building.construction_request_layout = watch and watch.layout or reservation_layout(building, required(building))
  building.construction_request_watch = watch
  building.construction_deferred_proxy = nil
  building.construction_deferred_counts = nil
  building.construction_deferred_removal = nil
  building.awaiting_request_slots = blocked_item and true or nil
  set_blocked_item(building, blocked_item)
  enqueue(building)
end

function Requests.invalidate(building)
  if not building then return end
  if building.construction_request_watch then building.construction_request_watch.dirty = true end
  building.construction_deferred_counts = nil
end

local function request_counts(proxy)
  local counts = {}
  for _, item in ipairs(proxy.item_requests) do
    local id = key(item)
    counts[id] = (counts[id] or 0) + item.count
  end
  return counts
end

local function reserved_position(ranges, position)
  if position.inventory ~= defines.inventory.chest then return false end
  for _, range in ipairs(ranges) do
    if position.stack >= range.first and position.stack <= range.last then return true end
  end
  return false
end

-- An equipment name alone cannot establish ownership: plugins can also be raw materials.
-- During a rebind the existing proxy still targets its originally assigned ranges.
local function construction_positions(building, proxy, requirements, export, scale, native, counts)
  local owned = proxy == building.construction_request_proxy
  local layout = owned and building.construction_request_layout or reservation_layout(building, requirements, export, scale)
  if #native == 0 then return owned and not next(counts) end
  if not layout then return false end
  for id, count in pairs(counts) do
    if not layout.by_item[id] then return false end
    -- With no recorded owner, a request beyond the actual shortfall is ambiguous.
    if not owned and count > requirements[id].count * scale - inventory_count(building.inventory, requirements[id]) then return false end
  end
  for _, request in ipairs(native) do
    local ranges = layout.by_item[key(request.id)]
    local positions = request.items.in_inventory
    if not ranges or not positions or #positions == 0 or (request.items.grid_count or 0) ~= 0 then return false end
    for _, position in ipairs(positions) do
      if not reserved_position(ranges, position) then return false end
    end
  end
  return true
end

function Requests.can_replace(building, proxy)
  if not (proxy and proxy.valid) then return true end
  if next(proxy.removal_plan or {}) then return false end
  local requirements, export, scale = required(building)
  return construction_positions(building, proxy, requirements, export, scale, proxy.insert_plan, request_counts(proxy))
end

function Requests.defer_for_proxy(building, proxy, counts, removal)
  if building.is_ghost or not (proxy and proxy.valid) then return end
  building.construction_deferred_proxy = proxy
  building.construction_deferred_counts = counts or request_counts(proxy)
  if removal == nil then removal = next(proxy.removal_plan or {}) ~= nil end
  building.construction_deferred_removal = removal or nil
  building.construction_request_watch = nil
  building.awaiting_request_slots = nil
  set_blocked_item(building, nil)
  enqueue(building)
end

local function same_counts(a, b)
  for id, count in pairs(a) do if b[id] ~= count then return false end end
  for id in pairs(b) do if not a[id] then return false end end
  return true
end

local function unchanged(building, watch, requirements, export, scale, requested)
  local inventory = building.inventory
  if not watch or watch.dirty or watch.requirements ~= requirements or watch.layout.export ~= export
    or watch.layout.scale ~= scale or watch.inventory ~= inventory or watch.size ~= #inventory
    or not same_counts(requested, watch.requested) then return false end
  for id, item in pairs(requirements) do
    if inventory_count(inventory, item) ~= watch.stock[id] then return false end
  end
  for _, item in pairs(watch.obstructions) do
    if inventory_count(inventory, item) ~= item.count then return false end
  end

  -- Counts alone miss silent same-inventory moves. Cover the saved ranges
  -- incrementally; native GUI moves and pastes also invalidate immediately.
  local ranges = watch.ranges
  if #ranges == 0 then return true end
  local index, slot = watch.range_index or 1, watch.slot or ranges[1].first
  for _ = 1, math.min(sample_limit, watch.slots) do
    local range = ranges[index]
    if slot_space(inventory, slot, range.item, range.stack_size) ~= range.space then return false end
    if slot == range.last then
      index = index % #ranges + 1
      slot = ranges[index].first
    else
      slot = slot + 1
    end
  end
  watch.range_index, watch.slot = index, slot
  return true
end

-- Native plans have no guaranteed row order, and may split a slot's count.
-- Compare integer positions exactly, without sorting or stringifying slots.
local function same_positions(desired, actual)
  local remaining, total = {}, 0
  for _, request in ipairs(desired) do
    local slots = {}
    remaining[key(request.id)] = slots
    for _, position in ipairs(request.items.in_inventory) do
      slots[position.stack] = position.count
      total = total + position.count
    end
  end
  for _, request in ipairs(actual) do
    local slots = remaining[key(request.id)]
    if not slots or (request.items.grid_count or 0) ~= 0 then return false end
    for _, position in ipairs(request.items.in_inventory or {}) do
      local count = position.count or 1
      local left = slots[position.stack]
      if position.inventory ~= defines.inventory.chest or not left or left < count then return false end
      slots[position.stack] = left - count
      total = total - count
    end
  end
  return total == 0
end

local function equipment_missing(building, requirements, scale)
  for _, item in pairs(requirements) do
    if inventory_count(building.inventory, item) < item.count * scale then return true end
  end
  return false
end

function Requests.synchronize(building, adopt_legacy)
  if not building then return end
  if building.is_ghost or not building.entity.valid
    or not building.inventory or not building.inventory.valid then Requests.unregister(building);return end
  if building.retained_input_filters or building.retained_input_tail then Buildings.clear_retained_slots(building) end
  local owned = building.construction_request_proxy
  local deferred = building.construction_deferred_proxy
  local pending = building.awaiting_request_slots or deferred
  if not (owned and owned.valid) and not pending and not adopt_legacy then
    -- Opening a finished factory must never adopt a player's new raw-material request.
    if owned then Requests.unregister(building) end
    return
  end
  local requirements, export, scale = required(building)
  if not requirements then Requests.unregister(building);return end

  local proxy = owned and owned.valid and owned or building.entity.item_request_proxy
  local native, requested = nil, {}
  if proxy and proxy.valid then
    requested = request_counts(proxy)
    if proxy == deferred then
      if not equipment_missing(building, requirements, scale) then Requests.unregister(building);return end
      local previous = building.construction_deferred_counts
      -- A known foreign insert plan stays entirely untouched while it is unchanged.
      if previous and same_counts(previous, requested)
        and (not building.construction_deferred_removal or next(proxy.removal_plan or {})) then
        enqueue(building)
        return
      end
    end
    local removal = next(proxy.removal_plan or {}) ~= nil
    if not removal and proxy == owned
      and unchanged(building, building.construction_request_watch, requirements, export, scale, requested) then
      enqueue(building)
      return
    end
    if not removal then native = proxy.insert_plan end
    if removal or not construction_positions(building, proxy, requirements, export, scale, native, requested) then
      if (pending or proxy == owned) and equipment_missing(building, requirements, scale) then
        Requests.defer_for_proxy(building, proxy, requested, removal)
      else
        Requests.unregister(building)
      end
      return
    end
    if proxy ~= owned then Requests.register(building, proxy) end
  elseif not pending then
    Requests.unregister(building)
    return
  else
    proxy = nil
    if unchanged(building, building.construction_request_watch, requirements, export, scale, requested) then
      enqueue(building)
      return
    end
  end

  enqueue(building)
  local plan, blocked, item, watch = allocate(building, requirements, export, scale)
  if not proxy then
    Buildings.set_insert_plan(building, plan, blocked, item, watch)
    return #plan > 0 and "updated" or nil
  end
  if #plan == 0 and not blocked then
    proxy.destroy()
    Requests.unregister(building)
    return "removed"
  end

  building.construction_request_watch = watch
  building.construction_deferred_proxy = nil
  building.construction_deferred_counts = nil
  building.construction_deferred_removal = nil
  building.awaiting_request_slots = blocked or nil
  set_blocked_item(building, item)
  if blocked then
    -- A partially obstructed existing request stays intact until it fits.
    building.construction_request_layout = building.construction_request_layout or watch.layout
    watch.requested = requested
    return
  end
  building.construction_request_layout = watch.layout
  if not same_counts(watch.requested, requested) or not same_positions(plan, native) then
    proxy.insert_plan = plan
    return "updated"
  end
end

function Requests.process()
  local q = queue()
  local limit = math.min(batch_limit, #q.ids)
  for _ = 1, limit do
    if #q.ids == 0 then break end
    q.cursor = q.cursor % #q.ids + 1
    local id = q.ids[q.cursor]
    local building = storage.buildings[id]
    if building then Requests.synchronize(building)
    else Requests.unregister{index=id} end
  end
end

function Requests.on_load()
  -- Only restore conditional event registration. Do not mutate storage or access game.
  sync_timer()
end

function Requests.on_fast_transfer(event)
  local entity = event.entity
  if entity and entity.valid then
    local building = storage.buildings[entity.unit_number]
    if building then
      Requests.invalidate(building)
      Requests.synchronize(building)
    end
  end
end

function Requests.on_cursor_changed(event)
  local player = game.get_player(event.player_index)
  local view = storage.information_views and storage.information_views[event.player_index]
  local index = view and view.building_index
  if not index and player and player.opened_gui_type == defines.gui_type.entity
    and player.opened and player.opened.valid then
    index = player.opened.unit_number
  end
  local building = index and storage.buildings[index]
  if building then
    Requests.invalidate(building)
    Requests.synchronize(building)
  end
end

function Requests.initialize()
  local old = storage.construction_requests
  local adopt_legacy = not (old and old.ownership_checked)
  storage.construction_requests = {ids={}, positions={}, cursor=0, ownership_checked=true}
  for _, building in pairs(storage.buildings) do
    if not building.is_ghost and building.entity.valid and building.inventory and building.inventory.valid then
      Requests.synchronize(building, adopt_legacy)
    end
  end
  sync_timer()
end

return Requests
