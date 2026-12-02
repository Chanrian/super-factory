local Layout = {north_south="north-south",east_output="east-output"}
Layout.extra_interface_kinds={"spaced",Layout.north_south,Layout.east_output}
local config=require("config")
local layouts_by_kind={dense={},spaced={},[Layout.north_south]={},[Layout.east_output]={}}
local interface_names={dense="crafter-b-",spaced="fluid-interface-",
  [Layout.north_south]="north-south-fluid-interface-",[Layout.east_output]="east-output-fluid-interface-"}
local sides={"north","south","east","west"}
local sizes,legacy_items,current_items={},{},{}
for tier,factory in ipairs(config.factories) do
  local size=factory.size
  sizes[tier],sizes[tier+3]=size,size
  local edge=(size-1)/2
  current_items[size]={
    input={name="input-west-"..tier,offset={-edge,0},width=1,height=size},
    output={name="output-east-"..tier,offset={edge,0},width=1,height=size},
  }
  legacy_items[size]={
    input={name="input-legacy-"..tier,offset={0,0},width=size,height=size},
    output={name="output-"..tier,offset=factory.south_output.offset,width=factory.south_output.width,height=1},
  }
end
function Layout.size(tier) return sizes[tier] end
function Layout.directional(kind)
  return kind==Layout.east_output or kind==Layout.north_south
end
function Layout.item_ports(size,kind)
  return (kind==Layout.east_output and current_items or legacy_items)[size]
end
function Layout.saved_kind(kind,compact)
  if kind==nil then return compact and "spaced" or "dense" end
  return layouts_by_kind[kind] and kind or nil
end
function Layout.interface_name(kind,tier,old_inlets)
  local name=interface_names[kind]..tier
  return kind==Layout.north_south and not old_inlets and "batch-"..name or name
end
function Layout.ports(size,kind)
  if kind==nil or type(kind)=="boolean" then kind=Layout.saved_kind(nil,kind) end
  local layouts=layouts_by_kind[kind]
  if layouts[size] then return layouts[size] end
  local layout={indexed={},usable={}}
  local indexed,usable=layout.indexed,layout.usable
  local half=size/2
  local pickup=legacy_items[size].output
  local pickup_x,pickup_half_width=pickup.offset[1],pickup.width/2
  local function add(side,lane,role)
    local along=lane-half-0.5
    local x,y,mx,my
    if side=="north" then x,y,mx,my=along,-half+0.501,along,-half-0.5
    elseif side=="south" then x,y,mx,my=along,half-0.501,along,half+0.5
    elseif side=="east" then x,y,mx,my=half-0.501,along,half+0.5,along
    else x,y,mx,my=-half+0.501,along,-half-0.5,along end
    -- Keep disconnected fluidboxes in place so saved fluidbox indices stay stable.
    local blocked=kind~=Layout.east_output and side=="south" and math.abs(along-pickup_x)<pickup_half_width
    local port={index=#indexed+1,side=side,lane=lane,role=role,
      position={x=x,y=y},marker={mx,my},blocked=blocked}
    indexed[port.index]=port
    if not blocked then usable[#usable+1]=port end
  end
  if Layout.directional(kind) then
    for lane=1,size,2 do add("north",lane,"input") end
    layout.inlets=#usable
    for lane=1,size,2 do
      if kind==Layout.north_south and lane-half-0.5>=pickup_x-pickup_half_width then break end
      add("south",lane,"output")
    end
    layout.outlets=#usable-layout.inlets
  else
    -- Old blueprints and native fluidboxes use this exact index order.
    local compact=kind=="spaced"
    for _,side in ipairs(sides) do
      for lane=compact and 3 or 1,size,compact and 4 or 1 do add(side,lane) end
    end
    if compact then
      for _,side in ipairs(sides) do
        for lane=1,size,4 do add(side,lane) end
      end
    end
  end
  layouts[size]=layout
  return layout
end
return Layout
