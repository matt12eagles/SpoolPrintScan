# SpoolPrintScan

An iPhone app that finds filament orders in your email, keeps a shelf of the colors you own, suggests what to print and buy, and turns models and object scans into files for Bambu Studio.

- `App/`: the iPhone app (SwiftUI, iOS 17 or later).
- `FilamentCore/`: reads order emails, talks to mail servers and the printer, and keeps the shelf. Runs and tests without an iPhone.
- `BambuEngine/`: the part of Bambu Studio that saves projects and slices them, compiled for the iPhone. Its own folder names the version and the notices.

## Put it on your iPhone

You need a Mac with Xcode 16 or later.

1. Double-click `Update on this Mac.command`. It gets the newest version, rebuilds the engine when its code has changed, and opens the project in Xcode.
2. Select the BambuHelper target (the project's older name), open Signing & Capabilities, and choose your Apple account as the team. Change the bundle identifier to one of your own.
3. Connect the iPhone, choose it at the top of the window, and press Run.

With a free Apple account the app stops opening after 7 days. Run it from Xcode again to renew it; the shelf is kept.

## Connect mail

The app needs an app password for each account, not your normal password.

- Gmail: https://myaccount.google.com/apppasswords (needs 2-Step Verification)
- iCloud Mail: App-Specific Passwords at https://account.apple.com

The app opens mailboxes read-only, reads order emails on the phone and sends nothing anywhere else.

## Send to the printer

Works with Bambu Lab printers in their normal cloud mode, so Bambu Handy keeps working. All 16 current models are built in, but only the P1S has been tried on a real printer. The iPhone has to be on the printer's Wi-Fi.

1. In the app, tap Send to my printer on a model. The app looks for the printer on your Wi-Fi.
2. Type in the access code once. The app shows where to find it on your model.
3. When the file is on the printer, open Files, then Model, in the printer's settings in Bambu Handy, and start it there.

The app slices on the iPhone and puts a `.gcode.3mf` on the printer's microSD card or USB stick over FTPS. It has no code to start, stop or change a print, because Bambu only allows that for its own apps. It remembers the printer's certificate and sends the access code to no other machine.

## Sharpen details

Scans can be sharpened with Depth Anything V2 Small, which isn't in this repository because of its size (49 MB). Put `DepthAnythingV2Small_1064x616_F16.mlpackage` in `App/BambuHelper/Models/` before building. Without it the app leaves the button out.

## Test

    swift test --package-path FilamentCore

Set `PRINTER_PORT` and `PRINTER_CODE` to also test sending against an FTPS server on this computer (user `bblp`, implicit TLS, session reuse required).

## TestFlight

`scripts/testflight.sh TEAMID --upload` builds the app for the store with the paid Apple team and sends it to App Store Connect. Without `--upload` it only builds and checks. Raise `CURRENT_PROJECT_VERSION` for every upload.

Run `python3 Art/licenses.py` after adding or updating a part. It writes the license texts that the app shows.

The compiled engine in `BambuEngine/BambuEngineCore.xcframework` can be older than its source. `BambuEngine/Engine/rebuild.sh` builds it again.

## Help and privacy

Questions, problems and prints on a model nobody has tried yet are welcome under [Issues](https://github.com/matt12eagles/SpoolPrintScan/issues). Issues are public, so leave out access codes, email addresses and order details. The [privacy policy](docs/privacy.md) says what the app does with your data.

## License

The app contains Bambu Studio's engine and color list, so all of this code is under AGPL-3.0, see `LICENSE`. The notices of the parts are in `App/BambuHelper/Licenses.txt` and `BambuEngine/Licenses/`. An independent app, not made or approved by Bambu Lab or Thingiverse. It comes without a warranty: stay with the first print on your printer.
