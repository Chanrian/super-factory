local Beacon = {}
local Numbers = require("scripts.gui-numbers")

local function rejected_value(value, supported)
  local display = Numbers.detail(value)
  if display == tostring(supported) then
    return (value < supported and "<" or ">") .. display
  end
  return display
end

local function footprint(entity_prototype)
  local collision_box = entity_prototype.collision_box

  return math.ceil(collision_box.right_bottom.x - collision_box.left_top.x),
    math.ceil(collision_box.right_bottom.y - collision_box.left_top.y)
end

function Beacon.required_for_line(line, machine, prototype)
  local beacon = line.beacon
  if prototype.type ~= "beacon" then return nil, {"super-factory.export-machine", beacon.name} end
  local beacon_range = prototype.get_supply_area_distance(beacon.quality)
  local beacon_width, beacon_height = footprint(prototype)
  local machine_width, machine_height = footprint(machine)
  local supported, share = Beacon.beacon_can_reach_x_of(
    beacon.count, beacon_width, beacon_height, beacon_range, machine_width, machine_height)
  if not supported then return nil, share end

  local minimum = math.ceil(math.ceil(line.count) / share)
  local count = beacon.total_count
  if count == nil then return minimum end
  if type(count) ~= "number" or count < minimum or count % 1 ~= 0 then
    return nil, {"super-factory.fp21-beacon-ratio"}
  end
  return count
end

-- this function should return how many buildings of a certain dimension are able to touch the beacon's range,
-- it should not care about input/output/inserters/belts, all it should care about is how many it can squeeze in.
Beacon.beacon_can_reach_x_of = function(beacon_c, beacon_w, beacon_h, beacon_r, machine_w, machine_h)
  local beacon_footprint = string.format("%sx%s", beacon_w, beacon_h)
  local machine_footprint = string.format("%sx%s", machine_w, machine_h)

  if beacon_c ~= 1 then
    return false, {"super-factory-ui.beacon-count", rejected_value(beacon_c, 1)}
  end

  if beacon_footprint ~= "3x3" then
    return false, {"super-factory-ui.beacon-size", beacon_footprint}
  end

  if beacon_r ~= 3 then
    return false, {"super-factory-ui.beacon-range", rejected_value(beacon_r, 3)}
  end

  local map = {
    ["1x1"] = 72,
    ["2x2"] = 24,
    ["3x3"] = 12,
    ["4x4"] =  8,
    ["5x5"] =  8,
    ["6x6"] =  6,
    ["7x7"] =  6,

    ["2x3"] = 20,
    ["3x2"] = 20,
  }
  local in_map = map[machine_footprint]
  if in_map then
    return true, in_map
  end

  if machine_w ~= machine_h then
    return false, {"super-factory-ui.machine-shape", machine_footprint}
  end

  return true, 4 -- anything 8x8 or larger will always be 4
end

local tests = {
  {1, 3, 3, 3, 1, 1, 72}, -- 72 1x1 entities fit around 1 normal beacon
  {1, 3, 3, 3, 2, 2, 24}, -- 24 2x2 entities fit around 1 normal beacon
  {1, 3, 3, 3, 3, 3, 12}, -- 12 3x3 entities fit around 1 normal beacon
  {1, 3, 3, 3, 4, 4,  8}, --  8 4x4 entities fit around 1 normal beacon
  {1, 3, 3, 3, 5, 5,  8}, --  8 5x5 entities fit around 1 normal beacon
  {1, 3, 3, 3, 6, 6,  6}, --  6 6x6 entities fit around 1 normal beacon
  {1, 3, 3, 3, 7, 7,  6}, --  6 7x7 entities fit around 1 normal beacon
  {1, 3, 3, 3, 8, 8,  4}, --  4 8x8 entities fit around 1 normal beacon
  {1, 3, 3, 3, 9, 9,  4}, --  4 9x9 entities fit around 1 normal beacon

  {1, 3, 3, 3, 2, 3, 20}, -- 20 2x3 entities fit around 1 normal beacon (SE casting machine)
  {1, 3, 3, 3, 3, 2, 20}, -- 20 3x2 entities fit around 1 normal beacon (SE casting machine)
}

for _, test in ipairs(tests) do
  local success, x = Beacon.beacon_can_reach_x_of(test[1], test[2], test[3], test[4], test[5], test[6])
  local debug = serpent.line({test, success, x})
  assert(success, debug)
  assert(x == test[7], debug)
end

return Beacon
