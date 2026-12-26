"""Joins the license files of everything in the app into the text its About page shows.

Run from the repository's root after adding or updating a part: python3 Art/licenses.py
"""
from pathlib import Path

root = Path(__file__).resolve().parent.parent
parts = [("SpoolPrintScan and Bambu Studio's engine (AGPL-3.0)", root / "LICENSE"),
         ("Mbed TLS 3.6.8 (used under Apache-2.0)", root / "FilamentCore/Sources/CMbedTLS/LICENSE"),
         ("The parts of the engine", root / "BambuEngine/Licenses/README.md")]
parts.append(("Depth Anything V2 Small (Apache-2.0)", root / "Art/DepthAnythingV2.txt"))
parts += [(file.stem, file) for file in sorted((root / "BambuEngine/Licenses").glob("*.txt"), key=lambda f: f.name.lower())]
text = "\n\n".join(f"{'=' * 60}\n{title}\n{'=' * 60}\n\n{file.read_text(encoding='utf-8', errors='replace').strip()}" for title, file in parts)
(root / "App/BambuHelper/Licenses.txt").write_text(text + "\n", encoding="utf-8")
print(len(parts), "licenses,", len(text), "characters")
