-- Test-only screenshot harness for train-station-history (driven by tools/screenshot.py).
-- In a real save loaded via `--load-game`, on a 1-second timer: open the mod window at the 1h range,
-- wait ~15s (so the on-load "achievement unlocked" popups fade), take one full screenshot, and write
-- a "tsh-done" marker. Output lands in <write-data>/script-output/.

local IFACE = "train-station-history"
local step = 0

script.on_nth_tick(60, function()
  step = step + 1

  if step == 1 then
    remote.call(IFACE, "open", 1)
    remote.call(IFACE, "set_range", 1, "1h")
    return
  end

  if step == 16 then -- ~15s after opening
    local res = game.players[1].display_resolution
    game.take_screenshot {
      by_player = 1, show_gui = true, force_render = true,
      resolution = { res.width, res.height }, path = "tsh.png",
    }
    game.set_wait_for_screenshots_to_finish()
    helpers.write_file("tsh-done", "done\n", false)
  end
end)
