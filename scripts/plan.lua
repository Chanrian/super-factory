-- Validated, portable production definitions. No world mutation or production here.
local Plan = {}
local Mining = require("scripts.mining")
local Binding = require("scripts.binding")
local Conditions = require("scripts.plan-conditions")
local Beacon = require("scripts.beacon")
local py_enabled = script and script.active_mods and script.active_mods.pycoalprocessing
Plan.productivity_revision = 1

local function finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function reject(reason, subject)
  return nil, {"super-factory-plan." .. reason, subject or ""}
end

local function key(item)
  return item.type .. "/" .. item.name
end

local function quality_is_normal(value)
  return value == nil or value == "normal"
end

-- FP stores these bonuses as integers at 1/10000 precision.
local function productivity(force, recipe_name)
  local recipe = force.recipes[recipe_name]
  return recipe and math.floor((recipe.productivity_bonus or 0) * 10000 + 1e-4)
end

local variable_recipes
local function can_apply_productivity(recipe)
  if not recipe or recipe.maximum_productivity == 0 then return false end
  for _, product in ipairs(recipe.products) do
    if (product.amount or product.amount_max or 0) > (product.ignored_by_productivity or 0) then return true end
  end
  return false
end

function Plan.productivity_context(lines, force, saved_bonuses)
  if not variable_recipes then
    variable_recipes = {}
    for _, technology in pairs(prototypes.technology) do
      for _, effect in ipairs(technology.effects) do
        if effect.type == "change-recipe-productivity" and effect.change ~= 0 then
          variable_recipes[effect.recipe] = true
        end
      end
    end
  end
  local result = {}
  for _, line in ipairs(lines) do
    if not line.mining_resource and can_apply_productivity(prototypes.recipe[line.recipe]) then
      local bonus = productivity(force, line.recipe)
      local saved = saved_bonuses and saved_bonuses[line.recipe]
      if variable_recipes[line.recipe] or (bonus and bonus ~= 0) or (saved and saved ~= 0) then
        result[line.recipe] = bonus or false
      end
    end
  end
  return result
end

local function check_item(item)
  local proto = prototypes[item.type] and prototypes[item.type][item.name]
  if not proto then return reject("missing-prototype", item.name) end
  if item.type == "item" then
    if proto.get_spoil_ticks() > 0 then return reject("spoiling", item.name) end
    if not quality_is_normal(item.quality) or not quality_is_normal(item.quality_min)
      or not quality_is_normal(item.quality_max) or (item.quality_change or 0) ~= 0 then
      return reject("quality", item.name)
    end
  end
  return true
end

local function check_modules(modules)
  for _, module in ipairs(modules) do
    local proto = prototypes.item[module.name]
    if not proto then return reject("missing-prototype", module.name) end
    if not prototypes.quality[module.quality] then return reject("quality", module.name) end
    if proto.module_effects and (proto.module_effects.quality or 0) > 0 then
      return reject("quality", module.name)
    end
  end
  return true
end

local function supports_fuel(burner, item, allow_residue)
  if not item or item.fuel_value <= 0 then return false end
  if item.burnt_result and (not allow_residue or burner.burnt_inventory_size == 0) then return false end
  for _, category in ipairs(item.fuel_categories or {}) do
    if burner.fuel_categories[category] then return true end
  end
  return false
end

local function record_fuel(rates, name, field, rate)
  local row = rates[name] or {burned=0, residue=0}
  row[field] = row[field] + rate
  rates[name] = row
end

function Plan.compile(export, force, saved_source, frozen_mining_bonus)
  if not finite(export.power) or export.power < 0 or not finite(export.pollution) or export.pollution < 0 then
    return reject("invalid-rates")
  end
  local graph, fluid_inputs, fluid_outputs, surface_conditions = {}, {}, {}, {}
  local fuel_rates = {}
  local track_fuel_balance = py_enabled
  if not track_fuel_balance then
    -- Electrically mined coal may fuel a different line (e.g. a stone furnace).
    -- Rebalance that burn as well when a mining plan's energy setting changes.
    for _, line in ipairs(export.lines) do
      if line.mining_resource then
        track_fuel_balance = true
        break
      end
    end
  end
  local mining_productivity_bonus = saved_source and saved_source.mining_productivity_bonus
  local machine_error = py_enabled and "py-machine" or "machine"
  local productivity_bonuses, beacon_counts = {}, {}
  local custom = export.fp_factory_pack and export.fp_factory_pack.productivity_boni or {}
  for index, line in ipairs(export.lines) do
    local machine = prototypes.entity[line.name]
    local mining = line.mining_resource ~= nil
    if not machine or (mining and machine.type ~= "mining-drill")
      or (not mining and machine.type ~= "assembling-machine" and machine.type ~= "furnace") then
      return reject(machine_error, line.name)
    end
    local fuel = line.fuel
    if not machine.electric_energy_source_prototype then
      local burner = machine.burner_prototype
      if not burner or (not py_enabled and not mining and (machine.type ~= "furnace"
        or (line.name ~= "stone-furnace" and line.name ~= "steel-furnace"))) then
        return reject(machine_error, line.name)
      end
      local item = fuel and prototypes.item[fuel.name]
      if not fuel or not finite(fuel.rate) or fuel.rate <= 0 or (not py_enabled and not mining and fuel.name ~= "coal")
        or not supports_fuel(burner, item, mining or py_enabled) then
        return reject(py_enabled and "py-fuel" or "fuel", line.name)
      end
      if track_fuel_balance then
        local ok, reason = check_item{type="item", name=fuel.name}
        if not ok then return nil, reason end
        record_fuel(fuel_rates, fuel.name, "burned", fuel.rate)
        if item.burnt_result then
          local residue = item.burnt_result.name
          ok, reason = check_item{type="item", name=residue}
          if not ok then return nil, reason end
          record_fuel(fuel_rates, residue, "residue", fuel.rate)
        end
      end
    elseif fuel then
      return reject(py_enabled and "py-fuel" or "fuel", line.name)
    end
    if not prototypes.quality[line.quality] then return reject("quality", line.name) end
    if machine.effect_receiver and (machine.effect_receiver.base_effect.quality or 0) > 0 then
      return reject("quality", line.name)
    end
    local ok, reason = check_modules(line.modules)
    if not ok then return nil, reason end
    if line.beacon then
      local beacon = prototypes.entity[line.beacon.name]
      if not beacon then return reject("machine", line.beacon.name) end
      if not prototypes.quality[line.beacon.quality] then return reject("quality", line.beacon.name) end
      ok, reason = check_modules(line.beacon.modules)
      if not ok then return nil, reason end
      if not beacon.items_to_place_this or not beacon.items_to_place_this[1] then
        return reject("machine", line.beacon.name)
      end
      local count, error = Beacon.required_for_line(line, machine, beacon)
      if not count then return nil, error end
      beacon_counts[index] = count
    end
    local recipe
    if mining then
      local resource, resource_error = Mining.resource(line.recipe, machine)
      if resource_error then return nil, resource_error end
      if not resource or resource.name ~= line.mining_resource then return reject("mining-resource", line.recipe) end
      recipe, reason = Mining.recipe(resource, machine, force, export.space_location)
      if not recipe then return nil, reason end
      -- FP's solved rates already include mining productivity. Record the force value
      -- at import for override checks and portable plan identity, never to scale a batch.
      if not saved_source and mining_productivity_bonus == nil and Mining.uses_productivity(machine) then
        mining_productivity_bonus = frozen_mining_bonus or Mining.bonus(force)
        if custom["custom-mining"] ~= nil and custom["custom-mining"] ~= mining_productivity_bonus then
          return reject("custom-productivity", resource.name)
        end
      end
    else
      recipe = prototypes.recipe[line.recipe]
      local unlocked = force.recipes[line.recipe]
      if not recipe or not unlocked then return reject("missing-recipe", line.recipe) end
      if not unlocked.enabled then return reject("locked-recipe", line.recipe) end
      if unlocked.hidden then
        -- The three compatibility recipes still have their original ingredients and results.
        local tier=mod.container_name_to_tier[line.recipe]
        if not tier or mod.tier_to_container_name[tier]==line.recipe then return reject("locked-recipe",line.recipe) end
      end
      local bonus = productivity(force, line.recipe)
      if not saved_source and custom[line.recipe] ~= nil and custom[line.recipe] ~= bonus then
        return reject("custom-productivity", line.recipe)
      end
      productivity_bonuses[line.recipe] = bonus
      local blacklist = prototypes.mod_data[mod_prefix .. "recipe-name-blacklisted"].data
      if blacklist[line.recipe] then return reject("special-recipe", line.recipe) end
    end
    for _, prototype in ipairs({recipe, machine, line.beacon and prototypes.entity[line.beacon.name]}) do
      for _, condition in ipairs(prototype.surface_conditions or {}) do
        surface_conditions[#surface_conditions + 1] = {
          property=condition.property, min=condition.min, max=condition.max,
        }
      end
    end
    local inputs = {}
    if fuel and not py_enabled then
      local id = key{type="item", name=fuel.name}
      inputs[id] = true
      graph[id] = graph[id] or {}
    end
    for _, ingredient in ipairs(recipe.ingredients) do
      ok, reason = check_item(ingredient)
      if not ok then return nil, reason end
      if not py_enabled then
        local id = key(ingredient)
        inputs[id] = true
        graph[id] = graph[id] or {}
      end
      if ingredient.type == "fluid" then
        local bounds = fluid_inputs[ingredient.name] or {min=-math.huge, max=math.huge}
        bounds.min = math.max(bounds.min, ingredient.temperature or ingredient.minimum_temperature or -math.huge)
        bounds.max = math.min(bounds.max, ingredient.temperature or ingredient.maximum_temperature or math.huge)
        if bounds.min > bounds.max then return reject("temperature", ingredient.name) end
        fluid_inputs[ingredient.name] = bounds
      end
    end
    for _, product in ipairs(recipe.products) do
      ok, reason = check_item(product)
      if not ok then return nil, reason end
      local shared = product.shared_probability
      if (product.independent_probability or 1) ~= 1
        or (shared and (shared.min ~= 0 or shared.max ~= 1))
        or product.amount == nil or (product.extra_count_fraction or 0) ~= 0 then
        return reject("probability", line.recipe)
      end
      if not py_enabled then
        local id = key(product)
        -- A burner drill can use part of the coal it mines. FP has already
        -- netted that fuel, and the fuel ledger retains its gross burn rate.
        local self_fueled = mining and fuel and product.type == "item" and product.name == fuel.name
        if (inputs[id] and not self_fueled) or (product.ignored_by_productivity or 0) > 0 then
          return reject("catalyst", line.recipe)
        end
        for input in pairs(inputs) do
          if input ~= id then graph[input][id] = true end
        end
      end
      if product.type == "fluid" then
        local temperature = product.temperature or prototypes.fluid[product.name].default_temperature
        if fluid_outputs[product.name] and fluid_outputs[product.name] ~= temperature then
          return reject("temperature", product.name)
        end
        fluid_outputs[product.name] = temperature
      end
    end
  end

  local visiting, visited = {}, {}
  local function cyclic(id)
    if visiting[id] then return true end
    if visited[id] then return false end
    visiting[id] = true
    for next_id in pairs(graph[id] or {}) do if cyclic(next_id) then return true end end
    visiting[id], visited[id] = nil, true
    return false
  end
  for id in pairs(graph) do if cyclic(id) then return reject("cycle") end end
  for name, temperature in pairs(fluid_outputs) do
    local bounds = fluid_inputs[name]
    if bounds and (temperature < bounds.min or temperature > bounds.max) then
      return reject("temperature", name)
    end
  end

  local definition = {
    schema_version=1, revision=1, force_index=force.index, rate_unit="per-second",
    name=export.name, space_location=export.space_location, pollutant_type=export.pollutant_type,
    power_watts=export.power, pollution_per_second=export.pollution / 60,
    ingredients={}, products={}, byproducts={}, surface_conditions=surface_conditions,
    equipment=export.entities, modules=export.modules,
    source={modset=export.fp_factory_modset, fp_version=export.fp_factory_pack_version,
      schema=export.fp_factory_pack_schema, export_string=export.fp_factory_export_string,
      lines=table.deepcopy(export.lines), productivity_bonuses=productivity_bonuses,
      mining_productivity_bonus=mining_productivity_bonus},
  }
  if next(fuel_rates) then
    definition.py_fuel_rates = fuel_rates
    for name, rates in pairs(fuel_rates) do
      if not finite(rates.burned) or not finite(rates.residue) then return reject("invalid-rates", name) end
    end
  end
  for _, category in ipairs({"ingredients", "products", "byproducts"}) do
    for _, item in ipairs(export[category]) do
      local ok, reason = check_item(item)
      if not ok then return nil, reason end
      if not finite(item.count) or item.count < 0 then return reject("invalid-rates", item.name) end
      local entry = {type=item.type, name=item.name, quality=item.quality, rate=item.count / 60}
      if item.count > 0 and entry.rate <= 1e-12 then return reject("rate-too-small", item.name) end
      if item.fuel_count ~= nil then
        local rates = fuel_rates[item.name]
        local known_fuel = rates and rates.burned > 0 or not py_enabled and item.name == "coal"
        if category ~= "ingredients" or item.type ~= "item" or not known_fuel
          or not finite(item.fuel_count) or item.fuel_count <= 0 or item.fuel_count > item.count then
          return reject("invalid-rates", item.name)
        end
        entry.fuel_rate = item.fuel_count / 60
      end
      if item.type == "fluid" then
        local proto = prototypes.fluid[item.name]
        if category == "ingredients" then
          local bounds = fluid_inputs[item.name] or {min=-math.huge, max=math.huge}
          local low, high = math.max(proto.default_temperature, bounds.min), math.min(proto.max_temperature, bounds.max)
          if item.temperature ~= nil then low, high = math.max(low, item.temperature), math.min(high, item.temperature) end
          if not finite(low) or not finite(high) or low > high then return reject("temperature", item.name) end
          entry.minimum_temperature, entry.maximum_temperature = low, high
          if low == high then entry.temperature = low end
        else
          entry.temperature = item.temperature or fluid_outputs[item.name]
          if not finite(entry.temperature) or entry.temperature < proto.default_temperature
            or entry.temperature > proto.max_temperature
            or (fluid_outputs[item.name] and entry.temperature ~= fluid_outputs[item.name]) then
            return reject("temperature", item.name)
          end
        end
      end
      definition[category][#definition[category] + 1] = entry
    end
  end
  return definition, nil, beacon_counts
end

-- Validate the saved contract; never replace its rates with an unsolved old FP pack.
function Plan.revalidate(factory, force, configuration_changed, py_state)
  local source = factory.definition.source
  if not force or not source or not source.lines or not source.productivity_bonuses then
    return reject("legacy-snapshot")
  end
  -- Compilation only reads export; don't duplicate the full FP pack on each research event.
  local export = {}
  for name, value in pairs(factory.export) do export[name] = value end
  export.lines = source.lines
  local same, key, subject = Conditions.compare_py(source.conditions, source.lines, force, py_state)
  if not same then return reject(key, subject) end
  local definition, reason = Plan.compile(export, force, source)
  if not definition then return nil, reason end
  for _, list in ipairs({export.entities, export.modules}) do
    for _, item in ipairs(list) do
      if not prototypes.item[item.name] then return reject("missing-prototype", item.name) end
      if not prototypes.quality[item.quality or "normal"] then return reject("quality", item.name) end
    end
  end
  local variable = Plan.productivity_context(source.lines, force, source.productivity_bonuses)
  if source.productivity_verification ~= Plan.productivity_revision and next(variable) then
    return reject("fp-productivity-unverified", factory.export.name)
  end
  for name, bonus in pairs(variable) do
    if source.productivity_bonuses[name] ~= bonus then return reject("productivity-changed", name) end
  end
  if configuration_changed then
    if not source.conditions then return reject("configuration-changed") end
    local unchanged, key, subject = Conditions.compare(source.conditions, Conditions.capture(export, source.lines, force, py_state))
    if not unchanged then return reject(key, subject) end
  end
  return true, nil, definition.surface_conditions
end

local function ledger_items(list)
  local result = {}
  for _, item in ipairs(list or {}) do
    result[key(item) .. "/" .. (item.quality or "normal")] = item
  end
  return result
end

local function ledger_equal(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) == "number" then
    return math.abs(a - b) <= math.min(1e-6, 1e-9 * math.max(1, math.abs(a), math.abs(b)))
  end
  if type(a) ~= "table" then return a == b end
  for key, value in pairs(a) do
    if not ledger_equal(value, b[key]) then return false end
  end
  for key in pairs(b) do
    if a[key] == nil then return false end
  end
  return true
end

function Plan.reconcile(factory, verified_export, force)
  if factory.force_index ~= force.index then return false end
  local old, fresh = factory.definition, verified_export.definition
  if old.space_location ~= fresh.space_location or old.pollutant_type ~= fresh.pollutant_type
    or old.source.mining_productivity_bonus ~= fresh.source.mining_productivity_bonus
    or not ledger_equal(old.power_watts, fresh.power_watts)
    or not ledger_equal(old.pollution_per_second, fresh.pollution_per_second)
    or not ledger_equal(old.py_fuel_rates, fresh.py_fuel_rates)
    or not table.compare(factory.export.recipes, verified_export.recipes) then return false end
  for _, field in ipairs({"ingredients", "products", "byproducts", "equipment", "modules"}) do
    if not ledger_equal(ledger_items(old[field]), ledger_items(fresh[field])) then return false end
  end
  if not ledger_equal(old.surface_conditions, fresh.surface_conditions)
    or not ledger_equal(old.source.conditions and old.source.conditions.py,
      fresh.source.conditions and fresh.source.conditions.py) then return false end
  local conditions = Conditions.capture(factory.export, old.source.lines, force)
  if not conditions then return false end

  -- The newly solved plan proves the existing ledger. Leave its quantities,
  -- identity, source FP plan and factory references intact.
  old.source.productivity_bonuses = fresh.source.productivity_bonuses
  old.source.productivity_verification = fresh.source.productivity_verification
  old.source.conditions = conditions
  factory.validation_error = nil
  return true
end

-- Research only changes recipe availability, recipe productivity, and mining
-- availability among the conditions checked here. Mining productivity is frozen.
local mining_key = "mining-with-fluid"

function Plan.track(factory, remove)
  if not storage.plan_research_index then return end
  local index = storage.plan_research_index[factory.force_index]
  if not index then
    if remove then return end
    index = {}
    storage.plan_research_index[factory.force_index] = index
  end
  local source = factory.definition.source
  for _, line in ipairs(source and source.lines or {}) do
    local key = line.mining_resource and mining_key or "recipe/" .. line.recipe
    local ids = index[key]
    if not ids and not remove then ids = {}; index[key] = ids end
    if ids then
      if remove then
        ids[factory.index] = nil
        if not next(ids) then index[key] = nil end
      else
        ids[factory.index] = true
      end
    end
  end
end

function Plan.reindex()
  storage.plan_research_index = {}
  for _, factory in pairs(storage.factories) do Plan.track(factory) end
end

function Plan.research_candidates(force_index, effects)
  if not storage.plan_research_index then Plan.reindex() end
  local index = storage.plan_research_index[force_index] or {}
  local candidates = {}
  for _, effect in ipairs(effects) do
    local kind = effect.type
    if kind == "change-recipe-productivity" or kind == "unlock-recipe" then
      for id in pairs(index["recipe/" .. effect.recipe] or {}) do candidates[id] = true end
    end
    -- Recipe unlocks can also reveal resources or the fluids they require.
    if kind == "mining-with-fluid" or kind == "unlock-recipe" then
      for id in pairs(index[mining_key] or {}) do candidates[id] = true end
    end
  end
  return candidates
end

function Plan.refresh(force_index, configuration_changed, candidates)
  local newly_invalid = 0
  local py_states = {}
  for id in pairs(candidates or storage.factories) do
    local factory = storage.factories[id]
    if factory and not factory.validation_error and (not force_index or factory.force_index == force_index) then
      local force = game.forces[factory.force_index]
      local py_state = py_states[factory.force_index]
      if py_state == nil then
        py_state = force and Conditions.py_state(force) or false
        py_states[factory.force_index] = py_state
      end
      local ok, reason, conditions = Plan.revalidate(factory, force, configuration_changed, py_state)
      if not ok then
        factory.validation_error = reason
        newly_invalid = newly_invalid + 1
      end
      if ok then
        -- Refresh validation metadata only; keep all saved rates and instance assets.
        Binding.update_conditions(factory, conditions)
      end
      -- Invalid snapshots stay invalid until explicitly reimported as a new version.
    end
  end
  return newly_invalid
end

return Plan
