local PyTechnology = {}
local interface_name = "fp-integration-pyalienlife"
local effect_names = {"speed", "productivity", "consumption", "pollution", "quality"}
local unavailable = {unavailable=true}
local unlock_recipes

function PyTechnology.enabled()
  return script and script.active_mods and script.active_mods.pyalienlife ~= nil
end

local function get_data(interface, method, field, force_index)
  if not interface or not interface[method] then return end
  local dataset = remote.call(interface_name, method, force_index)
  if type(dataset) == "table" and dataset.version == 1 and type(dataset[field]) == "table" then
    return dataset[field]
  end
end

local function machine_effects(interface, force_index)
  local raw_effects = get_data(interface, "machine_effects", "effects", force_index)
  if not raw_effects then return end
  local effects = {}
  for machine, values in pairs(raw_effects) do
    local rounded = {}
    for _, name in ipairs(effect_names) do
      -- Factory Planner 2.1.21 uses integer module effects at this precision.
      local value = math.floor((values[name] or 0) * 10000 + 1e-4)
      if value ~= 0 then rounded[name] = value end
    end
    if next(rounded) then effects[machine] = rounded end
  end
  return effects
end

local function get_unlock_recipes()
  local interface = remote.interfaces.pywiki_turd_page
  if not (interface and interface.get_tech_upgrades) then return end
  local recipes = {}
  -- The recipe-substitution provider materializes every TURD's effects first.
  for _, upgrade in pairs(remote.call("pywiki_turd_page", "get_tech_upgrades")) do
    for _, sub_tech in pairs(upgrade.sub_techs) do
      for _, effect in pairs(sub_tech.effects) do
        if effect.type=="unlock-recipe" and not effect.also_unlocked_by_techs then recipes[effect.recipe]=true end
      end
    end
  end
  return recipes
end

function PyTechnology.state(force)
  if not PyTechnology.enabled() then return end
  local interface = remote.interfaces[interface_name]
  local recipes = get_data(interface, "recipe_substitutions", "substitutions", force.index)
  local machines = get_data(interface, "machine_substitutions", "substitutions", force.index)
  local effects = machine_effects(interface, force.index)
  if not (recipes and machines and effects) then return unavailable end
  unlock_recipes = unlock_recipes or get_unlock_recipes()
  if not unlock_recipes then return unavailable end
  local enabled = {}
  for name in pairs(unlock_recipes) do
    local recipe = force.recipes[name]
    enabled[name] = recipe~=nil and recipe.enabled
  end
  return {recipes=recipes, machines=machines, effects=effects, enabled=enabled}
end

local function relevant_substitutions(substitutions, names)
  local result = {}
  for from, to in pairs(substitutions) do
    if names[from] or names[to] then result[from] = to end
  end
  return result
end

function PyTechnology.snapshot(lines, state)
  local recipes, machines, effects, enabled = {}, {}, {}, {}
  for _, line in ipairs(lines) do
    recipes[line.recipe] = true
    machines[line.name] = true
    effects[line.name] = state.effects[line.name]
    enabled[line.recipe] = state.enabled[line.recipe]
  end
  return {version=1, recipes=relevant_substitutions(state.recipes, recipes),
    machines=relevant_substitutions(state.machines, machines), effects=effects, enabled=enabled}
end

local function changed_effects(previous,current)
  local changed = {}
  for name, values in pairs(previous) do
    if not table.compare(values,current[name] or {}) then changed[name]=true end
  end
  for name in pairs(current) do
    if not previous[name] then changed[name]=true end
  end
  return changed
end

local function observe_effects(force_index)
  local effects = machine_effects(remote.interfaces[interface_name], force_index)
  if not effects then return end
  local records = storage.py_technology_effects
  local record = records[force_index]
  if not record then
    records[force_index] = {current=effects, changed={}, revision=0}
    return
  end
  if table.compare(record.current,effects) then return end
  record.revision = record.revision + 1
  for name in pairs(changed_effects(record.current,effects)) do record.changed[name]=record.revision end
  record.current = effects
  return true
end

function PyTechnology.initialize()
  if not PyTechnology.enabled() then return end
  unlock_recipes = nil
  storage.py_technology_effects = storage.py_technology_effects or {}
  for _, force in pairs(game.forces) do observe_effects(force.index) end
  for _, player in pairs(game.players) do
    local data = storage.playerdata[player.index]
    data.py_fp_force_index = data.py_fp_force_index or player.force.index
  end
end

function PyTechnology.on_player_force_changed(player, previous_index)
  local records = storage.py_technology_effects
  if not PyTechnology.enabled() or not records then return end
  local data = storage.playerdata[player.index]
  previous_index = data.py_fp_force_index or previous_index
  local current_index = player.force.index
  if current_index==previous_index then return end
  local previous, current = records[previous_index], records[current_index]
  data.py_fp_force_index = current_index
  data.py_fp_refresh_plans = nil
  local changes = changed_effects(previous and previous.current or {},current and current.current or {})
  if next(changes) then
    data.py_fp_force_effects = data.py_fp_force_effects or {}
    for name in pairs(changes) do data.py_fp_force_effects[name] = true end
  end
end

function PyTechnology.on_forces_merged(event)
  local records = storage.py_technology_effects
  if not PyTechnology.enabled() or not records then return end
  for _, player in pairs(event.destination.players) do
    if storage.playerdata[player.index].py_fp_force_index==event.source_index then
      PyTechnology.on_player_force_changed(player,event.source_index)
    end
  end
  records[event.source_index] = nil
end

function PyTechnology.on_fp_refresh(player, factory_id)
  local record = storage.py_technology_effects and storage.py_technology_effects[player.force.index]
  local data = storage.playerdata[player.index]
  if not (record and data and factory_id) then return end
  local force_index = player.force.index
  local plans = data.py_fp_refresh_plans
  if not plans or plans.force_index~=force_index then
    plans = {force_index=force_index,revisions={}}
    data.py_fp_refresh_plans = plans
  end
  plans.revisions[factory_id] = record.revision
end

function PyTechnology.export_is_current(player, factory_id, lines, state)
  local record = storage.py_technology_effects and storage.py_technology_effects[player.force.index]
  if not record then return true end
  local data = storage.playerdata[player.index]
  local plans = data.py_fp_refresh_plans
  local revision = (plans and plans.force_index==player.force.index and plans.revisions[factory_id]) or nil
  for _, line in ipairs(lines) do
    local machine = line.name
    if (not revision and data.py_fp_force_effects and data.py_fp_force_effects[machine])
      or (record.changed[machine] or 0)>(revision or 0)
      or not table.compare(record.current[machine] or {},state.effects[machine] or {}) then return false end
  end
  return true
end

-- FP repulls providers when Py tells it to invalidate an integration. The
-- tables are already updated in Py, but let FP finish processing the change.
local refresh
local function process_pending()
  local forces = storage.py_technology_pending_forces
  local update_effects = false
  for force_index in pairs(forces) do
    if game.forces[force_index] and observe_effects(force_index) then update_effects=true end
  end
  -- Py can reapply TURDs during a technology reset and only invalidate recipes.
  if update_effects then remote.call("fp-integration", "invalidate", {version=1,integration="machine_effects"}) end
  storage.py_technology_pending_forces = nil
  script.on_event(defines.events.on_tick, nil)
  refresh(forces)
end

local function queue(force_index)
  if not storage.py_technology_effects then return end
  local forces = storage.py_technology_pending_forces
  if not forces then
    forces = {}
    storage.py_technology_pending_forces = forces
    script.on_event(defines.events.on_tick, process_pending)
  end
  forces[force_index] = true
end

local function queue_machine_effects(force_index)
  if storage.py_technology_effects then observe_effects(force_index) end
  queue(force_index)
end

function PyTechnology.register(on_forces_changed)
  if not PyTechnology.enabled() then return end
  refresh = on_forces_changed
  remote.add_interface("fp-integration-super-factory", {
    machine_effects=queue_machine_effects, recipe_substitutions=queue, machine_substitutions=queue,
  })
end

function PyTechnology.on_load()
  if refresh and storage.py_technology_pending_forces then
    script.on_event(defines.events.on_tick, process_pending)
  elseif refresh and not storage.py_technology_effects then
    script.on_event(defines.events.on_tick, function()
      PyTechnology.initialize()
      for _, force in pairs(game.forces) do queue(force.index) end
      process_pending()
    end)
  end
end

return PyTechnology
