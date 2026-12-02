local item_sounds = require("__base__.prototypes.item_sounds")
local item_tints = require("__base__.prototypes.item-tints")
local sounds = require("__base__.prototypes.entity.sounds")

require("shared")
local factory_pictures = require("graphics.factory.industrial-v1.sprites")
local legacy_factory_art = mod_directory .. "/graphics/factory/industrial-v1/"
local factory_art = mod_directory .. "/graphics/factory/industrial-v2/"
local config = require("config")
local factory_visuals = config.factories
require("prototypes.planet")
require("prototypes.mod-data")

local FluidLayout = require("fluid-port-layout")

local function get_fluidboxes(side_length, kind, old_inlets)
  local fluidboxes = {}

  for _, port in ipairs(FluidLayout.ports(side_length, kind).indexed) do
    local north_inlet = FluidLayout.directional(kind) and port.role == "input"
    -- Bidirectional inlets are part of the attached pipe network. Only the script reserves fluid.
    local flow_direction = north_inlet and not old_inlets and "input-output" or (port.role or "input-output")
    table.insert(fluidboxes, {
      production_type = port.role or "input",
      volume = north_inlet and (old_inlets and 1000000 or 1) or 2000,
      pipe_connections = port.blocked and {} or {
        {
          hide_connection_info = true,
          flow_direction = flow_direction,
          position = port.position,
          direction = defines.direction[port.side],
          connection_type = "underground",
          max_underground_distance = 1,
        },
        {
          hide_connection_info = true,
          flow_direction = flow_direction,
          position = port.position,
          direction = defines.direction[port.side],
          connection_type = "normal",
        },
      },
    })
  end

  return fluidboxes
end

local factories = {
  {
    name_key = "entity-name.small-super-factory",
    legacy_material = {type = "item", name = "wood", amount = 10},
    order = "c-a",
    selection_box = {{-4.0, -4.0}, {4.0, 4.0}},
    selection_box_door = {{-1.0, 2.1}, {1.0, 4.0}},
    collision_box = {{-3.8, -3.8}, {3.8, 3.8}},
    max_health = 2000,
    container_size = 30,
    ingredients = {
      {type = "item", name = "wooden-chest", amount = 1},
    },
    per_rocket = 4,
  },
  {
    name_key = "entity-name.medium-super-factory",
    legacy_material = {type = "item", name = "iron-plate", amount = 25},
    order = "c-b",
    selection_box = {{-6.0, -6.0}, {6.0, 6.0}},
    selection_box_door = {{-1.5, 3.8}, {1.5, 6.0}},
    collision_box = {{-5.8, -5.8}, {5.8, 5.8}},
    max_health = 3500,
    container_size = 60,
    ingredients = {
      {type = "item", name = "iron-chest", amount = 1},
    },
    per_rocket = 2,
  },
  {
    name_key = "entity-name.large-super-factory",
    legacy_material = {type = "item", name = "steel-plate", amount = 50},
    order = "c-c",
    selection_box = {{-8.0, -8.0}, {8.0, 8.0}},
    selection_box_door = {{-1.8, 5.5}, {1.8, 8.0}},
    collision_box = {{-7.8, -7.8}, {7.8, 7.8}},
    max_health = 5000,
    container_size = 120,
    ingredients = {
      {type = "item", name = "steel-chest", amount = 1},
    },
    per_rocket = 1,
  },
}

-- The same dimensions locate inserter targets, native loader targets and Alt markers.
local function set_item_port_size(prototype, port)
  local x, y = port.width/2, port.height/2
  prototype.tile_width, prototype.tile_height = port.width, port.height
  prototype.selection_box = {{-x, -y}, {x, y}}
  prototype.collision_box = {{-x + 0.15, -y + 0.15}, {x - 0.15, y - 0.15}}
end

local recipe_category = {
  type = "recipe-category",
  name = mod_prefix .. "recipe-category",
}
data:extend{recipe_category}

-- IDs 4-6 remain loadable for placed entities, assigned recipes and imported blueprints.
-- The crafting menu, mining results and FP picker use only IDs 1-3.
for index = 1, 6 do
  local tier = (index - 1) % 3 + 1
  local factory = factories[tier]
  local size = FluidLayout.size(tier)
  local legacy = index > 3
  local canonical = mod_prefix .. "container-" .. tier
  local size_name = ({"small", "medium", "large"})[tier]
  local art = legacy and legacy_factory_art or factory_art
  local factory_icon = art .. "icons/" .. size_name .. ".png"
  local factory_picture = table.deepcopy(factory_pictures[size])
  if not legacy then
    -- Both art sets share the original canvas sizes and tile anchors.
    factory_picture.layers[1].filename = art .. size_name .. "-shadow.png"
    factory_picture.layers[2].filename = art .. size_name .. ".png"
  end

  local container = {
    type = "container",
    name = mod_prefix .. "container-" .. index,
    localised_name = {factory.name_key},
    icon = factory_icon,
    icon_size = 64,
    order = factory.order,

    selection_box = factory.selection_box,
    collision_box = factory.collision_box,
    max_health = factory.max_health,

    inventory_size = legacy and tier == 3 and 0 or factory.container_size,
    inventory_type = "with_filters_and_bar",

    -- Robots and the player still supply this real inventory. Only the input proxy admits belts and inserters.
    flags = {"player-creation", "placeable-player", "no-automated-item-removal", "no-automated-item-insertion"},

    -- the factory does not benefit from any quality bonuses
    -- Retain legacy prototype sizing until runtime can safely return any overflow.
    quality_affects_inventory_size = not legacy,
    hidden = legacy,
    placeable_by = {{item = canonical, count = 1}, {item = mod_prefix .. "container-" .. (tier + 3), count = 1}},

    picture = factory_picture,

    circuit_wire_max_distance = default_circuit_wire_max_distance,
    open_sound = sounds.machine_open,
    close_sound = sounds.machine_close,
    impact_category = "metal",

    icon_draw_specification = {scale = 0, scale_for_many = 0},
    icons_positioning = {
      {inventory_index = defines.inventory.chest, shift = util.by_pixel(0, -70), max_icons_per_row = 1, max_icon_rows = 1, scale = 1, separation_multiplier = 0},
    },

    additional_pastable_entities = {},

    -- hide_resistances = false,
    resistances = {
      {type = "acid", percent = 100},
      {type = "physical", percent = 100},
    }
  }


  local item = {
    type = "item-with-tags",
    name = container.name,
    icon = container.icon,
    icon_size = 64,
    subgroup = "tool",
    order = factory.order,
    inventory_move_sound = item_sounds.metal_chest_inventory_move,
    pick_sound = item_sounds.metal_chest_inventory_pickup,
    drop_sound = item_sounds.metal_chest_inventory_move,
    localised_name = {factory.name_key},
    place_result = canonical,
    hidden = legacy,
    stack_size = 1,
    flags = legacy and {"not-stackable"} or {"not-stackable", "primary-place-result"},
    random_tint_color = item_tints.iron_rust,
    weight = 1000*kg / factory.per_rocket,
  }

  container.minable = {mining_time = 0.5, result = canonical}

  local ingredients = table.deepcopy(factory.ingredients)
  if legacy then table.insert(ingredients, factory.legacy_material) end

  local recipe = {
    type = "recipe",
    name = item.name,
    enabled = true,
    ingredients = ingredients,
    -- Already assigned legacy recipes still feed their existing filters and FP plans.
    results = {{type="item", name=item.name, amount=1}},
    localised_name = {factory.name_key},
    hidden = legacy,
    energy_required = 10,
  }

  local crafter_recipe = {
    type = "recipe",
    name = mod_prefix .. "recipe-" .. index,
    localised_name = {factory.name_key},
    icon = factory_icon,
    icon_size = 64,
    categories = {recipe_category.name},
    enabled = true,
    auto_recycle = false,
    energy_required = config.cycle_seconds,
    raise_on_crafted = true,
    maximum_productivity = 0,
    ingredients = {},
    results = {},
    hide_from_player_crafting = true,
    hidden_in_factoriopedia = true,
  }

  local crafter_a = {
    type = "assembling-machine",
    name = mod_prefix .. "crafter-a-" .. index,
    localised_name = {factory.name_key},
    icon = factory_icon,
    icon_size = 64,
    order = factory.order,

    selection_priority = 51,
    selection_box = factory.selection_box_door,
    collision_box = factory.collision_box,
    collision_mask = {layers = {}},

    crafting_speed = 1,
    crafting_categories = {recipe_category.name},

    energy_usage = "1kW",
    energy_source = {type = "electric", usage_priority = "secondary-input", drain = "0W"},

    fixed_recipe = crafter_recipe.name,
    fixed_quality = "normal",

    icon_draw_specification = {scale = 0},
    hidden = true,

    flags = {
      "no-automated-item-insertion",
      "no-automated-item-removal",
      "not-blueprintable",
      "not-deconstructable",
      "not-upgradable",
      "not-in-kill-statistics",
    },
    se_allow_in_space = true,
  }

  -- a crafter with a recipe set force-disables all unused fluidboxes
  local crafter_b = table.deepcopy(crafter_a)
  crafter_b.name = mod_prefix .. "crafter-b-" .. index
  crafter_b.selection_box = factory.selection_box
  crafter_b.fixed_recipe = nil
  crafter_b.fixed_quality = nil
  crafter_b.fluid_boxes = get_fluidboxes(size, "dense")
  crafter_b.selection_priority = 49
  crafter_b.energy_source = {type = "void"}

  if not legacy then
    for _, kind in ipairs(FluidLayout.extra_interface_kinds) do
      local interface = table.deepcopy(crafter_b)
      interface.name = mod_prefix .. FluidLayout.interface_name(kind, tier)
      interface.fluid_boxes = get_fluidboxes(size, kind)
      if FluidLayout.directional(kind) then
        interface.selectable_in_game = false
        table.insert(interface.flags, "not-rotatable")
      end
      if kind == FluidLayout.north_south then
        -- Keep the old directional entity and its capacity until its stored fluid is recovered.
        local old_interface = table.deepcopy(interface)
        old_interface.name = mod_prefix .. FluidLayout.interface_name(kind, tier, true)
        old_interface.fluid_boxes = get_fluidboxes(size, kind, true)
        data:extend{old_interface}
      end
      data:extend{interface}
    end
  end

  -- The player interacts with the parent factory. The timer is an invisible child.
  crafter_a.selectable_in_game = false
  crafter_a.hidden_in_factoriopedia = true
  crafter_a.energy_usage = config.clock_watts .. "W"
  crafter_a.energy_source.render_no_power_icon = false
  crafter_a.energy_source.render_no_network_icon = false
  crafter_a.effect_receiver = {
    uses_module_effects = false, uses_beacon_effects = false,
    uses_surface_effects = false, uses_local_effects = false,
  }
  table.insert(crafter_a.flags, "not-on-map")
  table.insert(crafter_a.flags, "hide-alt-info")
  if index == 1 then
    -- Zero-cost and legacy energy-reserved batches can use the off-grid timer.
    local free_clock = table.deepcopy(crafter_a)
    free_clock.name = mod_prefix .. "free-clock"
    free_clock.energy_source = {type = "void"}
    local long_recipe = table.deepcopy(crafter_recipe)
    long_recipe.name = mod_prefix .. "long-cycle"
    long_recipe.hidden = true
    long_recipe.energy_required = config.long_cycle_seconds
    local long_clock = table.deepcopy(crafter_a)
    long_clock.name = mod_prefix .. "long-clock"
    long_clock.fixed_recipe = long_recipe.name
    local long_free_clock = table.deepcopy(free_clock)
    long_free_clock.name = mod_prefix .. "long-free-clock"
    long_free_clock.fixed_recipe = long_recipe.name
    data:extend{free_clock, long_recipe, long_clock, long_free_clock}
  end

  local eei = {
    type = "electric-energy-interface",
    name = mod_prefix .. "eei-" .. index,
    localised_name = {factory.name_key},
    icon = factory_icon,
    icon_size = 64,

    selection_priority = 52,
    selection_box = table.deepcopy(factory_visuals[tier].power_selection_box),
    collision_box = factory.collision_box,
    collision_mask = {layers = {}},

    -- gui_mode = "all",
    energy_source =
    {
      type = "electric",
      usage_priority = "dynamic", -- Runtime mode and flow limits control this interface in 2.1.
      buffer_capacity = "1J",
      input_flow_limit = "0W",
      output_flow_limit = "0W",
      drain = "0W",
      render_no_power_icon = false,
      render_no_network_icon = false,
    },

    render_layer = "cargo-hatch",
    picture = {filename = "__core__/graphics/empty.png", width = 1, height = 1},
    hidden = true,
    -- Script-spawned compound child only; must not survive blueprints/clones/area copies.
    flags = {
      "not-blueprintable",
      "not-deconstructable",
      "not-upgradable",
      "not-on-map",
      "not-in-kill-statistics",
    },
    se_allow_in_space = true,
  }

  local output = {
    type = "container",
    name = mod_prefix .. "output-" .. index,
    localised_name = {"entity-name.super-factory-output"},
    icon = container.icon,
    icon_size = container.icon_size,
    inventory_size = 1,
    inventory_type = "with_bar",
    quality_affects_inventory_size = false,
    collision_mask = {layers = {}},
    selection_priority = 60,
    max_health = 1,
    hidden = true,
    hidden_in_factoriopedia = true,
    allow_copy_paste = false,
    -- Native loaders only recognize a player-creation container as an inventory target.
    flags = {"player-creation", "not-blueprintable", "not-deconstructable", "not-upgradable", "not-on-map",
      "no-automated-item-insertion", "not-in-kill-statistics", "hide-alt-info"},
    picture = {filename="__core__/graphics/empty.png",width=1,height=1},
    open_sound = sounds.machine_open,
    close_sound = sounds.machine_close,
  }
  local legacy_ports = FluidLayout.item_ports(size, FluidLayout.north_south)
  set_item_port_size(output, legacy_ports.output)
  data:extend{container, item, recipe, crafter_recipe, crafter_a, crafter_b, eei, output}
  if not legacy then
    local current_ports = FluidLayout.item_ports(size, FluidLayout.east_output)
    local east_output = table.deepcopy(output)
    east_output.name = mod_prefix .. current_ports.output.name
    set_item_port_size(east_output, current_ports.output)
    data:extend{east_output}

    for _, port in ipairs({current_ports.input, legacy_ports.input}) do
      local input = {
        type = "proxy-container",
        name = mod_prefix .. port.name,
        localised_name = {"entity-name.super-factory-input"},
        icon = container.icon,
        icon_size = container.icon_size,
        max_health = 1,
        collision_mask = {layers = {}},
        selectable_in_game = false,
        allow_copy_paste = false,
        draw_inventory_content = false,
        hidden = true,
        hidden_in_factoriopedia = true,
        flags = {"player-creation", "not-rotatable", "not-blueprintable", "not-deconstructable", "not-upgradable",
          "not-on-map", "no-automated-item-removal", "not-in-kill-statistics", "hide-alt-info"},
      }
      set_item_port_size(input, port)
      data:extend{input}
    end
  end
end

data:extend({
  {
    type="custom-input",name=mod_prefix.."open-management",
    key_sequence="CONTROL + SHIFT + F",consuming="game-only",
  },
  {
    type="shortcut",name=mod_prefix.."open-management",action="lua",
    associated_control_input=mod_prefix.."open-management",
    icon=factory_art.."icons/small.png",icon_size=64,order="z[super-factory]",
    small_icon=factory_art.."icons/small.png",small_icon_size=64,
  },
  {
    type = "custom-input",
    name = mod_prefix .. "toggle-pause",
    key_sequence = "SHIFT + P",
    consuming = "none",
    include_selected_prototype = true,
  },
})

data:extend{{
  type = "item",
  name = mod_prefix .. "empty-filter",
  icon = "__core__/graphics/empty.png",
  icon_size = 1,
  stack_size = 1,
  hidden = true,
}}

if data.raw["mod-data"] and data.raw["mod-data"]["fh_add_items_hooks"] then
  local hooks = data.raw["mod-data"]["fh_add_items_hooks"].data
  local drop = {"super-factory", "fh_add_items_drop_target_entity"}
  local pickup = {"super-factory", "fh_add_items_pickup_target_entity"}
  for i = 1, 6 do
    hooks.drop_target[mod_prefix .. "container-" .. i] = drop
    hooks.pickup_target[mod_prefix .. "container-" .. i] = pickup
    hooks.pickup_target[mod_prefix .. "output-" .. i] = pickup
  end
  for tier = 1, 3 do
    local size = FluidLayout.size(tier)
    local current = FluidLayout.item_ports(size, FluidLayout.east_output)
    local legacy = FluidLayout.item_ports(size, FluidLayout.north_south)
    hooks.drop_target[mod_prefix .. current.input.name] = drop
    hooks.drop_target[mod_prefix .. legacy.input.name] = drop
    hooks.pickup_target[mod_prefix .. current.output.name] = pickup
  end
end

-- Information panel power bar: green fill with overlaid "current / max" text (Factorio 2.0).
local default_style = data.raw["gui-style"]["default"]
require("prototypes.management-styles")
default_style.super_factory_power_progressbar = {
  type = "progressbar_style",
  parent = "electric_statistics_progressbar",
  embed_text_in_bar = true,
  font = "default-bold",
  font_color = {r = 1, g = 1, b = 1},
  filled_font_color = {r = 1, g = 1, b = 1},
  side_text_padding = 8,
}

default_style.super_factory_batch_progressbar = {
  type = "progressbar_style",
  parent = "progressbar",
  horizontally_squashable = "off",
}
