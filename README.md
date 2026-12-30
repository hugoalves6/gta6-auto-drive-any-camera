# Auto Drive in Any Camera

![Auto Drive in any camera](cover.png)

GTA 6 only lets you use auto drive in the cinematic camera. This mod brings it to the other cameras: set a waypoint, press two buttons, and the game's own autopilot follows the GPS route there.

It is a single Luau script for the VISE mod loader and changes no game files.

## Install

You need VISE and game build 1.0.2.1.

1. Download `auto_drive.luau` from the [latest release](https://github.com/hugoalves6/gta6-auto-drive-any-camera/releases/latest).
2. Put it in VISE's `scripts` folder.

To uninstall, delete the file.

## Controls

| Controller | Keyboard | Action |
|---|---|---|
| D-pad down, then A | Down, then Enter | Start or stop auto drive |
| RT | W | Faster |
| LT | S | Slower |

You need a waypoint on the map and must be in the driver's seat. While auto drive is on, the pedals, handbrake and steering are blocked. Press D-pad down, then A to take the car back. It also turns itself off about two seconds after the car parks near the waypoint.

Tap D-pad down and press A within two seconds. The available buttons are shown at the bottom right, and hidden while you hold D-pad down for the game's own list. If another mod draws there too, raise `ROWS_UP` at the top of the script.

The keyboard keys are fixed.

## Speeds

| Speed | Target | Driving |
|---|---|---|
| Slow | 75% of the road's limit | Lawful |
| Normal | The road's limit | Lawful |
| Fast | 80 mph | Normal traffic behaviour |
| Reckless | The car's top speed | Aggressive: set to ignore lights, lanes and pedestrians, and may leave the road to overtake |

In the lawful speeds, the script also turns the headlights on at night.

## Known limits

- In the cinematic camera, the game's own auto drive is used instead.
- It does not react when police try to pull you over. Stop auto drive and pull over yourself.
- It is made for road vehicles. Don't use it in boats or aircraft.
- The driving flags use GTA V's meanings, which are only partly confirmed for GTA 6.

## Development

`auto_drive_test.luau` runs the script against a fake game. You need the [Luau](https://github.com/luau-lang/luau/releases) command-line tool:

```sh
sed '/^--INSERT/r auto_drive.luau' auto_drive_test.luau > run.luau && luau run.luau
```

`6mods.json` is the manifest for gta6-mods.io. To build the package, zip it together with `auto_drive.luau`.

## License

[MIT](LICENSE)
