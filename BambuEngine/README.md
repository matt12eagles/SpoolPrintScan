# BambuEngine

Saves Bambu Studio projects (.3mf) on the iPhone and slices them for printing, with Bambu Studio's own engine. Nothing is sent to a server.

```swift
import BambuEngine

let warnings = try await BambuEngine.saveProject(
    points: points,                 // [SIMD3<Float>], mm, Z up
    triangles: triangles,           // [SIMD3<UInt32>]
    triangleColors: triangleColors, // [UInt8], one per triangle, counting from 0
    colors: ["#E16E0E", "#250A09"], // up to 16
    printer: "P1S",                 // from BambuEngine.printers
    nozzle: "0.4",                  // from BambuEngine.nozzles
    material: .petg,                // .pla if left out
    supports: true,                 // tree supports for parts in mid-air; false if left out
    name: "Figure",
    pictures: BambuPictures(plate: png), // optional PNG files, 512 x 512
    to: outputURL)
```

It throws `BambuEngineError` with a readable message. Each color becomes one filament with the settings of Bambu PLA Basic or, for `.petg`, Generic PETG, and the printer's default 0.4 mm (or other nozzle) print profile is used. A model that would touch the purge tower is moved aside.

`supports: true` sets "Enable support" with the type tree(auto), as if it was switched on in Bambu Studio, where it shows as a changed setting. The supports themselves are made when the project is sliced. They can stand outside the model, so the model then keeps 5 mm and a tenth of its height (at most 25 mm) more from the purge tower. If the plate has less than half of that to spare, a warning says so. This is a rule of thumb: Bambu Studio's tree supports don't know about the purge tower, and those of a tall model can now and then lean out further.

## Slicing

```swift
let print = try await BambuEngine.slice(points: points, triangles: triangles, triangleColors: triangleColors, colors: colors,
                                        printer: "P1S", supports: false, name: "Figure", to: gcode3mfURL) { percent in }
// print.time, print.grams, print.layers, print.needsSupports
```

It takes the same input and writes a `.gcode.3mf`: the file the desktop app sends to a printer, with the G-code, the filaments, the time, the weight and pictures, but without the model. `needsSupports` is true when supports were off and Bambu's slicer found parts in mid-air. Cancelling the task stops the slicer. For printers with several nozzles, the engine decides which color goes to which nozzle so that the least is flushed, as Bambu Studio does by default, counting on one AMS with four rolls for each nozzle. It slices for the textured plate.

The steps follow the desktop app (`Plater::send_gcode`, `PartPlateList::store_to_3mf_structure`). It refuses a print that the engine's own checks reject, such as one that leaves the plate. The pictures are drawn by our own code in `Engine/api`, because the desktop app draws them with OpenGL.

## What is in here

- `BambuEngineCore.xcframework`: the engine for iPhone and simulator (both arm64, iOS 17 and later), without symbols. Only two C functions, `bp_save_project` and `bp_slice_project`, are visible from outside.
- `Sources/BambuEngine`: the Swift function, and in `Resources/engine` the printer, print and filament profiles for 16 printers with four nozzles each
- `Engine`: our C and C++ sources, the patches, and `rebuild.sh`
- `Tests`: run them on an iPhone simulator

## Where the source comes from

- Bambu Studio 02.09.02.62, https://github.com/bambulab/BambuStudio, tag `v02.09.02.62`, commit `23a33758933e712c6041e1f8f135f7d6b50004aa`. Its source is not changed.
- Boost, oneTBB, CGAL, cereal, NLopt, libpng and libnoise from the addresses in `Engine/rebuild.sh`, in the versions Bambu Studio uses. Bambu's own patches for CGAL, Boost and libpng are applied, and one fix from https://github.com/h3ckman/OrcaCore that lets a newer CMake configure Boost. All are in `Engine/patches`.
- `Engine/shim` and `Engine/stubs` are ours. They replace what iOS doesn't have and answer for the parts left out: STEP, SVG and glTF import, 3D text, texture painting, resin hollowing, post-processing scripts and the desktop log.
- `Engine/api` is ours too. Its rules for flushing volumes, nozzles and the purge tower are rewritten from Bambu Studio's desktop code.

To rebuild the engine and the profiles, with Xcode installed:

```bash
Engine/rebuild.sh <an empty folder for downloads and build files>
```

## License

GNU Affero General Public License, version 3: see `LICENSE`. An app that contains this package has to be offered under the same license, with its source. The parts inside and their terms are listed in `Licenses/README.md`.
