data:extend({
  {
    type = "double-setting",
    name = "rich-resources-multiplier",
    setting_type = "runtime-global",
    default_value = 2,
    minimum_value = 0.001,
    maximum_value = 1000000,
    order = "a[richresources]-a1[multiplier]"
  },
  {
    type = "bool-setting",
    name = "richresources-apply-to-existing-ores",
    setting_type = "runtime-global",
    default_value = false,
    order = "a[richresources]-a2[apply-to-existing-ores]"
  },
  {
    type = "double-setting",
    name = "rich-resources-randomness-factor",
    setting_type = "runtime-global",
    default_value = 0.0,
    minimum_value = 0.0,
    maximum_value = 1.0,
    order = "a[richresources]-b1[randomness-factor]"
  },
  {
    type = "bool-setting",
    name = "richresources-enable-distance-bonus",
    setting_type = "runtime-global",
    default_value = false,
    order = "a[richresources]-c1[enable-distance-bonus]"
  },
  {
    type = "int-setting",
    name = "richresources-distance-interval",
    setting_type = "runtime-global",
    default_value = 1000,
    minimum_value = 100,
    order = "a[richresources]-c2[distance-interval]"
  },
  {
    type = "double-setting",
    name = "richresources-distance-rate",
    setting_type = "runtime-global",
    default_value = 0.5,
    minimum_value = 0.01,
    maximum_value = 100.0,
    order = "a[richresources]-c3[distance-rate]"
  },
  {
    type = "int-setting",
    name = "rich-resources-infinite-min-base",
    setting_type = "runtime-global",
    default_value = 30000,
    minimum_value = 1,
    maximum_value = 1000000000,
    order = "a[richresources]-d1[infinite-min-base]"
  },
  {
    type = "int-setting",
    name = "rich-resources-finite-min-base",
    setting_type = "runtime-global",
    default_value = 1,
    minimum_value = 1,
    maximum_value = 1000000000,
    order = "a[richresources]-d2[finite-min-base]"
  },
  {
    type = "int-setting",
    name = "richresources-tasks-per-tick",
    setting_type = "runtime-global",
    default_value = 50,
    minimum_value = 1,
    maximum_value = 2000,
    order = "a[richresources]-e1[tasks-per-tick]"
  }
})
