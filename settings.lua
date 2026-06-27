-- Train Station History: runtime-global settings.

data:extend {
  {
    type = "int-setting",
    name = "tsh-poll-interval",
    setting_type = "runtime-global",
    default_value = 60,
    minimum_value = 10,
    maximum_value = 600,
    order = "a",
  },
  {
    type = "int-setting",
    name = "tsh-bar-width",
    setting_type = "runtime-global",
    default_value = 600,
    minimum_value = 100,
    maximum_value = 2000,
    order = "b",
  },
  {
    type = "string-setting",
    name = "tsh-default-range",
    setting_type = "runtime-global",
    default_value = "10m",
    allowed_values = { "1m", "10m", "1h", "10h" },
    order = "c",
  },
}
