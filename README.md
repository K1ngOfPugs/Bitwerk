<p align="center">
  <img src="App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="120" alt="Bitwerk icon">
</p>

<h1 align="center">Bitwerk</h1>

<p align="center">
  Open-source VAG diagnostics and long coding for iPhone, using your OBDeleven adapter.<br>
  No account, no credits, no cloud. Everything stays on your phone.
</p>

<p align="center">
  <a href="https://github.com/K1ngOfPugs/Bitwerk/releases/latest"><b>Download the IPA</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#coding-a-control-unit">Coding guide</a> ·
  <a href="#safety">Safety</a>
</p>

<!-- screenshots -->

## What it does

| | |
|---|---|
| **Full vehicle scan** | Reads the gateway's installation list, then every control unit: identification, fault memory, coding. Works on UDS cars (MQB, MLB, MEB) and older KWP2000 / TP2.0 cars (PQ). |
| **Fault codes** | Active vs. stored, status bits, mileage and date of the last occurrence, priority, frequency, plus a built-in description database with causes and things to check. Clear per unit or for the whole car, share as text. |
| **Long coding editor** | Labelled settings with switches and drop-downs, a byte grid with per-bit toggles, hex entry, and a review screen that lists every changed bit before anything is written. |
| **Safe writes** | The current coding is read and stored in History before each write, the result is read back and verified, and any change can be restored with one tap. |
| **One-tap tweaks** | Comfort settings found in the label packs that match your control units (safety systems are never offered as tweaks). |
| **Your own labels** | Name bits as you learn them, or import label packs (Bitwerk JSON, vibesODB2 JSON, or plain text lines such as `B11 b2 Daytime running lights`). |
| **Live data** | OBD-II gauges and charts, UDS data identifiers, KWP2000 measuring blocks with graphs. Emission codes (stored, pending, permanent) and readiness reset. |
| **Adaptation** | Read and write UDS data identifiers with backup and read-back verification. |
| **Expert tools** | Security access (login codes), diagnostic sessions, routines, unit restart, raw request console (flashing services are blocked). |
| **Tools** | Coding compare, coding-to-binary table, OBDeleven backup reader (restore codings, export CSV), PR code decoder, VIN decoder, SVM code calculator, communication log. |
| **Demo car** | Try everything without an adapter: the demo speaks the real OBDeleven protocol against a simulated Golf 7 (UDS) or Golf 6 (KWP2000). |

## Supported hardware

| Adapter | Works | Notes |
|---|---|---|
| OBDeleven 3 / OBDeleven Pro | Yes | Bluetooth LE |
| OBDeleven 2nd generation ("NextGen") | Yes | Bluetooth LE |
| OBDeleven 1st generation | No | Uses classic Bluetooth (SPP), which iOS apps cannot access |

Close the OBDeleven app before connecting: the adapter accepts one connection at a time. Bitwerk only uses the adapter's diagnostic channel; it never sends firmware-update, password or configuration commands to the adapter.

## Install

Download `Bitwerk.ipa` from the [latest release](https://github.com/K1ngOfPugs/Bitwerk/releases/latest) (or from the newest successful [Build workflow run](https://github.com/K1ngOfPugs/Bitwerk/actions/workflows/build.yml), artifact `Bitwerk-ipa`). The IPA is unsigned; your sideloading tool signs it.

**LiveContainer**
1. Open LiveContainer, tap **+** and pick `Bitwerk.ipa`.
2. Launch Bitwerk from LiveContainer. When you connect the first time, iOS asks for Bluetooth access for LiveContainer; allow it.

**As a normal app** (AltStore, SideStore, Sideloadly, TrollStore, or your own signing)
1. Install `Bitwerk.ipa` with your tool of choice.
2. Allow Bluetooth access when asked.

Requires iOS 16 or newer.

## First scan

1. Plug the adapter into the OBD port (under the dashboard, driver side) and switch the ignition on.
2. In Bitwerk, tap **Connect adapter** and pick your OBDeleven.
3. Bitwerk scans the car automatically. Tap any control unit for details.

## Coding a control unit

1. **Garage › control unit › Long coding.**
2. Use **Settings** for labelled options, or **Bytes** to change any bit. Changed values are highlighted.
3. Tap **Review changes**. Check the list of changed bits, then **Write coding**.
4. Bitwerk backs up the current coding, writes the new one, reads it back and tells you if it was accepted.
5. To undo: **History › the change › Restore previous value**.

Some control units need a login code before they accept a new coding; enter it on the review screen. Some changes only take effect after switching the ignition off and on.

KWP2000 cars (PQ platform, about 2004–2014): reading works fully; writing long coding is experimental and has to be enabled in **Settings › Coding**.

## Safety

- Never scan or code while driving.
- Keep the battery above 12 V while writing (connect a charger for longer sessions).
- Label packs are community knowledge and are not verified for every car or control unit version. Review every change before writing.
- Brakes, airbags, seat belts and driver assistance are safety systems. Bitwerk warns you and asks for confirmation before writing to them; do not change what you do not understand.
- You use Bitwerk at your own risk. See [LICENSE](LICENSE).

## Build from source

The app is built in CI ([.github/workflows/build.yml](.github/workflows/build.yml)) on every push: protocol tests on Linux, an unsigned IPA on macOS, and screenshots of the demo car in the iOS simulator.

Locally (macOS, Xcode 16 or newer):

```sh
brew install xcodegen
xcodegen generate
open Bitwerk.xcodeproj
```

The protocol and diagnostics library is a plain Swift package and builds anywhere Swift runs:

```sh
swift test --package-path Packages/VAGKit
```

## How it is organised

- `Packages/VAGKit`: OBDeleven Bluetooth framing, ISO-TP/UDS and TP2.0/KWP2000 clients, VW control unit catalog, fault codes, coding model and label packs, the protocol-accurate simulator, and tests.
- `App`: the SwiftUI app (iOS 16+): Bluetooth LE link, screens, history and backups.
- `docs/PLAN.md`: architecture and protocol notes.

## Credits

Bitwerk started from [obd-tools](https://github.com/itsEzz/obd-tools) by Adrian Gast (backup converter, coding tools, PR codes). Fault code descriptions and label packs come from [vibesODB2](https://github.com/orviwan/vibesODB2). OBDeleven framing details come from [obd11-re](https://github.com/jebbadee/obd11-re). See [NOTICE](NOTICE) for licenses.

Bitwerk is an independent project. It is not affiliated with or endorsed by OBDeleven / Voltasit or the Volkswagen Group.
