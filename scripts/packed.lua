-- Assets live in this save, keyed by the actual unique item, never in copyable tags.
local Packed = {}
local Modules=require("scripts.direct-modules")
local Clock=require("scripts.native-clock")
local Binding=require("scripts.binding")
local Scheduler=require("scripts.scheduler")
local Ports=require("scripts.fluid-ports")
local Output=require("scripts.output-inventory")
local Mode=require("scripts.operating-mode")
local fields={"operating_parameters","production","production_statistics","item_input_buffer","item_output_buffer",
  "fluid_input_buffer","fluid_output_buffer","port_fluids","fluid_outputs","compact_fluid_ports","fluid_port_layout"}

local function key(stack)
  if stack and stack.valid_for_read and stack.is_item_with_tags and stack.item_number then
    return string.format("%.0f",stack.item_number)
  end
end
function Packed.find(event)
  local entity=event.entity or event.destination
  if entity.type=="entity-ghost" or event.source then return end
  local tier=mod.container_name_to_tier[get_entity_name(entity)]
  local function find(stack)
    local id=key(stack);local record=id and (storage.packed or {})[id]
    if record and stack.name==record.entity_name and mod.container_name_to_tier[stack.name]==tier
      and stack.tags[mod_prefix.."packed"]==id then return record,id end
  end
  if event.consumed_items then
    for i=1,#event.consumed_items do
      local record,id=find(event.consumed_items[i]);if record then return record,id end
    end
  elseif event.stack then return find(event.stack) end
  -- Ghost tags, scripts and clones cannot claim a carried item's assets.
end
-- The engine can refill the cursor with a same-name item after placing one.
-- Keep a carried factory out of a run of ordinary placements.
function Packed.return_refill(event)
  if event.name~=defines.events.on_built_entity or not event.consumed_items then return end
  local player=event.player_index and game.get_player(event.player_index)
  local cursor=player and player.cursor_stack
  local tag=mod_prefix.."packed"
  if not cursor or not cursor.valid_for_read or not cursor.is_item_with_tags or not cursor.tags[tag] then return end
  for i=1,#event.consumed_items do
    local item=event.consumed_items[i]
    if item.valid_for_read and item.name==cursor.name and not item.tags[tag] then
      player.clear_cursor()
      return
    end
  end
end

function Packed.mine(building,buffer)
  local stack
  local mining_result=mod.tier_to_container_name[mod.container_name_to_tier[building.entity.name]]
  for i=1,#buffer do
    local candidate=buffer[i]
    if candidate.valid_for_read and candidate.name==mining_result and candidate.is_item_with_tags
      and not candidate.tags[mod_prefix.."packed"] then stack=candidate;break end
  end
  assert(stack,"mining result has no untagged Super Factory item")
  local id=assert(key(stack),"packed factory requires a unique item")
  storage.packed=storage.packed or {}
  assert(not storage.packed[id],"factory item already owns a packed state")
  -- Snapshot native progress while the child exists. Time carried cannot advance it.
  Clock.pause(building)
  local record={version=1,entity_name=stack.name,factory_index=building.factory_index,
    factory_revision=building.factory_revision,paused=building.paused,
    binding_reference=building.binding_reference,binding_issue=building.binding_issue,
    output_direction=Output.direction(building),output_mirrored=false,output_target_slots=building.output_target_slots,
    energy=building.packed_energy or (building.children.eei and building.children.eei.valid and building.children.eei.energy) or 0}
  for _,field in ipairs(fields) do record[field]=building[field] end
  record.port_fluids=record.port_fluids or {}
  local port=building.children.crafter_b
  if port and port.valid then
    local inlets=Ports.capacities(building)
    for index=1,port.fluids_count do
      local input=inlets and index<=inlets or not inlets and not (building.fluid_outputs or {})[tostring(index)]
      -- An isolated inlet may still have its own segment. Only a live connection
      -- to a different entity makes that inlet part of the external network.
      local connected=false
      if input then
        for _,neighbour in ipairs(Ports.neighbours(port,index) or {}) do
          if neighbour.entity.valid and neighbour.entity~=port then connected=true;break end
        end
      end
      if not connected then
        local fluid=port.clear_fluid(index)
        if fluid and fluid.amount>0 then
          record.port_fluids[#record.port_fluids+1]={index=index,fluid=fluid,input=input or nil}
        end
      end
    end
  end
  local output=building.output_inventory
  if building.packed_output then
    record.output,record.output_bar=building.packed_output,building.packed_output_bar
    building.packed_output,building.packed_output_bar=nil,nil
  elseif output and output.valid then
    record.output=game.create_inventory(#output)
    record.output_bar=output.supports_bar() and output.get_bar() or nil
    for slot=1,#output do
      if output[slot].valid_for_read then
        assert(record.output[slot].swap_stack(output[slot]),"cannot pack output stack")
      end
    end
  end
  -- The panel's real module inventory changes owners with this unique item.
  record.module_inventory,building.module_inventory=building.module_inventory,nil
  storage.packed[id]=record
  local factory=storage.factories[building.factory_index]
  if factory then factory.packed_count=(factory.packed_count or 0)+1 end
  local tags=Binding.tags(building);tags[mod_prefix.."packed"]=id;stack.tags=tags
  stack.custom_description={"super-factory-lifecycle.packed-description",
    factory and factory.export.name or {"super-factory-ui.unconfigured"}}
  local registration=script.register_on_object_destroyed(stack.item)
  record.registration=registration
  storage.deathrattles[registration]={name="packed",id=id}
  Scheduler.remove(building.index)
  -- Native mining returns the input chest. The packed record owns the internal assets.
end
-- A consumed item's native stock belongs to the building even if creation of
-- one of its children has to be retried. Each asset transfers exactly once.
function Packed.restore_native(building)
  local held=building.packed_output
  local output=building.output_inventory
  if held and output and output.valid then
    building.children.output.set_inventory_size_override(defines.inventory.chest,
      math.max(#output,#held))
    for slot=1,#held do
      if held[slot].valid_for_read then
        assert(not output[slot].valid_for_read and output[slot].swap_stack(held[slot]),"cannot restore output stack")
      end
    end
    local bar=building.packed_output_bar
    if bar then
      output.set_bar(bar>#held and #output+1 or bar)
    end
    held.destroy()
    building.packed_output,building.packed_output_bar=nil,nil
    Output.configure(building,storage.factories[building.factory_index],building.output_target_slots)
  end
  local eei=building.children.eei
  if building.packed_energy~=nil and eei and eei.valid then
    eei.electric_buffer_size=math.max(1,building.packed_energy)
    eei.energy=building.packed_energy
    building.packed_energy=nil
  end
end

function Packed.restore(building,record,id)
  assert(storage.packed[id]==record,"packed state was already consumed")
  storage.deathrattles[record.registration]=nil
  storage.packed[id]=nil
  building.packed_output,building.packed_output_bar=record.output,record.output_bar
  building.packed_energy=record.energy or 0
  for _,field in ipairs(fields) do building[field]=record[field] end
  building.module_inventory,record.module_inventory=record.module_inventory,nil
  Modules.refresh(building)
  building.operating_parameters=Mode.validate(record.operating_parameters) or Mode.defaults()
  building.paused=record.paused
  building.binding_reference=record.binding_reference
  building.binding_issue=record.binding_issue
  Crafter.inflate_buffers(building)
  Ports.retire_overlaps(building)
  Ports.normalize(building)
  building.output_target_slots=record.output_target_slots or building.output_target_slots
  Buildings.restore_layout(building,true)
  Packed.restore_native(building)
  Output.configure(building,storage.factories[record.factory_index],building.output_target_slots)
  Crafter.restore_port_fluids(building)
  Crafter.configure_power(building,false)
  local factory=storage.factories[record.factory_index]
  if factory then factory.packed_count=math.max(0,(factory.packed_count or 0)-1) end
  Scheduler.wake(building)
end
function Packed.destroy(id)
  local record=(storage.packed or {})[id]
  if not record then return end
  if record.output and record.output.valid then record.output.destroy() end
  if record.module_inventory and record.module_inventory.valid then record.module_inventory.destroy() end
  storage.packed[id]=nil
  local factory=storage.factories[record.factory_index]
  if factory then
    factory.packed_count=math.max(0,(factory.packed_count or 0)-1)
    Factories.update_counts(factory.index)
  end
end
return Packed
