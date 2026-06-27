# Train Station History

A diagnostic overlay for Factorio 2.1 (Space Age) that records how loaded each train station is
over time and draws a compact, color-coded timeline per station.

## What it shows

Stations are **grouped by name** (all stops sharing a name across all your surfaces are one row).
Each row is a left-to-right timeline (**oldest on the left, now on the right**) drawn as a thin
two-line step trace centered vertically in the row, so each moment is encoded by **both color and
vertical position**:

| Appearance                          | Meaning                                            |
|-------------------------------------|----------------------------------------------------|
| **Green line, just above center**   | Full — trains at the station's limit (`count ≥ limit`) |
| **Red line, just below center**     | Below limit — spare capacity                       |
| **Grey lines, straddling center**   | No train limit set, or circuit-disabled            |
| **Empty gap**                       | The station didn't exist during that time          |

For a name with several stops, the row reads as **full (green)** only when all limited stops are
saturated, **below (red)** when any stop still has spare limited capacity, and **grey** when none of
the stops have a limit.

## Using it

- Toggle the window with **Ctrl+T** (rebindable under Settings → Controls), or the **shortcut button**
  in the top-right toolbar.
- Pick the time range with the **1m / 10m / 1h / 10h** buttons in the title bar.
- The view **auto-advances** about once per second while open. With many stations the list scrolls.
- Stations are grouped into **collapsible per-surface sections** (shown when more than one surface
  has stations). Click a surface header's arrow to collapse/expand it.
- Each row shows the station **name**, the number of stops **[N]** (blue), and the trains-going /
  available-spots count, right-aligned.
- **Click a station name** to expand it (only one open at a time). You get one line per physical
  stop of that name: a `trains / limit` button (click to open that stop's native window), then the
  train currently **at** the stop (after a station icon), an arrow, and the **en-route** trains
  nearest-first (each with its straight-line distance shown inline as `[Nm]` in blue). Each train
  shows its cargo as product icon(s) + a short fill bar (current vs. a full train of that product);
  exact amounts are in the tooltip. **Click a train's icon to open its train window.** Long lines
  scroll horizontally.
- Your selected range, collapsed surfaces, and the expanded station are remembered per player.

## Settings (Settings → Mod settings → Map)

- **Sampling interval (ticks)** — how often station states are sampled (default 60 = 1 s).
- **Timeline width (pixels)** — width of each bar (default 600).
- **Default time range** — range selected when the window first opens.

## Remote interface

Other mods or the console can call interface `train-station-history`:

- `open(player_index)`, `close(player_index)`, `toggle(player_index)`
- `poll_now()` — force an immediate sample
- `dump(force_index)` — return the recorded history table (used by the test suite)

## How it works

A timer samples all train stops every *N* ticks, classifies each, aggregates by name, and stores a
**run-length-encoded** history in `storage` (only state *changes* are recorded), pruned to the last
10 hours. The timeline is rendered from that history as colored GUI blocks whose widths are
proportional to each state's duration.

## Notes / limitations

- A station with no train limit set, or that is circuit-disabled, shows grey (it has no "full"
  threshold to compare against).
- State changes shorter than the sampling interval may be missed.
- Colors are fixed in this version.
