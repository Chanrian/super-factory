local Crafter = {}
local Statistics = require("scripts.production-statistics")
local Output = require("scripts.output-inventory")
local Mode = require("scripts.operating-mode")
local Ports = require("scripts.fluid-ports")
local FluidLayout = require("fluid-port-layout")

local Clock = require("scripts.native-clock")
local config = require("config")
Crafter.unit_seconds = config.cycle_seconds
local FLUID_STEP = 2 ^ -24 -- Factorio 2.1 FluidAmount precision.
local EPSILON = 1e-12

local item_key = Mode.item_input_key
local function item_with_quality_id(item)
  local quality=item.quality
  if quality==nil or quality=="normal" then return item.name end
  return {name=item.name,quality=quality}
end
local function fluid_key(item) return item.name .. "@" .. string.format("%.17g", item.temperature) end
local function sorted_values(map)
  local keys, result = {}, {}
  for key in pairs(map) do keys[#keys+1]=key end
  table.sort(keys)
  for _, key in ipairs(keys) do result[#result+1]=map[key] end
  return result
end
local function clean(value) return math.abs(value) < EPSILON and 0 or value end
local function whole_items(value) return math.floor(value + EPSILON) end
local function fluid_payout(value) return math.floor(value / FLUID_STEP) * FLUID_STEP end
local function temperature_matches(temperature, input)
  return temperature >= input.minimum_temperature and temperature <= input.maximum_temperature
end
local function add_item_map(list, map)
  for _, item in ipairs(list) do
    if item.type ~= "fluid" then
      local key=item_key(item)
      local value=map[key] or {name=item.name,quality=item.quality or "normal",count=0}
      value.count=value.count+item.count;map[key]=value
    end
  end
end

-- A legacy or incomplete FP line list cannot establish whether its rates already include beacons.
local function direct_module_eligibility(source)
  local lines=type(source)=="table" and source.lines
  if type(lines)~="table" or #lines==0 then return false,"missing-lines" end
  local records,has_beacon=0,false
  for index,line in pairs(lines) do
    if type(index)~="number" or index%1~=0 or index<1 or index>#lines
      or type(line)~="table" or type(line.name)~="string" or type(line.recipe)~="string"
      or type(line.count)~="number" or not (line.count>0 and line.count<math.huge) then
      return false,"missing-lines"
    end
    records=records+1
    if line.beacon then has_beacon=true end
  end
  if records~=#lines then return false,"missing-lines" end
  if has_beacon then return false,"fp-beacon" end
  return true
end

function Crafter.prepare_factory(factory)
  local prepared={buildings_map={},ingredients_map={},output_map={},inputs={},outputs={}}
  prepared.direct_modules_allowed,prepared.direct_modules_reason=direct_module_eligibility(factory.definition.source)
  add_item_map(factory.export.entities,prepared.buildings_map)
  add_item_map(factory.export.modules,prepared.buildings_map)
  prepared.equipment=sorted_values(prepared.buildings_map)
  add_item_map(factory.export.ingredients,prepared.ingredients_map)
  add_item_map(factory.export.products,prepared.output_map)
  add_item_map(factory.export.byproducts,prepared.output_map)
  local inputs,outputs={},{}
  for _, input in ipairs(factory.definition.ingredients) do
    local row=table.deepcopy(input)
    row.key=input.type=="fluid" and input.name or item_key(input)
    inputs[row.type.."/"..row.key]=row
  end
  for _, category in ipairs({"products","byproducts"}) do
    local list=factory.definition[category]
    for _, product in ipairs(list) do
      local key=product.type.."/"..(product.type=="fluid" and fluid_key(product) or item_key(product))
      local row=outputs[key] or table.deepcopy(product)
      if outputs[key] then row.rate=row.rate+product.rate end
      row.target_rate=(row.target_rate or 0)+(category=="products" and product.rate or 0)
      row.key=product.type=="fluid" and fluid_key(product) or item_key(product)
      outputs[key]=row
    end
  end
  prepared.inputs,prepared.outputs=sorted_values(inputs),sorted_values(outputs)
  for _, list in ipairs({prepared.inputs,prepared.outputs}) do
    for _, row in ipairs(list) do
      local limit=row.type=="fluid" and (2^39-1) or (2^32-2)
      if row.rate~=row.rate or row.rate<0 or row.rate>limit then prepared.invalid=true end
      if not (row.type=="fluid" and prototypes.fluid[row.name] or row.type=="item" and prototypes.item[row.name]) then prepared.invalid=true end
      if row.type=="item" and not prototypes.quality[row.quality or "normal"] then prepared.invalid=true end
    end
  end
  for _,output in ipairs(prepared.outputs) do
    if not Crafter.output_available(output) then prepared.invalid=true end
  end
  for _, equipment in pairs(prepared.buildings_map) do
    if not prototypes.item[equipment.name] or not prototypes.quality[equipment.quality or "normal"] then prepared.invalid=true end
  end
  if not prepared.invalid then
    prepared.input_slots=Buildings.required_input_slots(factory.export)
    prepared.output_slots=Output.required_slots(factory.export)
  end
  factory.crafting=prepared
  return prepared
end

function Crafter.prepared(factory)
  local cached=factory.crafting
  if cached and cached.direct_modules_allowed~=nil and (cached.input_slots or cached.invalid) then return cached end
  return Crafter.prepare_factory(factory)
end

function Crafter.inflate_buffers(building)
  building.item_output_buffer=building.item_output_buffer or {}
  building.fluid_input_buffer=building.fluid_input_buffer or {}
  building.fluid_output_buffer=building.fluid_output_buffer or {}
  -- Phase 1 never produced; its fluid entries were numeric zero placeholders.
  for _, map in ipairs({building.fluid_input_buffer,building.fluid_output_buffer}) do
    for key,value in pairs(map) do
      if type(value)=="number" then assert(value==0,"unexpected phase-1 fluid balance");map[key]=nil
      elseif map==building.fluid_input_buffer and value.count==0 then map[key]=nil end
    end
  end
  if not building.production then
    building.production={status="paused",energy_consumed=0}
  end
  if building.production.version~=2 then Clock.upgrade_state(building.production) end
end

local function balance(map,key,row)
  local value=map[key]
  if not value then
    value={name=row.name,quality=row.quality or "normal",temperature=row.temperature,count=0}
    map[key]=value
  end
  value.quality=value.quality or row.quality or "normal"
  value.type=row.type or (row.temperature and "fluid" or "item")
  return value
end

function Crafter.reclaim_port_fluid(building,fluid,assigned_output)
  local map=fluid.name==assigned_output and building.fluid_output_buffer or building.fluid_input_buffer
  local value=balance(map,fluid_key(fluid),fluid)
  value.count=value.count+fluid.amount
end

function Crafter.has_material(building)
  if building.production and building.production.cycle then return true end
  if building.port_fluids and #building.port_fluids>0 then return true end
  for _, map in ipairs({building.item_input_buffer or {},building.item_output_buffer or {},
    building.fluid_input_buffer or {},building.fluid_output_buffer or {}}) do
    for _, value in pairs(map) do if type(value)=="table" and value.count>0 then return true end end
  end
  return false
end

function Crafter.can_change_plan(building)
  local state=building.production
  local cycle=state and state.cycle
  if cycle then
    if not cycle.pay_at_finish or cycle.ready or cycle.transferring or cycle.finished or (cycle.work or 0)>0 then
      return false
    end
    -- A zero-time batch may already have brought in fluid from a small external network.
    if cycle.reserve_fluids then
      for _,entry in pairs(building.fluid_input_buffer or {}) do
        if type(entry)=="table" and entry.count>0 and cycle.reserve_fluids[entry.name] then return false end
      end
    end
  end
  for _, value in pairs(building.item_output_buffer or {}) do if whole_items(value.count)>0 then return false end end
  for _, value in pairs(building.fluid_output_buffer or {}) do
    if type(value)=="table" and fluid_payout(value.count)>0 then return false end
  end
  return true
end

function Crafter.configure_power(building, enabled)
  if building.is_ghost then return end
  local eei=building.children.eei
  if not eei or not eei.valid then return end
  local cycle=building.production and building.production.cycle
  local charge,usage,capacity=0,0,0
  if enabled and cycle then
    if cycle.pay_at_finish then
      -- The native electric timer draws the first watt of normal running demand.
      usage=math.max(0,cycle.power-config.clock_watts)
      charge,capacity=usage,usage
    elseif not cycle.legacy_energy_reserved then
      -- Collect any shortfall in the old buffer without burning its existing charge.
      charge=cycle.power
      capacity=cycle.power*math.max(0,cycle.duration-cycle.saved_work)
    end
  end
  eei.electric_buffer_size=math.max(1,capacity,eei.energy)
  if eei.electric_interface_mode~=defines.electric_interface_mode.secondary_input then
    eei.electric_interface_mode=defines.electric_interface_mode.secondary_input
  end
  eei.power_production=0
  eei.output_flow_limit=0
  eei.input_flow_limit=charge/60
  eei.power_usage=usage/60
end

local function set_status(building,status,reason)
  local state=building.production
  if state.phase~=status then storage.management_status_revision=(storage.management_status_revision or 0)+1 end
  state.phase,state.reason=status,reason
  if building.line_3 then
    local label=reason and reason.name or ""
    if reason and reason.name then
      local proto=(reason.type=="fluid" and prototypes.fluid or prototypes.item)[reason.name]
      if proto then label=proto.localised_name or reason.name end
    end
    if status=="missing-equipment" and reason and reason.required then
      if reason.quality and reason.quality~="normal" then
        local quality=prototypes.quality[reason.quality]
        label={"",label," (",quality and quality.localised_name or reason.quality,")"}
      end
      building.line_3.text={"",label," · ",{"super-factory-panel.equipment-shortage",reason.actual,reason.required}}
    else
      building.line_3.text=reason and reason[1] and reason or {"super-factory-panel.status-"..status,label}
    end
    building.line_4.text=building.binding_issue and {"super-factory-lifecycle."..building.binding_issue} or ""
  end
end

function Crafter.fluid_sources(building,neighbour_cache)
  local result,seen,empty={},{},false
  local entity=building.children.crafter_b
  if not entity or not entity.valid then return result end
  local inlets=Ports.capacities(building)
  local function add_source(owner,index)
    local segment=owner.get_fluid_segment_id(index)
    if seen[segment] then return end
    seen[segment]=true
    local fluid=owner.get_fluid_segment_fluid(index)
    if fluid and fluid.amount>0 then
      result[#result+1]={entity=owner,fluid=fluid,segment=segment}
    else
      empty=true
    end
  end
  local count=entity.fluids_count
  for index=1,math.min(inlets or count,count) do
    if not (building.fluid_outputs or {})[tostring(index)] then
      for _, connection in ipairs(Ports.neighbours(entity,index,neighbour_cache) or {}) do
        local pipe=neighbour_cache and connection or connection.entity
        -- A single storage has index 1, even when the bulk API only supplies the entity.
        if pipe.valid and pipe.fluids_count==1 then
          add_source(pipe,neighbour_cache and 1 or connection.index)
        end
      end
    end
  end
  table.sort(result,function(a,b) return a.segment<b.segment end)
  return result,empty
end

local function fluid_credit(building,input)
  local total=0
  for _, value in pairs(building.fluid_input_buffer) do
    if value.name==input.name and temperature_matches(value.temperature,input) then total=total+value.count end
  end
  return total
end

function Crafter.fluid_stock(building,input,sources)
  local available,unusable=0,0
  for _,source in ipairs(sources) do
    local fluid=source.fluid
    if fluid.name==input.name then
      if temperature_matches(fluid.temperature,input) then available=available+fluid.amount
      else unusable=unusable+fluid.amount end
    end
  end
  return available,unusable,fluid_credit(building,input)
end

function Crafter.output_available(row)
  if row.type=="fluid" or row.temperature then
    local fluid=prototypes.fluid[row.name]
    return fluid and row.temperature>=fluid.default_temperature and row.temperature<=fluid.max_temperature
  end
  return prototypes.item[row.name] and prototypes.quality[row.quality or "normal"]
end

local function batch_failure(factory, cycle)
  for _,equipment in ipairs(Crafter.prepared(factory).equipment) do
    if not Crafter.output_available(equipment) then return "equipment",equipment.name end
  end
  local source=factory.definition.source
  local lines=source and source.lines or {}
  for _,line in ipairs(lines) do
    if not prototypes.entity[line.name] then return "equipment",line.name end
    if line.beacon and not prototypes.entity[line.beacon.name] then return "equipment",line.beacon.name end
  end
  -- Once the batch paid for its inputs, the saved rates describe everything
  -- still needed for settlement, even if those source prototypes disappear.
  if not cycle.ready then
    for _,input in ipairs(cycle.inputs) do
      if input.type=="fluid" then
        local fluid=prototypes.fluid[input.name]
        if not fluid or (input.minimum_temperature or -math.huge)>fluid.max_temperature
          or (input.maximum_temperature or math.huge)<fluid.default_temperature then return "input",input.name end
      elseif not Crafter.output_available(input) then return "input",input.name end
    end
    for _,line in ipairs(lines) do
      if line.mining_resource then
        if not prototypes.entity[line.mining_resource] then return "recipe",line.mining_resource end
      elseif not prototypes.recipe[line.recipe] then return "recipe",line.recipe end
    end
  end
end

-- Only explicit confirmation can write off an unfinishable batch or missing output.
function Crafter.settlement(building)
  local state=building.production
  local cycle=state and state.cycle
  local factory=storage.factories[building.factory_index]
  local action,detail,outputs,lost
  local invalid=factory and (factory.validation_error or (factory.crafting and factory.crafting.invalid))
  if cycle and invalid then
    local failure,name=batch_failure(factory,cycle)
    outputs,lost={},{}
    for _,row in ipairs(cycle.outputs) do
      local list=Crafter.output_available(row) and outputs or lost
      list[#list+1]=row
    end
    if failure then
      action,detail="abandon",{"super-factory-panel.settle-missing-"..failure,name}
    elseif #lost>0 then
      action=cycle.ready and #outputs>0 and "partial" or "abandon"
      detail={"super-factory-panel.settle-missing-output",lost[1].name,#lost}
    end
  end
  local balances={}
  for _,map in ipairs({building.item_output_buffer or {},building.fluid_output_buffer or {}}) do
    for key,row in pairs(map) do
      if type(row)=="table" and row.count>0 and not Crafter.output_available(row) then
        balances[#balances+1]={map=map,key=key,row=row,count=row.count}
      end
    end
  end
  if not action and #balances==0 then return end
  return {building=building.index,plan=building.factory_index,revision=building.factory_revision,
    cycle=cycle,action=action or "balances",detail=detail,outputs=outputs,balances=balances}
end

function Crafter.same_settlement(a,b)
  if type(a)~="table" or not b or a.building~=b.building or a.plan~=b.plan or a.revision~=b.revision
    or a.cycle~=b.cycle or a.action~=b.action or #a.balances~=#b.balances then return false end
  if not table.compare(a.detail or {},b.detail or {}) then return false end
  for _,entry in ipairs(a.balances) do
    if entry.map[entry.key]~=entry.row or entry.row.count~=entry.count then return false end
    if Crafter.output_available(entry.row) then return false end
  end
  if a.action=="partial" then
    if #a.outputs~=#b.outputs then return false end
    for i,row in ipairs(a.outputs) do if row~=b.outputs[i] then return false end end
  end
  return true
end

function Crafter.apply_settlement(building, approved)
  local current=Crafter.settlement(building)
  if not Crafter.same_settlement(approved,current) then return false end
  for _,entry in ipairs(current.balances) do entry.map[entry.key]=nil end
  if current.action=="partial" then
    current.cycle.outputs=current.outputs
    building.production.stop_after_cycle=nil
    Buildings.finish_then_pause(building)
  elseif current.action=="abandon" then
    Buildings.set_paused(building,true)
    local state=building.production
    state.cycle,state.fault,state.waiting_for_batch=nil,nil,nil
    -- The next explicit binding archives this plan's recorded production.
    state.preserve_statistics=true
  end
  return true
end

local function can_finish_invalid_cycle(factory,cycle)
  if not cycle or batch_failure(factory,cycle) then return false end
  for _,output in ipairs(cycle.outputs) do
    if not Crafter.output_available(output) then return false end
  end
  -- Revalidation gates the next batch. This one owns its original terms and
  -- may settle once if the actual equipment and outstanding flows still exist.
  return cycle.ready or cycle.finished or (cycle.work or 0)>0 or cycle.transferring
end

local function sorted_payable_keys(buffer,payout)
  local keys
  for key,value in pairs(buffer) do
    if payout(value.count)>0 then
      keys=keys or {}
      keys[#keys+1]=key
    end
  end
  if keys and #keys>1 then table.sort(keys) end
  return keys
end

function Crafter.flush_outputs(building,neighbour_cache)
  local status,reason,invalid
  local item_buffer=building.item_output_buffer
  local item_keys=sorted_payable_keys(item_buffer,whole_items)
  if item_keys then
    local inventory=building.output_inventory
    for _,key in ipairs(item_keys) do
      local value=item_buffer[key]
      if not Crafter.output_available(value) then invalid=value
      elseif not inventory or not inventory.valid then status,reason="output-unavailable",value
      else
        local amount=whole_items(value.count)
        local inserted=Output.insert(building,{name=value.name,quality=value.quality,count=amount})
        value.count=clean(value.count-inserted)
        if inserted>0 then building.item_statistics.on_flow(item_with_quality_id(value),inserted) end
        if whole_items(value.count)>0 then status,reason="item-output-full",value end
      end
    end
  end
  local fluid_buffer=building.fluid_output_buffer
  local fluid_keys=sorted_payable_keys(fluid_buffer,fluid_payout)
  if fluid_keys then
    local names,seen={},{}
    for _,key in ipairs(fluid_keys) do
      local name=fluid_buffer[key].name
      if not seen[name] then
        names[#names+1]=name
        seen[name]=true
      end
    end
    local connections=Buildings.get_fluid_output_connections(building,names,neighbour_cache)
    for _,key in ipairs(fluid_keys) do
      local value=fluid_buffer[key]
      if not Crafter.output_available(value) then invalid=value
      else
        local outlet=connections.outlets[value.name]
        if outlet then
          local pipe=outlet.pipe
          local stock_amount=outlet.stock_amount
          -- A later temperature entry for this outlet must see the previous insertion.
          outlet.stock_amount=nil
          if stock_amount==nil then
            local stock=pipe.get_fluid_segment_fluid(1)
            stock_amount=stock and stock.amount or 0
          end
          local room=pipe.get_fluid_segment_capacity(1)-stock_amount
          if room>0 then
            local amount=fluid_payout(value.count)
            local inserted=pipe.insert_fluid{name=value.name,amount=math.min(amount,room),temperature=value.temperature}
            value.count=clean(value.count-inserted)
            if inserted>0 then building.fluid_statistics.on_flow(value.name,inserted) end
          end
        end
        if fluid_payout(value.count)>0 then status,reason=outlet and "fluid-output-full" or (connections.errors and connections.errors[value.name] or "fluid-disconnected"),value end
      end
    end
  end
  if invalid then return false,"invalid-plan",invalid end
  return status==nil,status,reason
end

local function withdraw_fluid(building,input,source,amount)
  local fluid=source.fluid
  local request=math.min(fluid.amount,amount)
  local removed=source.entity.extract_fluid{name=input.name,amount=request,temperature=fluid.temperature}
  if removed>0 then
    local value=balance(building.fluid_input_buffer,fluid_key(fluid),fluid)
    value.count=value.count+removed
    fluid.amount=fluid.amount-removed
    building.fluid_statistics.on_flow(input.name,-removed)
  end
  return removed,request
end

-- A network that can hold a batch is sampled at settlement. Small networks can
-- reserve fluid up to the missing batch amount, with one retry per second while flowing.
function Crafter.prefill_fluids(building,cycle,draw,sources,empty,neighbour_cache)
  if cycle.fluid_inputs==nil then
    cycle.fluid_inputs=false
    for _,input in ipairs(cycle.inputs) do
      if input.type=="fluid" then
        cycle.fluid_inputs=cycle.fluid_inputs or {}
        cycle.fluid_inputs[#cycle.fluid_inputs+1]=input
      end
    end
  end
  if not cycle.fluid_inputs then return end

  local delay
  for _,input in ipairs(cycle.fluid_inputs) do
    local remaining=fluid_payout(input.rate*cycle.duration-fluid_credit(building,input))
    if remaining>0 then
      if not sources then sources,empty=Crafter.fluid_sources(building,neighbour_cache) end
      local capacity=0
      for _,source in ipairs(sources) do
        local fluid=source.fluid
        if fluid.name==input.name and temperature_matches(fluid.temperature,input) then
          source.capacity=source.capacity or source.entity.get_fluid_segment_capacity(1)
          capacity=capacity+source.capacity
        end
      end
      local reserved=cycle.reserve_fluids and cycle.reserve_fluids[input.name]
      if capacity>0 and (capacity<remaining or reserved) then
        cycle.reserve_fluids=cycle.reserve_fluids or {}
        cycle.reserve_fluids[input.name]=true
        if draw then
          for _,source in ipairs(sources) do
            if remaining==0 then break end
            local fluid=source.fluid
            if fluid.amount>0 and fluid.name==input.name and temperature_matches(fluid.temperature,input) then
              remaining=remaining-withdraw_fluid(building,input,source,remaining)
            end
          end
        end
        if remaining>0 then delay=60 end
      elseif capacity==0 and empty then
        delay=delay or 120
      end
    end
  end
  return delay
end

local function cycle_equipment_scale(cycle)
  return cycle.equipment_scale or Mode.multiplier(cycle.parameters)
end

function Crafter.item_input_stock(building,input,buildings_map,inventory_count,equipment_scale,whole_batch)
  local key=item_key(input)
  local reserved=buildings_map[key]
  local credit=building.item_input_buffer and building.item_input_buffer[key]
  local count=inventory_count or building.inventory.get_item_count(item_with_quality_id(input))
  if reserved then
    if not equipment_scale then
      local cycle=building.production and building.production.cycle
      equipment_scale=cycle and cycle_equipment_scale(cycle) or Mode.multiplier(building.operating_parameters)
    end
    count=count-reserved.count*equipment_scale
  end
  local prepaid=math.max(0,credit and credit.count or 0)
  if credit and whole_batch then prepaid=math.ceil(prepaid) end
  return math.max(0,count),prepaid
end

function Crafter.input_gap(required,available,credit)
  local supplied=available+credit
  return supplied+EPSILON<required and required-supplied or 0
end

-- Delivery space belongs to the completed batch. Only its ingredients are required at settlement.
local function check_inputs(building,prepared,buildings_map,neighbour_cache)
  local sources,empty
  local equipment_scale=cycle_equipment_scale(prepared)
  local item_input_counts=prepared.item_input_counts
  for _, input in ipairs(prepared.inputs) do
    if input.type=="item" then
      local whole_count=item_input_counts and item_input_counts[input.key]
      local available,credit=Crafter.item_input_stock(building,input,buildings_map,nil,equipment_scale,whole_count~=nil)
      local required=whole_count or Mode.legacy_item_batch_amount(input.rate*prepared.duration)
      if Crafter.input_gap(required,available,credit)>0 then return nil,"missing-ingredient",input end
    else
      local required=input.rate*prepared.duration
      if not sources then sources,empty=Crafter.fluid_sources(building,neighbour_cache) end
      local network,unusable,credit=Crafter.fluid_stock(building,input,sources)
      if Crafter.input_gap(required,network,credit)>0 then
        return nil,unusable>0 and "fluid-temperature" or "missing-ingredient",input
      end
    end
  end
  return sources or {},nil,nil,empty
end

local function withdraw_item(building,input,count)
  if count==0 then return 0 end
  local removed=building.inventory.remove{name=input.name,quality=input.quality,count=count}
  if removed>0 then building.item_statistics.on_flow(item_with_quality_id(input),-removed) end
  return removed
end

local function fund_whole_input(building,input,required)
  local buffer=building.item_input_buffer
  local value=buffer and buffer[input.key]
  local prepaid=0
  if value then
    -- Convert credit left by an old batch once, preserving any paid fraction.
    local credit=math.ceil(math.max(0,value.count))
    prepaid=math.min(credit,required)
    if credit>prepaid then
      value.count=credit-prepaid
    else
      buffer[input.key]=nil
      if not next(buffer) then building.item_input_buffer=nil end
    end
  end
  return prepaid+withdraw_item(building,input,required-prepaid)
end

local function retain_whole_payment(building,input,paid)
  if not paid or paid==0 then return end
  building.item_input_buffer=building.item_input_buffer or {}
  local value=balance(building.item_input_buffer,input.key,input)
  value.count=math.max(0,value.count)+paid
end

local function incomplete_transfer(building,cycle,index,partial)
  local counts=cycle.item_input_counts
  if counts then
    -- The previous inputs were fully funded in this attempt. Store them only on failure.
    for i=1,index-1 do
      local input=cycle.inputs[i]
      if input.type=="item" then retain_whole_payment(building,input,counts[input.key]) end
    end
    retain_whole_payment(building,cycle.inputs[index],partial)
  end
  building.production.fault="input-transfer-incomplete"
  building.paused=true
  return false
end

local function fund_cycle(building,cycle,sources)
  local item_input_counts=cycle.item_input_counts
  cycle.transferring=true
  for index,input in ipairs(cycle.inputs) do
    if input.type=="item" then
      if item_input_counts then
        local required=item_input_counts[input.key]
        local paid=fund_whole_input(building,input,required)
        if paid~=required then return incomplete_transfer(building,cycle,index,paid) end
      else
        local required=Mode.legacy_item_batch_amount(input.rate*cycle.duration)
        building.item_input_buffer=building.item_input_buffer or {}
        local value=balance(building.item_input_buffer,input.key,input)
        value.count=math.max(0,value.count)
        local request=math.max(0,math.ceil(required-value.count-EPSILON))
        local removed=withdraw_item(building,input,request)
        value.count=value.count+removed
        if removed~=request then return incomplete_transfer(building,cycle,index) end
      end
    else
      local required=input.rate*cycle.duration
      local missing=required-fluid_credit(building,input)
      for _, source in ipairs(sources) do
        local fluid=source.fluid
        if missing>EPSILON and fluid.amount>0 and fluid.name==input.name and temperature_matches(fluid.temperature,input) then
          local amount=math.ceil(missing/FLUID_STEP)*FLUID_STEP
          local removed,request=withdraw_fluid(building,input,source,amount)
          missing=required-fluid_credit(building,input)
          if removed~=request then return incomplete_transfer(building,cycle,index) end
        end
      end
      if missing>EPSILON then return incomplete_transfer(building,cycle,index) end
    end
  end
  -- Settle saved fractional item and fluid balances after all transfers succeed.
  local buffered_inputs=cycle.inputs
  if item_input_counts then buffered_inputs=cycle.fluid_inputs end
  if buffered_inputs then
    for _,input in ipairs(buffered_inputs) do
      if input.type=="item" then
        local required=Mode.legacy_item_batch_amount(input.rate*cycle.duration)
        local value=building.item_input_buffer[input.key]
        value.count=math.max(0,clean(value.count-required))
      else
        local required=input.rate*cycle.duration
        for _,value in ipairs(sorted_values(building.fluid_input_buffer)) do
          if value.name==input.name and temperature_matches(value.temperature,input) then
            local used=math.min(required,value.count)
            value.count=clean(value.count-used);required=clean(required-used)
            if value.count==0 then building.fluid_input_buffer[fluid_key(value)]=nil end
          end
        end
        assert(required==0,"fluid debit does not match funded cycle")
      end
    end
  end
  cycle.transferring=nil
  cycle.ready=true
  return true
end

local function prepare_cycle(building,factory)
  if building.capacity_pending then Buildings.normalize_capacity(building) end
  local work,layout=Mode.prepare_cycle(building,factory)
  if not work then return nil,"invalid-mode",layout end
  Buildings.apply_layout(building,factory,layout)
  work.pay_at_finish=true
  return Clock.track_cycle(work)
end

local function complete_cycle(building)
  local state,cycle=building.production,building.production.cycle
  for _, output in ipairs(cycle.outputs) do
    local map=output.type=="fluid" and building.fluid_output_buffer or building.item_output_buffer
    local value=balance(map,output.key,output)
    local amount=output.rate*cycle.duration
    value.count=value.count+amount
    Statistics.record_product(building,output,amount)
  end
  Statistics.finish_batch(building,cycle.duration)
  state.cycle=nil
  if cycle.pollution>0 then building.entity.surface.pollute(building.entity.position,cycle.pollution*cycle.duration,building.entity.name) end
end

local function check_equipment(building,base,scale)
  for i,equipment in ipairs(base.equipment) do
    if base.invalid and not Crafter.output_available(equipment) then return "invalid-plan",equipment end
    local required=equipment.count*scale
    local actual=building.inventory.get_item_count(item_with_quality_id(equipment))
    if actual<required then
      return "missing-equipment",{type="item",name=equipment.name,quality=equipment.quality,
        actual=actual,required=required},i
    end
  end
end

local function stop(building,status,reason,discard_unfunded)
  local state=building.production
  Clock.pause(building)
  Crafter.configure_power(building,false)
  local cycle=state.cycle
  if discard_unfunded and cycle and cycle.finished and cycle.pay_at_finish and not cycle.ready and not cycle.transferring then
    -- Missing inputs or production requirements invalidate an unfunded minute.
    state.cycle=nil
    state.waiting_for_batch=true
    if state.stop_after_cycle then
      state.stop_after_cycle=nil
      building.paused=true
      status,reason="paused",nil
    end
  end
  set_status(building,status,reason)
  return Crafter.has_pending_output(building)
    or (not building.paused and building.factory_index~=nil and status~="invalid-plan" and not state.fault)
end

-- Only a failed settlement needs to check if an edit changed the next batch's terms.
local function module_terms_changed(building,base,cycle)
  local original=cycle.module_effects
  local current=base.direct_modules_allowed and building.module_effects or nil
  if current==original then return false end
  -- Restoring a packed factory may recreate an equivalent table.
  return (original and original.speed or 0)~=(current and current.speed or 0)
    or (original and original.consumption or 0)~=(current and current.consumption or 0)
    or (original and original.productivity or 0)~=(current and current.productivity or 0)
end

local function stop_for_retry(building,factory,base,status,reason,prepared)
  local retry=stop(building,status,reason,true)
  if not retry or building.production.cycle or building.paused or building.production.stop_after_cycle
    or factory.validation_error or base.invalid or building.port_fluids or building.capacity_pending
    or building.retained_input_tail or building.retained_input_filters
    or Crafter.has_pending_output(building) or next(building.fluid_input_buffer) then return retry end
  return true,nil,nil,{factory=factory,base=base,parameters=building.operating_parameters,
    equipment_scale=Mode.multiplier(building.operating_parameters),status=status,reason=reason,prepared=prepared}
end

function Crafter.retry_blocked(building,check)
  local state=building.production
  local factory=storage.factories[building.factory_index]
  local inventory=building.inventory
  local eei=building.children.eei
  if not state or state.version~=2 or state.fault or state.cycle or state.stop_after_cycle or building.paused
    or state.phase~=check.status or state.reason~=check.reason
    or not factory or factory~=check.factory or factory.validation_error or factory.crafting~=check.base
    or building.operating_parameters~=check.parameters or check.equipment_scale~=(building.applied_equipment_scale or 1)
    or not inventory or not inventory.valid or not eei or not eei.valid
    or not building.item_statistics.valid or not building.fluid_statistics.valid
    or building.capacity_pending or building.retained_input_tail or building.retained_input_filters
    or building.port_fluids or Crafter.has_pending_output(building)
    or next(building.fluid_input_buffer)
    or factory.force_index~=building.entity.force.index
    or not Factories.allowed_on_surface(factory,building.entity.surface) then return false end
  if not check.prepared then
    -- Partial deliveries refresh the displayed actual count as well as the final wake-up.
    return check.status=="missing-equipment" and check.reason.required~=nil
      and inventory.get_item_count(item_with_quality_id(check.reason))==check.reason.actual
  end

  local prepared=check.prepared
  local layout=prepared.layout
  if not state.waiting_for_batch or building.cycle_preparation~=prepared
    or (Buildings.fixed_input_capacity(building) or 0)~=prepared.capacity
    or building.inventory_size~=layout.input_slots or building.applied_input_scale~=layout.input_scale
    or (building.applied_equipment_scale or 1)~=layout.equipment_scale
    or building.applied_fuel_scale~=layout.fuel_scale or building.applied_item_input_counts~=layout.item_input_counts
    or building.output_target_slots~=layout.output_slots then return false end
  if check_equipment(building,check.base,layout.equipment_scale) then return false end
  local _,status,reason=check_inputs(building,prepared.work,check.base.buildings_map)
  return status==check.status and reason==check.reason
end

local function has_pending_delivery_work(building)
  if building.output_resize_slot or building.move_pending then return true end
  return building.port_fluids and #building.port_fluids>0 or false
end

-- Invoked for this factory by a native completion, a local change, or an idle retry.
-- Only Clock.on_crafted can mark a unit finished.
function Crafter.service(building,allow_start)
  Crafter.inflate_buffers(building)
  local state=building.production
  if building.move_pending and not Buildings.align_children(building) then return stop(building,"output-unavailable") end
  if building.port_fluids then Crafter.restore_port_fluids(building) end
  if building.output_resize_slot then Output.resize(building) end
  if not building.item_statistics.valid or not building.fluid_statistics.valid then Buildings.refresh_statistics(building) end
  -- The first lookup happens after the children and their retained contents are restored.
  -- Only adjacency is shared. Fluid amounts and filters are read at each point of use.
  local neighbour_cache=FluidLayout.directional(building.fluid_port_layout) and {} or nil
  local clear,status,reason=Crafter.flush_outputs(building,neighbour_cache)
  if state.fault then return stop(building,state.fault) end
  if building.paused then return stop(building,"paused") end
  local factory=storage.factories[building.factory_index]
  if not factory then return stop(building,"unconfigured") end
  if factory.force_index~=building.entity.force.index or not Factories.allowed_on_surface(factory,building.entity.surface) then
    -- A force merge, relocation or surface property change can make this valid again.
    return stop(building,"invalid-plan") or not building.paused
  end
  if not building.inventory or not building.inventory.valid or not building.children.eei or not building.children.eei.valid then
    return stop(building,"output-unavailable")
  end
  if not clear then return stop(building,status,reason) end
  local base=Crafter.prepared(factory)
  local cycle=state.cycle
  local invalidation=factory.validation_error
  local finishing_old_cycle=false
  if invalidation or base.invalid then
    if not can_finish_invalid_cycle(factory,cycle) then
      return stop(building,"invalid-plan",invalidation)
    end
    -- Only this existing cycle can finish on its saved rates. Its successor needs a valid plan.
    finishing_old_cycle=true
  end
  local keep_finished=finishing_old_cycle
  local checked_scale
  if cycle then
    local scale=cycle_equipment_scale(cycle)
    -- Changed settings and legacy contracts keep their paid clock while waiting for the original requirements.
    keep_finished=keep_finished or not cycle.equipment_scale or scale~=Mode.multiplier(building.operating_parameters)
    status,reason=check_equipment(building,base,scale)
    if status then return stop(building,status,reason,not keep_finished and not module_terms_changed(building,base,cycle)) end
    if not building.capacity_pending and not building.retained_input_tail and not building.retained_input_filters then
      checked_scale=cycle.equipment_scale
    end
  end
  local sources,empty
  if cycle and not cycle.ready and (cycle.finished or not cycle.pay_at_finish) then
    -- Older partially funded units retain their duration, input credit and timing.
    sources,status,reason,empty=check_inputs(building,cycle,base.buildings_map,neighbour_cache)
    if not sources then
      keep_finished=keep_finished or module_terms_changed(building,base,cycle)
      if reason.type=="fluid" and cycle.pay_at_finish and (not state.stop_after_cycle or keep_finished) then
        Crafter.prefill_fluids(building,cycle,true,nil,nil,neighbour_cache)
        if cycle.reserve_fluids and cycle.reserve_fluids[reason.name] then
          -- Keep the completed clock while a small supply network refills.
          return stop(building,status,reason)
        end
      end
      return stop(building,status,reason,not keep_finished)
    end
    if not fund_cycle(building,cycle,sources) then return stop(building,state.fault) end
  end
  local next_batch=cycle and cycle.finished
  if next_batch then
    complete_cycle(building)
    clear,status,reason=Crafter.flush_outputs(building,neighbour_cache)
    if state.stop_after_cycle then
      state.stop_after_cycle=nil
      building.paused=true
    end
    cycle=nil
  end
  if not cycle then
    local blocked,detail
    if not factory.validation_error and not base.invalid then
      -- Install the next batch's filters and delivery requests even when the previous batch left a backlog
      -- or the player requested a stop after settlement. The actual items remain in the two inventories.
      cycle,blocked,detail=prepare_cycle(building,factory)
    else
      blocked,detail="invalid-plan",factory.validation_error
    end
    if not clear then return stop(building,status,reason) end
    if building.paused then return stop(building,"paused") end
    if not cycle then return stop(building,blocked,detail) end
    if checked_scale~=cycle.equipment_scale then
      local index
      status,reason,index=check_equipment(building,base,cycle.equipment_scale)
      if status then
        -- A later missing device can be superseded by an earlier row before the next retry.
        if index==1 then return stop_for_retry(building,factory,base,status,reason) end
        return stop(building,status,reason)
      end
    end
    if state.waiting_for_batch then
      sources,status,reason,empty=check_inputs(building,cycle,base.buildings_map,neighbour_cache)
      if not sources then
        if reason.type=="fluid" then Crafter.prefill_fluids(building,cycle,true,nil,nil,neighbour_cache) end
        if reason.type=="item" and not cycle.fluid_inputs and building.cycle_preparation then
          return stop_for_retry(building,factory,base,status,reason,building.cycle_preparation)
        end
        return stop(building,status,reason)
      end
    end
    -- Delay only a fresh start. Native completion rolls directly into the next batch.
    if not next_batch and not state.waiting_for_batch and not allow_start
      and cycle.duration==config.cycle_seconds then
      set_status(building,"waiting-start")
      return false,true
    end
    state.waiting_for_batch=nil
    state.cycle=cycle
  end
  if not cycle.pay_at_finish and not Clock.reserve_legacy_energy(building,cycle) then
    Crafter.configure_power(building,true)
    set_status(building,"no-power")
    return true
  end
  if not Clock.start(building,cycle) then return stop(building,"output-unavailable") end
  Crafter.configure_power(building,true)
  set_status(building,"working")
  local delay
  if cycle.pay_at_finish and not cycle.ready then
    delay=Crafter.prefill_fluids(building,cycle,false,sources,empty,neighbour_cache)
  end
  if next_batch then
    -- The second delivery cleared the payable balances. Starting and prefilling only changes inputs.
    return has_pending_delivery_work(building), nil, delay
  end
  return Crafter.has_pending_output(building), nil, delay
end

function Crafter.has_pending_output(building)
  if has_pending_delivery_work(building) then return true end
  for _,value in pairs(building.item_output_buffer or {}) do if whole_items(value.count)>0 then return true end end
  for _,value in pairs(building.fluid_output_buffer or {}) do if fluid_payout(value.count)>0 then return true end end
  return false
end

function Crafter.restore_port_fluids(building)
  local port=building.children.crafter_b
  if not port or not port.valid then return end
  local pending={}
  local inlets=Ports.capacities(building) or 0
  for _,entry in ipairs(building.port_fluids or {}) do
    local fluid=entry.fluid
    if entry.input or entry.index<=inlets then
      Crafter.reclaim_port_fluid(building,fluid)
    else
      if entry.index<=port.fluids_count and prototypes.fluid[fluid.name] then
        local prototype=prototypes.fluid[fluid.name]
        if fluid.temperature>=prototype.default_temperature and fluid.temperature<=prototype.max_temperature then
          fluid.amount=fluid.amount-port.add_fluid(entry.index,fluid)
        end
      end
      if fluid.amount>0 then pending[#pending+1]=entry end
    end
  end
  building.port_fluids=#pending>0 and pending or nil
end

return Crafter
