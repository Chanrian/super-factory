local Factories = {}
local Binding = require("scripts.binding")
local Plan = require("scripts.plan")
local Numbers = require("scripts.gui-numbers")

function Factories.primary_product(factory)
  local definition=factory and factory.definition
  return definition and (definition.products[1] or definition.byproducts[1])
end

function Factories.held_by(player_index)
  local pd=storage.playerdata[player_index]
  local factory=pd and storage.factories[pd.hold_factory_index]
  if not factory then return nil end
  local player=game.get_player(player_index)
  if player and factory.force_index==player.force.index then return factory end
end

local function changed()
  storage.management_revision=(storage.management_revision or 0)+1
end

function Factories.rename(index, force_index, name)
  local factory=storage.factories[index]
  if not factory or factory.force_index~=force_index then return false end
  name=type(name)=="string" and name:match("^%s*(.-)%s*$") or ""
  if name=="" or #name>200 or name:find("[%c]") then return false end
  -- Display metadata only; immutable production content and bindings stay intact.
  factory.export.name=name;factory.definition.name=name
  Factories.refresh_list()
  return true
end

function Factories.copy(index, force_index)
  local factory=storage.factories[index]
  if not factory or factory.force_index~=force_index then return nil end
  local export=table.deepcopy(factory.export)
  export.definition=table.deepcopy(factory.definition)
  export.validation_error=table.deepcopy(factory.validation_error)
  return Factories.add(export,force_index)
end

Factories.add = function(export, force_index, previous_index)
  assert(export.definition and export.definition.force_index == force_index)
  local previous=previous_index and storage.factories[previous_index]
  if previous_index and (not previous or previous.force_index~=force_index) then return nil end
  local index=mod.next_index_for("factory")
  local family_index=previous and (previous.family_index or previous.index) or index
  local version_key="plan-revision:"..family_index
  local revision=1
  if previous then
    revision=(storage.index[version_key] or 0)+1
    for _,factory in pairs(storage.factories) do
      if (factory.family_index or factory.index)==family_index then revision=math.max(revision,factory.revision+1) end
    end
  end
  storage.index[version_key]=revision
  export.definition.revision=revision
  local struct = new_struct(storage.factories, {
    index = index,
    export = export,
    definition = export.definition,
    force_index = force_index,
    revision = revision,
    family_index = family_index,
    previous_index = previous_index,
    validation_error = export.validation_error,
    count = 0,
  })
  export.definition = nil
  export.validation_error = nil
  Plan.track(struct)
  Crafter.prepare_factory(struct)
  Binding.invalidate(force_index)
  log(string.format("creating factory #%d (%s)", struct.index, struct.export.name))

  Factories.refresh_list()
  return struct
end

Factories.delete_by_index = function(index, force_index, revision)
  assert(index)

  local factory = storage.factories[index]
  if not factory or factory.force_index~=force_index or (revision and factory.revision~=revision)
    or factory.count>0 or (factory.packed_count or 0)>0 then return false end
  for _, building in pairs(storage.buildings) do
    if building.factory_index==index then return false end
  end
  for _, record in pairs(storage.packed or {}) do
    if record.factory_index==index then return false end
  end
  log(string.format("removing factory #%d (%s)", factory.index, factory.export.name))

  Plan.track(factory, true)
  storage.factories[index] = nil
  Binding.invalidate(force_index)
  for _, playerdata in pairs(storage.playerdata) do
    local pick=playerdata.factory_placement
    if pick and pick.factory_index==index then playerdata.factory_placement=nil end
    if playerdata.hold_factory_index == index then playerdata.hold_factory_index = nil end
  end
  Factories.refresh_list()
  return true
end

local function get_scroll_pane(player)
  local frame = player.gui.relative[mod.relative_frame_left_name]
  return frame and frame["inner"] and frame["inner"]["scroll-pane"]
end

local function is_hut_open(player)
  return player.opened_gui_type == defines.gui_type.entity and player.opened
    and mod.container_names_map[get_entity_name(player.opened)]
end

local function set_list_ready(scroll_pane, ready)
  local tags = scroll_pane.tags
  tags[mod_prefix .. "list-ready"] = ready
  scroll_pane.tags = tags
end

Factories.refresh_player_list = function(player)
    local scroll_pane = get_scroll_pane(player)
    if not scroll_pane then return end
    scroll_pane.clear()

    for _, factory in pairs(storage.factories) do
      if factory.force_index == player.force.index then
      local flow = scroll_pane.add{
        type = "flow",
        name = mod_prefix .. "factory-" .. factory.index,
        style = "horizontal_flow",
        index = 1,
      }
      flow.style.minimal_width = 340
      flow.style.maximal_height = 24
      flow.style.vertical_align = "center"
      flow.style.horizontal_spacing = 0
      flow.style.horizontally_stretchable = true

      local tooltip = {""}

      table.insert(tooltip, {"super-factory-ui.exporter", factory.export.exported_by or ""})

      local entities_string = ""
      for _, entity in ipairs(factory.export.entities) do
        entities_string = entities_string .. string.format("\n[%s=%s] × %s", entity.type, entity.name, Numbers.detail(entity.count))
      end
      table.insert(tooltip, {"", {"super-factory-ui.tooltip-buildings"}, entities_string})

      local modules_string = ""
      for _, module in ipairs(factory.export.modules) do
        modules_string = modules_string .. string.format("\n[%s=%s] × %s", module.type, module.name, Numbers.detail(module.count))
      end
      if next(factory.export.modules) then
        table.insert(tooltip, {"", {"super-factory-ui.tooltip-modules"}, modules_string})
      end

      local products_string = ""
      for _, product in ipairs(factory.export.products) do
        products_string = products_string .. string.format("\n[%s=%s] × %s", product.type, product.name, Numbers.detail(product.count))
      end
      table.insert(tooltip, {"", {"super-factory-ui.tooltip-products"}, products_string})

      local byproducts_string = ""
      for _, byproduct in ipairs(factory.export.byproducts) do
        byproducts_string = byproducts_string .. string.format("\n[%s=%s] × %s", byproduct.type, byproduct.name, Numbers.detail(byproduct.count))
      end
      if next(factory.export.byproducts) then
        table.insert(tooltip, {"", {"super-factory-ui.tooltip-byproducts"}, byproducts_string})
      end

      local ingredients_string = ""
      for _, ingredient in ipairs(factory.export.ingredients) do
        ingredients_string = ingredients_string .. string.format("\n[%s=%s] × %s", ingredient.type, ingredient.name, Numbers.detail(ingredient.count))
      end
      table.insert(tooltip, {"", {"super-factory-ui.tooltip-ingredients"}, ingredients_string})

      local button = flow.add{
        type = "button",
        name = "select-factory",
        style = "list_box_item",
        tags = {
          action = mod_prefix .. "select-factory",
          factory_index = factory.index,
        },
        tooltip = tooltip
      }
      -- button.auto_toggle = true
      -- button.style.hovered_font_color = {0, 0, 0}
      -- button.style.clicked_font_color = {0, 0, 0}
      -- button.style.disabled_font_color = {0, 0, 0}
      -- button.style.selected_font_color = {0, 0, 0}
      -- button.style.selected_hovered_font_color = {0, 0, 0}
      -- button.style.selected_clicked_font_color = {0, 0, 0}

      local factory_name = button.add{
        type = "label",
        caption = string.format("[img=%s] %s", factory.export.space_location_icon, factory.export.name),
      }
      factory_name.style.maximal_width = flow.style.minimal_width - 60
      -- factory_name.style.font_color = {0, 0, 0}

      local piston = button.add{
        type = "flow",
      }
      piston.style.horizontally_stretchable = true -- the piston is still needed even though it does jack shit

      local factory_count = button.add{
        type = "label",
        name = "count",
        caption = tostring(factory.count),
      }
      factory_count.style.minimal_width = flow.style.minimal_width - 50
      factory_count.style.horizontal_align = "right"

      local trash = flow.add{
        type = "sprite-button",
        name = "delete-factory",
        style = "tool_button_red",
        enabled = factory.count == 0 and (factory.packed_count or 0) == 0,
        sprite = "utility/trash",
        tooltip = {"super-factory-ui.delete-factory"},
        tags = {
          action = mod_prefix .. "delete-factory",
          factory_index = factory.index,
        }
      }
      end
    end
    set_list_ready(scroll_pane, true)
end

Factories.refresh_list = function()
  changed()
  for _, playerdata in pairs(storage.playerdata) do
    local player = playerdata.player
    local scroll_pane = get_scroll_pane(player)
    if scroll_pane then
      if is_hut_open(player) then
        Factories.refresh_player_list(player)
      else
        set_list_ready(scroll_pane, false)
      end
    end
  end
end

local function update_count(scroll_pane, index)
  local factory = index and storage.factories[index]
  if not factory then return true end
  local row = scroll_pane[mod_prefix .. "factory-" .. index]
  if not row then return false end
  row["select-factory"]["count"].caption = tostring(factory.count)
  row["delete-factory"].enabled = factory.count == 0 and (factory.packed_count or 0) == 0
  return true
end

Factories.update_counts = function(old_index, new_index)
  changed()
  for _, playerdata in pairs(storage.playerdata) do
    local player = playerdata.player
    local scroll_pane = get_scroll_pane(player)
    if scroll_pane then
      if not is_hut_open(player) then
        set_list_ready(scroll_pane, false)
      elseif not scroll_pane.tags[mod_prefix .. "list-ready"]
        or not update_count(scroll_pane, old_index)
        or not update_count(scroll_pane, new_index) then
        Factories.refresh_player_list(player)
      end
    end
  end
end

Factories.on_gui_opened = function(event)
  if not event.entity or not mod.container_names_map[get_entity_name(event.entity)] then return end
  local player = game.get_player(event.player_index)
  local scroll_pane = get_scroll_pane(player)
  if scroll_pane and not scroll_pane.tags[mod_prefix .. "list-ready"] then
    Factories.refresh_player_list(player)
  end
end

Factories.on_gui_click = function (event)
  if not event.element.tags.action then return end

  if event.element.tags.action == mod_prefix .. "delete-factory" then
    local player=game.get_player(event.player_index)
    local scroll_pane=get_scroll_pane(player)
    local f=storage.factories[event.element.tags.factory_index]
    if f and is_hut_open(player) and scroll_pane and event.element.parent.parent==scroll_pane then
      Management.confirm_delete(player,f)
    end
  elseif event.element.tags.action == mod_prefix .. "select-factory" then
    local factory = storage.factories[event.element.tags.factory_index]
    local player = game.get_player(event.player_index)
    if factory and factory.force_index == player.force.index then
      if player.opened_gui_type == defines.gui_type.entity and mod.container_names_map[player.opened.name] then
        local building = storage.buildings[player.opened.unit_number]
        if building.entity.force.index ~= player.force.index then return end
        if building.factory_index == factory.index then
          Buildings.set_factory_index(building, nil) -- select active factory to unconfigure it
        else
          Buildings.set_factory_index(building, factory.index)
        end
      end
    end
  end
end

Factories.allowed_on_surface = function(factory, surface)
  -- allowed on the mod's special surface
  if surface == storage.surface then return false end
  for _, condition in ipairs(factory.definition.surface_conditions) do
    if not prototypes.surface_property[condition.property] then return false end
    local value = surface.get_property(condition.property)
    if value < condition.min or value > condition.max then return false end
  end

  -- exported when there were no different planets
  if factory.export.space_location == nil then
    return true
  end

  -- district matches the planet
  if surface.planet and surface.planet.name == factory.export.space_location then
    return true
  end

  -- space platforms match the space platform prototype
  if surface.platform and "space-platform" == factory.export.space_location then
    return true
  end

  return false
end

return Factories
