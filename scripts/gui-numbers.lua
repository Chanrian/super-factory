local Numbers = {}

local function finite(value)
  return value == value and math.abs(value) < math.huge
end

function Numbers.decimal(value)
  if not finite(value) then return "—" end
  if value == 0 then return "0" end
  if math.abs(value) < 0.1 then
    return value > 0 and "<0.1" or ">-0.1"
  end
  return (string.format("%.1f", value):gsub("%.0$", ""))
end

function Numbers.compact(value)
  if not finite(value) then return "—" end
  local magnitude = math.abs(value)
  if magnitude >= 1e9 then return Numbers.decimal(value / 1e9) .. "G" end
  if magnitude >= 1e6 then return Numbers.decimal(value / 1e6) .. "M" end
  if magnitude >= 1e3 then return string.format("%.1fk", value / 1e3) end
  return Numbers.decimal(value)
end

function Numbers.detail(value)
  local text = Numbers.decimal(value)
  local sign, integer, fraction = text:match("^(-?)(%d+)(.*)$")
  if not integer then return text end
  local grouped = integer:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
  return sign .. grouped .. fraction
end

local function power_scale(watts)
  if watts >= 1e9 then return 1e9, "GW" end
  if watts >= 1e6 then return 1e6, "MW" end
  if watts >= 1e3 then return 1e3, "kW" end
  return 1, "W"
end

function Numbers.power(watts)
  if not finite(watts) then return "—" end
  local scale, unit = power_scale(math.abs(watts))
  return Numbers.decimal(watts / scale) .. " " .. unit
end

local function power_reading(value)
  if value ~= 0 and math.abs(value) < 0.1 then
    return value > 0 and "<0.1" or ">-0.1"
  end
  return string.format("%.1f", value)
end

function Numbers.power_pair(current, demand)
  if not finite(current) or not finite(demand) then return "—" end
  local scale, unit = power_scale(math.max(math.abs(current), math.abs(demand)))
  return power_reading(current / scale) .. " / " .. power_reading(demand / scale) .. " " .. unit
end

return Numbers
