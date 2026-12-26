"""Writes the home screen's dinosaur as a colored model, for the App Store pictures.

    pip install bpy; python sample.py OUTPUT.txt

One line per point (v x y z red green blue, in mm) and per triangle (f a b c, counted from 0).
"""
import os, sys

file = os.path.abspath(sys.argv[1])
# render.py draws everything it is not told to leave out, so ask it for nothing and borrow its parts.
sys.argv = ["render.py", os.path.dirname(file), "nothing"]
from render import bpy, dinosaur, reset

SIZE = 26  # millimeters for each of Blender's units

reset(64, 64, (0, 0, 0.9), 8, 10, 10)
body, plates, eyes = dinosaur()
less = body.modifiers.new("d", "DECIMATE")
bpy.context.view_layer.update()
less.ratio = min(1, 16000 / max(1, len(body.evaluated_get(bpy.context.evaluated_depsgraph_get()).data.polygons)))
bpy.context.view_layer.update()

lines, count = [], 0
for o, color in [(body, "0 134 214")] + [(o, "244 238 42") for o in plates] + [(o, "20 20 22") for o, _ in eyes]:
    o = o.evaluated_get(bpy.context.evaluated_depsgraph_get())
    mesh, place = o.to_mesh(), o.matrix_world
    mesh.calc_loop_triangles()
    lines += ["v %.3f %.3f %.3f %s" % (*(place @ v.co * SIZE), color) for v in mesh.vertices]
    lines += ["f %d %d %d" % tuple(v + count for v in t.vertices) for t in mesh.loop_triangles]
    count += len(mesh.vertices)
with open(file, "w") as f:
    f.write("\n".join(lines) + "\n")
print(count, "points")
