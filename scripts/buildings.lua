local config = require("config")
local Statistics = require("scripts.production-statistics")
local Requests = require("scripts.construction-requests")
local Output = require("scripts.output-inventory")
local LogisticRequests = require("scripts.logistic-requests")

local Binding = require("scripts.binding")
local Packed = require("scripts.packed")
local Scheduler = require("scripts.scheduler")
local Clock = require("scripts.native-clock")
local Mode = require("scripts.operating-mode")
local Ports = require("scripts.fluid-ports")
local FluidLayout = require("fluid-port-layout")

local Buildings = {graphics_revision=7}

function Buildings.refresh_statistics(building)
  local entity=building.entity
  building.item_statistics=entity.force.get_item_production_statistics(entity.surface)
  building.fluid_statistics=entity.force.get_fluid_production_statistics(entity.surface)
end

local function ensure_interfaces(building)
  local entity=building.entity
  for _,kind in ipairs({"crafter_b","eei"}) do
    local child=building.children[kind]
    local replace_old_inlets=kind=="crafter_b" and child and child.valid
      and building.fluid_port_layout==FluidLayout.north_south and child.name==Ports.interface_name(building,true)
    if not child or not child.valid or replace_old_inlets then
      local name
      if kind=="eei" then name=mod.container_name_to_eei_name[entity.name]
      else name=Ports.interface_name(building) end
      local replacement=entity.surface.create_entity{name=name,position=entity.position,force=entity.force,create_build_effect_smoke=false}
      if not replacement then return false end
      if replace_old_inlets then
        local outputs=building.fluid_outputs or {}
        for index=1,child.fluids_count do
          local fluid=child.clear_fluid(index)
          if fluid then Crafter.reclaim_port_fluid(building,fluid,outputs[tostring(index)]) end
        end
        child.destroy()
      end
      replacement.destructible=false
      building.children[kind]=replacement
    end
  end
  return true
end

function Buildings.watch_children(building)
  local registrations=building.child_registrations or {}
  building.child_registrations=registrations
  for _,kind in ipairs({"crafter_b","eei","input","output"}) do
    local child=building.children[kind]
    if child and child.valid then
      local id=script.register_on_object_destroyed(child)
      if registrations[kind] and registrations[kind]~=id then storage.deathrattles[registrations[kind]]=nil end
      registrations[kind]=id
      storage.deathrattles[id]={name="child",building_index=building.index,kind=kind}
    end
  end
end

Buildings.fixed_input_slots = {30,60}

function Buildings.fixed_input_capacity(building)
  local tier=mod.container_name_to_tier[get_entity_name(building.entity)]
  return Buildings.fixed_input_slots[tier]
end

function Buildings.normalize_capacity(building)
  local capacity=Buildings.fixed_input_capacity(building)
  if not capacity then return end
  building.inventory_size=capacity
  if not building.is_ghost and not Crafter.can_change_plan(building) then
    local cycle=building.production and building.production.cycle
    local factory=storage.factories[building.factory_index]
    local prepared=factory and Crafter.prepared(factory)
    if cycle and cycle.ready and prepared and prepared.input_slots then
      local needed=prepared.input_slots
      if needed>#building.inventory and needed<=65535 then
        -- A carried legacy unit may need its old equipment space to finish once.
        building.entity.set_inventory_size_override(defines.inventory.chest,needed)
        Buildings.set_filters(building,Buildings.get_filters(building))
        Buildings.set_insert_plan(building,Buildings.get_insert_plan(building))
      end
    end
    building.capacity_pending=true
    return
  end
  if building.is_ghost then
    building.entity.set_inventory_size_override(defines.inventory.chest,capacity)
  elseif #building.inventory<capacity then
    building.entity.set_inventory_size_override(defines.inventory.chest,capacity)
  elseif #building.inventory>capacity then
    Buildings.clear_retained_slots(building)
  end
  building.capacity_pending=nil
end

function Buildings.clear_product_icons(building)
  for _, icon in ipairs(building.product_icons or {}) do
    if icon.valid then icon.destroy() end
  end
  building.product_icons = nil
  local legacy_icon = building.product_icon
  if legacy_icon and legacy_icon.valid then legacy_icon.destroy() end
  building.product_icon = nil
end

local function draw_product_icons(entity, sprites, visual)
  local count = #sprites
  if count == 0 then return nil, 0 end

  local columns = count <= 3 and count or math.ceil(math.sqrt(count))
  local rows = math.ceil(count / columns)
  -- Budget two tiles per unscaled icon and a quarter-tile gap.
  local icon_width, icon_pitch = 2, 2.25
  local group_width = icon_width + (columns - 1) * icon_pitch
  local group_height = icon_width + (rows - 1) * icon_pitch
  local scale = visual.product_icon_scale
  if count > 1 then
    local area = entity.prototype.selection_box
    -- Leave room at the edges for port markers and below the icons for status text.
    local width = area.right_bottom.x - area.left_top.x - 2
    local height = 2 * (area.right_bottom.y - 2)
    scale = math.min(scale, width / group_width, height / group_height)
  end
  local pitch = scale * icon_pitch
  local row_size = math.floor(count / rows)
  local extra_rows = count % rows
  local icons = {}
  local index = 1
  for row = 1, rows do
    local size = row <= extra_rows and row_size + 1 or row_size
    local y = (row - (rows + 1) / 2) * pitch
    for column = 1, size do
      local x = (column - (size + 1) / 2) * pitch
      icons[index] = rendering.draw_sprite{
        sprite=sprites[index], surface=entity.surface, target={entity=entity, offset={x, y}},
        x_scale=scale, y_scale=scale, only_in_alt_mode=true,
      }
      index = index + 1
    end
  end
  local status_y = count > 1 and (group_height * scale / 2 + 0.3) or 0
  return icons, status_y
end

function Buildings.refresh_plan_display(building)
  local entity=building.entity
  local factory=storage.factories[building.factory_index]
  local visual=config.factories[mod.container_name_to_tier[get_entity_name(entity)]]
  if building.line_1 then
    if building.line_1.valid then building.line_1.destroy() end
    building.line_1=nil
  end

  if building.line_2 then
    if building.line_2.valid then building.line_2.destroy() end
    building.line_2=nil
  end

  Buildings.clear_product_icons(building)
  local sprites = {}
  local definition = factory and factory.definition
  if definition and not building.is_ghost then
    local products = definition.products
    if #products == 0 then products = {definition.byproducts[1]} end
    for _, product in ipairs(products) do
      local sprite = product.type .. "/" .. product.name
      if helpers.is_valid_sprite_path(sprite) then sprites[#sprites + 1] = sprite end
    end
  end
  local icons, status_y = draw_product_icons(entity, sprites, visual)
  building.product_icons = icons
  local shift = math.max(0, status_y - visual.offset_message[2])
  if building.line_3 and building.line_3.valid then
    building.line_3.target = {entity=entity, offset={visual.offset_message[1], visual.offset_message[2] + shift}}
  end
  if building.line_4 and building.line_4.valid then
    building.line_4.target = {entity=entity, offset={visual.offset_verbose[1], visual.offset_verbose[2] + shift}}
  end
end

Buildings.on_created_entity = function(event)
  local entity = event.entity or event.destination
  if storage.buildings[entity.unit_number] then return end
  local packed, packed_id = Packed.find(event)
  local factory_index, binding_issue, binding_reference, parameters, fluid_config = Binding.from_event(event)
  if packed then
    factory_index=packed.factory_index
    parameters=packed.operating_parameters
  end

  local entity_name = get_entity_name(entity)
  local tier=mod.container_name_to_tier[entity_name]
  if not packed and not fluid_config and entity_name~=mod.tier_to_container_name[tier] then
    -- Alternate legacy entities may come from blueprints that predate layout tags.
    fluid_config={size=FluidLayout.size(tier),layout="dense",assignments={}}
  end
  if type(parameters)=="table" and parameters.output_multiplier==nil then
    -- Unversioned legacy blueprint settings describe only the retired operating modes.
    parameters=Mode.defaults()
  end
  local building = new_struct(storage.buildings, {
    index = entity.unit_number,
    entity = entity,
    is_ghost = entity.type == "entity-ghost",

    inventory = entity.get_inventory(defines.inventory.chest),
    inventory_size = prototypes.entity[entity_name].get_inventory_size(defines.inventory.chest, entity.quality),

    line_3 = nil,
    line_4 = nil,

    children = {},
    factory_new = true,
    factory_index = nil,
    paused = true,
    operating_parameters = Mode.validate(parameters) or table.deepcopy(parameters),
    fluid_port_layout = Ports.placement_kind(fluid_config,packed),
    factory_revision = nil,

    fluid_input_buffer = {},
    item_output_buffer = {},
    fluid_output_buffer = {},
  })
  if event.source and storage.buildings[event.source.unit_number] and not building.is_ghost and building.inventory then
    -- Native container cloning also copies its stacks. A factory clone carries configuration only.
    building.inventory.clear()
  end
  Buildings.refresh_statistics(building)

  local factory_config = config.factories[mod.container_name_to_tier[entity_name]]

  building.line_3 = rendering.draw_text{
    text = "",
    color = {1, 1, 1},
    surface = entity.surface,
    target = {entity = entity, offset = factory_config.offset_message},
    alignment = "center",
    use_rich_text = true,
    scale = 1,
  }

  building.line_4 = rendering.draw_text{
    text = "",
    color = {1, 1, 1},
    surface = entity.surface,
    target = {entity = entity, offset = factory_config.offset_verbose},
    alignment = "center",
    use_rich_text = true,
    scale = 0.5,
  }

  if not building.is_ghost and not ensure_interfaces(building) then building.move_pending=true end

  local assignments,port_error=Ports.decode(building,fluid_config)
  building.fluid_outputs=assignments or {}
  if not Output.create(building) then building.move_pending=true end
  if not building.is_ghost then Buildings.watch_children(building) end
  building.registration=script.register_on_object_destroyed(entity)
  storage.deathrattles[building.registration]={name="building",building_index=building.index}
  -- A matching tagged blueprint, clone or packed building restores its own binding.
  -- A held plan or a blueprint resized to a different tier is a new binding.
  local restore_binding=packed~=nil or (binding_reference or event.source) and not port_error
    and fluid_config and fluid_config.size==Ports.size(building)
  local bound,binding_error=Buildings.set_factory_index(building,factory_index,nil,nil,restore_binding)
  if not bound and not packed then
    Buildings.set_factory_index(building,nil)
    building.line_4.text=binding_error
    -- A resized ghost must not rewrite a rejected binding with its new size
    -- and then qualify as a matching blueprint when construction robots revive it.
    if factory_index and not restore_binding then binding_reference=nil end
    local player=event.player_index and game.get_player(event.player_index)
    if player then player.create_local_flying_text{position=entity.position,surface=entity.surface,text=binding_error} end
  end
  if packed then
    -- A transported instance keeps its immutable binding even on an incompatible
    -- surface/force. The engine stops it there without discarding paid work.
    if building.factory_index~=packed.factory_index then
      building.factory_index=packed.factory_index
      building.factory_revision=packed.factory_revision
      local factory=storage.factories[building.factory_index]
      if factory then factory.count=factory.count+1 end
      Buildings.refresh_plan_display(building)
    end
    Packed.restore(building,packed,packed_id)
    if not bound then Buildings.allow_paid_equipment(building) end
    Factories.update_counts(building.factory_index)

  end
  if not packed then
    building.binding_issue,building.binding_reference=binding_issue,binding_reference
  end
  if building.binding_issue then building.line_4.text={"super-factory-lifecycle."..building.binding_issue} end
  if port_error and not packed then building.line_4.text=port_error end
  if not building.fluid_port_markers then Ports.normalize(building) end
  if building.is_ghost then Binding.write_ghost(building) end
  Information.register_building(building)
  if not building.is_ghost then Packed.return_refill(event) end
  Scheduler.wake(building)
end

Buildings.set_status_not_configured = function(building)
  building.line_3.text = {"super-factory-ui.unconfigured"}
  building.line_4.text = {"super-factory-ui.export-help"}
end

local legacy_labels = {
  ["[img=utility/status_inactive] not configured"]="unconfigured",
  ["[img=utility/status_not_working] missing construction items"]="missing-equipment",
  ["[img=utility/status_yellow] item output full"]="item-output-full",
  ["[img=utility/status_blue] fluid output full"]="fluid-output-full",
  ["[img=utility/status_blue] missing fluid ingredients"]="missing-fluid",
  ["[img=utility/status_not_working] missing item ingredients"]="missing-item",
  ["[img=utility/status_working] working"]="working",
  ["head into factory planner and export a factory"]="export-help",
  ["insert all of the buildings and modules required for this factory"]="equipment-help",
  ["place sign posts next to underground pipes"]="fluid-port-help",
  ["factories from that district cannot be built here"]="wrong-location",
}
Buildings.localise_labels = function(building)
  if building.localisation_revision == 1 then return end
  for _, name in ipairs({"line_3", "line_4"}) do
    local label = building[name]
    if label and label.valid ~= false and type(label.text) == "string" then
      local key = legacy_labels[label.text]
      local needed, capacity = label.text:match("^export %((%d+)%) too big for building %((%d+)%)$")
      if key then label.text = {"super-factory-ui." .. key}
      elseif needed then label.text={"super-factory-ui.capacity",needed,capacity} end
    end
  end
  building.localisation_revision = 1
end

function Buildings.parameters_for_binding(building, candidate)
  local previous=storage.factories[building.factory_index]
  if building.factory_new or (previous and candidate
    and (previous.family_index or previous.index)==(candidate.family_index or candidate.index)) then
    return building.operating_parameters or Mode.defaults()
  end
  local reference=building.binding_reference
  if not previous and candidate and reference and reference.revision==candidate.revision
    and Binding.reference(candidate).content==reference.content then
    return building.operating_parameters or Mode.defaults()
  end
  return Mode.defaults()
end

Buildings.set_factory_index = function (building, factory_index, defer_gui_refresh, parameters, restore_binding)
  if building.factory_index == factory_index and not building.factory_new then return true end
  if not building.is_ghost and not Crafter.can_change_plan(building) then
    building.line_4.text = {"super-factory-production.plan-busy"}
    return false,building.line_4.text
  end
  local new_factory = storage.factories[factory_index]
  if factory_index and not new_factory then return false,{"super-factory-management.not-owned"} end
  local layout
  if new_factory then
    if new_factory.validation_error and not restore_binding then
      building.line_4.text=new_factory.validation_error
      return false,new_factory.validation_error
    end
    if new_factory.force_index ~= building.entity.force.index then
      building.line_4.text = {"super-factory-plan.wrong-force"}
      return false,building.line_4.text
    end

    if not Factories.allowed_on_surface(new_factory, building.entity.surface) then
      building.line_4.text = {"super-factory-ui.wrong-location"}
      return false,building.line_4.text
    end

    parameters=parameters or Buildings.parameters_for_binding(building,new_factory)
    if not new_factory.validation_error then
      local work
      work,layout=Mode.prepare_for_building(building,new_factory,parameters,restore_binding)
      if not work then
        building.line_4.text=layout
        return false,layout
      end
    end
  end

  Scheduler.cancel_start(building.index)
  building.factory_new=false
  building.cycle_preparation=nil
  local old_factory_index = building.factory_index
  if parameters then building.operating_parameters=parameters
  elseif old_factory_index then building.operating_parameters=Mode.defaults() end
  if old_factory_index then
    local old_factory = storage.factories[old_factory_index]
    if old_factory then
      old_factory.count = old_factory.count - 1
    end
  end

  building.binding_reference,building.binding_issue=nil,nil
  building.factory_index = factory_index
  building.factory_revision = factory_index and storage.factories[factory_index].revision or nil
  Buildings.refresh_plan_display(building)
  if building.production then
    Clock.pause(building)
    building.production.cycle=nil -- can_change_plan already protected paid work and inputs.
    building.production.waiting_for_batch=nil
    building.production.stop_after_cycle=nil
    building.production.phase="unconfigured"
    building.production.fault=nil
    if building.production.preserve_statistics and building.production_statistics then
      local history=building.production.recovered_statistics or {}
      history[#history+1]=building.production_statistics
      building.production.recovered_statistics=history
      building.production.preserve_statistics=nil
    end
  end
  Statistics.reset(building)
  Ports.normalize(building)
  Buildings.turn_eei_off(building)
  Scheduler.wake(building)

  if building.is_ghost then
    Binding.write_ghost(building)
  end

  if building.factory_index == nil then
    building.applied_input_scale=nil
    building.applied_item_input_counts=nil
    building.applied_equipment_scale=nil
    building.applied_adjusted_export=nil
    building.applied_fuel_scale=nil
    Buildings.normalize_capacity(building)
    Buildings.set_status_not_configured(building)
    Buildings.set_filters_empty(building)
    Output.configure(building,nil)
    if not defer_gui_refresh then Factories.update_counts(old_factory_index) end
    return true
  end

  local factory = storage.factories[building.factory_index]
  factory.count = factory.count + 1
  if not defer_gui_refresh then Factories.update_counts(old_factory_index, factory.index) end

  building.line_3.text = {"super-factory-ui.missing-equipment"}
  building.line_4.text = {"super-factory-ui.equipment-help"}

  if not layout then
    -- A matching saved placement keeps its reference while revalidation blocks new work.
    Crafter.inflate_buffers(building)
    Buildings.normalize_capacity(building)
    building.production.phase="invalid-plan"
    building.line_3.text={"super-factory-panel.status-invalid-plan"}
    building.line_4.text=factory.validation_error
    return true
  end
  Buildings.apply_layout(building,factory,layout,true)
  Crafter.inflate_buffers(building)
  if building.paused then
    Buildings.set_paused(building, true, true)
  end
  return true
end

script.on_event(defines.events.on_player_setup_blueprint,Binding.blueprint)
script.on_event(defines.events.on_player_pipette,function(event)
  local player=game.get_player(event.player_index)
  local selected=player.selected
  local building=selected and storage.buildings[selected.unit_number]
  if building then
    local factory=storage.factories[building.factory_index]
    local id=factory and factory.force_index==player.force.index and building.entity.force.index==player.force.index and factory.index or nil
    Binding.remember_placement(player,id)
  end
end)
local requesting_chests = {}
for _, prototype in pairs(prototypes.get_entity_filtered{{filter = "type", type = "logistic-container"}}) do
  if prototype.logistic_mode == "requester" or prototype.logistic_mode == "buffer" then
    requesting_chests[prototype.name] = true
  end
end

Buildings.get_inserters = function(building) -- nearby inserters that have either their drop or pickup location as the factory
  local array = {}

  local bb = building.entity.bounding_box
  local nearby = 3 -- 1 for normal, 2 for long, 3 for configurable inserter shenanigans
  local area = {{bb.left_top.x - nearby, bb.left_top.y - nearby}, {bb.right_bottom.x + nearby, bb.right_bottom.y + nearby}}

  -- note: ghost inserters (or always unpowered ones) do not have their targets set yet, would have to fallback to checking the vector collisions
  for _, inserters in ipairs({
    building.entity.surface.find_entities_filtered{area = area,       type = {"inserter"}},
  --building.entity.surface.find_entities_filtered{area = area, ghost_type = {"inserter"}},
  }) do
    for _, inserter in ipairs(inserters) do
      if inserter.drop_target == building.entity or (building.children.input and inserter.drop_target==building.children.input)
        or inserter.pickup_target == building.entity then
        table.insert(array, inserter)
      end
    end
  end

  return array
end

local function feeds_building(inserter,building)
  local target=inserter.drop_target
  return target and (target==building.entity or target==building.children.input)
end

local function inlet_whitelists(building,pickup,exclude)
  local filters={}
  for _,inserter in ipairs(Buildings.get_inserters(building)) do
    if inserter~=exclude and feeds_building(inserter,building) and (not pickup or inserter.pickup_target==pickup)
      and inserter.use_filters and inserter.inserter_filter_mode=="whitelist" then
      for slot=1,inserter.filter_slot_count do
        local filter=inserter.get_filter(slot)
        if filter then filters[#filters+1]=filter end
      end
    end
  end
  return filters
end

local function quality_matches(item_quality,filter)
  if not filter.quality then return true end
  local comparator=filter.comparator or "="
  if comparator=="=" then return item_quality==filter.quality end
  if comparator=="≠" then return item_quality~=filter.quality end
  local actual,expected=prototypes.quality[item_quality],prototypes.quality[filter.quality]
  if not actual or not expected then return false end
  local a,b=actual.level,expected.level
  return comparator==">" and a>b or comparator=="<" and a<b
    or comparator=="≥" and a>=b or comparator=="≤" and a<=b
end

local function matches_whitelist(item,filters)
  for _,filter in ipairs(filters) do
    if (not filter.name or filter.name==item.name) and quality_matches(item.quality or "normal",filter) then return true end
  end
  return false
end

local function valid_filter_item(item)
  return item.type=="item" and prototypes.item[item.name] and prototypes.quality[item.quality or "normal"]
end

-- Native container settings have already changed by the time the paste event arrives.
script.on_event(defines.events.on_pre_entity_settings_pasted,function(event)
  local target=storage.buildings[event.destination.unit_number]
  if not target or not storage.buildings[event.source.unit_number] then return end
  local bar,size=Mode.input_bar(target)
  if not size then return end
  local snapshot={source=event.source.unit_number,bar=bar,size=size,filters={}}
  if target.is_ghost then
    local chest=defines.inventory.chest
    snapshot.override=target.entity.get_inventory_size_override(chest)
    snapshot.insert_plan=target.entity.insert_plan
    for slot=1,size do snapshot.filters[slot]=target.entity.get_inventory_filter(chest,slot) end
    target.before_settings_paste=snapshot
    return
  end
  local inv=target.inventory
  for i=1,#inv do snapshot.filters[i]=inv.get_filter(i) end
  local proxy=target.entity.item_request_proxy
  if proxy then
    snapshot.insert_plan=proxy.insert_plan
    snapshot.removal_plan=proxy.removal_plan or {}
    snapshot.managed=proxy==target.construction_request_proxy
  end
  target.before_settings_paste=snapshot
end)

local function restore_paste(target,snapshot)
  if not snapshot then return end
  if target.is_ghost then
    local entity,chest=target.entity,defines.inventory.chest
    entity.set_inventory_size_override(chest,snapshot.override)
    for slot=1,snapshot.size do entity.set_inventory_filter(chest,slot,snapshot.filters[slot]) end
    entity.set_inventory_bar(chest,snapshot.bar)
    entity.insert_plan=snapshot.insert_plan
    return
  end
  local inv=target.inventory
  for slot=1,#inv do inv.set_filter(slot,snapshot.filters[slot]) end
  inv.set_bar(snapshot.bar)
  local proxy=target.entity.item_request_proxy
  if snapshot.insert_plan and (next(snapshot.insert_plan) or next(snapshot.removal_plan)) then
    if not proxy then
      proxy=target.entity.surface.create_entity{name="item-request-proxy",target=target.entity,
        position=target.entity.position,force=target.entity.force,
        modules=snapshot.insert_plan,removal_plan=snapshot.removal_plan}
    end
    if proxy and proxy.valid then
      local had_removals=next(snapshot.removal_plan)~=nil
      local change_removals=not table.compare(proxy.removal_plan or {},snapshot.removal_plan)
      if had_removals and change_removals then proxy.removal_plan=snapshot.removal_plan end
      if not table.compare(proxy.insert_plan,snapshot.insert_plan) then proxy.insert_plan=snapshot.insert_plan end
      if not had_removals and change_removals then proxy.removal_plan={} end
      if snapshot.managed and proxy~=target.construction_request_proxy then Requests.register(target,proxy) end
    end
  elseif proxy then proxy.destroy();Requests.unregister(target) end
end

local function paste_factory(source,target,player)
  if source.entity.force.index~=target.entity.force.index or (player and player.force.index~=target.entity.force.index) then
    return false,{"super-factory-plan.wrong-force"}
  end
  local parameters,reason=Mode.validate(source.operating_parameters)
  if not parameters then return false,reason end
  local ports;ports,reason=Ports.decode(target,Ports.export(source))
  if not ports then return false,reason end
  local ok
  if target.factory_index==source.factory_index then
    ok,reason=Buildings.set_operating_parameters(target,parameters)
  else
    ok,reason=Buildings.set_factory_index(target,source.factory_index,nil,parameters)
  end
  if not ok then return false,reason end
  Ports.apply(target,ports)
  if target.is_ghost then Binding.write_ghost(target) end
  Scheduler.wake(target)
  Information.refresh_building(target)
  return true
end

local function apply_item_filters(destination,items)
  local slot=0
  for _,item in ipairs(items) do
    if slot<destination.filter_slot_count and valid_filter_item(item) then
      slot=slot+1
      destination.set_filter(slot,{name=item.name,quality=item.quality or "normal"})
    end
  end
  for i=slot+1,destination.filter_slot_count do destination.set_filter(i,nil) end
  if destination.type=="inserter" then
    destination.use_filters=slot>0
    if slot>0 then destination.inserter_filter_mode="whitelist" end
  elseif slot>0 then destination.loader_filter_mode="whitelist" end
end

script.on_event(defines.events.on_entity_settings_pasted, function(event)
  local source=storage.buildings[event.source.unit_number]
  local target=storage.buildings[event.destination.unit_number]
  if not source then LogisticRequests.forget(event.destination.unit_number) end
  if target then Requests.invalidate(target) end
  local player=event.player_index and game.get_player(event.player_index)
  if source and target then
    local snapshot=target.before_settings_paste
    target.before_settings_paste=nil
    -- Native settings paste already replaced this inventory's filters, bar and
    -- requests. Validate against the destination's own available slots and stock.
    if snapshot and snapshot.source==source.index then restore_paste(target,snapshot) end
    local ok,reason=paste_factory(source,target,player)
    if not ok and player and reason then player.print(reason) end
    return
  end
  if player and event.destination.force.index~=player.force.index then return end
  Buildings.invalidate_fluid_connections_near(event.destination)
  if not source or (player and source.entity.force.index~=player.force.index) or not storage.factories[source.factory_index] then return end
  local material_scale=source.applied_input_scale or 1
  local fuel_scale=source.applied_fuel_scale
  local factory=storage.factories[source.factory_index]
  local export=source.applied_adjusted_export or factory.export
  local item_input_counts=source.applied_item_input_counts
  local function supply_count(item)
    if item_input_counts then return item_input_counts[Mode.item_input_key(item)] or 0 end
    return math.ceil(Mode.scale_input(item.count,item.fuel_count,material_scale,fuel_scale))
  end
  if requesting_chests[get_entity_name(event.destination)] then
    local filters=inlet_whitelists(source,event.destination)
    local requests={}
    for _,item in ipairs(export.ingredients) do
      if valid_filter_item(item) and (#filters==0 or matches_whitelist(item,filters)) then
        local count=supply_count(item)
        if count>0 then
          requests[#requests+1]={value={type="item",name=item.name,quality=item.quality or "normal"},
            min=math.min(2147483647,count)}
        end
      end
    end
    LogisticRequests.apply(event.destination,requests,player)
  elseif mod.container_names_map[get_entity_name(event.source)] and get_entity_type(event.destination) == "infinity-container" then
    local building_a = storage.buildings[event.source.unit_number]
    local factory_a = storage.factories[building_a.factory_index]

    if factory_a then
      local infinity_container_filters = {}
      for _, item in ipairs(export.ingredients) do
        if valid_filter_item(item) then
          local count=supply_count(item)
          if count>0 then
            table.insert(infinity_container_filters, {
              name = item.name,
              quality = item.quality,
              count = count,
              index = #infinity_container_filters+1,
            })
          end
        end
      end
      event.destination.infinity_container_filters = infinity_container_filters
    end
  elseif mod.container_names_map[get_entity_name(event.source)] and get_entity_type(event.destination) == "inserter" then

    local building = storage.buildings[event.source.unit_number]
    if event.destination.pickup_target==building.children.output or event.destination.pickup_target==event.source then
      apply_item_filters(event.destination,source.applied_adjusted_export and export.products or factory.crafting.outputs)
    elseif feeds_building(event.destination,building) then
      local filters=inlet_whitelists(building,nil,event.destination)
      local ingredients={}
      for _,item in ipairs(export.ingredients) do
        if item.type=="item" and not matches_whitelist(item,filters) then ingredients[#ingredients+1]=item end
      end
      apply_item_filters(event.destination,ingredients)
    end

  elseif mod.container_names_map[get_entity_name(event.source)] and (get_entity_type(event.destination) == "loader-1x1" or get_entity_type(event.destination) == "loader") then
    local destination=event.destination
    if destination.loader_type=="output" and (destination.loader_container==source.children.output or destination.loader_container==source.entity) then
      apply_item_filters(destination,source.applied_adjusted_export and export.products or factory.crafting.outputs)
    elseif destination.loader_type=="input" and (destination.loader_container==source.entity
      or (source.children.input and destination.loader_container==source.children.input)) then
      apply_item_filters(destination,export.ingredients)
    end
  end
end)

-- Count before constructing filters so an imported huge rate cannot allocate billions of slots.
-- A false item count map marks a saved batch with fractional inputs.
Buildings.required_input_slots = function(export,material_scale,filters,fuel_scale,equipment_scale,item_input_counts)
  local total=0
  for _,group in ipairs({"entities","modules","ingredients"}) do
    for _,item in ipairs(export[group]) do
      if item.type=="item" then
        local amount=item.count
        if group=="ingredients" then
          if item_input_counts then
            amount=item_input_counts[Mode.item_input_key(item)] or 0
          else
            local fuel_rate=item.fuel_count and item.fuel_count/60
            local batch_amount=Mode.scale_input(item.rate or item.count/60,fuel_rate,material_scale or 1,fuel_scale)*config.cycle_seconds
            amount=item_input_counts==false and Mode.legacy_item_batch_amount(batch_amount) or math.ceil(batch_amount)
          end
        else
          amount=amount*(equipment_scale or 1)
        end
        local slots=math.ceil(math.max(0,amount-1e-12)/prototypes.item[item.name].stack_size)
        total=total+slots
        if filters then
          for _=1,slots do filters[#filters+1]={name=item.name,quality=item.quality} end
        end
      end
    end
  end
  return total
end

Buildings.get_filters_from_export = function(export,material_scale,fuel_scale,equipment_scale,item_input_counts)
  local filters={}
  Buildings.required_input_slots(export,material_scale,filters,fuel_scale,equipment_scale,item_input_counts)
  return filters
end

Buildings.get_filters = function(building)
  local factory=storage.factories[building.factory_index]
  return factory and Buildings.get_filters_from_export(building.applied_adjusted_export or factory.export,
    building.applied_input_scale,building.applied_fuel_scale,building.applied_equipment_scale,building.applied_item_input_counts or false) or {}
end

function Buildings.apply_layout(building,factory,layout,refilter)
  local size=building.inventory and #building.inventory or building.inventory_size
  local equipment_scale=layout.equipment_scale or 1
  local changed_equipment=(building.applied_equipment_scale or 1)~=equipment_scale
  local item_input_counts=layout.item_input_counts or false
  local changed=refilter or building.inventory_size~=layout.input_slots or size<layout.input_slots
    or (size>layout.input_slots and not building.retained_input_tail)
    or changed_equipment or (building.applied_input_scale or 1)~=layout.input_scale
    or building.applied_fuel_scale~=layout.fuel_scale or building.applied_adjusted_export~=layout.adjusted_export
  if not changed and building.applied_item_input_counts~=item_input_counts then
    -- A power- or productivity-only edit can rebuild the projection with identical ingredient counts.
    local previous=building.applied_item_input_counts
    changed=not (previous and item_input_counts and table.compare(previous,item_input_counts))
  end
  if changed then
    local filters=Buildings.get_filters_from_export(layout.adjusted_export or factory.export,layout.input_scale,
      layout.fuel_scale,equipment_scale,item_input_counts)
    Buildings.set_filters(building,filters,layout.input_slots)
  elseif building.retained_input_tail or building.retained_input_filters then
    Buildings.clear_retained_slots(building)
  end
  building.inventory_size=layout.input_slots
  building.applied_input_scale=layout.input_scale
  building.applied_item_input_counts=item_input_counts
  building.applied_equipment_scale=equipment_scale
  building.applied_fuel_scale=layout.fuel_scale
  building.applied_adjusted_export=layout.adjusted_export
  building.capacity_pending=nil
  if building.output_target_slots~=layout.output_slots then
    Output.configure(building,factory,layout.output_slots)
  end
  if refilter or changed_equipment then
    Buildings.set_insert_plan(building, Buildings.get_insert_plan(building))
  end
end

-- Existing work owns its parameters until settlement, including after a packed move.
function Buildings.restore_layout(building,refilter)
  local factory=storage.factories[building.factory_index]
  local cycle=building.production and building.production.cycle
  if factory and not factory.validation_error and not (cycle and not cycle.pay_at_finish) then
    local work=cycle or Mode.projected_work(building,factory)
    if work and not Crafter.prepared(factory).invalid then
      local layout=Mode.inventory_layout(building,factory,work)
      if layout then
        Buildings.apply_layout(building,factory,layout,refilter)
        return
      end
    end
  end
  Buildings.normalize_capacity(building)
end

-- A relocated paid unit may still need its equipment even when a removed ingredient
-- prevents binding the original plan to a fresh inventory.
function Buildings.allow_paid_equipment(building)
  local cycle=building.production and building.production.cycle
  local factory=storage.factories[building.factory_index]
  if not cycle or not cycle.ready or not factory then return end
  local filters={}
  for _,item in ipairs(Crafter.prepared(factory).equipment) do
    local proto=prototypes.item[item.name]
    if proto and prototypes.quality[item.quality or "normal"] then
      local slots=math.ceil(item.count*Mode.multiplier(cycle.parameters)/proto.stack_size)
      if #filters+slots>65535 then return end
      for _=1,slots do
        filters[#filters+1]={name=item.name,quality=item.quality}
      end
    end
  end
  if #filters>#building.inventory then building.entity.set_inventory_size_override(defines.inventory.chest,#filters) end
  Buildings.set_filters(building,filters)
end

Buildings.get_insert_plan = Requests.plan

Buildings.clear_fulfilled_requests = function(building)
  return Requests.synchronize(building) == "removed"
end

Buildings.set_filters_empty = function(building)
  if building.is_ghost then
    if building.ghost_requested_equipment then
      Buildings.set_filters(building,{},building.inventory_size)
      Buildings.set_insert_plan(building,{})
    end
  elseif building.inventory then
    Buildings.set_filters(building,{},building.inventory_size)
    Buildings.set_insert_plan(building,{})
  else Requests.unregister(building) end
end

local empty_slot_filter={name=mod_prefix.."empty-filter",quality="normal"}

local function fits_filter(stack,filter)
  return filter and filter.name==stack.name and (filter.quality or "normal")==stack.quality.name
end

-- Reducing a multiplier may leave perfectly usable machines or ingredients in stock.
-- Keep them accessible in the real input inventory until withdrawn or consumed.
function Buildings.clear_retained_slots(building)
  local inventory=building.inventory
  local pending=building.retained_input_filters
  if pending then
    local cursor=building.retained_filter_cursor or 1
    local released=false
    -- A large drop in output may leave thousands of spare stacks. Revisit just
    -- a few at each existing wake-up while waiting for the player to remove them.
    for _=1,math.min(16,#pending) do
      if cursor>#pending then cursor=1 end
      local entry=pending[cursor]
      local slot=entry.slot
      local stack=slot<=#inventory and inventory[slot]
      if not stack or not stack.valid_for_read or fits_filter(stack,entry.filter) then
        if stack then
          inventory.set_filter(slot,entry.filter)
          if entry.filter.name~=empty_slot_filter.name then released=true end
        end
        pending[cursor]=pending[#pending]
        pending[#pending]=nil
      else cursor=cursor+1 end
    end
    if #pending==0 then
      building.retained_input_filters=nil
      building.retained_filter_cursor=nil
    else building.retained_filter_cursor=cursor end
    if released and building.awaiting_request_slots then Requests.invalidate(building) end
  end
  local size,target=#inventory,building.inventory_size
  if target>=size then building.retained_input_tail=nil;return end
  local last=building.retained_input_tail
  if last and last>target and last<=size and inventory[last].valid_for_read then return end
  for slot=size,target+1,-1 do
    if inventory[slot].valid_for_read then building.retained_input_tail=slot;return end
  end
  local bar=inventory.get_bar()
  building.entity.set_inventory_size_override(defines.inventory.chest,target)
  inventory.set_bar(bar>size and target+1 or math.min(bar,target+1))
  building.retained_input_tail=nil
  if building.retained_input_filters then
    local kept={}
    for _,entry in ipairs(building.retained_input_filters) do
      if entry.slot<=target then kept[#kept+1]=entry end
    end
    building.retained_input_filters=#kept>0 and kept or nil
    building.retained_filter_cursor=nil
  end
end

Buildings.set_filters = function(building,filters,target)
  local inventory=building.inventory
  if building.is_ghost then
    if target then
      local bar,size=Mode.input_bar(building)
      local entity,chest=building.entity,defines.inventory.chest
      entity.set_inventory_size_override(chest,target)
      -- Ghosts may still expose only the prototype slots until the real factory is built.
      local _,writable_size=Mode.input_bar(building)
      local filter_slots=math.min(target,writable_size)
      for slot=1,filter_slots do entity.set_inventory_filter(chest,slot,filters[slot] or empty_slot_filter) end
      entity.set_inventory_bar(chest,bar>size and filter_slots+1 or math.min(bar,filter_slots+1))
    end
    return
  end
  if not inventory then return end
  local size,bar=#inventory,inventory.get_bar()
  target=target or size
  local physical=math.max(size,target)
  local moved
  for slot=1,size do
    local stack=inventory[slot]
    if stack.valid_for_read and not fits_filter(stack,filters[slot]) then
      moved=moved or game.create_inventory(size)
      assert(moved[slot].swap_stack(stack),"cannot move factory inventory stack")
    end
  end
  if physical>size then building.entity.set_inventory_size_override(defines.inventory.chest,physical) end
  building.retained_input_filters=nil
  building.retained_filter_cursor=nil
  building.retained_input_tail=nil
  for slot=1,physical do inventory.set_filter(slot,filters[slot] or empty_slot_filter) end
  if moved then
    inventory.set_bar()
    inventory.transfer_from_inventory(moved)
    if not moved.is_empty() then
      -- Fill unused slots first. If all slots are assigned, retain surplus stacks
      -- in empty reserved slots; construction requests already detect blocked slots.
      local spare=math.min(#filters,physical)
      local scanned=0
      local pending={}
      for from=1,#moved do
        local stack=moved[from]
        if stack.valid_for_read then
          local slot
          repeat
            assert(scanned<physical,"no free slot to retain factory stock")
            slot=(spare+scanned)%physical+1
            scanned=scanned+1
          until not inventory[slot].valid_for_read
          inventory.set_filter(slot,nil)
          assert(inventory[slot].swap_stack(stack),"cannot retain factory inventory stack")
          -- Disable additional deliveries of unrelated items to this occupied slot.
          inventory.set_filter(slot,{name=inventory[slot].name,quality=inventory[slot].quality.name})
          pending[#pending+1]={slot=slot,filter=filters[slot] or empty_slot_filter}
        end
      end
      building.retained_input_filters=pending
    end
    moved.destroy()
  end
  building.inventory_size=target
  local new_bar=bar>size and physical+1 or math.min(bar,physical+1)
  if inventory.get_bar()~=new_bar then inventory.set_bar(new_bar) end
  if physical>target then Buildings.clear_retained_slots(building) end
end

Buildings.set_insert_plan = function(building,insert_plan,blocked,blocked_item,watch)
  if building.is_ghost then
    local factory=storage.factories[building.factory_index]
    local current=factory and Crafter.prepared(factory).buildings_map
    local previous=building.ghost_requested_equipment
    local native=building.entity.insert_plan or {}
    local merged={}
    for _,entry in ipairs(native) do
      local key=(entry.id.quality or "normal").." "..entry.id.name
      if not (current and current[key] or previous and previous[key]) then merged[#merged+1]=entry end
    end
    for _,entry in ipairs(insert_plan) do merged[#merged+1]=entry end
    if not table.compare(native,merged) then building.entity.insert_plan=merged end
    building.ghost_requested_equipment=current
    return
  end
  if not building.inventory then return end
  local proxy=building.construction_request_proxy
  if not proxy or not proxy.valid then proxy=building.entity.item_request_proxy end
  if proxy and proxy.valid and not Requests.can_replace(building,proxy) then
    if #insert_plan>0 or blocked then
      Requests.defer_for_proxy(building,proxy)
    else Requests.unregister(building) end
    return
  end
  Requests.unregister(building)
  if #insert_plan==0 then
    if proxy and proxy.valid then proxy.destroy() end
    building.construction_request_proxy=nil
    if blocked then Requests.register(building,nil,blocked_item,watch) end
    return
  end
  if proxy and proxy.valid then
    proxy.insert_plan=insert_plan
  else
    proxy=building.entity.surface.create_entity{name="item-request-proxy",force=building.entity.force,
      position=building.entity.position,target=building.entity,modules=insert_plan}
  end
  Requests.register(building,proxy,blocked_item,watch)
end

-- Construction request feedback, without replacing a deliberately paused label.
Buildings.set_status = function(building, status)
  if building.factory_index == nil then return end
  if building.paused then return end

  if type(status) == "table" and status[1] == "super-factory-ui.missing-equipment" and building.construction_blocked_item then
    building.line_3.text = {"super-factory-ui.equipment-slot-blocked"}
    building.line_4.text = {"super-factory-ui.equipment-slot-blocked-help"}
    return
  end
  building.line_3.text = status
  building.line_4.text = ""
end

Buildings.turn_eei_on = function(building)
  Crafter.configure_power(building,not building.paused)
end

Buildings.turn_eei_off = function(building)
  Crafter.configure_power(building,false)
end

-- Pipe changes wake only nearby factories; routing uses fixed fluidbox indices.
Buildings.invalidate_fluid_connections_near = function(entity)
  if not entity or not entity.valid or not Ports.is_pipe(get_entity_type(entity)) then return end
  local position=entity.position
  for _,hut in ipairs(entity.surface.find_entities_filtered{
    area={{position.x-3,position.y-3},{position.x+3,position.y+3}},name=mod.container_names_list,
  }) do
    local building=storage.buildings[hut.unit_number]
    if building then Scheduler.wake(building) end
  end
end

-- Keep the existing children, including the output inventory and the EEI's charge.
function Buildings.align_children(building)
  if building.is_ghost then return true end
  if not ensure_interfaces(building) then return false end
  local position=building.entity.position
  local surface=building.entity.surface
  for _,name in ipairs({"crafter_b","eei","clock"}) do
    local child=building.children[name]
    if child and child.valid then
      if child.surface~=surface then return false end
      if (child.position.x~=position.x or child.position.y~=position.y) and not child.teleport(position) then return false end
    end
  end
  if not Output.normalize(building) then return false end
  if building.packed_output or building.packed_energy~=nil then Packed.restore_native(building) end
  local proxy=building.entity.item_request_proxy
  if proxy and (proxy.position.x~=position.x or proxy.position.y~=position.y) then
    if not proxy.teleport(position) and proxy==building.construction_request_proxy then
      Buildings.set_insert_plan(building,Buildings.get_insert_plan(building))
    end
  end
  Buildings.watch_children(building)
  Information.unregister_building(building)
  Information.register_building(building)
  building.move_pending=nil
  return true
end

script.on_event(defines.events.script_raised_teleported,function(event)
  local building=storage.buildings[event.entity.unit_number]
  if not building then
    Output.retarget(event.entity)
    return
  end
  building.move_pending=not Buildings.align_children(building) or nil
  Buildings.refresh_statistics(building)
  storage.management_revision=(storage.management_revision or 0)+1
  Scheduler.wake(building)
end)

Buildings.get_fluid_output_connections = Ports.connections

Buildings.output_all_fluids = function(building)
  return Crafter.flush_outputs(building)
end

script.on_event(defines.events.on_post_entity_died, function(event)
  local building = storage.buildings[event.unit_number]
  if not building then return end

  local ghost = event.ghost
  if ghost then
    local tags = ghost.tags or {}
    for key,value in pairs(Binding.tags(building,ghost.ghost_name)) do tags[key]=value end
    tags[mod_prefix .. "factory-index"] = nil
    tags[mod_prefix .. "packed"] = nil
    ghost.tags = tags
    script.raise_script_built{entity = ghost}
  end
end, {
  {filter = "type", type = "container"},
})

Buildings.set_operating_parameters = function(building,parameters)
  local p,reason=Mode.validate(parameters)
  if not p then return false,reason end
  local factory=storage.factories[building.factory_index]
  local layout
  if factory then
    local work
    work,layout=Mode.prepare_for_building(building,factory,p)
    if not work then return false,layout end
  end
  if building.operating_parameters and building.operating_parameters.output_multiplier==p.output_multiplier then return true end
  if layout and not (building.production and building.production.cycle) then
    Buildings.apply_layout(building,factory,layout)
  end
  Scheduler.cancel_start(building.index)
  building.operating_parameters=p
  building.cycle_preparation=nil
  if building.is_ghost then Binding.write_ghost(building) end
  -- Do not reset time, progress, inventory, statistics, faults or paid electricity.
  Scheduler.wake(building)
  Information.refresh_building(building)
  return true
end

Buildings.is_paused = function(building)
  return building and building.paused == true
end

Buildings.set_paused = function(building,paused)
  if not building or building.is_ghost then return end
  Crafter.inflate_buffers(building)
  if building.paused~=paused then storage.management_status_revision=(storage.management_status_revision or 0)+1 end
  building.paused=paused and true or false
  building.production.stop_after_cycle=nil
  if building.paused then
    Scheduler.cancel_start(building.index)
    Clock.pause(building)
    Crafter.configure_power(building,false)
  else
    building.production.fault=nil
  end
  local state=building.production
  local fresh_minute=building.factory_index and not state.cycle and not state.waiting_for_batch
  state.phase=building.paused and "paused" or (fresh_minute and "waiting-start" or "working")
  building.line_3.text={"super-factory-panel.status-"..building.production.phase}
  building.entity.minable_flag=true
  Scheduler.wake(building)
  if Information then Information.refresh_building(building) end
end

Buildings.finish_then_pause = function(building)
  if not building or building.is_ghost or not building.entity.valid then return end
  Crafter.inflate_buffers(building)
  local state=building.production
  if state.stop_after_cycle then return end
  local cycle=state.cycle
  if not cycle then
    Buildings.set_paused(building,true)
  else
    Buildings.set_paused(building,false)
    state.stop_after_cycle=true
  end
  Scheduler.wake(building)
  Information.refresh_building(building)
end

Buildings.toggle_paused = function(building)
  if not building or building.is_ghost then return end
  Buildings.set_paused(building, not building.paused)
end


return Buildings
