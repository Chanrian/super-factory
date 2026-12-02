local config = require("config")
local Startup = {interval = 72, start_interval = 12}
local group_size = 20
local phases = config.cycle_seconds * 60 / Startup.interval
local subphases = Startup.interval / Startup.start_interval

local function state()
  storage.startup = storage.startup or {
    order = {}, pending = {}, count = 0,
    phase_by_id = {}, phase_count = {}, active = 0, probes = {},
  }
  return storage.startup
end

local function queue_positions(s)
  -- Old saves stored a dense array. Its existing ticket identities and order are valid.
  if not s.head then
    s.head, s.tail = 1, #s.order
  end
end

function Startup.has_pending()
  return storage.startup and storage.startup.count > 0 or false
end

function Startup.has_reservations()
  local s = storage.startup
  return s and (s.reservation_count or 0) > 0 or false
end

function Startup.enqueue(id)
  local s = state()
  if s.pending[id] or (s.reserved and s.reserved[id]) then return end
  local entry = {id = id}
  s.pending[id] = entry
  queue_positions(s)
  s.tail = s.tail + 1
  s.order[s.tail] = entry
  s.count = s.count + 1
end

local function remove_pending(s, id)
  s.pending[id] = nil
  s.count = s.count - 1
  if s.count == 0 then
    s.order = {}
    s.head, s.tail = 1, 0
  end
end

local function clear_idle_probes(s)
  if s.count == 0 and not Startup.has_reservations() then s.probes = {} end
end

local function remove_reservation(s, id)
  s.reserved[id] = nil
  s.reservation_count = s.reservation_count - 1
  if s.reservation_count == 0 then s.due = {} end
end

function Startup.cancel_reservation(id)
  local s = storage.startup
  if s and s.reserved and s.reserved[id] then
    remove_reservation(s, id)
    clear_idle_probes(s)
  end
end

function Startup.cancel(id)
  Startup.cancel_reservation(id)
  local s = storage.startup
  if s and s.pending[id] then
    remove_pending(s, id)
    clear_idle_probes(s)
  end
end

local function phase(tick)
  return math.floor(tick / Startup.interval) % phases
end

local function set_phase(s, id, slot)
  local old = s.phase_by_id[id]
  if old == slot then return end
  if old then
    s.phase_count[old] = s.phase_count[old] - 1
    s.active = s.active - 1
  end
  s.phase_by_id[id] = slot
  if slot then
    s.phase_count[slot] = (s.phase_count[slot] or 0) + 1
    s.active = s.active + 1
  end
end

function Startup.remove(id)
  Startup.cancel(id)
  if storage.startup then set_phase(storage.startup, id, nil) end
end

function Startup.observe(building, reached_phase)
  local cycle = building.production and building.production.cycle
  if building.paused or not cycle or cycle.duration ~= config.cycle_seconds or not cycle.clock or not cycle.clock.valid then
    if storage.startup then set_phase(storage.startup, building.index, nil) end
  elseif reached_phase then
    set_phase(state(), building.index, phase(game.tick))
  end
end

local function grid_of(building, grids)
  local eei = building.children.eei
  local subnet = eei and eei.valid and eei.electric_network
  if not subnet then return end
  local prefix = building.entity.surface.index .. "/"
  local key = prefix .. subnet.id
  if grids[key] then return grids[key] end

  local network = subnet.parent_network
  local connected = network.sub_networks
  local first = subnet.id
  for _, node in ipairs(connected) do first = math.min(first, node.id) end
  local grid = {key = prefix .. first, network = network}
  for _, node in ipairs(connected) do grids[prefix .. node.id] = grid end
  grids[key] = grid
  return grid
end

local function power_ready(grid, probe, grids, tick)
  local elapsed = probe and probe.tick and tick - probe.tick
  if elapsed and elapsed > 0 and elapsed <= Startup.interval then
    local building = storage.buildings[probe.id]
    local cycle = building and building.entity.valid and building.production.cycle
    if cycle == probe.cycle and cycle.clock and cycle.clock.valid and cycle.saved_work == 0
      and grid_of(building, grids) == grid then
      -- Allow one tick of tolerance for the first native update at creation.
      if cycle.work + 1e-6 < (elapsed - 1) / 60 then return false end
    end
  end
  local flow = grid.network.flow_last_tick
  -- An idle tertiary source offers power before any of it is counted as production.
  return (flow.maximum_production > 0 or flow.tertiary_output > 0 or flow.accumulator_energy > 0)
    and (flow.secondary_demand == 0 or flow.secondary_demand_usage > 0)
end

local function can_release(building, s, grids, tick)
  local factory = storage.factories[building.factory_index]
  -- Every new batch is one minute and its output multiplier is strictly positive.
  if not factory or factory.definition.power_watts == 0 then return true end
  local grid = grid_of(building, grids)
  if not grid then return false end
  if grid.ready == nil then grid.ready = power_ready(grid, s.probes[grid.key], grids, tick) end
  return grid.ready, grid.key
end

local function start(s, building, key, tick, release)
  local previous = building.production.cycle
  release(building, true)
  local cycle = building.production.cycle
  if key and cycle and cycle ~= previous and cycle.duration == config.cycle_seconds
    and cycle.clock and cycle.clock.valid and (not s.probes[key] or s.probes[key].tick ~= tick) then
    s.probes[key] = {id = building.index, cycle = cycle, tick = tick}
  end
end

local function reserve(s, building, tick)
  s.reserved = s.reserved or {}
  s.due = s.due or {}
  -- The same ticket in both tables distinguishes a new booking from a cancelled one.
  local ticket = {id = building.index, tick = tick}
  s.reserved[ticket.id] = ticket
  s.reservation_count = (s.reservation_count or 0) + 1
  local due = s.due[tick] or {}
  due[#due + 1] = ticket
  s.due[tick] = due
end

function Startup.release_due(tick, release)
  local s = storage.startup
  local due = s and s.due and s.due[tick]
  if not due then return end
  s.due[tick] = nil
  local grids = {}
  for _, ticket in ipairs(due) do
    local id = ticket.id
    if s.reserved[id] == ticket then
      remove_reservation(s, id)
      local building = storage.buildings[id]
      if building and building.entity.valid and not building.is_ghost and not building.paused then
        local ready, key = can_release(building, s, grids, tick)
        if ready then
          start(s, building, key, tick, release)
        else
          Startup.enqueue(id)
        end
      end
    end
  end
  clear_idle_probes(s)
end

function Startup.process(tick, release)
  local s = storage.startup
  local slot = phase(tick)
  local reserved = s.reservation_count or 0
  local capacity = math.max(group_size, math.ceil((s.active + s.count + reserved) / phases))
  local occupied = (s.phase_count[slot] or 0) + (s.reservation_phase == slot and reserved or 0)
  local budget = math.min(group_size, capacity - occupied)
  if budget <= 0 then return end

  queue_positions(s)
  local order, grids, approved = s.order, {}, {}
  local cursor, last, inspected = s.head, s.tail, 0
  while cursor <= last and budget > 0 and inspected < group_size do
    local entry = order[cursor]
    order[cursor] = nil
    cursor = cursor + 1
    inspected = inspected + 1
    local id = entry.id
    if s.pending[id] == entry then
      local building = storage.buildings[id]
      if not building or not building.entity.valid or building.is_ghost or building.paused then
        remove_pending(s, id)
      else
        local ready, key = can_release(building, s, grids, tick)
        if ready then
          budget = budget - 1
          remove_pending(s, id)
          approved[#approved + 1] = {building = building, key = key}
        else
          -- Retry after the unvisited suffix. A disconnected prefix cannot
          -- use up every subsequent inspection window.
          s.tail = s.tail + 1
          order[s.tail] = entry
        end
      end
    end
  end
  if s.count > 0 then s.head = cursor end
  local count = #approved
  if count == 1 then
    start(s, approved[1].building, approved[1].key, tick, release)
  elseif count > 1 then
    local per_slot = math.floor(count / subphases)
    local extra = count % subphases
    local rotation = s.extra_phase or 0
    local i = 1
    s.extra_phase = (rotation + extra) % subphases
    s.reservation_phase = slot
    for offset = 0, subphases - 1 do
      local n = per_slot + ((offset - rotation) % subphases < extra and 1 or 0)
      for _ = 1, n do
        local entry = approved[i]
        if offset == 0 then
          start(s, entry.building, entry.key, tick, release)
        else
          reserve(s, entry.building, tick + offset * Startup.start_interval)
        end
        i = i + 1
      end
    end
  end
  clear_idle_probes(s)
end

return Startup
