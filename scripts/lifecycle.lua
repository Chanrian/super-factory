local Lifecycle={production_settings_revision=3}
local Modules=require("scripts.direct-modules")
local Output=require("scripts.output-inventory")
local Requests=require("scripts.construction-requests")
local LogisticRequests=require("scripts.logistic-requests")
local Scheduler=require("scripts.scheduler")
local Clock=require("scripts.native-clock")
local Binding=require("scripts.binding")
local Packed=require("scripts.packed")
local Mode=require("scripts.operating-mode")
local Plan=require("scripts.plan")
local FP21=require("scripts.fp-21")
local Ports=require("scripts.fluid-ports")

function Lifecycle.remove(building)
  if storage.buildings[building.index]~=building then return end
  storage.buildings[building.index]=nil
  Scheduler.remove(building.index)
  Clock.forget(building)
  if building.registration then storage.deathrattles[building.registration]=nil end
  for _,id in pairs(building.child_registrations or {}) do storage.deathrattles[id]=nil end
  Information.unregister_building(building)
  Requests.unregister(building)
  -- Mining already packed this inventory. Combat/script destruction destroys it.
  Output.release(building,false)
  if building.module_inventory and building.module_inventory.valid then building.module_inventory.destroy() end
  if building.packed_output and building.packed_output.valid then building.packed_output.destroy() end
  Ports.clear_markers(building.fluid_port_markers)
  for _,child in pairs(building.children or {}) do if child.valid then child.destroy() end end
  Buildings.clear_product_icons(building)
  for _,key in ipairs({"line_1","line_2","line_3","line_4"}) do
    local label=building[key];if label and label.valid then label.destroy() end
  end
  local factory=storage.factories[building.factory_index]
  if factory then factory.count=math.max(0,factory.count-1);Factories.update_counts(factory.index)
  else storage.management_revision=(storage.management_revision or 0)+1 end
end
function Lifecycle.mine(event)
  local building=storage.buildings[event.entity.unit_number]
  if not building then return end
  Packed.mine(building,event.buffer)
  Lifecycle.remove(building)
end
function Lifecycle.destroyed(event)
  local record=storage.deathrattles[event.registration_number]
  if not record then return end
  storage.deathrattles[event.registration_number]=nil
  if record.name=="packed" then Packed.destroy(record.id)
  elseif record.name=="logistic-requests" then LogisticRequests.forget(record.entity_id)
  elseif record.name=="child" then
    local b=storage.buildings[record.building_index]
    if b and b.entity.valid and b.child_registrations[record.kind]==event.registration_number then
      b.child_registrations[record.kind]=nil
      if record.kind=="clock" then
        Clock.pause(b)
        Clock.forget(b)
        b.children.clock=nil
      else
        b.move_pending=true
      end
      Scheduler.wake(b)
    end
  elseif record.name=="building" then
    local building=storage.buildings[record.building_index]
    if building then Lifecycle.remove(building) end
  end
end
function Lifecycle.clear_surface(event)
  local ids={}
  for id,building in pairs(storage.buildings) do
    if building.entity.valid and building.entity.surface.index==event.surface_index then ids[#ids+1]=id end
  end
  table.sort(ids)
  for _,id in ipairs(ids) do Lifecycle.remove(storage.buildings[id]) end
end
function Lifecycle.refresh_displays()
  for _,building in pairs(storage.buildings) do
    if building.entity.valid then
      Buildings.refresh_plan_display(building)
      Ports.normalize(building)
    end
  end
  storage.graphics_revision=Buildings.graphics_revision
end

-- The previous source build recorded force bonuses and permanently flagged plans
-- on a bonus change. Recover just those plans after checking their other conditions.
function Lifecycle.restore_mining_plans()
  if not storage.fp_mining_bonuses then return end
  local reviewed={}
  for id,factory in pairs(storage.factories) do
    local reason=factory.validation_error
    if reason and reason[1]=="super-factory-plan.mining-productivity-changed" then
      local ok,other_reason,conditions=Plan.revalidate(factory,game.forces[factory.force_index],true)
      factory.validation_error=other_reason
      if ok then Binding.update_conditions(factory,conditions) end
      reviewed[id]=true
    end
  end
  storage.fp_mining_bonuses=nil
  for _,data in pairs(storage.playerdata) do data.mining_fp_refreshed=nil end
  if next(reviewed) then
    for _,building in pairs(storage.buildings) do
      if reviewed[building.factory_index] then Scheduler.wake(building) end
    end
    Factories.refresh_list()
  end
end

local legacy_children={"crafter_a","proxy_container_1","constant_combinator_1","constant_combinator_2",
  "decider_combinator_1","trigger_1","trigger_2","trigger_3"}
local function current_parameters(value)
  if type(value)~="table" or value.output_multiplier==nil then return Mode.defaults() end
  return Mode.validate(value) or value
end

function Lifecycle.initialize(configuration_changed,preserve_plans)
  local upgrade=(storage.schema_version or 0)<3
  local reclaim_old_overlaps=(storage.fluid_port_layout_revision or 0)<1
  storage.clock_owners={}
  storage.packed=storage.packed or {}
  for _,record in pairs(storage.packed) do
    record.operating_parameters=current_parameters(record.operating_parameters)
  end
  Plan.reindex()
  -- Refresh constraints before rewriting any ghost's portable plan identity.
  if not preserve_plans then Plan.refresh(nil,configuration_changed) end
  Lifecycle.restore_mining_plans()
  for _,factory in pairs(storage.factories) do
    if storage.audit_revision~=4 and not factory.validation_error and not FP21.saved_rates_match(factory) then
      factory.validation_error={"super-factory-plan.reimport-rates"}
    end
    Crafter.prepare_factory(factory)
  end
  local ids={};for id in pairs(storage.buildings) do ids[#ids+1]=id end;table.sort(ids)
  for _,id in ipairs(ids) do
    local building=storage.buildings[id]
    building.cycle_preparation=nil
    building.operating_parameters=current_parameters(building.operating_parameters)
    if not building.entity.valid then Lifecycle.remove(building)
    else
      if upgrade then
        for _,key in ipairs(legacy_children) do
          local child=building.children[key]
          if child and child.valid then child.destroy() end
          building.children[key]=nil
        end
        for n=1,3 do building["trigger_"..n.."_input_stack"]=nil;building["trigger_"..n.."_output_stack"]=nil end
        building.x_offset=nil;building.trigger_generation=nil
        if building.is_ghost then Binding.write_ghost(building) end
      end
      building.registration=script.register_on_object_destroyed(building.entity)
      storage.deathrattles[building.registration]={name="building",building_index=id}
      Buildings.refresh_plan_display(building)
      if not building.is_ghost then Crafter.inflate_buffers(building) end
      if reclaim_old_overlaps then Ports.retire_overlaps(building) end
      Ports.normalize(building)
      if building.is_ghost then
        Buildings.restore_layout(building)
        Output.normalize(building)
        Binding.write_ghost(building)
      else
        local clock=building.children.clock
        if clock and clock.valid then storage.clock_owners[clock.unit_number]=id end
        local cycle=building.production.cycle
        if building.paused or (cycle and not cycle.pay_at_finish and not cycle.legacy_energy_reserved) then
          Clock.pause(building)
        end
        if not cycle or not cycle.clock then Crafter.configure_power(building,false) end
        Modules.refresh(building)
        building.move_pending=not Buildings.align_children(building) or nil
        Buildings.restore_layout(building)
        Output.configure(building,storage.factories[building.factory_index],building.output_target_slots)
        Buildings.refresh_statistics(building)
        building.entity.minable_flag=true
      end
    end
  end
  if upgrade then
    for registration,record in pairs(storage.deathrattles) do
      if record.name=="trigger" then storage.deathrattles[registration]=nil end
    end
    -- Only the old private clock surface's power source; never scan player worlds
    -- during ordinary build/mine/death or delete their entities by proximity.
    if storage.surface and storage.surface.valid then
      for _,entity in ipairs(storage.surface.find_entities_filtered{name="electric-energy-interface",position={-1,-1}}) do
        if entity.force.name=="neutral" then entity.destroy() end
      end
    end
  end
  Information.initialize()
  Requests.initialize()
  if Management then Management.initialize() end
  Scheduler.initialize()
  storage.schema_version=4
  storage.graphics_revision=Buildings.graphics_revision
  storage.audit_revision=4
  storage.fp_productivity_revision=Plan.productivity_revision
  storage.clock_revision=3
  storage.production_settings_revision=Lifecycle.production_settings_revision
  storage.fluid_intake_revision=2
  storage.fluid_port_layout_revision=Ports.layout_revision
end
return Lifecycle
