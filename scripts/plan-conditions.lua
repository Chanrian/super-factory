local Conditions = {}
local PyTechnology = require("scripts.py-technology")

Conditions.py_state = PyTechnology.state

-- Fields used by FP for crafting rates, fuel, power, emissions and eligibility.
-- Store plain data so the import's conditions survive prototype changes and save/load.
local fields = {
  recipe = {"ingredients","products","main_product","energy","categories","maximum_productivity",
    "emissions_multiplier","allowed_effects","allowed_module_categories","surface_conditions","hidden"},
  machine = {"type","crafting_categories","crafting_speed_quality_multiplier","energy_usage","energy_usage_quality_multiplier",
    "quality_affects_energy_usage","heating_energy","emissions_per_second","effect_receiver","ingredient_count",
    "max_item_product_count","allowed_effects","allowed_module_categories","module_inventory_size","module_slots_quality_bonus",
    "quality_affects_module_slots","surface_conditions","items_to_place_this","uses_force_mining_productivity_bonus",
    "tile_width","tile_height","hidden"},
  drill = {"type","resource_categories","mining_speed","resource_drain_rate_percent","uses_force_mining_productivity_bonus",
    "energy_usage","heating_energy","emissions_per_second","effect_receiver","allowed_effects","allowed_module_categories",
    "module_inventory_size","quality_affects_module_slots","surface_conditions","items_to_place_this","vector_to_place_result",
    "minimum_input_temperature","maximum_input_temperature","tile_width","tile_height","hidden"},
  resource = {"resource_category","infinite_resource","hidden"},
  drill_quality = {"mining_drill_module_slots_bonus","mining_drill_resource_drain_multiplier"},
  beacon = {"type","energy_usage","heating_energy","allowed_effects","allowed_module_categories","module_inventory_size",
    "quality_affects_module_slots","quality_affects_supply_area_distance","distribution_effectivity",
    "distribution_effectivity_bonus_per_quality_level","profile","beacon_counter","surface_conditions","items_to_place_this","hidden"},
  module = {"module_effects","category","consumption_quality_multiplier","speed_quality_multiplier",
    "productivity_quality_multiplier","pollution_quality_multiplier","quality_quality_multiplier","hidden"},
  quality = {"level","beacon_module_slots_bonus","beacon_power_usage_multiplier","beacon_supply_area_distance_bonus",
    "module_consumption_multiplier","module_speed_multiplier","module_productivity_multiplier",
    "module_pollution_multiplier","module_quality_multiplier"},
  item = {"stack_size","fuel_value","fuel_categories","fuel_emissions_multiplier"},
  fluid = {"default_temperature","max_temperature"},
  location = {"surface_properties","hidden"},
}

local function fields_from(prototype, keys)
  local result = {}
  for _,key in ipairs(keys) do result[key]=prototype[key] end
  return result
end

local function capture(factory, lines, py_state)
  local mods = script and script.active_mods
  if not (mods and mods.base and mods.factoryplanner) then return end
  local py_fuels = mods.pycoalprocessing
  local snapshot = {
    versions={base=mods.base,factoryplanner=mods.factoryplanner,quality=mods.quality,
      ["space-age"]=mods["space-age"],pycoalprocessing=py_fuels},
    entries={}, complete=true,
  }
  if py_state then snapshot.py=PyTechnology.snapshot(lines,py_state) end
  local seen = {}
  local function record(kind,name,prototype)
    local key=kind.."/"..name
    if seen[key] then return end
    if not prototype then snapshot.complete=false;return end
    local values=fields_from(prototype,fields[kind])
    seen[key]=values
    if py_fuels and kind=="item" then
      local burnt_result=prototype.burnt_result
      values.burnt_result=burnt_result and burnt_result.name
    end
    snapshot.entries[#snapshot.entries+1]={kind=kind,name=name,values=values}
    return values
  end
  local function record_item(item)
    local prototype=prototypes[item.type][item.name]
    if item.type=="fluid" then record("fluid",item.name,prototype)
    else record("item",item.name,prototype) end
  end
  local function record_modules(modules)
    for _,module in ipairs(modules) do
      record("module",module.name,prototypes.item[module.name])
      record("quality",module.quality,prototypes.quality[module.quality])
    end
  end

  for _,line in ipairs(lines) do
    if line.mining_resource then
      local resource=prototypes.entity[line.mining_resource]
      local values=record("resource",line.mining_resource,resource and resource.type=="resource" and resource)
      if values then
        local properties=resource.mineable_properties
        values.mineable=fields_from(properties,{"minable","mining_time","products","required_fluid","fluid_amount"})
        for _,item in ipairs(properties.products or {}) do record_item(item) end
        if properties.required_fluid then record("fluid",properties.required_fluid,prototypes.fluid[properties.required_fluid]) end
      end
    else
      local recipe=prototypes.recipe[line.recipe]
      if record("recipe",line.recipe,recipe) then
        for _,item in ipairs(recipe.ingredients) do record_item(item) end
        for _,item in ipairs(recipe.products) do record_item(item) end
      end
    end
    local machine=prototypes.entity[line.name]
    local values
    if line.mining_resource then
      values=record("drill",line.name,machine and machine.type=="mining-drill" and machine)
    else
      values=record("machine",line.name,machine)
    end
    if values then
      if not line.mining_resource then
        values.crafting_speed=machine.get_crafting_speed()
        values.fixed_recipe=machine.fixed_recipe and machine.fixed_recipe.name
      end
      values.maximum_energy_usage=machine.get_max_energy_usage()
      local electric=machine.electric_energy_source_prototype
      local burner=machine.burner_prototype
      values.electric=electric and fields_from(electric,{"drain","emissions_per_joule"})
      values.burner=burner and fields_from(burner,{"effectivity","emissions_per_joule","fuel_categories"})
      if line.mining_resource then
        if burner then values.burner.burnt_inventory_size=burner.burnt_inventory_size end
        -- FP removes normal quality's bonus to recover the base slots or power.
        local normal=prototypes.quality.normal
        if machine.quality_affects_module_slots then values.normal_slot_bonus=normal.mining_drill_module_slots_bonus end
        if not machine.energy_usage then values.normal_power_multiplier=normal.default_multiplier end
      end
      values.fluidboxes={}
      for i,box in ipairs(machine.fluidbox_prototypes) do
        values.fluidboxes[i]={production_type=box.production_type,filter=box.filter and box.filter.name}
      end
    end
    if line.fuel then
      local fuel=prototypes.item[line.fuel.name]
      record("item",line.fuel.name,fuel)
      local burnt_result=(py_fuels or line.mining_resource) and fuel and fuel.burnt_result
      if line.mining_resource and burnt_result then seen["item/"..line.fuel.name].burnt_result=burnt_result.name end
      if burnt_result then record("item",burnt_result.name,burnt_result) end
    end
    record("quality",line.quality,prototypes.quality[line.quality])
    if line.mining_resource then record("drill_quality",line.quality,prototypes.quality[line.quality]) end
    record_modules(line.modules)
    if line.beacon then
      local beacon=prototypes.entity[line.beacon.name]
      values=record("beacon",line.beacon.name,beacon)
      if values then
        values.electric=beacon.electric_energy_source_prototype~=nil
        values.supply_area_distance=beacon.get_supply_area_distance()
      end
      record("quality",line.beacon.quality,prototypes.quality[line.beacon.quality])
      record_modules(line.beacon.modules)
    end
  end
  for _,group in ipairs({"ingredients","products","byproducts","entities","modules"}) do
    for _,item in ipairs(factory[group]) do record_item(item) end
  end
  local name=factory.space_location
  if name then
    local space_location=prototypes.space_location[name]
    local values=record("location",name,space_location or prototypes.surface[name])
    if values and space_location then
      values.entities_require_heating=space_location.entities_require_heating
      values.pollutant=space_location.pollutant_type and space_location.pollutant_type.name
    end
  else snapshot.complete=false end

  -- Only the installed Py providers whose contracts we know can be validated.
  for interface in pairs(remote.interfaces) do
    local supported=interface=="fp-integration-factoryplanner"
      or (py_state and (interface=="fp-integration-pyalienlife" or interface=="fp-integration-super-factory"))
      or (py_fuels and interface=="fp-integration-pycoalprocessing")
    if not supported and interface:sub(1,15)=="fp-integration-" then
      snapshot.complete=false
      break
    end
  end
  return snapshot
end

function Conditions.capture(factory,lines,force,py_state)
  if py_state==nil and force then py_state=Conditions.py_state(force) end
  local ok,snapshot=pcall(capture,factory,lines,py_state)
  if not ok then
    log("super-factory: could not record production conditions: "..tostring(snapshot))
    return nil
  end
  return snapshot
end

function Conditions.check_py_import(lines, state)
  if not state then return true end
  if state.unavailable then return false,"py-technology-unavailable" end
  for _,line in ipairs(lines) do
    if state.recipes[line.recipe] then return false,"py-technology-changed",line.recipe end
    if state.machines[line.name] then return false,"py-technology-changed",line.name end
    local effects=state.effects[line.name]
    if effects and (effects.quality or 0)>0 then return false,"quality",line.name end
  end
  return true
end

function Conditions.compare_py(saved, lines, force, state)
  if state==nil then state=Conditions.py_state(force) end
  local previous=saved and saved.py
  if not state and not previous then return true end
  if state and state.unavailable then return false,"py-technology-unavailable" end
  if not (state and previous and previous.version==1) then return false,"configuration-changed" end

  local current=PyTechnology.snapshot(lines,state)
  for _,line in ipairs(lines) do
    if state.recipes[line.recipe] then return false,"py-technology-changed",line.recipe end
    if state.machines[line.name] then return false,"py-technology-changed",line.name end
    if not table.compare(previous.effects[line.name] or {},current.effects[line.name] or {}) then
      return false,"py-technology-changed",line.name
    end
    if previous.enabled[line.recipe]~=current.enabled[line.recipe] then return false,"py-technology-changed",line.recipe end
  end
  if not table.compare(previous.recipes,current.recipes) or not table.compare(previous.machines,current.machines) then
    return false,"py-technology-changed"
  end
  return true
end

local changed_reason={
  recipe="recipe-changed",machine="machine-changed",drill="machine-changed",beacon="machine-changed",module="module-changed",
}

function Conditions.compare(saved,current)
  if not (saved and current) then return false,"configuration-changed" end
  for i,entry in ipairs(saved.entries) do
    local now=current.entries[i]
    if not now or now.kind~=entry.kind or now.name~=entry.name or not table.compare(entry.values,now.values) then
      return false,changed_reason[entry.kind] or "prototype-changed",entry.name
    end
  end
  if not table.compare(saved.versions,current.versions) then return false,"solver-changed" end
  if #saved.entries~=#current.entries or not saved.complete or not current.complete then
    return false,"configuration-changed"
  end
  return true
end

return Conditions
