local Output = {}
local Layout = require("fluid-port-layout")

local OUTPUT_BORDER = {r=0.50,g=0.40,b=0.14,a=0.50}
local OUTPUT_ARROW = {r=0.54,g=0.44,b=0.16,a=0.58}
local INPUT_BORDER = {r=0.20,g=0.58,b=0.76,a=0.60}
local INPUT_ARROW = {r=0.36,g=0.75,b=0.92,a=0.78}
local SOUTH_ARROW = {{x=-0.14,y=0.08},{x=0.14,y=0.08},{x=0,y=0.28}}
local EAST_ARROW = {{x=0.04,y=-0.20},{x=0.04,y=0.20},{x=0.32,y=0}}

local function factory_size(building)
  return Layout.size(mod.container_name_to_tier[get_entity_name(building.entity)])
end

function Output.direction(building)
  return building.fluid_port_layout==Layout.east_output and "east" or "south"
end

local function clear_marker(building,key)
  local marker=building[key]
  if marker and marker.valid then marker.destroy() end
  building[key]=nil
end

local function ensure_marker(building,key,shape,vertices,border_color,arrow_color)
  local port=building.is_ghost and building.entity or building.children[key]
  if not port or not port.valid then return end
  local label_key,arrow_key=key.."_label",key.."_arrow"
  local label,arrow=building[label_key],building[arrow_key]
  if label and label.valid and label.type~="rectangle" then clear_marker(building,label_key) end
  if arrow and arrow.valid and arrow.type~="polygon" then clear_marker(building,arrow_key) end
  -- A ghost has no native ports yet. Attach its preview to the same offsets on the parent.
  local offset=building.is_ghost and shape.offset
  local x,y=offset and offset[1] or 0,offset and offset[2] or 0
  if not label or not label.valid then
    local half_width,half_height=shape.width/2-0.12,shape.height/2-0.12
    building[label_key]=rendering.draw_rectangle{
      surface=port.surface,color=border_color,width=1.5,filled=false,only_in_alt_mode=true,
      left_top={entity=port,offset={x-half_width,y-half_height}},
      right_bottom={entity=port,offset={x+half_width,y+half_height}},
    }
  end
  if not arrow or not arrow.valid then
    building[arrow_key]=rendering.draw_polygon{
      surface=port.surface,color=arrow_color,vertices=vertices,
      target={entity=port,offset={x,y}},only_in_alt_mode=true,
    }
  end
end

function Output.ensure_marker(building)
  local east=Output.direction(building)=="east"
  local ports=Layout.item_ports(factory_size(building),building.fluid_port_layout)
  ensure_marker(building,"output",ports.output,east and EAST_ARROW or SOUTH_ARROW,OUTPUT_BORDER,OUTPUT_ARROW)
  if east then ensure_marker(building,"input",ports.input,EAST_ARROW,INPUT_BORDER,INPUT_ARROW) end
end

local function port_position(building,port)
  local origin=building.entity.position
  return {x=origin.x+port.offset[1],y=origin.y+port.offset[2]}
end

function Output.position(building)
  local ports=Layout.item_ports(factory_size(building),building.fluid_port_layout)
  return port_position(building,ports.output)
end

local function stack_slots(name,count)
  return math.ceil(math.ceil(count)/prototypes.item[name].stack_size)
end

function Output.required_slots(export, batch_scale)
  local counts = {}
  for _, name in ipairs({"products", "byproducts"}) do
    for _, item in ipairs(export[name]) do
      if item.type == "item" then
        local key=(item.quality or "normal") .. " " .. item.name
        local entry=counts[key] or {name=item.name,count=0}
        entry.count=entry.count+item.count
        counts[key]=entry
      end
    end
  end
  local slots=0
  -- FP quantities are per minute. The output inventory buffers two projected batches.
  local buffered_batches=2*(batch_scale or 1)
  for _, item in pairs(counts) do
    slots=slots+stack_slots(item.name,item.count*buffered_batches)
  end
  return math.max(1, slots)
end

-- Prepared rows have already merged target and excess production of the same item and quality.
function Output.required_work_slots(rows,duration)
  local slots=0
  for _,row in ipairs(rows) do
    if row.type=="item" then slots=slots+stack_slots(row.name,row.rate*duration*2) end
  end
  return math.max(1,slots)
end

function Output.resize(building)
  local target=building.output_target_slots
  local inventory=building.output_inventory
  if not inventory or not inventory.valid or not target then return end
  local size=#inventory
  if size>target then
    -- Preserve every occupied tail slot until it has been emptied by the player or logistics.
    local occupied=building.output_resize_slot
    if occupied and occupied>target and occupied<=size and inventory[occupied].valid_for_read then return end
    for slot=target+1,size do
      if inventory[slot].valid_for_read then building.output_resize_slot=slot;return end
    end
  end
  building.output_resize_slot=nil
  if size~=target then
    local bar=inventory.get_bar()
    building.children.output.set_inventory_size_override(defines.inventory.chest,target)
    local new_bar=bar>size and target+1 or math.min(bar,target+1)
    if inventory.get_bar()~=new_bar then inventory.set_bar(new_bar) end
  end
end

function Output.insert(building,stack)
  local inventory=building.output_inventory
  if building.output_resize_slot then
    local bar=inventory.get_bar()
    local limit=building.output_target_slots+1
    if bar>limit then
      inventory.set_bar(limit)
      local inserted=inventory.insert(stack)
      inventory.set_bar(bar)
      return inserted
    end
  end
  return inventory.insert(stack)
end

function Output.configure(building,factory,target_slots)
  if not target_slots then
    local prepared=factory and Crafter.prepared(factory)
    target_slots=factory and (prepared.output_slots or building.output_target_slots) or 1
  end
  building.output_target_slots=target_slots
  if not building.is_ghost then Output.resize(building) end
end

function Output.batch_fits(building, output_map)
  local inventory=building.output_inventory
  if not inventory or not inventory.valid then return false end
  local slots=0
  for key, product in pairs(output_map) do
    local payout=math.floor((building.item_output_buffer[key] and building.item_output_buffer[key].count or 0)+product.count)
    if payout > 0 then
      if inventory.get_insertable_count{name=product.name,quality=product.quality} < payout then return false end
      slots=slots+math.ceil(payout/prototypes.item[product.name].stack_size)
    end
  end
  local available=#inventory
  if inventory.supports_bar() then available=math.min(available,inventory.get_bar()-1) end
  return slots <= available
end

-- Query physical port capacity, accounting for shared empty slots and partial stacks.
function Output.can_fit(building, payouts)
  local inventory=building.output_inventory
  if not inventory or not inventory.valid then return false end
  local limit=math.min(#inventory,building.output_target_slots or #inventory)
  if inventory.supports_bar() then limit=math.min(limit,inventory.get_bar()-1) end
  local needed,slots= {},0
  for _,payout in ipairs(payouts) do
    local key=(payout.quality or "normal").." "..payout.name
    local entry=needed[key] or {count=0,stack_size=prototypes.item[payout.name].stack_size}
    entry.count=entry.count+payout.count;needed[key]=entry
  end
  for _,entry in pairs(needed) do slots=slots+math.ceil(entry.count/entry.stack_size) end
  if slots==0 then return true end
  local empty=0
  for slot=1,limit do
    local stack=inventory[slot]
    if stack.valid_for_read then
      local quality=type(stack.quality)=="string" and stack.quality or stack.quality.name
      local key=quality.." "..stack.name
      local entry=needed[key]
      if entry and entry.count>0 then
        local old_slots=math.ceil(entry.count/entry.stack_size)
        entry.count=math.max(0,entry.count-math.max(0,entry.stack_size-stack.count))
        slots=slots-old_slots+math.ceil(entry.count/entry.stack_size)
      end
    else empty=empty+1 end
    -- Unvisited slots cannot reduce the space already proven sufficient.
    if empty>=slots then return true end
  end
  return false
end

local function align_port(building,key,shape)
  local entity=building.entity
  local position=port_position(building,shape)
  local port=building.children[key]
  if not port or not port.valid then
    port=entity.surface.create_entity{name=mod_prefix..shape.name,force=entity.force,
      position=position,create_build_effect_smoke=false}
    if not port then return end
    building.children[key]=port
    port.destructible=false
    port.minable_flag=false
    return port,nil,true
  end

  if port.surface~=entity.surface then return end
  local old=port.position
  if old.x==position.x and old.y==position.y then return port end
  -- Move the same entity so that item stacks, metadata, inventory bars and wire targets survive.
  if not port.teleport(position) then return end
  return port,{x=old.x-shape.offset[1],y=old.y-shape.offset[2]}
end

function Output.normalize(building)
  building.output_direction=Output.direction(building)
  building.output_mirrored=false
  if building.is_ghost then
    Output.ensure_marker(building)
    return true
  end
  local ports=Layout.item_ports(factory_size(building),building.fluid_port_layout)
  -- Each successful child is retained even when the other child must be retried.
  local output,old_output,created=align_port(building,"output",ports.output)
  if output then
    building.output_inventory=output.get_inventory(defines.inventory.chest)
    if created then Output.configure(building,storage.factories[building.factory_index],building.output_target_slots) end
  end
  local input,old_input=align_port(building,"input",ports.input)
  if input then
    if input.proxy_target_entity~=building.entity then input.proxy_target_entity=building.entity end
    if input.proxy_target_inventory~=defines.inventory.chest then input.proxy_target_inventory=defines.inventory.chest end
  end

  Output.ensure_marker(building)
  if old_output then Output.reconnect(building,old_output) end
  if old_input and (not old_output or old_input.x~=old_output.x or old_input.y~=old_output.y) then
    Output.reconnect(building,old_input)
  end
  Output.reconnect(building)
  return output~=nil and input~=nil
end

Output.create=Output.normalize

function Output.release(building, spill)
  for _,name in ipairs({"output_arrow","output_label","input_arrow","input_label"}) do clear_marker(building,name) end
  local input=building.children.input
  if input and input.valid then
    input.proxy_target_entity=nil
    input.destroy()
  end
  building.children.input=nil
  local port=building.children.output
  if port and port.valid then
    local inventory=building.output_inventory
    if spill~=false and inventory and inventory.valid and not inventory.is_empty() then
      port.surface.spill_inventory{position=port.position,inventory=inventory,force=port.force,
        allow_belts=false,drop_full_stack=true,use_start_position_on_failure=true}
      inventory.clear()
    end
    port.destroy()
  end
  building.children.output=nil
  building.output_inventory=nil
end

local function tile_overlaps(position, box)
  local x,y=math.floor(position.x),math.floor(position.y)
  return x<box.right_bottom.x and x+1>box.left_top.x
    and y<box.right_bottom.y and y+1>box.left_top.y
end

local function retarget_endpoint(inserter,position,field,kind)
  local x,y=math.floor(position.x),math.floor(position.y)
  local factories=inserter.surface.find_entities_filtered{area={{x,y},{x+1,y+1}},name=mod.container_names_list}
  local target=inserter[field]
  for _,entity in ipairs(factories) do
    local building=storage.buildings[entity.unit_number]
    local port=building and building.children[kind]
    if port and port.valid and tile_overlaps(position,port.bounding_box) then
      if target~=port then inserter[field]=port end
      return
    end
  end
  -- Clear stale script targets after a move/rotation, without overriding another machine's target.
  if target and (mod.container_names_map[target.name] or mod.output_names_map[target.name]
    or mod.compound_child_names_map[target.name]) then
    inserter[field]=nil
  end
end

function Output.retarget(entity)
  if not entity or not entity.valid then return end
  if entity.type=="inserter" then
    retarget_endpoint(entity,entity.drop_position,"drop_target","input")
    retarget_endpoint(entity,entity.pickup_position,"pickup_target","output")
  elseif entity.type=="loader" or entity.type=="loader-1x1" then
    -- Each native loader chooses its target using its own orientation and container_distance.
    entity.update_connections()
  end
end

function Output.reconnect(building,origin)
  local entity=building.entity
  if not entity.valid then return end
  origin=origin or entity.position
  local half=factory_size(building)/2+4
  for _,connection in ipairs(entity.surface.find_entities_filtered{
    area={{origin.x-half,origin.y-half},{origin.x+half,origin.y+half}},type={"inserter","loader","loader-1x1"},
  }) do
    Output.retarget(connection)
  end
end

return Output
