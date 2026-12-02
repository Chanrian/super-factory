-- The private inventory is the sole owner of the modules. The panel and production
-- read snapshots; only a manual transfer or save restoration inspects these slots.
local Modules = {}
-- EffectValue has four decimal places. Sum its fixed-point units before converting
-- back to fractional bonuses so repeated modules cannot introduce rounding drift.
local effect_units = 10000

function Modules.capacity(building)
  return mod.container_name_to_tier[get_entity_name(building.entity)] + 1
end

local function bonuses(prototype, quality)
  if prototype.type ~= "module" then return end
  -- A perishable item can change identity without a manual slot operation.
  if prototype.get_spoil_ticks(quality) > 0 then return nil, "spoiling" end
  local effect = prototype.get_module_effects(quality)
  if not effect then return end
  local speed = effect.speed or 0
  local consumption = effect.consumption or 0
  local productivity = math.max(0, effect.productivity or 0)
  if speed <= 0 and consumption >= 0 and productivity == 0 then return end
  if productivity > 0 then speed = math.max(0, speed) end
  return math.floor(speed * effect_units + 0.5), math.floor(consumption * effect_units + 0.5),
    math.floor(productivity * effect_units + 0.5)
end

function Modules.refresh(building)
  local inventory = building.module_inventory
  local slots, effects
  if inventory and inventory.valid then
    local speed, consumption, productivity = 0, 0, 0
    for i = 1, #inventory do
      local stack = inventory[i]
      if stack.valid_for_read then
        local quality = stack.quality.name
        slots = slots or {}
        slots[i] = {name=stack.name, quality=quality}
        local speed_bonus, energy_bonus, productivity_bonus = bonuses(stack.prototype, quality)
        if speed_bonus then
          speed = speed + speed_bonus
          consumption = consumption + energy_bonus
          productivity = productivity + productivity_bonus
        end
      end
    end
    if speed ~= 0 or consumption ~= 0 or productivity ~= 0 then
      speed = math.max(-8000, speed) / effect_units
      consumption = math.max(-8000, consumption) / effect_units
      productivity = productivity / effect_units
      effects = {speed=speed, consumption=consumption, productivity=productivity}
    end
    if not slots then inventory.destroy() end
  end
  if not slots then building.module_inventory = nil end
  if slots or building.module_slots then
    building.module_revision = (building.module_revision or 0) + 1
  end
  building.module_slots = slots
  building.module_effects = effects
  building.cycle_preparation = nil
end

function Modules.blocked_reason(building, factory)
  if not factory then return "unbound" end
  if factory.validation_error or factory.force_index ~= building.entity.force.index
    or not Factories.allowed_on_surface(factory, building.entity.surface) then return "invalid" end
  local base = Crafter.prepared(factory)
  if base.invalid then return "invalid" end
  if not base.direct_modules_allowed then return base.direct_modules_reason or "missing-lines" end
end

-- A stale click on a filled slot must never become a request to remove the other
-- player's new module (or a request to install one after they removed theirs).
function Modules.change(building, player, index, expected_revision, expected_plan, choice)
  if building.is_ghost or not building.entity.valid or building.entity.force ~= player.force
    or building.module_revision ~= expected_revision or building.factory_index ~= expected_plan
    or index < 1 or index > Modules.capacity(building) then return false, "stale" end
  if player.controller_type == defines.controllers.remote or not player.can_reach_entity(building.entity) then
    return false, "out-of-reach"
  end
  local backpack = player.get_main_inventory()
  if not backpack then return false, "no-inventory" end
  local inventory = building.module_inventory
  local slot = inventory and inventory[index]
  if slot and slot.valid_for_read then
    -- Passing the real stack to insert preserves its quality and other stack data.
    local inserted = backpack.insert(slot)
    if inserted == 0 then return false, "inventory-full" end
    if inserted == slot.count then slot.clear()
    else slot.count = slot.count - inserted end
  else
    local blocked = Modules.blocked_reason(building, storage.factories[building.factory_index])
    if blocked then return false, blocked end
    if not choice then return false, "choose" end
    local source = backpack.find_item_stack(choice)
    if not source then return false, "missing-item" end
    local speed, detail = bonuses(source.prototype, source.quality.name)
    if speed == nil then return false, detail or "unsupported" end
    if not inventory then
      inventory = game.create_inventory(Modules.capacity(building))
      building.module_inventory = inventory
    end
    if not inventory[index].transfer_stack(source, 1) then
      if inventory.is_empty() then inventory.destroy(); building.module_inventory = nil end
      return false, "missing-item"
    end
  end
  Modules.refresh(building)
  return true
end

return Modules
