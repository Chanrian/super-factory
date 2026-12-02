local root = "__super-factory__/graphics/factory/industrial-v1/"

return {
  [8] = {
    layers = {
      {
        filename = root .. "small-shadow.png",
        width = 768, height = 832,
        scale = 0.5, shift = {1, -0.5},
        draw_as_shadow = true,
      },
      {
        filename = root .. "small.png",
        width = 768, height = 832,
        scale = 0.5, shift = {1, -0.5},
      },
    },
  },
  [12] = {
    layers = {
      {
        filename = root .. "medium-shadow.png",
        width = 1024, height = 1088,
        scale = 0.5, shift = {1, -0.5},
        draw_as_shadow = true,
      },
      {
        filename = root .. "medium.png",
        width = 1024, height = 1088,
        scale = 0.5, shift = {1, -0.5},
      },
    },
  },
  [16] = {
    layers = {
      {
        filename = root .. "large-shadow.png",
        width = 1280, height = 1344,
        scale = 0.5, shift = {1, -0.5},
        draw_as_shadow = true,
      },
      {
        filename = root .. "large.png",
        width = 1280, height = 1344,
        scale = 0.5, shift = {1, -0.5},
      },
    },
  },
}
