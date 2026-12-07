# Bitwerk — build plan & status

Goal: a feature-rich VAG (VW/Audi/Seat/Škoda) diagnostics & coding app for iOS, compatible with the
OBDeleven adapter (2nd gen / Pro 3, BLE), delivered as an unsigned IPA built by GitHub Actions
(public repo), sideloadable in LiveContainer or as a normal app. Long coding read/write with a sleek UI.

## Architecture

- `Packages/VAGKit` — pure Swift (Foundation only, builds/tests on Linux):
  - `Core` hex, CRC16, errors/NRC, async serial gate, logging
  - `Adapter/OBDeleven` wire codec (XOR key + CRC16/XMODEM + 0F..04 SLIP), reply parser, command engine
  - `Adapter/ELM327` ELM327/STN text protocol (UDS over ISO-TP)
  - `Protocols` DiagnosticInterface, UDS client, KWP2000 (TP2.0) client, OBD-II
  - `VAG` control unit catalog (CAN ids), identification, DTC model/decoder, gateway installation list (DID 2A26), VIN decoder, measuring-block formulas
  - `Coding` long coding model, label packs, tweaks
  - `Tools` SVM XOR, PR codes, coding compare, OBDeleven backup parser
  - `Simulator` virtual car + simulated OBDeleven device (loopback) for demo mode & e2e tests
- `App` — SwiftUI iOS 16+ app (CoreBluetooth link, screens), XcodeGen `project.yml`
- `.github/workflows/build.yml` — Linux `swift test`, macOS unsigned IPA, simulator screenshots, release upload

## Protocol facts (sources: obd11-re REPORT/GEN1-PROTOCOL (CC0/MIT), OBDLevelControl README (facts only))

- BLE service FFE0 / char FFE1 (write + notify); FFE3/FFE4 = firmware (never touch). 20-byte writes.
- Frame: `0F` + escape(key, payload^rotating key, CRC16-XMODEM LE) + `04`; escape 04/05/0F with 05.
- Commands: `08` gen, `10` version, `11` serial, `12` cpu id, `15` voltage, `1C` full version,
  `20 pp` protocol (02 ISO-TP, 03 TP2.0), `22 00 <rx LE32>` / `22 01 <tx LE32>` (TP2.0: `22 00 <addr>`),
  `21 <len LE16> <payload>` → `21 00` ACK then `21 00 <len LE16> <data>`; `21 FE` not connected, `21 01` timeout.
- KWP over TP2.0: payload prefixed with 2-byte BE length; reply carries the same prefix.
- VW UDS ids: response = request + 0x6A (VW block 0x700..0x7BF), +8 for 0x7E0..0x7E7.
- Gateway (0x710) DID 2A26 = installation list bitmap, bit n → request id 0x700+n.
- DTC extended data rec 01 = priority, occurrences; rec 02 = aging, mileage u24, time ind., timestamp.

## Status

- [ ] VAGKit core + tests (Linux docker)
- [ ] Simulator + e2e tests
- [ ] iOS app UI
- [ ] CI: IPA + screenshots + release
- [ ] README, licenses, attribution
