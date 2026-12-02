return {
  cycle_seconds = 60,
  long_cycle_seconds = 600, -- Only the hidden clocks for unfinished legacy batches use this recipe.
  clock_watts = 1,
  factories = {
    [1] = {
      size = 8,
      south_output = {offset={1, 3.5}, width=2},
      power_selection_box = {{-1.9, 1.7}, {-0.7, 2.8}},
      product_icon_scale = 1.50,
      offset_message     = {0,  1.60},
      offset_verbose     = {0,  2.20},
    },
    [2] = {
      size = 12,
      south_output = {offset={2.5, 5.5}, width=3},
      power_selection_box = {{-3.1, 3.6}, {-1.6, 5.0}},
      product_icon_scale = 1.80,
      offset_message     = {0,  2.00},
      offset_verbose     = {0,  2.60},
    },
    [3] = {
      size = 16,
      south_output = {offset={4.5, 7.5}, width=3},
      power_selection_box = {{-4.0, 4.8}, {-2.0, 6.5}},
      product_icon_scale = 2.10,
      offset_message     = {0,  2.75},
      offset_verbose     = {0,  2.75 + 0.60},
    },
  }
}
