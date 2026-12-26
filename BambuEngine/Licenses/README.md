# What is inside BambuEngineCore

The whole engine is used under the GNU Affero General Public License, version 3 (`../LICENSE`). The parts keep their own terms:

| Part | Version | License | Text |
|---|---|---|---|
| Bambu Studio's `libslic3r` and its BBL profiles, based on PrusaSlicer by Prusa Research and Slic3r by Alessandro Ranellucci | 02.09.02.62 | AGPL-3.0 | `../LICENSE` |
| Purge tower, flushing and size rules in `Engine/api/bambu_project.cpp`, rewritten from Bambu Studio's desktop code | 02.09.02.62 | AGPL-3.0 | `../LICENSE` |
| `Engine/patches`: four patches from Bambu Studio, and one CMake fix from OrcaCore, an OrcaSlicer fork | | AGPL-3.0 | `../LICENSE` |
| CGAL | 5.4 | GPL-3.0-or-later and LGPL-3.0-or-later, by package | `cgal.txt`, `GPL-3.0.txt`, `LGPL-3.0.txt` |
| mcut, with parts of CDT | in Bambu Studio | GPL-3.0 | `mcut.txt`, `GPL-3.0.txt`, `MPL-2.0.txt` |
| ADMesh | in Bambu Studio | GPL-2.0-or-later | `admesh.txt`, `GPL-2.0.txt` |
| libnest2d | in Bambu Studio | see the text | `libnest2d.txt` |
| NLopt | 2.5.0 | LGPL and MIT, by part | `nlopt.txt` |
| libnoise | 1.0.0 (Bambu's copy) | LGPL-2.1 | `libnoise-LGPL-2.1.txt` |
| libigl | in Bambu Studio | MPL-2.0 | `libigl.txt`, `MPL-2.0.txt` |
| Eigen | in Bambu Studio | MPL-2.0 | `eigen.txt`, `MPL-2.0.txt` |
| Boost, Clipper, Clipper2 | 1.84.0; in Bambu Studio | BSL-1.0 | `boost-and-clipper-BSL-1.0.txt` |
| oneTBB | 2021.5.0 | Apache-2.0 | `onetbb-Apache-2.0.txt` |
| cereal | 1.3.0 | BSD-3-Clause | `cereal.txt` |
| Expat | in Bambu Studio | MIT | `expat.txt` |
| libpng | 1.6.35 | libpng | `libpng.txt` |
| qhull | in Bambu Studio | Qhull | `qhull.txt` |
| miniz, semver.c, nlohmann/json, unordered_dense, fast_float | in Bambu Studio | MIT (fast_float: see the text) | `miniz.txt`, `semver.txt`, `nlohmann-json.txt`, `unordered_dense.txt`, `fast_float.txt` |
| GLU libtess | in Bambu Studio | SGI Free Software License B 2.0 | `glu-libtess.txt` |
| NanoSVG | in Bambu Studio | zlib | `nanosvg.txt` |
| Anti-Grain Geometry | in Bambu Studio | see the text | `agg.txt` |

zlib and the C++ library come from iOS.
