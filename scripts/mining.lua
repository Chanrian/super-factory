-- Factory Planner's impostor recipes refer to resource prototypes, never live deposits.
local Mining = {}

function Mining.resource(recipe, drill)
  local name = type(recipe) == "string" and recipe:match("^impostor%-(.+)$")
  local resource = name and prototypes.entity[name]
  if drill and drill.type == "mining-drill" and resource and resource.type == "resource"
    and drill.resource_categories and drill.resource_categories[resource.resource_category] then
    if resource.hidden then return nil, {"super-factory-plan.mining-resource-locked", resource.name} end
    if drill.hidden then return nil, {"super-factory.export-machine", drill.name} end
    local mine = resource.mineable_properties
    if mine.minable and mine.products and #mine.products > 0 then return resource end
  end
end

local function invalid_resource(name)
  return nil, {"super-factory-plan.mining-resource", name}
end

function Mining.verify_line(line, resource, drill, pollutant)
  local mine = resource.mineable_properties
  if resource.infinite_resource or mine.mining_time <= 0.001 then
    return nil, {"super-factory.fp21-mining-capacity", resource.name}
  end
  local deposit_name = "custom-" .. resource.name
  if resource.name == "electric-power" or resource.name == "heat-power" or resource.name == "heating-power"
    or prototypes.airborne_pollutant[resource.name] then return invalid_resource(resource.name) end
  local deposit, liquid_input, power = 0, false, false
  local products = {}
  for _, product in ipairs(mine.products) do products[product.type .. "/" .. product.name] = true end
  local fuel = line.machine.fuel
  local fuel_item = fuel and fuel.proto and prototypes.item[fuel.proto.name]
  local residue = fuel_item and fuel_item.burnt_result
  if residue then products["item/" .. residue.name] = true end
  if type(line.ingredients) ~= "table" or type(line.products) ~= "table" then return invalid_resource(resource.name) end
  for _, side in ipairs({"ingredients", "products"}) do
    for _, row in ipairs(line[side]) do
      if type(row.amount) ~= "number" or not (row.amount >= 0 and row.amount < math.huge) or not row.proto then
        return invalid_resource(resource.name)
      end
      if row.amount > 0 then
        local kind, name = row.proto.category, row.proto.name
        if kind == "entity" then
          if side == "ingredients" and name == deposit_name then deposit = deposit + row.amount
          elseif side == "ingredients" and name == "custom-electric-power" then power = true
          elseif name == "custom-heat-power" or name == "custom-heating-power" then
            return nil, {"super-factory.export-heat"}
          elseif not pollutant or name ~= "custom-" .. pollutant then
            return nil, {"super-factory.export-unsupported-item"}
          end
        else
          if kind == "fluid" then name = name:match("^([^|]+)") end
          if side == "products" then
            if not products[kind .. "/" .. name] then return invalid_resource(resource.name) end
          elseif kind == "fluid" and name == mine.required_fluid then liquid_input = true
          elseif not (kind == "item" and fuel_item and name == fuel_item.name) then
            return invalid_resource(resource.name)
          end
        end
      end
    end
  end
  local quality = prototypes.quality[line.machine.quality_proto.name]
  if not quality then return nil, {"super-factory-plan.quality", drill.name} end
  if drill.resource_drain_rate_percent * quality.mining_drill_resource_drain_multiplier > 0 and deposit <= 0 then
    return invalid_resource(resource.name)
  end
  if mine.required_fluid and not liquid_input and not products["fluid/" .. mine.required_fluid] then
    return invalid_resource(resource.name)
  end
  if mine.required_fluid then
    local temperatures = line.recipe.temperatures or {}
    local temperature = temperatures[mine.required_fluid]
    if temperature and not (temperature >= (drill.minimum_input_temperature or -math.huge)
      and temperature <= (drill.maximum_input_temperature or math.huge)) then
      return nil, {"super-factory-plan.temperature", mine.required_fluid}
    end
  end
  local electric = drill.electric_energy_source_prototype
  if electric and not power then
    local receiver = drill.effect_receiver
    local minimum_consumption = receiver and receiver.consumption_limits.low or -0.8
    if electric.drain > 0 or (drill.get_max_energy_usage() > 0 and minimum_consumption > -1) then
      return nil, {"super-factory.fp21-mining-capacity", resource.name}
    end
  end
  return deposit
end

local function has_fluidbox(drill, direction, name)
  for _, box in ipairs(drill.fluidbox_prototypes) do
    -- FP treats boxes without an explicit production_type (e.g. the electric drill)
    -- as inputs. Output boxes on FP-compatible drills are marked "output".
    if (box.production_type == "output") == (direction == "output")
      and (not box.filter or box.filter.name == name) then return true end
  end
  return false
end

-- FP generates its location list from prototypes. A visible surface takes
-- precedence over a planet of the same name, as in generator.locations.generate.
local function visible_location(prototype, category)
  return not prototype.hidden and prototype.surface_properties
    and helpers.is_valid_sprite_path(category .. "/" .. prototype.name)
end

local function index_locations()
  local locations, by_resource = {}, {}
  for name, surface in pairs(prototypes.surface) do
    if visible_location(surface, "surface") then locations[name] = true end
  end
  for name, location in pairs(prototypes.space_location) do
    if not locations[name] and visible_location(location, "space-location") then
      locations[name] = true
      local settings = location.type == "planet" and location.map_gen_settings
      local entities = settings and settings.autoplace_settings and settings.autoplace_settings.entity
      for entity_name in pairs(entities and entities.settings or {}) do
        local entity = prototypes.entity[entity_name]
        if entity and entity.type == "resource" then
          by_resource[entity_name] = by_resource[entity_name] or {}
          by_resource[entity_name][name] = true
        end
      end
    end
  end
  return locations, by_resource
end

local locations, resource_locations
function Mining.recipe(resource, drill, force, location)
  if not force.is_visible{type="entity", name=resource.name} then
    return nil, {"super-factory-plan.mining-resource-locked", resource.name}
  end
  if not locations then locations, resource_locations = index_locations() end
  -- FP leaves deposits available everywhere when no selectable planet declares them.
  local declared = resource_locations[resource.name]
  if not locations[location] or (declared and not declared[location]) then
    return nil, {"super-factory-plan.mining-location", resource.name, location}
  end
  local mine = resource.mineable_properties
  if resource.infinite_resource or mine.mining_time <= 0.001 then
    return nil, {"super-factory.fp21-mining-capacity", resource.name}
  end
  local ingredients = {}
  local fluid = mine.required_fluid
  if fluid then
    if not force.mining_with_fluid or not force.is_visible{type="mining-with-fluid"}
      or not force.is_visible{type="fluid", name=fluid} then
      return nil, {"super-factory-plan.mining-fluid-locked", fluid}
    end
    if not mine.fluid_amount or mine.fluid_amount <= 0 or not has_fluidbox(drill, "input", fluid) then
      return nil, {"super-factory-plan.mining-resource", resource.name}
    end
    ingredients[1] = {type="fluid", name=fluid, minimum_temperature=drill.minimum_input_temperature,
      maximum_temperature=drill.maximum_input_temperature}
  end
  for _, product in ipairs(mine.products) do
    if (product.type == "item" and not drill.vector_to_place_result)
      or (product.type == "fluid" and not has_fluidbox(drill, "output", product.name)) then
      return nil, {"super-factory-plan.mining-resource", resource.name}
    end
  end
  -- Quantities, including mining fluid, are already in FP's solved net rates.
  return {ingredients=ingredients, products=mine.products}
end

local has_mining_technology
function Mining.uses_productivity(drill)
  if drill.uses_force_mining_productivity_bonus then return true end
  if has_mining_technology == nil then
    -- FP also sets productivity_recipe on ALL resource recipes when a mining
    -- productivity technology exists. 2.1.21 omits hidden technologies.
    local filters = {{filter="has-effects"}}
    if script.active_mods.factoryplanner == "2.1.21" then
      filters[2] = {filter="hidden", invert=true, mode="and"}
    end
    has_mining_technology = false
    for _, technology in pairs(prototypes.get_technology_filtered(filters)) do
      for _, effect in ipairs(technology.effects) do
        if effect.type == "mining-drill-productivity-bonus" then
          has_mining_technology = true
          return true
        end
      end
    end
  end
  return has_mining_technology
end

function Mining.bonus(force)
  return math.floor((force.mining_drill_productivity_bonus or 0) * 10000 + 1e-4)
end

return Mining
