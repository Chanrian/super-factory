local config = require("config")
local Clock = {}

-- One-second batches from older saves finish on the original one-minute timer.
local function recipe_seconds(cycle)
  return cycle.duration==config.long_cycle_seconds and config.long_cycle_seconds or config.cycle_seconds
end

-- Keep the existing read-side fields live without updating every factory in Lua.
local cycle_meta = {__index = function(cycle, key)
  if key ~= "work" then return end
  local clock = cycle.clock
  if clock and clock.valid then
    local remaining = (1 - clock.crafting_progress) * recipe_seconds(cycle)
    return math.max(cycle.saved_work, math.min(cycle.duration, cycle.duration - remaining))
  end
  return cycle.saved_work
end}
local state_meta = {__index = function(state, key)
  if key ~= "status" and key ~= "last_power" then return end
  local cycle = state.cycle
  local clock = cycle and cycle.clock
  if key == "last_power" then
    if not clock or not clock.valid or cycle.power == 0 or cycle.legacy_energy_reserved then return 0 end
    local subnet = clock.electric_network
    return subnet and cycle.power * subnet.parent_network.flow_last_tick.secondary_demand_usage or 0
  end
  if state.phase == "working" and clock and clock.valid and cycle.power > 0 then
    local status = clock.status
    if status == defines.entity_status.no_power or status == defines.entity_status.low_power
      or status == defines.entity_status.not_plugged_in_electric_network then return "no-power" end
  end
  return state.phase
end}
script.register_metatable("production-cycle", cycle_meta)
script.register_metatable("production-state", state_meta)

function Clock.track_cycle(cycle)
  cycle.saved_work = cycle.work or 0
  cycle.work = nil
  return setmetatable(cycle, cycle_meta)
end

function Clock.upgrade_state(state)
  state.phase = state.status or "paused"
  state.energy_consumed = state.energy_consumed or 0
  state.status, state.last_power, state.last_tick = nil, nil, nil
  if state.cycle then Clock.track_cycle(state.cycle) end
  state.version = 2
  return setmetatable(state, state_meta)
end

local function checkpoint(building, work)
  local state = building.production
  local cycle = state.cycle
  -- Previously paid progress of a legacy or transported batch is already counted.
  state.energy_consumed = state.energy_consumed + cycle.power * math.max(0, work - cycle.saved_work)
  cycle.saved_work = work
  cycle.clock = nil
end

function Clock.pause(building)
  local state = building.production
  local cycle = state and state.cycle
  if cycle and cycle.clock then checkpoint(building, cycle.work) end
  local clock = building.children.clock
  if clock and clock.valid then clock.disabled_by_script = true end
end

-- Old batches were charged as they progressed. Reserve only their remaining joules
-- in the original interface, then let the native timer spend the remaining time off-grid.
function Clock.reserve_legacy_energy(building, cycle)
  if cycle.legacy_energy_reserved then return true end
  Clock.pause(building)
  local joules = math.max(0, cycle.duration - cycle.saved_work) * cycle.power
  local eei = building.children.eei
  if eei.energy < joules then return false end
  eei.energy = eei.energy - joules
  cycle.legacy_energy_reserved = true
  return true
end

function Clock.forget(building)
  if building.clock_id then storage.clock_owners[building.clock_id] = nil end
  building.clock_id = nil
  local registrations = building.child_registrations
  if registrations and registrations.clock then
    storage.deathrattles[registrations.clock] = nil
    registrations.clock = nil
  end
end

function Clock.start(building, cycle)
  local clock = building.children.clock
  if clock and clock.valid and cycle.clock == clock then return true end
  local prepaid = cycle.power == 0 or cycle.legacy_energy_reserved == true
  local seconds = recipe_seconds(cycle)
  local name
  if seconds==config.long_cycle_seconds then
    name=mod_prefix .. (prepaid and "long-free-clock" or "long-clock")
  else
    local tier=mod.container_name_to_tier[building.entity.name]
    name=prepaid and mod_prefix.."free-clock" or mod_prefix.."crafter-a-"..tier
  end
  if not clock or not clock.valid or clock.name~=name then
    Clock.forget(building)
    if clock and clock.valid then clock.destroy() end
    local entity = building.entity
    clock = entity.surface.create_entity{name=name, position=entity.position, force=entity.force,
      quality="normal", create_build_effect_smoke=false}
    building.children.clock = clock
    if not clock then return false end
    clock.destructible = false
    building.clock_id = clock.unit_number
    storage.clock_owners[clock.unit_number] = building.index
    local registration = script.register_on_object_destroyed(clock)
    building.child_registrations.clock = registration
    storage.deathrattles[registration] = {name="child", building_index=building.index, kind="clock"}
  end
  -- A running timer rolls straight into the next equal-length batch, retaining native overflow.
  -- For a paused, carried or legacy unit, seed just its remaining effective seconds.
  if clock.disabled_by_script or cycle.saved_work > 0 or cycle.duration ~= seconds then
    local remaining = cycle.duration - cycle.saved_work
    clock.crafting_progress = math.max(0, math.min(1, 1 - remaining / seconds))
  end
  clock.disabled_by_script = false
  cycle.clock = clock
  return true
end

function Clock.on_crafted(event)
  local entity = event.entity
  if event.bonus or not entity.valid then return end
  local owner = storage.clock_owners and storage.clock_owners[entity.unit_number]
  local building = owner and storage.buildings[owner]
  if not building or not building.entity.valid or building.paused then return end
  local cycle = building.production.cycle
  if not cycle or cycle.clock ~= entity then return end
  checkpoint(building, cycle.duration)
  cycle.finished = true
  return building
end

return Clock
