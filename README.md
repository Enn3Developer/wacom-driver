# wacom-driver

<p align="center">
  <a href="https://github.com/cadenburleson/wacom-driver/releases/latest/download/WacomDriver.dmg"><img src="docs/icon.png" width="128" alt="WacomDriver icon"></a>
</p>
<h2 align="center"><a href="https://github.com/cadenburleson/wacom-driver/releases/latest/download/WacomDriver.dmg">Download WacomDriver</a></h2>
<p align="center">
  For macOS 13 or later. Open the download and drag WacomDriver to Applications;
  <a href="#install">Install</a> has the full steps.
</p>

An open-source macOS driver for Wacom's 2015 Intuos pen tablets, written after Wacom's own
driver kept crashing on macOS 27.

It reads the tablet's raw USB reports and posts the pen as real tablet events, so apps get
absolute positioning, pressure and eraser detection. It runs entirely in user space: no
kernel or system extension and no network access. The only thing sent to the tablet is the
switch out of mouse emulation, which it forgets when unplugged.

This is an unofficial project and is not affiliated with or endorsed by Wacom. "Wacom" and
"Intuos" are trademarks of Wacom Co., Ltd.

## Supported tablets

| USB ID | Tablet | Status |
| --- | --- | --- |
| `056a:033b` | Intuos Draw S (CTL-490) | tested |
| `056a:033c` | Intuos Art S (CTH-490) | untested, pen only |
| `056a:033d` | Intuos Draw M (CTL-690) | untested |
| `056a:033e` | Intuos Art M (CTH-690) | untested, pen only |

To find your tablet's ID, hold Option and choose Apple menu → System Information → USB, or
run `system_profiler SPUSBDataType`. Other Wacom tablets use different report formats and
will be ignored; see [Other tablets](#other-tablets).

Requires macOS 13 or later. Tested on Apple silicon with macOS 27; the Intel build is
untested.

## Install

1. Uninstall Wacom's own driver if you have it (Wacom Tablet Utility → Uninstall), or the two
   will fight over the tablet.
2. Download
   [WacomDriver.dmg](https://github.com/cadenburleson/wacom-driver/releases/latest/download/WacomDriver.dmg)
   and open it.
3. Drag **WacomDriver** onto the Applications folder next to it, then open it from Applications.
4. When macOS asks, turn on **WacomDriver** in System Settings → Privacy & Security →
   Accessibility. The driver needs this to move the cursor.

The driver then runs in the background and starts whenever you log in; opening the app again
shows its settings. To update, replace the app with the new version and open it once. To
uninstall, open the app and choose **Uninstall…**, then move it to the Trash and replug the
tablet.

### With an AI assistant

If you use a coding assistant such as Claude Code, it can do the setup for you, and add
support for a tablet that is not on the list. Give it this:

> Clone https://github.com/cadenburleson/wacom-driver, read AGENTS.md, and set the driver up
> for my Wacom tablet. If my tablet is not supported yet, follow the guide to add it.

[AGENTS.md](AGENTS.md) tells it how the driver works, how to decode a new tablet, and which
steps it needs you for.

## Settings

Open WacomDriver to change how the tablet behaves.

<img src="docs/settings.png" width="480" alt="The WacomDriver settings window">

- **Tablet buttons:** press a button on the tablet and its row lights up, so you can tell
  which is which. Click a row's shortcut and type the keys you want. Pressing and releasing
  a modifier key on its own (Shift, say) makes the button hold that modifier while it is down.
- **Pen:** *Tip feel* sets how hard you have to press: soft needs less force for the same
  line, firm needs more. Each side switch can be a right click, a middle click, scroll,
  eraser or nothing. With *Scroll*, hold the switch and drag the pen: the content follows it.
  With *Eraser*, the pen erases while you hold it, since the Intuos pen has no eraser end.
- **Mapping:** which display the tablet covers, or all of them, and *Left-handed* for using
  the tablet rotated 180°.

Changes apply straight away.

The window edits `~/.config/wacom-driver/config.json`, which also holds two settings that
have no control yet, `keepAspect` and `tipThreshold`. Defaults:

```json
{
  "displayUUID": null,
  "leftHanded": false,
  "keepAspect": true,
  "pressureGamma": 1.0,
  "tipThreshold": 0.02,
  "penButtons": ["right", "middle"],
  "expressKeys": ["cmd+z", "cmd+shift+z", "[", "]"]
}
```

- `displayUUID`: which screen the tablet maps to, by its UUID, or `"all"` for the whole
  desktop. Unset, or naming a display that is unplugged, means the main display. Older files
  used `display`, a position in the display list; it is still read when `displayUUID` is unset.
- `leftHanded`: rotate the tablet 180°.
- `keepAspect`: use only the part of the tablet that matches the screen's shape, so circles
  stay round.
- `pressureGamma`: below 1 makes the pen softer, above 1 firmer. The slider runs from 0.4
  to 2.5.
- `tipThreshold`: how hard the tip must press, from 0 to 1, before it counts as a click.
- `penButtons`: lower and upper side switch; `"right"`, `"middle"`, `"scroll"`, `"eraser"` or
  `"none"`. The Intuos pen has no eraser end, so `"eraser"` makes the pen act as one while the
  switch is held: apps that switch tools on the eraser (Krita, Photoshop and the like) do so.
- `expressKeys`: the tablet's four buttons. Each is a key combination (`"cmd+shift+z"`,
  `"space"`) or bare modifiers (`"shift"`) that are held while the button is down. Characters
  mean what they type on your keyboard layout, so `"cmd+z"` presses whichever key types z, and
  `"["` on an Italian keyboard sends ⌥è. Switching layouts updates the bindings.

A value of the wrong type is ignored on its own and the rest of the file still applies. If the
file is not valid JSON at all, the settings window copies it to `config.json.bad` before
saving over it.

After editing the file by hand, open WacomDriver to apply it.

## Build from source

Needs Xcode or its command line tools.

```sh
git clone https://github.com/cadenburleson/wacom-driver.git
cd wacom-driver
scripts/install.sh
```

This builds `WacomDriver.app`, copies it to `~/Applications` and starts it;
`scripts/uninstall.sh` reverses that. Until the tablet is replugged it stays in pen mode, so
it does nothing while no driver is running. Without a Developer ID certificate the app is signed
ad hoc, and macOS asks for Accessibility again after every rebuild. To avoid that, create a
self-signed code signing certificate named `WacomDriver Local Signing` in your login keychain
(Keychain Access → Certificate Assistant → Create a Certificate, type Code Signing);
`scripts/build-app.sh` signs with it when it is there, and the grant then survives rebuilds.

`sudo scripts/remove-official-driver.sh` removes Wacom's driver if its own uninstaller is
missing or broken.

## Troubleshooting

- **The pen does nothing:** check that WacomDriver is turned on under Accessibility, then
  open the app again to restart the driver.
- **The pen only works as a basic mouse, with no pressure:** the driver is not running. Open
  the app.
- **Logs:** `~/Library/Logs/wacom-driver.log`.
- **Raw reports:** from a source checkout, `swift run wacom-driver --dump` prints what a
  supported tablet sends and how the driver decodes it.

## Other tablets

Each Wacom family has its own report format, so a new tablet needs its own decoder. If you
have one and want it supported, open an issue with the tablet's model and USB ID. The 2013
Intuos and Bamboo tablets are the closest relatives and the likeliest to be added.

## Credits and license

The report layout was worked out from the Linux kernel's Wacom driver
(`drivers/hid/wacom_wac.c`).

Licensed under the GNU General Public License, version 2 or (at your option) any later
version. See [LICENSE](LICENSE).
