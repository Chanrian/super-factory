local Statistics = {}

function Statistics.key(product)
  if product.type == "fluid" then return "fluid/" .. product.name end
  return "item/" .. product.name .. "/" .. (product.quality or "normal")
end

function Statistics.reset(building)
  building.production_statistics = {
    factory_index = building.factory_index,
    batches = 0,
    completed_seconds = 0,
    products = {},
  }
end

local function ensure(building)
  local statistics = building.production_statistics
  if not statistics or statistics.factory_index ~= building.factory_index then
    Statistics.reset(building)
    statistics = building.production_statistics
  end
  return statistics
end

function Statistics.record_product(building, product, amount)
  if amount <= 0 then return end
  local statistics = ensure(building)
  local key = Statistics.key(product)
  statistics.products[key] = (statistics.products[key] or 0) + amount
end

function Statistics.finish_batch(building, seconds)
  local statistics = ensure(building)
  -- Each batch counted by an older save represented one second.
  statistics.completed_seconds = (statistics.completed_seconds or statistics.batches) + seconds
  statistics.batches = statistics.batches + 1
end

function Statistics.total(building, product)
  local statistics = building.production_statistics
  if not statistics or statistics.factory_index ~= building.factory_index then return 0 end
  return statistics.products[Statistics.key(product)] or 0
end

function Statistics.batches(building)
  local statistics = building.production_statistics
  if not statistics or statistics.factory_index ~= building.factory_index then return 0 end
  -- The existing panel uses this accessor for seconds of completed planned work.
  return statistics.completed_seconds or statistics.batches
end

return Statistics
