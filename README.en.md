<p align="center"><img src="docs/assets/zaokonye.gif" width="960" alt="Snow settles on Mac windows, a shaken window drops its drift, then fireworks, cherry petals, summer rain and falling leaves"></p>

<h1 align="center">Zaokonye</h1>

<p align="center"><b>The seasons on your Mac windows: snow settles on them, leaves rustle under the cursor, and your work goes on undisturbed.</b></p>

<p align="center">
<a href="https://github.com/MoomiyTroll/zaokonye/releases/latest/download/Zaokonye.zip"><b>⬇ Download for Mac</b></a><br>
macOS 14 or later · Apple Silicon and Intel · free · <a href="README.md">Русский</a>
</p>

*Zaokonye* is Russian for “what lies outside the window”.

## Outside the window

| Winter | New Year |
|---|---|
| ![Winter: drifts, icicles, lights and a snowman](docs/assets/winter.jpg) | ![New Year: fireworks above the windows](docs/assets/newyear.jpg) |
| Drifts, icicles, string lights, a living snowman | Brighter lights, a countdown on 31 December, fireworks at midnight |

| Spring | Summer | Autumn |
|---|---|---|
| ![Spring: cherry petals](docs/assets/spring.jpg) | ![Summer: rain and fireflies](docs/assets/summer.jpg) | ![Autumn: maple leaves](docs/assets/autumn.jpg) |
| Cherry petals | Warm rain, fireflies at night | Maple leaves |

The season follows the calendar, or keep your favourite all year.

The pictures are drawn by the app itself: its engine and shaders over a neutral demo desktop (`make pictures`).

## Things to play with

- **Shake a window** and its drift falls off in chunks.
- **Mitten and shovel**: sweep the cursor over snow. Clicks go through to the app below.
- **Snowballs**: drag snow along a window edge. Three balls make a snowman that walks, jumps, climbs windows and waves.
- **Finger**: draw a groove in a drift.
- **Photo and GIF**: `⌃⌥⌘S` and `⌃⌥⌘G` save to the Desktop.
- **Real weather**: snowfall and wind as in your city, if you turn it on.
- Also sounds, a snow globe, frost while the Mac is idle and a couple of easter eggs.

With the snowball and finger tools the app takes the mouse only on the snow itself. With the mitten and shovel it never does, unless you hold `⌥`.

## Install

1. Download [Zaokonye.zip](https://github.com/MoomiyTroll/zaokonye/releases/latest/download/Zaokonye.zip) and double-click to unpack.
2. Move `Zaokonye` to Applications and open it.
3. macOS will say it cannot verify the app. Click Done, open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You do this once.

Snow starts right away and settings open under the snowflake in the menu bar. If the snowflake is hidden (menu bars around a notch fill up), open the app again and the settings appear.

**Why the warning?** The app has no paid Apple Developer ID signature and Apple has not checked it. The warning is honest: the system does not know the author. The code is open, you can build it yourself, and you can compare the download with `SHA256SUMS` from the same release:

```bash
shasum -a 256 ~/Downloads/Zaokonye.zip
```

**Remove:** quit from the snowflake menu and move the app to the Trash.

## Privacy

- No accounts, ads or analytics.
- Only “Real weather” uses the network, and it stays off until you switch it on and enter a city. The city name and its coordinates go to [Open-Meteo](https://open-meteo.com), which, like any site, sees your IP address. The app never asks for your Mac's location.
- The app knows where windows are, not what is in them. Screen Recording permission is needed only when you take a photo or GIF. Everything else works without it.
- Open at login is off until you turn it on.

## Load

Measured on a MacBook Air M2 with one display and the panel closed, as a share of one CPU core:

| Activity | CPU | Memory |
|---|---|---|
| Steady snowfall | 3.5–4% | 136 MB |
| A window being dragged non-stop | 8.5% | 137 MB |
| Paused | 0.5% | 96 MB |

On a Mac busy with other work, snowfall sometimes took 6–7%.

Drawing stops while paused and under a full-screen app. During calls and below 20% battery the snow hides itself (auto-pause, can be turned off).

## Known limits

- Not notarized by Apple, so the first launch takes one more step.
- Snowballs do not fly from one display to another.
- Windows of unusual shape are treated as rectangles.
- The Intel build is compiled and checked automatically, but nobody has run it on a real Intel Mac yet. If you do, [tell us how it went](https://github.com/MoomiyTroll/zaokonye/issues).

## Build from source

You need macOS 14+ and Command Line Tools (Swift 5.10 or later). No third-party libraries.

```bash
git clone https://github.com/MoomiyTroll/zaokonye.git
```

```bash
cd zaokonye && make run
```

`make test` runs the checks, `make universal` builds the archive for both architectures, `make pictures` draws the season pictures.

## Credits

Built on [Snow-Macbook (Tryflake)](https://github.com/byArto/Snow-Macbook) by byArto, MIT license: the snowfall physics, window tracking and the first tools come from there. Zaokonye adds seasons, icicles, lights, fireworks, weather, the living snowman, captures, sounds and a new panel. Sounds are synthesized in code, the icon and pictures are drawn by code; there are no third-party files in the project.

[MIT license](LICENSE).
