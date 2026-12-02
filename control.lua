require("util")
require("shared")
require("scripts.factoryplanner")
require("scripts.luagui-pretty-print")

Factories = require("scripts.factories")
Buildings = require("scripts.buildings")
Crafter = require("scripts.crafter")
local FP21 = require("scripts.fp-21")
local FP21UI = require("scripts.fp-21-ui")
Information = require("scripts.information-panel")
Management = require("scripts.management")
local Requests = require("scripts.construction-requests")
local Output = require("scripts.output-inventory")
local Scheduler=require("scripts.scheduler")
local Lifecycle=require("scripts.lifecycle")
local Plan=require("scripts.plan")
local PyTechnology=require("scripts.py-technology")
local Binding=require("scripts.binding")
local Clock=require("scripts.native-clock")
local Ports=require("scripts.fluid-ports")
local FluidLayout=require("fluid-port-layout")
script.on_event(defines.events.on_player_fast_transferred,function(event)
  Requests.on_fast_transfer(event)
  local building=event.entity and storage.buildings[event.entity.unit_number]
  Scheduler.wake(building)
end)

-- Manual inventory moves can remove installed equipment between native completions.
script.on_event({defines.events.on_player_cursor_stack_changed,defines.events.on_player_main_inventory_changed},function(event)
  local player=game.get_player(event.player_index)
  if event.name==defines.events.on_player_cursor_stack_changed then
    Binding.on_cursor_changed(player)
    Ports.on_cursor_changed(player)
  end
  if player.opened_gui_type~=defines.gui_type.entity then return end
  local entity=player.opened
  if entity and entity.valid and mod.container_names_map[entity.name] then
    local building=storage.buildings[entity.unit_number]
    if building and (building.retained_input_filters or building.retained_input_tail) then
      Buildings.clear_retained_slots(building)
    end
    Requests.invalidate(building)
    Scheduler.wake(building)
  end
end)
script.on_load(function()
  FP21UI.on_load()
  Information.on_load()
  Requests.on_load()
  Management.on_load()
  PyTechnology.on_load()
  Ports.sync_preview_timer()
  local full_upgrade=storage.schema_version~=4 or (storage.graphics_revision or 0)<4 or storage.audit_revision~=4
    or storage.fp_productivity_revision~=Plan.productivity_revision
    or storage.production_settings_revision~=Lifecycle.production_settings_revision
    or storage.clock_revision~=3 or storage.fluid_intake_revision~=2 or storage.fluid_port_layout_revision~=Ports.layout_revision
  local upgrade
  if full_upgrade then
    upgrade=Lifecycle.initialize
  elseif storage.graphics_revision~=Buildings.graphics_revision or storage.fp_mining_bonuses then
    upgrade=function()
      if storage.graphics_revision~=Buildings.graphics_revision then Lifecycle.refresh_displays() end
      Lifecycle.restore_mining_plans()
    end
  end
  Scheduler.on_load(upgrade)
end)

script.on_event(defines.events.on_gui_opened, function(event)
  Factoryplanner.on_gui_opened(event)
  Factories.on_gui_opened(event)
  Buildings.invalidate_fluid_connections_near(event.entity)
  Information.on_gui_opened(event)
end)

local function owns_gui(element)
  return element and element.valid and element.get_mod()==script.mod_name
end

script.on_event(defines.events.on_gui_click, function(event)
  local element=event.element
  if not element or not element.valid then return end
  local owner=element.get_mod()
  local tags=element.tags
  if owner=="factoryplanner" and tags.mod=="fp" then
    if tags.on_gui_click=="refresh_production" then Factoryplanner.on_fp_refresh(event) end
    FP21UI.observe(event)
    return
  end
  if owner~=script.mod_name then return end
  if element.name==mod_prefix.."fp-return" then
    FP21UI.queue(event, "return")
  elseif element.name==mod_prefix.."summon-super-factory" then
    FP21UI.queue(event, "export")
  elseif type(tags.action)=="string" and tags.action:sub(1,#mod_prefix)==mod_prefix then
    Management.on_gui_click(event)
    if not element.valid then return end
    Factories.on_gui_click(event)
    if element.valid then Information.on_gui_click(event) end
  end
end)

mod = {}

mod.container_name_to_tier = {}
mod.tier_to_container_name = {}
mod.container_name_to_eei_name = {}
mod.container_names_list = {}
mod.output_names_list = {}
mod.on_created_entity_filter = {}

for i = 1, 6 do
  local tier = (i - 1) % 3 + 1
  local name = mod_prefix .. "container-" .. i
  mod.container_name_to_tier[name] = tier
  mod.tier_to_container_name[tier] = mod_prefix .. "container-" .. tier
  mod.container_name_to_eei_name[name] = mod_prefix .. "eei-" .. tier
  table.insert(mod.container_names_list, name)
  table.insert(mod.output_names_list,mod_prefix.."output-"..i)
  table.insert(mod.on_created_entity_filter, {      filter = "name", name = mod_prefix .. "container-" .. i})
  table.insert(mod.on_created_entity_filter, {filter = "ghost_name", name = mod_prefix .. "container-" .. i})
end

mod.container_names_map = util.list_to_map(mod.container_names_list)

-- Script-spawned power, fluid and timing entities.
mod.compound_child_names_list = {mod_prefix .. "free-clock", mod_prefix .. "long-clock", mod_prefix .. "long-free-clock"}
for tier=1,3 do
  local size=FluidLayout.size(tier)
  local current=FluidLayout.item_ports(size,FluidLayout.east_output)
  local legacy=FluidLayout.item_ports(size,FluidLayout.north_south)
  table.insert(mod.output_names_list,mod_prefix..current.output.name)
  table.insert(mod.compound_child_names_list,mod_prefix..current.input.name)
  table.insert(mod.compound_child_names_list,mod_prefix..legacy.input.name)
  for _,kind in ipairs(FluidLayout.extra_interface_kinds) do
    table.insert(mod.compound_child_names_list,mod_prefix..FluidLayout.interface_name(kind,tier))
  end
  table.insert(mod.compound_child_names_list,mod_prefix..FluidLayout.interface_name(FluidLayout.north_south,tier,true))
end
for i = 1, 6 do
  table.insert(mod.compound_child_names_list, mod_prefix .. "crafter-a-" .. i)
  table.insert(mod.compound_child_names_list, mod_prefix .. "eei-" .. i)
  table.insert(mod.compound_child_names_list, mod_prefix .. "crafter-b-" .. i)
end
mod.compound_child_names_map = util.list_to_map(mod.compound_child_names_list)
mod.output_names_map = util.list_to_map(mod.output_names_list)

mod.mouse_button_to_tier = {
  [defines.mouse_button_type.left  ] = 1,
  [defines.mouse_button_type.middle] = 2,
  [defines.mouse_button_type.right ] = 3,
}

mod.next_index_for = function(key)
  local id = (storage.index[key] or 0) + 1
  storage.index[key] = id
  return id
end

script.on_init(function()
  storage.schema_version = 4
  storage.index = {} -- {string -> number}

  storage.factories = {} -- {number -> struct}
  storage.buildings = {} -- {unit_number -> struct}
  storage.deathrattles = {}

  storage.playerdata = {}
  Information.initialize()
  Requests.initialize()
  for _, player in pairs(game.players) do
    mod.on_player_created({player_index = player.index})
  end
  PyTechnology.initialize()
  Lifecycle.initialize()
end)

script.on_configuration_changed(function(event)
  -- Same-version clock, display and port changes preserve the imported rates.
  local layout_upgrade=(storage.graphics_revision~=Buildings.graphics_revision or storage.production_settings_revision~=Lifecycle.production_settings_revision
    or (storage.clock_revision or 0)<3
    or storage.fluid_intake_revision~=2 or storage.fluid_port_layout_revision~=Ports.layout_revision) and storage.schema_version==4
    and not event.old_version and not event.new_version and not event.mod_startup_settings_changed
    and not event.migration_applied and next(event.mod_changes)==nil
  local own=event.mod_changes[script.mod_name]
  local modules_only=own and own.old_version=="1.0.1" and own.new_version=="1.0.2"
    and not event.old_version and not event.new_version and not event.mod_startup_settings_changed
    and not event.migration_applied
  if modules_only then
    for name in pairs(event.mod_changes) do
      if name~=script.mod_name then modules_only=false; break end
    end
  end
  PyTechnology.initialize()
  -- Direct slots are empty on upgrade and the FP solver/prototypes are unchanged.
  Lifecycle.initialize(not layout_upgrade,modules_only)
  for _,player in pairs(game.players) do
    FP21UI.clear_freshness(storage.playerdata[player.index])
    mod.recreate_relative_gui(player)
    Ports.on_cursor_changed(player)
  end
  Factories.refresh_list()
end)

mod.relative_frame_left_name = mod_prefix .. "frame-left"
mod.relative_frame_right_name = mod_prefix .. "frame-right"

mod.on_player_created = function (event)
  local player = game.get_player(event.player_index) --[[@as LuaPlayer]]
  storage.playerdata[player.index] = {
    player = player,
    py_fp_force_index = PyTechnology.enabled() and player.force.index or nil,
  }

  mod.recreate_relative_gui(player)
end

mod.recreate_relative_gui = function(player)
  local frame = player.gui.relative[mod.relative_frame_left_name]
  if frame then frame.destroy() end

  frame = player.gui.relative.add{
    type = "frame",
    name = mod.relative_frame_left_name,
    anchor = {
      gui = defines.relative_gui_type.container_gui,
      position = defines.relative_gui_position.left,
      names = mod.container_names_list,
    },
  }
  frame.style.top_padding = 8

  local inner = frame.add{
    type = "frame",
    name = "inner",
    style = "inside_shallow_frame",
    direction = "vertical",
  }

  local scroll_pane = inner.add{
    type = "scroll-pane",
    name = "scroll-pane",
    style = "list_box_scroll_pane",
    vertical_scroll_policy = "always",
  }
  scroll_pane.style.padding = 1
  scroll_pane.style.top_padding = 4
  scroll_pane.style.bottom_padding = 4
  scroll_pane.style.vertically_stretchable = true
  scroll_pane.style.minimal_width = 340 + 14 -- to make sure it is not thin when empty
end

mod.on_player_removed = function (event)
  Management.close(event.player_index)
  Information.close(event.player_index)
  Ports.clear_preview(event.player_index)
  storage.playerdata[event.player_index] = nil
end

script.on_event(defines.events.on_player_created, mod.on_player_created)
script.on_event(defines.events.on_player_removed, mod.on_player_removed)
script.on_event(defines.events.on_player_left_game,function(event)
  Management.close(event.player_index)
  Information.close(event.player_index)
  Ports.clear_preview(event.player_index)
end)
script.on_event({defines.events.on_player_joined_game,defines.events.on_player_changed_surface},function(event)
  Ports.clear_preview(event.player_index)
  Ports.on_cursor_changed(game.get_player(event.player_index))
end)
script.on_event(defines.events.on_gui_checked_state_changed,function(event)
  if owns_gui(event.element) then Management.on_checked(event) end
end)
script.on_event(defines.events.on_gui_selection_state_changed,function(event)
  if not owns_gui(event.element) then return end
  Management.on_selection(event)
  if event.element.valid then Information.on_selection(event) end
end)
script.on_event(defines.events.on_gui_text_changed,function(event)
  local element=event.element
  if not owns_gui(element) then return end
  local action=element.tags.action
  if action==mod_prefix.."multiplier-field" then
    Information.on_multiplier_changed(event)
    Management.on_multiplier_changed(event)
  elseif action==mod_prefix.."plan-search" then
    Management.on_plan_search(event)
    Information.on_plan_search(event)
  end
end)
script.on_event(defines.events.on_gui_confirmed,function(event)
  if owns_gui(event.element) then Management.on_confirmed(event) end
end)
script.on_event(defines.events.on_gui_selected_tab_changed,function(event)
  if owns_gui(event.element) then Management.on_tab_changed(event) end
end)
script.on_event({defines.events.on_player_display_resolution_changed,defines.events.on_player_display_scale_changed},function(event)
  Management.on_display_changed(event)
  Information.on_display_changed(event)
end)
script.on_event(mod_prefix.."open-management",function(event)
  Management.toggle(game.get_player(event.player_index))
end)

local function observe_fp(event) FP21UI.observe(event) end
script.on_event("fp_toggle_interface", observe_fp)
script.on_event("fp_toggle_compact_view", observe_fp)
script.on_event("fp_refresh_production", Factoryplanner.on_fp_refresh)
script.on_event(defines.events.on_lua_shortcut, function(event)
  if event.prototype_name == "fp_open_interface" then observe_fp(event) end
  if event.prototype_name==mod_prefix.."open-management" then Management.toggle(game.get_player(event.player_index)) end
end)

local removal_filter={}
for _, pipe_type in ipairs(Ports.pipe_types) do
  local filter={filter="type",type=pipe_type}
  removal_filter[#removal_filter+1]=filter
  mod.on_created_entity_filter[#mod.on_created_entity_filter+1]=filter
  mod.on_created_entity_filter[#mod.on_created_entity_filter+1]={filter="ghost_type",type=pipe_type}
end
for _, name in ipairs(mod.container_names_list) do removal_filter[#removal_filter+1]={filter="name",name=name} end
table.insert(mod.on_created_entity_filter, {filter = "type", type = "inserter"})
table.insert(mod.on_created_entity_filter, {filter = "type", type = "loader"})
table.insert(mod.on_created_entity_filter, {filter = "type", type = "loader-1x1"})
for _,name in ipairs(mod.output_names_list) do table.insert(mod.on_created_entity_filter,{filter="name",name=name}) end
for _, name in ipairs(mod.compound_child_names_list) do
  table.insert(mod.on_created_entity_filter, {filter = "name", name = name})
end


for _, event in ipairs({
  defines.events.on_built_entity,
  defines.events.on_robot_built_entity,
  defines.events.on_space_platform_built_entity,
  defines.events.script_raised_built,
  defines.events.script_raised_revive,
  defines.events.on_entity_cloned,
}) do
  script.on_event(event, function(event)
    local entity = event.entity or event.destination
    if mod.container_names_map[get_entity_name(entity)] then
      Buildings.on_created_entity(event)
    elseif mod.output_names_map[entity.name] then
      -- Parent cloning copies configuration only; discard cloned compound children.
      if event.name == defines.events.on_entity_cloned then entity.destroy() end
    elseif mod.compound_child_names_map[entity.name] then
      -- EEI / crafters are only created in Buildings.on_created_entity (no raise_built).
      -- Area clone / undo / editor copies leave untracked duplicates on the power network.
      entity.destroy()
    else
      Buildings.invalidate_fluid_connections_near(entity)
      Output.retarget(entity)
    end
  end, mod.on_created_entity_filter)
end

for _, event in ipairs({
  defines.events.on_pre_player_mined_item,
  defines.events.on_robot_pre_mined,
  defines.events.on_entity_died,
  defines.events.script_raised_destroy,
}) do
  script.on_event(event, function(event)
    Buildings.invalidate_fluid_connections_near(event.entity)
  end, removal_filter)
end

for _, event in ipairs({defines.events.on_player_mined_entity, defines.events.on_robot_mined_entity,
  defines.events.on_space_platform_mined_entity}) do
  script.on_event(event, function(event)
    Lifecycle.mine(event)
  end, removal_filter)
end

for _, event in ipairs({defines.events.on_player_rotated_entity, defines.events.on_player_flipped_entity}) do
  script.on_event(event, function(event)
    Buildings.invalidate_fluid_connections_near(event.entity)
    Output.retarget(event.entity)
  end)
end

script.on_event(defines.events.on_gui_closed, function(event)
  Management.on_gui_closed(event)
  Information.on_gui_closed(event)
  Buildings.invalidate_fluid_connections_near(event.entity)
end)



script.on_event(defines.events.on_object_destroyed,Lifecycle.destroyed)
script.on_event(defines.events.on_pre_surface_deleted,Lifecycle.clear_surface)
script.on_event(defines.events.on_pre_surface_cleared,Lifecycle.clear_surface)

local function fh_add_items_drop_target_entity(target)
  local items = {}

  local id=target.unit_number
  local building=storage.buildings[id] or storage.buildings[(storage.information_targets or {})[id]]
  local factory=building and storage.factories[building.factory_index]

  if factory then
    for _, key in ipairs({"ingredients"}) do
      for _, item in ipairs(factory.export[key]) do
        if item.type == "item" then
          table.insert(items, {name = item.name, quality = item.quality})
        end
      end
    end
  end

  return items
end

local function fh_add_items_pickup_target_entity(target)
  local items = {}

  if mod.container_names_map[target.name] then return items end
  local index=(storage.information_targets or {})[target.unit_number]
  local building = index and storage.buildings[index]
  if not building then return items end
  local factory = storage.factories[building.factory_index]

  if factory then
    for _, key in ipairs({"products", "byproducts"}) do
      for _, item in ipairs(factory.export[key]) do
        if item.type == "item" then
          table.insert(items, {name = item.name, quality = item.quality})
        end
      end
    end
  end

  return items
end

local function get_held_factory_fp_pack(player_index)
  local factory=Factories.held_by(player_index)
  return factory and factory.export.fp_factory_pack
end

local function get_held_factory_index(player_index)
  local factory=Factories.held_by(player_index)
  return factory and factory.index
end

local function get_held_factory_fp_export(player_index)
  local factory=Factories.held_by(player_index)
  if not factory or not factory.export.fp_factory_pack then return nil end
  return {factory=factory.export.fp_factory_pack,schema=factory.export.fp_factory_pack_schema or 1,
    version=factory.export.fp_factory_pack_version}
end
script.on_event(mod_prefix .. "toggle-pause", function(event)
  local player = game.get_player(event.player_index)
  if not player then return end
  local selected = player.selected
  if not selected or not selected.valid then return end
  local building = storage.buildings[selected.unit_number]
  if not building then
    local index = (storage.information_targets or {})[selected.unit_number]
    building = index and storage.buildings[index]
  end
  if building and not building.is_ghost then
    if building.entity.force.index~=player.force.index then return end
    Buildings.toggle_paused(building)
    player.create_local_flying_text{
      text = building.paused and {"super-factory-panel.pause"} or {"super-factory-panel.resume"},
      create_at_cursor = true,
    }
  end
end)

remote.add_interface("super-factory", {
  fh_add_items_drop_target_entity = fh_add_items_drop_target_entity,
  fh_add_items_pickup_target_entity = fh_add_items_pickup_target_entity,
  
  -- [修复] 反向导入接口
  get_held_factory_fp_pack = get_held_factory_fp_pack,
  get_held_factory_index = get_held_factory_index,
  get_held_factory_fp_export = get_held_factory_fp_export,
})


script.on_event(defines.events.on_player_changed_force, function(event)
  Management.close(event.player_index)
  local pd = storage.playerdata[event.player_index]
  if pd then
    pd.factory_placement=nil;pd.hold_factory_index=nil;pd.fp21_pending=nil;pd.management=nil
    FP21UI.clear_freshness(pd)
  end
  Information.close(event.player_index)
  Ports.clear_preview(event.player_index)
  local player=game.get_player(event.player_index)
  PyTechnology.on_player_force_changed(player,event.force.valid and event.force.index)
  Ports.on_cursor_changed(player)
  Factories.refresh_list()
end)

script.on_event(defines.events.on_forces_merged, function(event)
  PyTechnology.on_forces_merged(event)
  FP21UI.clear_force_revision(event.source_index)
  for _, player in pairs(event.destination.players) do
    FP21UI.clear_freshness(storage.playerdata[player.index])
  end
  for _, factory in pairs(storage.factories) do
    if factory.force_index == event.source_index then
      factory.force_index = event.destination.index
      factory.definition.force_index = event.destination.index
    end
  end
  Binding.invalidate(event.source_index)
  Binding.invalidate(event.destination.index)
  for _,building in pairs(storage.buildings) do
    if building.entity.valid and building.entity.force.index==event.destination.index then
      Buildings.refresh_statistics(building)
    end
  end
  Plan.reindex()
  Plan.refresh(event.destination.index,false)
  Factories.refresh_list()
end)

local function research_changed(event)
  local force=event.force or event.research.force
  local effects = event.research and event.research.prototype.effects
  FP21UI.research_changed(force.index,effects)
  local candidates = effects and Plan.research_candidates(force.index,effects)
  local count=Plan.refresh(force.index,false,candidates)
  if count>0 then
    force.print{"super-factory-plan.reimport-warning",count}
    Factories.refresh_list()
  end
end
script.on_event(defines.events.on_research_finished,research_changed)
script.on_event(defines.events.on_research_reversed,research_changed)
script.on_event(defines.events.on_technology_effects_reset,research_changed)

PyTechnology.register(function(forces)
  local changed=false
  for force_index in pairs(forces) do
    local force=game.forces[force_index]
    if force then
      local count=Plan.refresh(force_index,false)
      if count>0 then
        force.print{"super-factory-plan.reimport-warning",count}
        changed=true
      end
    end
  end
  if changed then Factories.refresh_list() end
end)

local function batch_completed(event)
  local building=Clock.on_crafted(event)
  if building then Scheduler.service(building) end
end
script.on_event(prototypes.recipe[mod_prefix.."long-cycle"].on_crafted_event,batch_completed)
for tier=1,6 do
  script.on_event(prototypes.recipe[mod_prefix.."recipe-"..tier].on_crafted_event,batch_completed)
end
