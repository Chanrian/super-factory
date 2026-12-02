-- Unmodified Factory Planner 2.1: its public full pack contains solved rates.
local adapter = {}
local Mining = require("scripts.mining")
local epsilon = 1e-6
local py_fuels = script and script.active_mods and script.active_mods.pycoalprocessing

local function finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, item in pairs(value) do result[key] = copy(item) end
  return result
end

local function fail(key)
  return nil, {key or "super-factory.export-failed"}
end

local function walk(root, predicate)
  if not root or not root.valid then return nil end
  if predicate(root) then return root end
  for _, child in ipairs(root.children or {}) do
    local found = walk(child, predicate)
    if found then return found end
  end
end

function adapter.enabled()
  local interface = remote and remote.interfaces and remote.interfaces["fp-interface"]
  return interface ~= nil and interface.export_current_factory ~= nil and interface.export_preferences ~= nil
end

-- FP's portable Factory deliberately omits the containing District. Read only
-- its selected semantic label, never numbers or the player's current surface.
function adapter.get_location(root)
  local selected = walk(root, function(element)
    local tags = element.tags or {}
    return tags.mod == "fp" and tags.on_gui_click == "select_district" and element.toggled
  end)
  local parent = selected
  if not parent then
    local overview = walk(root, function(element)
      local tags = element.tags or {}
      return tags.mod == "fp" and tags.on_gui_click == "toggle_districts_view"
    end)
    parent = overview and overview.parent
  end
  local label = walk(parent, function(element)
    return element.type == "label" and type(element.caption) == "string"
      and element.caption:match("^%[img=[^%]]+%] ") ~= nil
  end)
  local sprite = label and label.caption:match("^%[img=([^%]]+)%] ")
  -- FP omits the location icon when its prototype list has only one location.
  -- Match FP 2.1's eligibility rules; never guess from the player's surface.
  if not sprite and parent then
    local count=0
    for _,source in ipairs({{category="space-location",values=prototypes.space_location},
      {category="surface",values=prototypes.surface}}) do
      for name,proto in pairs(source.values or {}) do
        local candidate=source.category.."/"..name
        if not proto.hidden and proto.surface_properties and helpers.is_valid_sprite_path(candidate) then
          count=count+1;sprite=candidate
        end
      end
    end
    if count~=1 then return nil end
  end
  if sprite == "fp_universal_planet" then return {name="universal", sprite=sprite} end
  if sprite == "surface/space-platform" and prototypes.surface and prototypes.surface["space-platform"] then
    return {name="space-platform", sprite=sprite}
  end
  local name = sprite and sprite:match("^space%-location/(.+)$")
  if not name then return nil end -- surface locations cannot be enforced by MH's planet check.
  local proto = prototypes.space_location and prototypes.space_location[name]
  if not proto then return nil end
  local pollutant = proto and proto.pollutant_type
  return {name=name, sprite=sprite, pollutant_type=pollutant and pollutant.name}
end

local function modules(module_set)
  local result = {}
  if type(module_set) ~= "table" or type(module_set.modules) ~= "table" then return nil end
  for _, module in ipairs(module_set.modules) do
    if not module.proto or not module.quality_proto or not finite(module.amount)
      or module.amount < 0 or module.amount % 1 ~= 0 then return nil end
    table.insert(result, {name=module.proto.name, quality=module.quality_proto.name, count=module.amount})
  end
  return result
end

local function convert(pack, context, rates_only)
  if type(pack) ~= "table" or pack.class ~= "Factory" or type(pack.items) ~= "table"
    or type(pack.top_floor) ~= "table" or type(pack.top_floor.products) ~= "table"
    or type(pack.top_floor.ingredients) ~= "table" then return fail("super-factory.fp21-data-format") end
  local location = context.location
  if not location then return fail("super-factory.fp21-location") end
  if location.name == "universal" then return fail("super-factory.export-universal") end
  local calculate_emissions = context.preferences and context.preferences.calculate_emissions

  local result = {name=pack.name, exported_by=context.exported_by,
    space_location=location.name, space_location_icon=location.sprite, pollutant_type=location.pollutant_type,
    power=0, power_prefix="", pollution=0, pollution_prefix="",
    products={}, byproducts={}, ingredients={}, lines={}}

  -- Explicit amount and belt targets must be satisfied; machine targets have
  -- no independently defined rate and therefore use the solver's net output.
  for _, item in ipairs(pack.items) do
    if item.category == "product" and item.active then
      if not item.proto or item.proto.category == "entity" then return fail("super-factory.export-unsupported-item") end
      local definition = item.definition
      local requested
      if definition.type == "amount" then requested = definition.amount
      elseif definition.type == "belts" then
        local belt = definition.belt_proto and prototypes.entity[definition.belt_proto.name]
        if not belt or not belt.belt_speed then return fail() end
        requested = definition.belt_count * belt.belt_speed * 480 * definition.belt_stack
      elseif definition.type == "machines" then
        if not finite(definition.machine_count) or definition.machine_count < 0 then return fail() end
        if definition.machine_count > 0 and item.amount <= 0 then return fail("super-factory-ui.unsatisfied") end
      else return fail() end
      if not finite(item.amount) or item.amount < 0 then return fail() end
      if requested ~= nil then
        if not finite(requested) or requested < 0 then return fail() end
        if requested - item.amount > epsilon * math.max(requested, item.amount) then
          return fail("super-factory-ui.unsatisfied")
        end
      end
    end
  end

  local fluid_temperatures = {}
  local item_indexes = {[result.products]={}, [result.byproducts]={}, [result.ingredients]={}}
  local function add_item(list, item, amount)
    if amount == 0 then return true end
    local proto = item.proto
    local name = proto.name
    local explicit_temperature
    if proto.category == "fluid" then
      local temperature = name:match("|(.+)$") or "unspecified"
      name = name:match("^([^|]+)")
      if fluid_temperatures[name] and fluid_temperatures[name] ~= temperature then
        return fail("super-factory.fp21-fluid-temperatures")
      end
      fluid_temperatures[name] = temperature
      if temperature ~= "unspecified" then
        explicit_temperature = tonumber(temperature)
        if not finite(explicit_temperature) then return fail("super-factory.fp21-fluid-temperatures") end
      end
    end
    if proto.category ~= "item" and proto.category ~= "fluid" then return false end
    local key = proto.category .. "/" .. name
    local existing = item_indexes[list][key]
    if existing then existing.count = existing.count + amount * 60
    else
      local entry = {type=proto.category, name=name, quality="normal", count=amount * 60, temperature=explicit_temperature}
      item_indexes[list][key] = entry
      table.insert(list, entry)
    end
    return true
  end

  local fuel_rates, deposits = {}, {}
  local function collect_floor(floor)
    if type(floor.lines) ~= "table" then return fail() end
    local first = floor.lines[1]
    if floor ~= pack.top_floor and first and first.class == "Line" and not first.active then return true end
    for _, line in ipairs(floor.lines) do
      if line.class == "Floor" then
        local ok, reason = collect_floor(line); if not ok then return nil, reason end
      elseif line.class == "Line" then
        local machine = line.machine
        if not machine or not finite(machine.amount) or machine.amount < 0 then return fail() end
        if line.active and machine.amount == 0 then
          -- Zero-demand lines export zero-valued rows too. A productive zero-machine
          -- drill is FP's infinite-resource workaround, which omits power and capacity.
          local drill = machine.proto and prototypes.entity[machine.proto.name]
          if drill and drill.type == "mining-drill" then
            for _, rows in ipairs({line.products, line.ingredients}) do
              for _, row in ipairs(rows) do
                if row.amount > 0 then
                  local recipe = line.recipe.proto.name
                  return nil, {"super-factory.fp21-mining-capacity", recipe:match("^impostor%-(.+)$") or recipe}
                end
              end
            end
          end
        end
        if line.active and machine.amount > 0 then
          local machine_modules = modules(machine.module_set)
          if not machine_modules or not machine.proto or not machine.quality_proto
            or not line.recipe or not line.recipe.proto then return fail() end
          local machine_proto = prototypes.entity[machine.proto.name]
          if machine_proto and machine_proto.heat_energy_source_prototype then
            return fail("super-factory.export-heat")
          end
          local entry = {name=machine.proto.name, quality=machine.quality_proto.name,
            recipe=line.recipe.proto.name, count=machine.amount, modules=machine_modules}
          if machine_proto and machine_proto.type == "mining-drill" then
            local resource, resource_error = Mining.resource(entry.recipe, machine_proto)
            if not resource then return nil, resource_error or {"super-factory-plan.mining-resource", entry.recipe} end
            local deposit_rate, reason = Mining.verify_line(line, resource, machine_proto, location.pollutant_type)
            if not deposit_rate then return nil, reason end
            entry.mining_resource = resource.name
            local name = "custom-" .. resource.name
            deposits[name] = (deposits[name] or 0) + deposit_rate
          end
          local fuel = machine.fuel
          if fuel then
            if type(fuel) ~= "table" or type(fuel.proto) ~= "table" or type(fuel.proto.name) ~= "string"
              or not finite(fuel.amount) or fuel.amount < 0 then return fail() end
            entry.fuel = {name=fuel.proto.name, rate=fuel.amount}
            local name = entry.fuel.name
            if py_fuels or entry.mining_resource or name == "coal" then
              fuel_rates[name] = (fuel_rates[name] or 0) + entry.fuel.rate
            end
          end
          local beacon = line.beacon
          if beacon then
            if not finite(beacon.amount) or beacon.amount < 0 then return fail() end
            if beacon.amount > 0 then
              if not finite(beacon.amount_per_machine) or beacon.amount_per_machine <= 0 then
                return fail("super-factory.fp21-beacon-ratio")
              end
              local beacon_modules = modules(beacon.module_set)
              if not beacon_modules or not beacon.proto or not beacon.quality_proto then return fail() end
              entry.beacon = {name=beacon.proto.name, quality=beacon.quality_proto.name, count=beacon.amount,
                total_count=math.max(1,math.ceil(machine.amount * beacon.amount_per_machine - epsilon)), modules=beacon_modules}
            end
          end
          table.insert(result.lines, entry)
        end
      else return fail() end
    end
    return true
  end
  local ok, reason = collect_floor(pack.top_floor)
  if not ok then return nil, reason end
  for _, category in ipairs({"products", "ingredients"}) do
    for _, item in ipairs(pack.top_floor[category]) do
      if type(item.proto) ~= "table" or not finite(item.amount) or item.amount < 0 then return fail() end
      if item.proto.category == "entity" then
        local name = item.proto.name
        if name == "custom-electric-power" and category == "ingredients" then
          result.power = result.power + item.amount
        elseif location.pollutant_type and name == "custom-" .. location.pollutant_type then
          if calculate_emissions then
            result.pollution = result.pollution + item.amount * (category == "products" and 1 or -1)
          end
        elseif item.amount > 0 then
          -- Floors normally hide deposits. Accept an exposed deposit only up to
          -- the matching verified lines' total. Their real mining fluid stays in the balance.
          if category ~= "ingredients" or not deposits[name] or item.amount > deposits[name] * (1 + epsilon) then
            return fail((name == "custom-heat-power" or name == "custom-heating-power")
              and "super-factory.export-heat" or "super-factory.export-unsupported-item")
          end
          deposits[name] = math.max(0, deposits[name] - item.amount)
        end
      elseif category == "products" then
        local target = item.required_amount or item.target_amount or 0
        if not finite(target) or target < 0 or target > item.amount + epsilon then return fail() end
        target = math.min(item.amount, target)
        -- FP may round the demand and its solved total one floating-point step apart.
        -- Keep the entire quantity in the primary row if their difference is only roundoff.
        if target>0 and item.amount-target<=8*2^-52*item.amount then target=item.amount end
        local ok, reason = add_item(result.products, item, target)
        if not ok then return nil, reason or {"super-factory.export-failed"} end
        ok, reason = add_item(result.byproducts, item, item.amount - target)
        if not ok then return nil, reason or {"super-factory.export-failed"} end
      else
        local ok, reason = add_item(result.ingredients, item, item.amount)
        if not ok then return nil, reason or {"super-factory.export-failed"} end
      end
    end
  end

  if #result.lines == 0 or (#result.products == 0 and #result.byproducts == 0) then return fail("super-factory.export-no-factory") end

  for name, rate in pairs(fuel_rates) do
    local input = item_indexes[result.ingredients]["item/" .. name]
    local count = rate * 60
    if not finite(count) then return fail() end
    if input and count > 0 then
      -- FP has already netted internally produced fuel against consumption.
      -- Allocate the net external supply to fuel first, ignoring solver roundoff.
      local roundoff = 8 * 2^-52 * input.count
      input.fuel_count = input.count - count <= roundoff and input.count or count
    end
  end

  if rates_only then return result end
  result.calculate_emissions = calculate_emissions == true
  result.fp_factory_pack = copy(pack)
  result.fp_factory_pack_schema = 2
  result.fp_factory_modset = copy(context.modset or {})
  result.fp_factory_pack_version = result.fp_factory_modset.factoryplanner
  if not result.fp_factory_pack_version then return fail() end
  result.fp_factory_export_string = helpers.encode_string(helpers.table_to_json({
    export_modset=result.fp_factory_modset, factories={result.fp_factory_pack}}))
  return result
end

-- Old 0.1.0 snapshots could omit small positive flows or their machines. Keep their paid
-- work intact and ask for a new version if the original FP pack yields different rates.
function adapter.saved_rates_match(factory)
  local export=factory.export
  if export.fp_factory_pack_schema~=2 then return true end
  local context={location={name=export.space_location,sprite=export.space_location_icon,pollutant_type=export.pollutant_type},
    preferences={calculate_emissions=true}}
  local ok,normalized=pcall(convert,export.fp_factory_pack,context,true)
  if not ok or not normalized then return false end
  for _,field in ipairs({"ingredients","products","byproducts"}) do
    if not table.compare(normalized[field],export[field]) then return false end
  end
  return table.compare(normalized.lines,factory.definition.source.lines)
end

function adapter.export_pack(pack, context)
  local ok, result, reason = pcall(convert, pack, context or {})
  if not ok then
    log("super-factory: FP conversion error: " .. tostring(result))
    return fail("super-factory.fp21-data-format")
  end
  return result, reason
end

local function selected_factory(root)
  return walk(root, function(element)
    local tags = element.tags or {}
    return tags.mod == "fp" and tags.on_gui_click == "act_on_factory" and element.toggled
  end)
end

local function districts_view(root)
  return walk(root, function(element)
    local tags = element.tags or {}
    return tags.mod == "fp" and tags.on_gui_click == "toggle_districts_view" and element.toggled
  end) ~= nil
end

function adapter.current_factory_id(player)
  local root = player.gui.screen["fp_frame_main_dialog"]
  if not root or not root.valid or not root.visible or player.opened ~= root then return end
  if districts_view(root) then return end
  local selected = selected_factory(root)
  if selected then
    local flags = selected.tags.flags or {}
    if not flags.archived and flags.valid ~= false then return selected.tags.factory_id, root end
  end
end

function adapter.export(player)
  if not adapter.enabled() then return fail("super-factory.fp21-interface") end
  local root = walk(player.gui.screen, function(element)
    return element.name == "fp_frame_main_dialog" or element.name == "factoryplanner_mainframe"
  end)
  local selected = selected_factory(root)
  if not selected or districts_view(root) then return fail("super-factory.export-no-factory") end
  local flags = selected.tags.flags or {}
  if flags.archived then return fail("super-factory.export-archived") end
  if flags.valid == false then return fail() end
  local location = adapter.get_location(root)
  if not location then return fail("super-factory.fp21-location") end
  local ok, pack = pcall(remote.call, "fp-interface", "export_current_factory", player.index)
  if not ok then
    log("super-factory: FP export_current_factory failed: " .. tostring(pack))
    return fail("super-factory.fp21-call-failed")
  end
  if not pack then return fail("super-factory.export-no-factory") end
  local prefs_ok, preferences = pcall(remote.call, "fp-interface", "export_preferences", player.index)
  if not prefs_ok then
    log("super-factory: FP export_preferences failed: " .. tostring(preferences))
    return fail("super-factory.fp21-call-failed")
  end
  if type(preferences) ~= "table" then return fail("super-factory.fp21-data-format") end
  local result, reason = adapter.export_pack(pack, {location=location, preferences=preferences,
    exported_by=player.name, modset=script.active_mods})
  if result then result.fp_factory_id = selected.tags.factory_id end
  return result, reason
end

return adapter
