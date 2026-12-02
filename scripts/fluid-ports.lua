local Ports={layout_revision=3}
local Layout=require("fluid-port-layout")
local config=require("config")
local Scheduler=require("scripts.scheduler")
local preview_radius=12
local preview_limit=12
local preview_interval=15
local inlet_color={r=0.42,g=0.85,b=1,a=1}
local outlet_color={r=1,g=0.68,b=0.32,a=1}
local arrow_vertices={{x=-0.22,y=0.14},{x=0,y=0.04},{x=0,y=-0.21},{x=0.22,y=0.14}}
local port_symbol_y=-0.23

Ports.pipe_types={"pipe-to-ground","pipe","infinity-pipe"}
local pipe_types={}
for _,pipe_type in ipairs(Ports.pipe_types) do pipe_types[pipe_type]=true end

function Ports.is_pipe(pipe_type) return pipe_types[pipe_type]==true end

function Ports.size(building)
  local name=building.is_ghost and building.entity.ghost_name or building.entity.name
  return Layout.size(mod.container_name_to_tier[name])
end
local function building_kind(building)
  return Layout.saved_kind(building.fluid_port_layout,building.compact_fluid_ports)
end
function Ports.placement_kind(config,packed)
  if packed then return building_kind(packed) end
  if type(config)=="table" then
    return Layout.saved_kind(config.layout,config.compact) or Layout.east_output
  end
  return Layout.east_output
end
function Ports.interface_name(building,old_inlets)
  local tier=mod.container_name_to_tier[building.entity.name]
  return mod_prefix..Layout.interface_name(building_kind(building),tier,old_inlets)
end
local function layout(building) return Layout.ports(Ports.size(building),building_kind(building)) end
function Ports.layout(building) return layout(building).usable end
function Ports.new_layout(tier)
  return Layout.ports(Layout.size(tier),Layout.east_output)
end
function Ports.split_reason(inputs,outputs)
  local largest=Ports.new_layout(#config.factories)
  if inputs>largest.inlets or outputs>largest.outlets then
    return {"super-factory-fluid-ports.split-plan",inputs,largest.inlets,outputs,largest.outlets}
  end
end
function Ports.capacities(building)
  if Layout.directional(building.fluid_port_layout) then
    local ports=layout(building)
    return ports.inlets,ports.outlets
  end
end
function Ports.help(building)
  local kind=building_kind(building)
  if kind==Layout.east_output then return {"super-factory-fluid-ports.east-output-help"} end
  if kind==Layout.north_south then return {"super-factory-fluid-ports.directional-help"} end
  return {"super-factory-fluid-ports.help"}
end
function Ports.port(building,index)
  local port=layout(building).indexed[index]
  return port and not port.blocked and port or nil
end
function Ports.export(building,prototype_name)
  local size=prototype_name and Layout.size(mod.container_name_to_tier[prototype_name]) or Ports.size(building)
  local kind=building_kind(building)
  return {size=size,layout=kind,compact=kind=="spaced",assignments=table.deepcopy(building.fluid_outputs or {})}
end

-- Configuration is portable; references to live pipes and material balances are not.
function Ports.decode(building,config)
  if config==nil then return {} end
  if type(config)~="table" or (config.size~=8 and config.size~=12 and config.size~=16)
    or (config.compact~=nil and type(config.compact)~="boolean")
    or type(config.assignments)~="table" then return nil,{"super-factory-fluid-ports.invalid-config"} end
  local kind=Layout.saved_kind(config.layout,config.compact)
  if not kind then return nil,{"super-factory-fluid-ports.invalid-config"} end
  local source=Layout.ports(config.size,kind).indexed
  local destination=Ports.layout(building)
  local result,used={},{}
  for key,name in pairs(config.assignments) do
    local index=tonumber(key)
    local port=index and source[index]
    if not port or port.role=="input" or type(name)~="string" or name=="" then
      return nil,{"super-factory-fluid-ports.invalid-config"}
    end
    -- Preserve the physical connection when pasting between layouts or sizes.
    local target
    for _,candidate in ipairs(destination) do
      if candidate.side==port.side and candidate.lane==port.lane and candidate.role~="input" then
        target=tostring(candidate.index);break
      end
    end
    if target then
      if result[target] or used[name] then return nil,{"super-factory-fluid-ports.duplicate"} end
      result[target]=name;used[name]=true
    elseif not port.blocked then
      return nil,{"super-factory-fluid-ports.size-mismatch"}
    end
  end
  return result
end

local function add_fluids(names,rows)
  for _,row in ipairs(rows) do
    if row.type=="fluid" and row.rate>0 then names[row.name]=true end
  end
end

local function plan_outputs(definition)
  local names={}
  add_fluids(names,definition.products)
  add_fluids(names,definition.byproducts)
  return names
end

function Ports.requirements(work)
  local inputs,outputs={},{}
  add_fluids(inputs,work.inputs)
  add_fluids(outputs,work.outputs)
  return table_size(inputs),table_size(outputs)
end

function Ports.capacity_caption(building,inputs,outputs)
  local ports=layout(building)
  if ports.inlets then
    if inputs then return {"super-factory-fluid-ports.directional-requirements",inputs,ports.inlets,outputs,ports.outlets} end
    return {"super-factory-fluid-ports.directional-capacity",ports.inlets,ports.outlets}
  end
  if inputs then return {"super-factory-fluid-ports.requirements",inputs,outputs,#ports.usable} end
  return {"super-factory-fluid-ports.requirements-unbound",#ports.usable}
end

function Ports.check_capacity(building,inputs,outputs)
  local ports=layout(building)
  local shortage
  if ports.inlets then
    if inputs>ports.inlets or outputs>ports.outlets then
      shortage={"super-factory-fluid-ports.directional-shortage",
        math.max(0,inputs-ports.inlets),math.max(0,outputs-ports.outlets)}
    end
  elseif inputs+outputs>#ports.usable then
    shortage={"super-factory-fluid-ports.shortage",inputs+outputs-#ports.usable}
  end
  if shortage then
    local split=Ports.split_reason(inputs,outputs)
    if split then return {"super-factory-fluid-ports.shortage-split",shortage,split} end
  end
  return shortage
end

function Ports.available(building)
  local factory=storage.factories[building.factory_index]
  local names=factory and plan_outputs(factory.definition) or {}
  local cycle=building.production and building.production.cycle
  if cycle and cycle.outputs then add_fluids(names,cycle.outputs) end
  for _,row in pairs(building.fluid_output_buffer or {}) do
    if type(row)=="table" and row.count>0 then names[row.name]=true end
  end
  return names
end

function Ports.clear_markers(markers)
  for _,marker in ipairs(markers or {}) do if marker.valid then marker.destroy() end end
end

local function port_orientation(port,outbound)
  local outward=defines.direction[port.side]/16
  return outbound and outward or (outward+0.5)%1
end

local function is_outlet(building,port)
  return port.role=="output" or (port.role~="input" and (building.fluid_outputs or {})[tostring(port.index)]~=nil)
end

local function draw_flow_arrow(entity,port,outbound,players,lifetime)
  local x,y=port.marker[1],port.marker[2]
  -- Keep the right half of each outlet tile available for its assigned fluid icon.
  return rendering.draw_polygon{
    surface=entity.surface,players=players,time_to_live=lifetime,only_in_alt_mode=not players,
    target={entity=entity,offset={x-(outbound and 0.25 or 0),y+port_symbol_y}},
    vertices=arrow_vertices,orientation=port_orientation(port,outbound),color=outbound and outlet_color or inlet_color}
end

local function draw_port(markers,building,port,player_index,lifetime,preview)
  local entity=building.entity
  local x,y=port.marker[1],port.marker[2]
  local players={player_index}
  local outbound=is_outlet(building,port)
  local direction_color=outbound and outlet_color or inlet_color
  local border=lifetime and {r=1,g=0.84,b=0.34,a=1} or {r=0.58,g=0.84,b=1,a=0.7}
  if preview then border=direction_color end
  markers[#markers+1]=rendering.draw_rectangle{
    surface=entity.surface,players=players,time_to_live=lifetime,
    left_top={entity=entity,offset={x-0.46,y-0.46}},
    right_bottom={entity=entity,offset={x+0.46,y+0.46}},
    color=border,width=lifetime and 3 or (preview and 2 or 1)}
  markers[#markers+1]=draw_flow_arrow(entity,port,outbound,players,lifetime)
  if preview then
    markers[#markers+1]=rendering.draw_rectangle{
      surface=entity.surface,players=players,
      left_top={entity=entity,offset={x-0.42,y+0.03}},
      right_bottom={entity=entity,offset={x+0.42,y+0.42}},
      color={r=0.05,g=0.07,b=0.09,a=0.9},filled=true}
  end
  local label=outbound and "preview-outlet" or "preview-inlet"
  markers[#markers+1]=rendering.draw_text{
    text=preview and {"super-factory-fluid-ports."..label} or tostring(port.index),
    color=preview and direction_color or {1,1,1},scale=0.75,
    surface=entity.surface,players=players,time_to_live=lifetime,
    target={entity=entity,offset=preview and {x,y+0.22} or {x+0.28,y+0.25}},
    alignment="center",vertical_alignment="middle"}
end

function Ports.draw_markers(building,player_index)
  local markers={}
  for _,port in ipairs(Ports.layout(building)) do
    if player_index then
      draw_port(markers,building,port,player_index)
    else
      local entity=building.entity
      local outbound=is_outlet(building,port)
      markers[#markers+1]=draw_flow_arrow(entity,port,outbound)
      local name=(building.fluid_outputs or {})[tostring(port.index)]
      if outbound and name and prototypes.fluid[name] then
        local x,y=port.marker[1],port.marker[2]
        markers[#markers+1]=rendering.draw_sprite{sprite="fluid/"..name,x_scale=0.3,y_scale=0.3,
          surface=entity.surface,target={entity=entity,offset={x+0.25,y+port_symbol_y}},only_in_alt_mode=true}
      end
    end
  end
  return markers
end

local function holding_pipe(player)
  local stack=player.cursor_stack
  local item
  if stack and stack.valid_for_read then item=stack.prototype
  elseif player.cursor_ghost then item=player.cursor_ghost.name end
  local entity=item and item.place_result
  return entity and Ports.is_pipe(entity.type)
end

local function nearby_ports(player)
  local position=player.position
  -- Include factories whose connection tiles are just outside their collision boxes.
  local extent=preview_radius+1
  local area={{position.x-extent,position.y-extent},{position.x+extent,position.y+extent}}
  local surface=player.surface
  local force=player.force
  local ports={}
  local function collect(entities)
    for _,entity in ipairs(entities) do
      local building=storage.buildings[entity.unit_number]
      if building then
        local origin=entity.position
        for _,port in ipairs(Ports.layout(building)) do
          local dx=origin.x+port.marker[1]-position.x
          local dy=origin.y+port.marker[2]-position.y
          local distance=dx*dx+dy*dy
          if distance<=preview_radius*preview_radius then
            ports[#ports+1]={building=building,port=port,distance=distance}
          end
        end
      end
    end
  end
  collect(surface.find_entities_filtered{area=area,force=force,name=mod.container_names_list})
  collect(surface.find_entities_filtered{area=area,force=force,type="entity-ghost",ghost_name=mod.container_names_list})
  table.sort(ports,function(a,b)
    if a.distance~=b.distance then return a.distance<b.distance end
    if a.building.index~=b.building.index then return a.building.index<b.building.index end
    return a.port.index<b.port.index
  end)
  return ports
end

local function refresh_preview(player,preview)
  Ports.clear_markers(preview.markers) -- Remove hover markers from older saves.
  local previous=preview.ports or {}
  local current={}
  if not (storage.information_views or {})[player.index] then
    local ports=nearby_ports(player)
    for i=1,math.min(#ports,preview_limit) do
      local building,port=ports[i].building,ports[i].port
      local key=building.index..":"..port.index
      local outbound=is_outlet(building,port)
      local entry=previous[key]
      local arrow=entry and entry.markers[2]
      if entry and entry.outbound==outbound and entry.markers[1].valid and arrow.valid and arrow.type=="polygon" then
        previous[key]=nil
      else
        entry={outbound=outbound,markers={}}
        draw_port(entry.markers,building,port,player.index,nil,true)
      end
      current[key]=entry
    end
  end
  for _,entry in pairs(previous) do Ports.clear_markers(entry.markers) end
  storage.fluid_port_hovers[player.index]={ports=current}
end

local function refresh_previews()
  for player_index,preview in pairs(storage.fluid_port_hovers) do
    local player=game.get_player(player_index)
    if player and player.connected and holding_pipe(player) then
      refresh_preview(player,preview)
    else
      Ports.clear_preview(player_index)
    end
  end
end

function Ports.sync_preview_timer()
  local previews=storage.fluid_port_hovers
  script.on_nth_tick(preview_interval,previews and next(previews) and refresh_previews or nil)
end

function Ports.clear_preview(player_index)
  local previews=storage.fluid_port_hovers
  local preview=previews and previews[player_index]
  if not preview then return end
  Ports.clear_markers(preview.markers)
  for _,entry in pairs(preview.ports or {}) do Ports.clear_markers(entry.markers) end
  previews[player_index]=nil
  Ports.sync_preview_timer()
end

function Ports.on_cursor_changed(player)
  if not player.connected or not holding_pipe(player) then
    Ports.clear_preview(player.index)
    return
  end
  local previews=storage.fluid_port_hovers
  if not previews then
    previews={}
    storage.fluid_port_hovers=previews
  end
  if not previews[player.index] then
    refresh_preview(player,{})
    Ports.sync_preview_timer()
  end
end

function Ports.locate(building,port,player)
  local position=building.entity.position
  player.set_controller{type=defines.controllers.remote,surface=building.entity.surface,
    position={position.x+port.marker[1],position.y+port.marker[2]}}
  player.zoom=math.max(player.zoom,1)
  draw_port({},building,port,player.index,480)
end

function Ports.retire_overlaps(building)
  local ports=layout(building).indexed
  local assignments=building.fluid_outputs or {}
  local interface=building.children.crafter_b
  if building.port_fluids then
    local remaining={}
    for _,entry in ipairs(building.port_fluids) do
      local port=ports[entry.index]
      if port and port.blocked then
        Crafter.reclaim_port_fluid(building,entry.fluid,assignments[tostring(entry.index)])
      else
        remaining[#remaining+1]=entry
      end
    end
    building.port_fluids=#remaining>0 and remaining or nil
  end
  for _,port in ipairs(ports) do
    if port.blocked then
      local key=tostring(port.index)
      -- Reclaim only this child fluidbox. The external pipe and its contents belong to the player.
      if interface and interface.valid then
        local fluid=interface.clear_fluid(port.index)
        if fluid then Crafter.reclaim_port_fluid(building,fluid,assignments[key]) end
      end
      assignments[key]=nil
    end
  end
end

local function rebuild_assigned_outlets(building)
  local outlets={}
  local assignments=building.fluid_outputs or {}
  -- Usable ports follow the native fluidbox index order, including in legacy layouts.
  for _,port in ipairs(Ports.layout(building)) do
    local name=assignments[tostring(port.index)]
    if name and port.role~="input" then
      outlets[#outlets+1]={index=port.index,name=name}
    end
  end
  building.assigned_fluid_outlets=outlets
  return outlets
end

function Ports.normalize(building)
  building.fluid_outputs=building.fluid_outputs or {}
  rebuild_assigned_outlets(building)
  building.fluid_port_revision=building.fluid_port_revision or 0
  building.fluid_output_connections=nil -- Discard the old sign-based lookup cache.
  Ports.clear_markers(building.fluid_port_markers)
  building.fluid_port_markers=Ports.draw_markers(building)
end
function Ports.apply(building,assignments)
  building.fluid_outputs=table.deepcopy(assignments)
  building.fluid_port_revision=(building.fluid_port_revision or 0)+1
  Ports.normalize(building)
  Scheduler.wake(building)
end
function Ports.set(building,index,name,expected_revision)
  if expected_revision~=(building.fluid_port_revision or 0) then return false,{"super-factory-fluid-ports.stale"} end
  local port=type(index)=="number" and Ports.port(building,index)
  if not port or port.role=="input" then
    return false,{"super-factory-fluid-ports.invalid-config"}
  end
  if name and (not prototypes.fluid[name] or not Ports.available(building)[name]) then
    return false,{"super-factory-fluid-ports.not-output"}
  end
  local assignments=table.deepcopy(building.fluid_outputs or {})
  for key,fluid in pairs(assignments) do
    if name and fluid==name and key~=tostring(index) then return false,{"super-factory-fluid-ports.duplicate"} end
  end
  assignments[tostring(index)]=name
  Ports.apply(building,assignments)
  return true
end

function Ports.neighbours(interface,index,cache)
  if cache then
    if not cache.neighbours then cache.neighbours=interface.fluidbox_neighbours end
    return cache.neighbours[index]
  end
  return interface.get_fluid_box_neighbours(index)
end

local function connected_pipe(building,index,cache)
  local interface=building.children.crafter_b
  if building.is_ghost or not interface or not interface.valid or index>interface.fluids_count then return nil end
  local found
  for _,connection in ipairs(Ports.neighbours(interface,index,cache) or {}) do
    local pipe=cache and connection or connection.entity
    if pipe.valid and Ports.is_pipe(pipe.type) and pipe.fluids_count==1 and (cache or connection.index==1) then
      if found and found~=pipe then return nil,"fluid-port-ambiguous" end
      found=pipe
    end
  end
  return found
end

function Ports.connections(building,fluid_names,cache)
  local result={outlets={},errors={}}
  local segments={}
  local outlets=building.assigned_fluid_outlets or rebuild_assigned_outlets(building)
  for _,port in ipairs(outlets) do
    local name=port.name
    local pipe,reason=connected_pipe(building,port.index,cache)
    if pipe then
      local segment=pipe.get_fluid_segment_id(1)
      local other=segments[segment]
      if other and other~=name then
        result.errors[name],result.errors[other]="fluid-output-conflict","fluid-output-conflict"
      end
      segments[segment]=name
      local fluid,filter=pipe.get_fluid_segment_fluid(1),pipe.get_fluid_segment_filter(1)
      if (fluid and fluid.amount>0 and fluid.name~=name) or (filter and filter.name~=name) then
        result.errors[name]="fluid-output-conflict"
      end
      result.outlets[name]={pipe=pipe,port=port.index,stock_amount=fluid and fluid.amount or 0}
    else result.errors[name]=reason or "fluid-disconnected" end
  end
  for name in pairs(result.errors) do result.outlets[name]=nil end
  for _,name in ipairs(fluid_names) do
    if not result.outlets[name] and not result.errors[name] then result.errors[name]="fluid-port-unconfigured" end
  end
  return result
end
return Ports
