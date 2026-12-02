-- Per-instance configuration. FP's solved plan and any in-flight work are immutable.
local config = require("config")
local Output = require("scripts.output-inventory")
local Ports = require("scripts.fluid-ports")
local Mode = {}
local slot_limit = 65535
local max_item_count = 2^32 - 1
local max_multiplier = 2^53 - 1 -- Largest integer a Lua double can increment exactly.

local function error_message(key) return {"super-factory-mode." .. key} end
local function finite(value) return type(value)=="number" and value>=0 and value<math.huge end
local function valid_multiplier(value)
  return finite(value) and value>=1 and value<=max_multiplier and value%1==0
end

function Mode.defaults()
  return {output_multiplier=1}
end

function Mode.multiplier(parameters)
  return type(parameters)=="table" and valid_multiplier(parameters.output_multiplier) and parameters.output_multiplier or 1
end

function Mode.validate(value)
  if value==nil then return Mode.defaults() end
  if type(value)=="table" then
    if valid_multiplier(value.output_multiplier) then return {output_multiplier=value.output_multiplier} end
    if value.output_multiplier==nil and (value.mode=="equivalent" or value.mode=="enhanced") then
      -- Former building and blueprint settings select 1x. An active cycle still owns its saved rates.
      return Mode.defaults()
    end
  end
  return nil,error_message("invalid-parameters")
end

-- Old layouts may still have distinct material and fuel factors when settings are pasted.
function Mode.scale_input(amount, fuel, material_scale, fuel_scale)
  if not fuel or not fuel_scale or material_scale==fuel_scale then return amount*material_scale end
  return (amount-fuel)*material_scale+fuel*fuel_scale
end

-- Snap only quantities within floating-point roundoff of a whole item.
function Mode.legacy_item_batch_amount(amount)
  local whole=math.floor(amount+0.5)
  if math.abs(amount-whole)<=amount*2^-52 then return whole end
  return amount
end

function Mode.item_input_key(item)
  return (item.quality or "normal") .. " " .. item.name
end

local effect_precision=10000 -- Factorio EffectValue has four decimal places.
local function with_bonus(amount,bonus)
  if not bonus or bonus==0 then return amount end
  local units=math.floor(bonus*effect_precision+0.5)
  return amount*(effect_precision+units)/effect_precision
end

function Mode.item_input_count(rate,multiplier,duration,effects)
  -- Preserve FP's full batch precision. Only module effects use fixed-point units.
  return math.ceil(with_bonus((rate*multiplier)*duration,effects and effects.speed))
end

function Mode.output_rate(row,multiplier,effects)
  local rate=row.rate*multiplier
  local target=row.target_rate*multiplier
  if not effects then return rate,target end
  rate=with_bonus(rate,effects.speed)
  target=with_bonus(target,effects.speed)
  if target==0 or effects.productivity==0 then return rate,target end
  local boosted_target=with_bonus(target,effects.productivity)
  return boosted_target+(rate-target),boosted_target
end

local function prepare_work(factory,base,parameters,effects)
  if base.invalid then return nil,error_message("invalid-plan") end
  local scale=parameters.output_multiplier
  local shared=scale==1 and not effects
  if shared and base.default_work then return base.default_work end
  local speed=effects and effects.speed
  local material_scale=with_bonus(scale,speed)
  local work={inputs={},outputs={},fluid_inputs=false,item_input_counts={},duration=config.cycle_seconds,parameters=parameters,
    equipment_scale=scale,material_scale=material_scale,module_effects=effects,
    power=with_bonus(factory.definition.power_watts*scale,effects and effects.consumption),
    pollution=with_bonus(factory.definition.pollution_per_second*scale,speed)}
  if not finite(work.power*work.duration) or not finite(work.pollution*work.duration) then
    return nil,error_message("numeric-limit")
  end
  for _,equipment in ipairs(base.equipment) do
    local count=equipment.count*scale
    if not finite(count) or count>max_item_count or count%1~=0 then return nil,error_message("numeric-limit") end
  end
  for _,kind in ipairs({"inputs","outputs"}) do
    for _,row in ipairs(base[kind]) do
      -- The solved net rates already account for burner fuel, residues and internal mining use.
      local rate,target_rate
      if kind=="outputs" then rate,target_rate=Mode.output_rate(row,scale,effects)
      else rate=with_bonus(row.rate*scale,speed) end
      if not finite(rate) then return nil,error_message("numeric-limit") end
      local amount=rate*work.duration
      local limit=row.type=="fluid" and (2^39-1) or (max_item_count-1)
      if kind=="inputs" and row.type=="item" then
        -- get_item_count returns one uint32 total including any installed modules of this quality.
        local installed=base.buildings_map[row.key]
        if installed then limit=math.min(limit,max_item_count-installed.count*scale) end
        amount=Mode.item_input_count(row.rate,scale,work.duration,effects)
        work.item_input_counts[row.key]=amount
      end
      if amount>limit then return nil,error_message("numeric-limit") end
      if rate>0 then
        if rate<=1e-12 then return nil,{"super-factory-plan.rate-too-small",row.name} end
        local scaled=row
        if rate~=row.rate or target_rate~=row.target_rate then
          scaled=table.deepcopy(row)
          scaled.rate,scaled.target_rate=rate,target_rate
          if row.fuel_rate then scaled.fuel_rate=with_bonus(row.fuel_rate*scale,speed) end
        end
        work[kind][#work[kind]+1]=scaled
        if kind=="inputs" and row.type=="fluid" then
          work.fluid_inputs=work.fluid_inputs or {}
          work.fluid_inputs[#work.fluid_inputs+1]=scaled
        end
      end
    end
  end
  work.input_slots=Buildings.required_input_slots(factory.export,material_scale,nil,nil,scale,work.item_input_counts)
  if effects and (effects.speed~=0 or effects.productivity~=0) then
    work.output_slots=Output.required_work_slots(work.outputs,work.duration)
  end
  if shared then
    base.default_work=work
    base.default_layouts=nil
  end
  return work
end

function Mode.prepare(factory,parameters,effects)
  local p,reason=Mode.validate(parameters)
  if not p then return nil,reason end
  local base=Crafter.prepared(factory)
  return prepare_work(factory,base,p,base.direct_modules_allowed and effects or nil)
end

-- A legacy batch owns its saved net rates, including old throughput, coefficients and Py residues.
local function legacy_layout_export(factory,work)
  local function rows(list)
    local result={}
    for _,row in ipairs(list) do
      result[#result+1]={type=row.type,name=row.name,quality=row.quality,
        temperature=row.temperature,rate=row.rate,count=row.rate*60}
    end
    return result
  end
  return {entities=factory.export.entities,modules=factory.export.modules,
    ingredients=rows(work.inputs),products=rows(work.outputs),byproducts={}}
end

local function inventory_layout(factory,work,fixed)
  local base=Crafter.prepared(factory)
  local equipment_scale=work.equipment_scale or Mode.multiplier(work.parameters)
  local input_scale=work.material_scale or equipment_scale
  local adjusted
  if not (work.parameters and work.parameters.output_multiplier) then
    adjusted=legacy_layout_export(factory,work)
    input_scale=work.duration/60
  end
  local export=adjusted or factory.export
  local item_input_counts=work.item_input_counts or false
  local needed=work.input_slots or Buildings.required_input_slots(export,input_scale,nil,nil,equipment_scale,item_input_counts)
  local output=work.output_slots or (not adjusted and input_scale==1 and base.output_slots) or Output.required_slots(export,input_scale)
  return {input_scale=input_scale,equipment_scale=equipment_scale,item_input_counts=item_input_counts,input_slots=fixed or needed,
    required_slots=needed,output_slots=output,adjusted_export=adjusted,
    input_limit=fixed or slot_limit,output_limit=slot_limit}
end

local function inventory_error(layout,input_limit,output_limit)
  input_limit=input_limit or layout.input_limit
  output_limit=output_limit or layout.output_limit
  if layout.required_slots>input_limit then
    local key=input_limit==slot_limit and "input-slot-limit" or "input-capacity"
    return {"super-factory-mode."..key,layout.required_slots,input_limit}
  end
  if layout.output_slots>output_limit then
    return {"super-factory-mode.output-capacity",layout.output_slots,output_limit}
  end
end

function Mode.inventory_layout(building,factory,work)
  local layout=inventory_layout(factory,work,Buildings.fixed_input_capacity(building))
  local reason=inventory_error(layout)
  if reason then return nil,reason end
  return layout
end

function Mode.recommend(factory,parameters)
  if factory.validation_error then return nil,factory.validation_error end
  local work,reason=Mode.prepare(factory,parameters)
  if not work then return nil,reason end
  local inputs,outputs=Ports.requirements(work)
  local layout=inventory_layout(factory,work)
  layout.required_inlets,layout.required_outlets=inputs,outputs
  reason=Ports.split_reason(inputs,outputs) or inventory_error(layout)
  if reason then return nil,reason,layout end
  for tier=1,#config.factories-1 do
    local ports=Ports.new_layout(tier)
    if inputs<=ports.inlets and outputs<=ports.outlets and layout.required_slots<=Buildings.fixed_input_slots[tier] then
      return tier,nil,layout
    end
  end
  return #config.factories,nil,layout
end

local function available_slots(inventory,limit)
  if inventory and inventory.valid then
    local bar=inventory.get_bar()
    -- An open bar expands along with the inventory; a deliberately closed section stays closed.
    if bar<=#inventory then return math.min(limit,bar-1) end
  end
  return limit
end

function Mode.input_bar(building)
  if building.is_ghost then
    local entity=building.entity
    local slots=entity.get_inventory_size_override(defines.inventory.chest)
      or entity.ghost_prototype.get_inventory_size(defines.inventory.chest,entity.quality)
    return entity.get_inventory_bar(defines.inventory.chest),slots
  end
  local inventory=building.inventory
  if inventory and inventory.valid then return inventory.get_bar(),#inventory end
end

function Mode.prepare_for_building(building,factory,parameters,restore_binding)
  local work,reason=Mode.prepare(factory,parameters,building.module_effects)
  if not work then return nil,reason end
  local inputs,outputs
  if not restore_binding then
    inputs,outputs=Ports.requirements(work)
    reason=Ports.check_capacity(building,inputs,outputs)
    if reason then return nil,reason,inputs,outputs end
  end
  local layout=inventory_layout(factory,work,Buildings.fixed_input_capacity(building))
  local bar,size=Mode.input_bar(building)
  if bar and bar<=size then layout.input_limit=math.min(layout.input_limit,bar-1) end
  layout.output_limit=available_slots(building.output_inventory,layout.output_limit)
  reason=inventory_error(layout)
  if reason then return nil,reason,inputs,outputs end
  return work,layout,inputs,outputs
end

local function building_preparation(building,factory)
  local base=Crafter.prepared(factory)
  local parameters=building.operating_parameters
  local capacity=Buildings.fixed_input_capacity(building) or 0
  local prepared=building.cycle_preparation
  -- Manual edits and asset restoration invalidate this cache at their point of change.
  if prepared and prepared.base==base and prepared.parameters==parameters and prepared.capacity==capacity then return prepared end

  local work,reason=Mode.prepare(factory,parameters,building.module_effects)
  local layout
  if work then
    -- Empty 1x buildings on the same plan share rows and one layout per tier.
    local shared=work==base.default_work
    layout=shared and base.default_layouts and base.default_layouts[capacity]
    if not layout then
      layout,reason=Mode.inventory_layout(building,factory,work)
      if layout and shared then
        base.default_layouts=base.default_layouts or {}
        base.default_layouts[capacity]=layout
      end
    end
  end
  prepared={base=base,parameters=parameters,capacity=capacity,work=work,layout=layout,reason=reason,
    check_bars=work and work.output_slots~=nil or nil}
  building.cycle_preparation=prepared
  return prepared
end

function Mode.projected_work(building,factory)
  local prepared=building_preparation(building,factory)
  return prepared.work,prepared.reason
end

function Mode.prepare_cycle(building,factory)
  local prepared=building_preparation(building,factory)
  if not prepared.layout then return nil,prepared.reason end
  local work=prepared.work
  local layout=prepared.layout
  if prepared.check_bars then
    -- Admit the new layout once. A blocked factory retries here when its bars may have opened.
    local reason=inventory_error(layout,available_slots(building.inventory,layout.input_limit),
      available_slots(building.output_inventory,layout.output_limit))
    if reason then return nil,reason end
    prepared.check_bars=nil
  end
  -- The timer, transfer progress and any output write-off belong only to this active batch.
  return {inputs=work.inputs,outputs=work.outputs,fluid_inputs=work.fluid_inputs,item_input_counts=work.item_input_counts,duration=work.duration,
    parameters=work.parameters,equipment_scale=work.equipment_scale,material_scale=work.material_scale,
    input_slots=work.input_slots,output_slots=work.output_slots,module_effects=work.module_effects,
    power=work.power,pollution=work.pollution},layout
end

function Mode.caption(parameters)
  local p,reason=Mode.validate(parameters)
  if not p then return reason end
  return {"super-factory-mode.multiplier-caption",p.output_multiplier}
end

return Mode
