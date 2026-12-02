Factoryplanner = {}
local Binding = require("scripts.binding")
local FP21 = require("scripts.fp-21")
local FP21UI = require("scripts.fp-21-ui")
local Plan = require("scripts.plan")
local Conditions = require("scripts.plan-conditions")
local Mining = require("scripts.mining")
local Output = require("scripts.output-inventory")
local PyTechnology = require("scripts.py-technology")
local Scheduler = require("scripts.scheduler")

-- The retained detail view displays per-minute amounts; normalized definitions use SI rates.
function prefix_to_multiplier(prefix)
  assert(prefix == "", "Super Factory imports unprefixed FP values only")
  return 1
end

function Factoryplanner.on_gui_opened(event) FP21UI.on_gui_opened(event) end

function Factoryplanner.on_fp_refresh(event)
  local player, factory_id = FP21UI.observe_refresh(event)
  if player then PyTechnology.on_fp_refresh(player, factory_id) end
end

local function add_to_contents(contents, type_name_count_quality)
  for _, content in ipairs(contents) do
    if content.type == type_name_count_quality.type
    and content.name == type_name_count_quality.name
    and content.quality == type_name_count_quality.quality then
      content.count = content.count + type_name_count_quality.count
      return
    end
  end

  table.insert(contents, type_name_count_quality)
end

local function import_context(player, factory)
  local py_state = Conditions.py_state(player.force)
  local supported, key, subject = Conditions.check_py_import(factory.lines, py_state)
  if not supported then return nil, {"super-factory-plan." .. key, subject or ""} end
  if py_state and not PyTechnology.export_is_current(player,factory.fp_factory_id,factory.lines,py_state) then
    return nil, {"super-factory-plan.py-refresh-fp"}
  end
  local verified
  if factory.fp_factory_id then
    local current
    current, verified = FP21UI.export_is_current(player, factory)
    if not current then return nil, {"super-factory-plan.fp-refresh-production", factory.name} end
  end
  return {py_state=py_state, productivity_verification=verified}
end

local function build_native_factory(player, factory, context, machine_multiplier, frozen_mining_bonus)
  factory.entities, factory.modules, factory.recipes = {}, {}, {}
  local definition, validation_error, beacon_counts = Plan.compile(factory, player.force, nil, frozen_mining_bonus)
  if not definition then return nil, validation_error end
  definition.source.productivity_verification = context.productivity_verification
  definition.import_settings = {
    machine_multiplier=machine_multiplier, calculate_emissions=factory.calculate_emissions,
  }
  for _, key in ipairs({"products", "byproducts", "ingredients"}) do
    factory[key .. "_have_fluids"] = false
    for _, item in ipairs(factory[key]) do
      if item.type == "fluid" then factory[key .. "_have_fluids"] = true
      end
    end
  end
  for index, line in ipairs(factory.lines) do
    if line.limit ~= nil then return nil, {"super-factory.export-limited"} end
    local proto = prototypes.entity[line.name]
    if not proto then
      return nil, {"super-factory.export-machine", line.name}
    end
    local item = proto.items_to_place_this and proto.items_to_place_this[1]
    if not item then return nil, {"super-factory.export-machine", line.name} end
    local count = math.ceil(line.count)
    add_to_contents(factory.entities, {
      type="item", name=item.name, quality=line.quality, count=item.count * count * machine_multiplier,
    })
    for _, module in ipairs(line.modules) do
      add_to_contents(factory.modules, {type="item", name=module.name, quality=module.quality, count=module.count * count})
    end
    if line.beacon then
      local beacon = line.beacon
      local beacon_item = prototypes.entity[beacon.name].items_to_place_this[1]
      local beacon_count = beacon_counts[index]
      add_to_contents(factory.entities, {type="item", name=beacon_item.name, quality=beacon.quality, count=beacon_item.count * beacon_count})
      for _, module in ipairs(beacon.modules) do
        add_to_contents(factory.modules, {type="item", name=module.name, quality=module.quality, count=module.count * beacon_count})
      end
    end
    factory.recipes[line.recipe] = true
  end
  if Buildings.required_input_slots(factory) > 65535 or Output.required_slots(factory) > 65535 then
    return nil, {"super-factory-plan.capacity"}
  end
  definition.source.conditions = Conditions.capture(factory, factory.lines, player.force, context.py_state)
  if not definition.source.conditions then
    if context.py_state then return nil, {"super-factory-plan.py-technology-unavailable"} end
    for _, line in ipairs(factory.lines) do
      if line.mining_resource then return nil, {"super-factory-plan.mining-resource", line.mining_resource} end
    end
  end
  factory.definition = definition
  factory.fp_factory_id = nil
  factory.lines = nil
  return factory
end


local function current_machine_multiplier()
  return settings.global[mod_prefix .. "machine-requirement-multiplier"].value
end

function Factoryplanner.prepare_export(player, factory)
  local context, reason = import_context(player, factory)
  if not context then return nil, reason end
  return build_native_factory(player, factory, context, current_machine_multiplier())
end

local function comparable_ledger(factory, player, previous, context)
  local old = previous.definition
  local import = old.import_settings
  if not import or type(import.machine_multiplier) ~= "number"
    or type(import.calculate_emissions) ~= "boolean"
    or (import.calculate_emissions and not factory.calculate_emissions) then return end

  local frozen = old.source.mining_productivity_bonus
  if frozen ~= nil then
    local custom = factory.fp_factory_pack.productivity_boni
    local solved_bonus = custom and custom["custom-mining"]
    solved_bonus = solved_bonus or Mining.bonus(player.force)
    if solved_bonus ~= frozen then return end
  end
  local comparable = FP21.export_pack(factory.fp_factory_pack, {
    location={name=factory.space_location, sprite=factory.space_location_icon, pollutant_type=factory.pollutant_type},
    modset=factory.fp_factory_modset, exported_by=factory.exported_by,
    preferences={calculate_emissions=import.calculate_emissions},
  })
  if comparable then return build_native_factory(player, comparable, context, import.machine_multiplier, frozen) end
end

function Factoryplanner.prepare_version(player, factory, previous)
  local context, reason = import_context(player, factory)
  if not context then return nil, reason end
  local validation = previous.validation_error and previous.validation_error[1]
  if context.productivity_verification and (validation == "super-factory-plan.fp-productivity-unverified"
    or validation == "super-factory-plan.productivity-changed") then
    local comparable = comparable_ledger(factory, player, previous, context)
    if comparable and Plan.reconcile(previous, comparable, player.force) then
      for _, building in pairs(storage.buildings) do
        if building.factory_index == previous.index and building.entity.valid then Scheduler.wake(building) end
      end
      Factories.refresh_list()
      return previous.export, nil, true
    end
  end
  return build_native_factory(player, factory, context, current_machine_multiplier())
end

local Mode=require("scripts.operating-mode")

function Factoryplanner.pick_factory(player,factory,minimum_tier)
  local tier,reason=Mode.recommend(factory)
  if not tier then return nil,reason end
  local name=mod.tier_to_container_name[math.max(tier,minimum_tier or 1)]
  if not player.pipette(prototypes.entity[name],"normal",true) then
    return nil,{"super-factory.fp-pick-failed"}
  end
  Binding.remember_placement(player,factory.index)
  return prototypes.entity[name].localised_name
end

function Factoryplanner.give_factory_to_player(player, export, event)
  local factory = Factories.add(export, player.force.index)
  local name,reason=Factoryplanner.pick_factory(player,factory,mod.mouse_button_to_tier[event.button])
  local text=name and {"super-factory.fp-picked",export.name,name}
    or {"super-factory.fp-saved-only",export.name,reason}
  player.create_local_flying_text{create_at_cursor=true,text=text}
  return factory
end

function Factoryplanner.on_gui_click(event)
  local player = game.get_player(event.player_index)
  local export, reason = FP21.export(player)
  if export then export, reason = Factoryplanner.prepare_export(player, export) end
  if not export then
    player.create_local_flying_text{create_at_cursor=true, text=reason}
    return
  end
  Factoryplanner.give_factory_to_player(player, export, event)
end
