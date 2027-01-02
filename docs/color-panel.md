# The Micro Color Panel

What the DaVinci Resolve Micro Color Panel sends and understands, for `src/app/color_panel/color_panel.zig`. Blackmagic Design doesn't document it. This was measured on one panel with firmware 2.2.0 on macOS 27.2.1, over USB and Bluetooth, except where it says otherwise. Only PREV STILL and NEXT STILL are not connected to anything.

## Connection

The panel is a HID device, over USB and over Bluetooth LE alike, with the same reports. macOS brings the driver, so IOKit's `IOHIDManager` finds it by its vendor `0x1edb` and product `0xda0f`.

| | USB | Bluetooth LE |
|---|---|---|
| `Transport` | `USB` | `Bluetooth Low Energy` |
| `Product` | DaVinci Resolve Micro Color Panel | Micro Color Panel |
| Time between reports of a moving wheel | 8 ms | about 30 ms, in bursts at 15, 30, and 45 ms |
| Time between reports of a turning knob | 17–23 ms | about 27 ms |

What goes by the speed of a control therefore has to use the time between reports, not count them. It isn't known whether both connections can be used at the same time. The app takes USB if both are there.

To pair it, press the Bluetooth button on the back, and choose *Micro Color Panel* in the Bluetooth settings of macOS.

A program can open the panel for itself alone, as hidapi does; opening it then fails with `kIOReturnExclusiveAccess`. The app opens it shared, so as not to take it away from another program.

## Reports

The first byte is always the number of the report. Numbers of several bytes are little-endian. The length includes the first byte.

| Report | Kind | Length | Contents |
|---|---|---:|---|
| `01` | Feature | 8 | Four bytes of identity, then the firmware version: `01 15 5b 3b fd 02 02 00` is 2.2.0 |
| `02` | Input | 9 | Buttons, a bit each |
| `02` | Output | 9 | Accepted, but does nothing that can be seen; see [Lights](#lights) |
| `03` | Feature | 3 | White light of all keys, `03 p p`, p in percent. Can't be read back |
| `04` | Output | 7 | Red and green lights, a bit each |
| `05` | Input | 37 | Trackballs and rings |
| `06` | Input | 65 | Knobs |
| `07` | Feature | 6 | Unknown, and changes. Leave it alone |
| `08` | Feature, input | 3 | Battery: `08 s p`, s is 1 while charging, p in percent. Also sent unasked at times |
| `09` | Feature | 33 | Serial number, ASCII |
| `0a` | Feature | 2 | Session: `0a 01` while a program uses the panel, `0a 00` otherwise |

## Lights

The keys are dark until a program lights them: first `0a 01`, then `03 p p`. Any whole percentage from 0 to 100 will do; above 100 it starts again from dark, according to others. Resolve repeats both about every 30 seconds, and the app every 20.

There is no command to reset the panel. To leave it as it was found, the app sends `04` with all bits off, `03 00 00`, and `0a 00`.

Ten keys also have a light of a fixed color, which shows whatever the white light is. The bits of report `04`:

| Bit | Key | Color | Bit | Key | Color |
|---:|---|---|---:|---|---|
| 0 | BYPASS | red | 5 | SHIFT DOWN | green |
| 1 | USER | green | 6 | PLAY STILL | green |
| 2 | OFFSET | green | 7 | WIPE STILL | green |
| 3 | DISABLE | red | 8 | H/LITE | green |
| 4 | SHIFT UP | green | 10 | CURSOR | green |

All ten are `04 ff 05 00 00 00 00`. No other key can be colored, and none can change its color.

The white light can't be set for single keys, so keys that do nothing at the moment can't be darkened. Tried over USB: report `02` with the bits of some or all keys changes nothing, with the white light on or off, and with the two numbers of `03` different all keys still go on and off together.

## Buttons

Report `02` holds the state of all buttons after each change, bit 0 being the lowest of the first byte after the number. `02 00 20 00 00 00 00 00 00` is OFFSET, bit 13. Several can be held at once. Bits 52 to 63 are unused.

| Bit | Button | Bit | Button | Bit | Button | Bit | Button |
|---:|---|---:|---|---:|---|---:|---|
| 0 | Y LIFT knob | 13 | OFFSET | 26 | PLAY STILL | 39 | PREV STILL |
| 1 | Y GAMMA knob | 14 | COPY | 27 | WIPE STILL | 40 | NEXT STILL |
| 2 | Y GAIN knob | 15 | PASTE | 28 | GRAB STILL | 41 | PREV KEYFRAME |
| 3 | CONTRAST knob | 16 | UNDO | 29 | H/LITE | 42 | NEXT KEYFRAME |
| 4 | PIVOT knob | 17 | REDO | 30 | VIEWER | 43 | PREV NODE |
| 5 | MID DETAIL knob | 18 | DELETE | 31 | CURSOR | 44 | NEXT NODE |
| 6 | COLOR BOOST knob | 19 | RESET | 32 | SELECT | 45 | PREV FRAME |
| 7 | SHADOWS knob | 20 | BYPASS | 33 | RESET LIFT | 46 | NEXT FRAME |
| 8 | HIGHLIGHTS knob | 21 | DISABLE | 34 | RESET GAMMA | 47 | PREV CLIP |
| 9 | SATURATION knob | 22 | USER | 35 | RESET GAIN | 48 | NEXT CLIP |
| 10 | HUE knob | 23 | LOOP | 36 | ADD NODE | 49 | Play backward |
| 11 | LUM MIX knob | 24 | SHIFT UP | 37 | ADD WINDOW | 50 | Play forward |
| 12 | AUTO COLOR | 25 | SHIFT DOWN | 38 | ADD KEYFRAME | 51 | Stop |

Some descriptions by others number the buttons from 8.

## Knobs

Report `06` is sixteen signed 32-bit numbers: how far each knob was turned since the last report, not where it is. The first twelve are the knobs from left to right, in the order of buttons 0 to 11, which are the same knobs pressed. The last four are always 0. Every value seen was a multiple of 360, up to about 284,000 at once. Clockwise is positive.

## Trackballs and rings

Report `05` is nine signed 32-bit numbers, also distances since the last report: x, y, and ring of the left trackball, then of the middle and the right one. Every value seen was a multiple of 4096. The balls gave up to about 827,000 at once, the rings up to about 28,000. x is positive to the left and y towards the user. `Decoder` turns both round.

Some descriptions by others skip a byte and read 24 bits, which is wrong: the first number starts right after the number of the report. A step of the left ring is `05`, eight bytes of 0, then `00 10 00 00`.

## In the app

`src/app/color_panel/color_panel.zig` turns reports into turns and presses, `src/app/color_panel/dials.zig` says which setting each knob and ring changes, and `App.panelEvent` does it. The limits are those of the sliders, which take them from `src/app/color_panel/dials.zig` too.

| Knob or ring | Changes | With SHIFT UP | With SHIFT DOWN |
|---|---|---|---|
| Y LIFT, left ring | Lift | – | – |
| Y GAMMA, middle ring | Gamma | – | – |
| Y GAIN, right ring | Gain | – | – |
| CONTRAST | Contrast | Paper grade | – |
| PIVOT | Pivot | – | – |
| MID DETAIL | Clarity | Texture | Sharpening |
| COLOR BOOST | Balance of the toning | Blending of its shadows and highlights | With *Tritone* that of its midtones |
| SHADOWS | Shadows | Toe | – |
| HIGHLIGHTS | Highlights | Shoulder, or Roll-off in color | – |
| SATURATION | Amounts of the toning, with *Tritone* of the midtones too if they have one | – | – |
| HUE | All hues of the toning, or Hue shift in color | – | – |
| LUM MIX | Exposure | – | – |
| Left ball | Hue and amount of the shadow toning | – | – |
| Middle ball | Those of the shadows and highlights together, or with *Tritone* of the midtones | Proportions of the mask | – |
| Right ball | Hue and amount of the highlight toning | Place of the mask | – |

For color film Y LIFT, Y GAMMA and Y GAIN are the cyan, magenta and yellow filters of the *Color head*, in that order. The rings and the other knobs of the grade work in color as well, and COLOR BOOST and SATURATION are the sliders of those names. MID DETAIL works as in monochrome, and HUE is *Hue shift*. CONTRAST with SHIFT UP does nothing, as color paper has no grades. The balls move the wheels of Lift, Gamma and Gain (`color.Wheel.push`), whose colors lie as on those of the toning. With a mask chosen, all of these are for the mask, and Y LIFT, Y GAMMA and Y GAIN are its lift, gamma and gain for color film too, as a mask has no filters of its own. With OFFSET on, the balls do nothing, and the left and middle rings do nothing for color film, which has a base and a range for each color.

With OFFSET on, the left ring is the film base, the middle one the range, and the right one Exposure, and the right ball moves the tints of the shadows and highlights, which is all of the picture alike. With SHIFT DOWN the middle ring straightens, the right ring punches in, the right ball moves the crop, and the middle ball tilts (`App.panelFrame`). With CURSOR on, the right ball sends mouse movements and SELECT is the button (`App.panelSelect`), so that every tool works with them.

A ball moves a tint over the plane of Oklab, turned by 90° so that the colors lie as on a vectorscope (`dials.push`), and so do the wheels in *Toning* (`wheel_color` in `shaders.metal`). *Settings › Panels* only reverses the balls for masks, as here a direction stands for a color.

Rolling a ball also moves its ring a little, by up to about 57,000 in all, and turning a ring can move the ball. `Wheel` in `src/app/color_panel/color_panel.zig` goes by the one that moves more until both have rested for half a second or the other clearly takes over. In a picture without toning a ball has to move further before it counts.

What the keys do is in `App.panelPress`, and in the [guide](guide.md#a-color-panel). The colored lights follow what the app shows, however that came about: `App.panelLights` is compared after each redraw, and sent if it changed. On other pages than *Edit* they are off, and only the two keys that lead to the grid do anything, to lead back.

While a mask is being worked on, the knobs and rings change its grade instead, which has no pivot, toe, shoulder, or toning. With SHIFT UP the rings and the middle and right ball shape the mask itself, in `App.panelShape`, by the directions on the screen. Without SHIFT UP the balls are ignored without a word then, as they are easily touched while turning a ring. A mask follows the hand, unless *Reverse them when adjusting masks* is on in *Settings › Panels*.

How far a turn goes is worked out in `Pace`. Up to 150,000 a second, 360,000 of a knob are 2% of the range of the slider. Faster turns count for more, up to 8 times as much. Those numbers come from how Resolve's *Saturation* reacted in tests by others. The numbers of a ring count five times, as brisk turns gave about 6 million a second for the knobs and 1.2 million for the rings. Those of a ball count 0.4 times, as brisk rolls gave about 15 million.

## In Resolve

What Resolve uses the controls for, from Blackmagic's guide, as people who have the panel are used to it:

- The balls set the color balance of lift, gamma, and gain, and the rings their level. The three RESET keys above reset both; with SHIFT UP only the color, with SHIFT DOWN only the level.
- Pressing a knob resets what it changes.
- OFFSET, lit green, turns the rings into temperature, tint, and exposure.
- BYPASS shows the picture without any grade, and DISABLE without the current node. Both are lit red meanwhile.
- WIPE STILL is held while the right ring moves the wipe. With CURSOR on, the right ball moves a pointer over the picture.
- Fast turns count for more than slow ones of the same length. That is up to the program, not the panel.

## Sources

- [Quick Start Guide](https://documents.blackmagicdesign.com/uk/InstallationGuides/DaVinciMicroColorPanelQSG.pdf) by Blackmagic Design, April 2024
- [xymm/davinci-resolve-micro-color-panel-protocol](https://github.com/xymm/davinci-resolve-micro-color-panel-protocol), where the bits of the colored lights come from
- [ra100/micro-color-panel-controller](https://github.com/ra100/micro-color-panel-controller) and [donutinit/esp-color-panel](https://github.com/donutinit/esp-color-panel)
