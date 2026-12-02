package.loaded["__super-factory__/shared.lua"] = nil
require("shared")
local FluidLayout = require("fluid-port-layout")

local entity_names = {mod_prefix .. "free-clock", mod_prefix .. "long-clock", mod_prefix .. "long-free-clock"}
for tier=1,3 do
  local size=FluidLayout.size(tier)
  local current=FluidLayout.item_ports(size,FluidLayout.east_output)
  local legacy=FluidLayout.item_ports(size,FluidLayout.north_south)
  table.insert(entity_names,mod_prefix..current.output.name)
  table.insert(entity_names,mod_prefix..current.input.name)
  table.insert(entity_names,mod_prefix..legacy.input.name)
  for _,kind in ipairs(FluidLayout.extra_interface_kinds) do
    table.insert(entity_names,mod_prefix..FluidLayout.interface_name(kind,tier))
  end
  table.insert(entity_names,mod_prefix..FluidLayout.interface_name(FluidLayout.north_south,tier,true))
end

for i = 1, 6 do
  table.insert(entity_names, mod_prefix .. "container-" .. i)
  table.insert(entity_names, mod_prefix .. "crafter-a-" .. i)
  table.insert(entity_names, mod_prefix .. "crafter-b-" .. i)
  table.insert(entity_names, mod_prefix .. "eei-" .. i)
  table.insert(entity_names, mod_prefix .. "output-" .. i)
end

for _, planet in pairs(data.raw["planet"]) do
  if planet.lightning_properties and planet.lightning_properties.exemption_rules then
    for _, entity_name in ipairs(entity_names) do
      table.insert(planet.lightning_properties.exemption_rules, {type = "id", string = entity_name})
    end
  end
end
