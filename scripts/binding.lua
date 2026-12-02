-- Exact canonical content identity. Local numeric IDs are never portable identities.
local Binding = {}
local Mode=require("scripts.operating-mode")
local Ports=require("scripts.fluid-ports")
local FluidLayout=require("fluid-port-layout")
local Output=require("scripts.output-inventory")
local function canonical(value)
  local kind=type(value)
  if kind=="nil" then return "z" end
  if kind=="number" then return "n"..string.format("%.17g",value)..";" end
  if kind=="boolean" then return value and "t" or "f" end
  if kind=="string" then return "s"..#value..":"..value end
  assert(kind=="table","plan identity must contain only data")
  local entries={}
  for key,entry in pairs(value) do entries[#entries+1]=canonical(key)..canonical(entry) end
  table.sort(entries)
  return "{"..table.concat(entries).."}"
end
local function rows(list)
  local result={};for _,row in ipairs(list or {}) do result[#result+1]=canonical(row) end
  table.sort(result);return result
end
local function content_signature(factory)
  local d=factory.definition
  local content={schema=d.schema_version,rate_unit=d.rate_unit,space_location=d.space_location,
    pollutant_type=d.pollutant_type,power_watts=d.power_watts,pollution_per_second=d.pollution_per_second}
  for _,field in ipairs({"ingredients","products","byproducts","equipment","modules","surface_conditions"}) do
    content[field]=rows(d[field])
  end
  local source=d.source
  content.py=source and source.conditions and source.conditions.py
  content.py_fuel_rates=d.py_fuel_rates
  -- Old plans have no mining rows. Omit these keys so their portable references still match.
  local mining
  for _,line in ipairs(source and source.lines or {}) do
    if line.mining_resource then
      mining=mining or {}
      mining[#mining+1]=canonical(line)
    end
  end
  if mining then
    table.sort(mining)
    content.mining=mining
    content.mining_productivity_bonus=source.mining_productivity_bonus
  end
  -- Different internal recipe chains must not bind merely because net flows match.
  content.recipes=factory.export.recipes or {}
  return canonical(content)
end

function Binding.reference(factory)
  factory.binding_content=factory.binding_content or content_signature(factory)
  local reference={version=1,revision=factory.revision,content=factory.binding_content}
  local definition=factory.definition
  local settings=definition.import_settings
  local lines=definition.source and definition.source.lines
  if settings and settings.machine_multiplier and lines then
    if not factory.binding_import_content then
      -- Match the same solved plan for diagnostics, excluding its equipment multiplier.
      factory.binding_import_content=helpers.encode_string(canonical{
        location=definition.space_location,pollutant=definition.pollutant_type,
        power=definition.power_watts,pollution=definition.pollution_per_second,
        lines=rows(lines),ingredients=rows(definition.ingredients),products=rows(definition.products),
        byproducts=rows(definition.byproducts),modules=rows(definition.modules),
        conditions=rows(definition.surface_conditions),
        py=definition.source.conditions and definition.source.conditions.py,
        py_fuel_rates=definition.py_fuel_rates,
        mining_productivity_bonus=definition.source.mining_productivity_bonus,
      })
    end
    reference.import_content=factory.binding_import_content
    reference.machine_multiplier=settings.machine_multiplier
  end
  return reference
end

function Binding.invalidate(force_index)
  if storage.binding_index then storage.binding_index[force_index]=nil end
end

function Binding.update_conditions(factory,conditions)
  local previous=factory.definition.surface_conditions or {}
  if #previous==#conditions then
    local same=true
    for i,entry in ipairs(conditions) do
      local old=previous[i]
      if old.property~=entry.property or old.min~=entry.min or old.max~=entry.max then same=false;break end
    end
    if same then return end
  end
  factory.definition.surface_conditions=conditions
  factory.binding_content=nil
  factory.binding_import_content=nil
  Binding.invalidate(factory.force_index)
end

function Binding.resolve(reference,force_index)
  if type(reference)~="table" or reference.version~=1 or type(reference.content)~="string" then
    return nil,"missing-plan"
  end
  storage.binding_index=storage.binding_index or {}
  local index=storage.binding_index[force_index]
  if not index or not index.revisions then
    index={revisions={},imports={}}
    for id,factory in pairs(storage.factories) do
      if factory.force_index==force_index then
        local local_reference=Binding.reference(factory)
        local matches=index.revisions[factory.revision] or {}
        local content=local_reference.content
        if matches[content]==nil then matches[content]=id else matches[content]=false end
        index.revisions[factory.revision]=matches

        local origin=local_reference.import_content
        if origin then
          local multipliers=index.imports[origin] or {}
          multipliers[local_reference.machine_multiplier]=true
          index.imports[origin]=multipliers
        end
      end
    end
    storage.binding_index[force_index]=index
  end
  local matches=index.revisions[reference.revision]
  local id=matches and matches[reference.content]
  if id==false then return nil,"ambiguous-plan" end
  if id then return id end
  local multipliers=type(reference.import_content)=="string" and index.imports[reference.import_content]
  if multipliers and type(reference.machine_multiplier)=="number" and not multipliers[reference.machine_multiplier] then
    return nil,"machine-multiplier-mismatch"
  end
  return nil,"missing-plan"
end
function Binding.tags(building,prototype_name)
  local factory=storage.factories[building.factory_index]
  return {
    [mod_prefix.."plan"]=factory and Binding.reference(factory) or building.binding_reference,
    [mod_prefix.."output-direction"]=Output.direction(building),
    [mod_prefix.."output-mirrored"]=false,
    [mod_prefix.."operating"]=table.deepcopy(building.operating_parameters or Mode.defaults()),
    [mod_prefix.."fluid-outputs"]=Ports.export(building,prototype_name),
  }
end
local function cursor_factory(player)
  if player.is_cursor_blueprint() then return end
  local stack=player.cursor_stack
  if stack and stack.valid_for_read then
    local tier=mod.container_name_to_tier[stack.name]
    if tier and stack.item_number then return tier,stack.item_number end
    return
  end
  local ghost=player.cursor_ghost
  local tier=ghost and mod.container_name_to_tier[ghost.name.name]
  if tier then return tier,nil,ghost.quality and ghost.quality.name or "normal" end
end

local function matches_cursor(player,pick)
  local tier,item_number,ghost_quality=cursor_factory(player)
  return tier==pick.tier and item_number==pick.item_number and ghost_quality==pick.ghost_quality
end

function Binding.remember_placement(player,factory_index)
  local data=storage.playerdata[player.index]
  if not data then return end
  -- Returning a plan to FP uses the last explicit choice, independently of placement.
  data.hold_factory_index=factory_index
  data.factory_placement=nil
  if not factory_index then return end
  local tier,item_number,ghost_quality=cursor_factory(player)
  if tier then
    data.factory_placement={
      factory_index=factory_index,tier=tier,item_number=item_number,ghost_quality=ghost_quality,
    }
  end
end

function Binding.on_cursor_changed(player)
  local data=storage.playerdata[player.index]
  local pick=data and data.factory_placement
  if pick and not matches_cursor(player,pick) then data.factory_placement=nil end
end

local function picked_plan(event,entity,tier)
  local data=event.player_index and storage.playerdata[event.player_index]
  local pick=data and data.factory_placement
  if not pick or pick.tier~=tier then return end
  if entity.type=="entity-ghost" then
    if matches_cursor(data.player,pick) then return pick.factory_index end
    return
  end
  -- The cursor can already be empty or replenished after placement. Only the
  -- exact item consumed by this build can carry the player's explicit choice.
  if not pick.item_number or not event.consumed_items then return end
  for i=1,#event.consumed_items do
    local stack=event.consumed_items[i]
    if stack.valid_for_read and stack.item_number==pick.item_number then
      data.factory_placement=nil
      return pick.factory_index
    end
  end
end

function Binding.from_event(event)
  local entity=event.entity or event.destination
  local tier=mod.container_name_to_tier[get_entity_name(entity)]
  local source=event.source and storage.buildings[event.source.unit_number]
  if source then return source.factory_index,source.binding_issue,source.binding_reference,table.deepcopy(source.operating_parameters or Mode.defaults()),Ports.export(source) end
  local tags=event.tags or (entity.type=="entity-ghost" and entity.tags or nil)
  if not tags and event.stack and event.stack.valid_for_read and event.stack.is_item_with_tags then tags=event.stack.tags end
  if not tags and event.consumed_items then
    for i=1,#event.consumed_items do
      local stack=event.consumed_items[i]
      if stack.valid_for_read and stack.is_item_with_tags and mod.container_name_to_tier[stack.name]==tier then
        tags=stack.tags
        break
      end
    end
  end
  local plan_tag=tags and (tags[mod_prefix.."plan"] or tags[mod_prefix.."factory-index"])
  local fluid_config=tags and tags[mod_prefix.."fluid-outputs"]
  local configured=tags and (plan_tag or fluid_config or tags[mod_prefix.."output-direction"]
    or tags[mod_prefix.."packed"] or tags[mod_prefix.."operating"])
  if configured and fluid_config==nil then
    -- Recognizable old blueprint tags can predate per-port settings.
    fluid_config={size=FluidLayout.size(tier),layout="dense",assignments={}}
  end
  if plan_tag then
    local reference=tags[mod_prefix.."plan"]
    local id,reason=Binding.resolve(reference,entity.force.index)
    return id,reason,reference,tags[mod_prefix.."operating"],fluid_config
  end
  if event.name==defines.events.on_built_entity and not configured then
    return picked_plan(event,entity,tier)
  end
  return nil,nil,nil,tags and tags[mod_prefix.."operating"],fluid_config
end
function Binding.write_ghost(building)
  local tags=building.entity.tags or {}
  tags[mod_prefix.."factory-index"]=nil
  tags[mod_prefix.."packed"]=nil
  for key,value in pairs(Binding.tags(building)) do tags[key]=value end
  if not building.factory_index and not building.binding_reference then tags[mod_prefix.."plan"]=nil end
  building.entity.tags=tags
end
function Binding.blueprint(event)
  local blueprint=event.stack or event.record
  if not blueprint then return end
  local mapping=event.mapping.get()
  for i,entry in ipairs(blueprint.get_blueprint_entities() or {}) do
    local number=entry.entity_number or i
    if mod.container_names_map[entry.name] then
      local entity=mapping[number]
      local building=entity and entity.valid and storage.buildings[entity.unit_number]
      if building then
        blueprint.set_blueprint_entity_tag(number,mod_prefix.."factory-index",nil)
        blueprint.set_blueprint_entity_tag(number,mod_prefix.."packed",nil)
        blueprint.set_blueprint_entity_tag(number,mod_prefix.."plan",nil)
        for key,value in pairs(Binding.tags(building)) do blueprint.set_blueprint_entity_tag(number,key,value) end
      end
    end
  end
end
return Binding
