"""Draws the app icon with Blender: the home screen's dinosaur, half scan and half print.

    pip install bpy; python icon.py OUTPUT.png [size]
    python icon.py OUTPUT.png wide      the whole dinosaur, for the top of the Scan tab
"""
import math, os, sys

file, wide = os.path.abspath(sys.argv[1]), sys.argv[2:] == ["wide"]
size = int(sys.argv[2]) if len(sys.argv) > 2 and not wide else 1024
# render.py draws everything it is not told to leave out, so ask it for nothing and borrow its parts.
sys.argv = ["render.py", os.path.dirname(file), "nothing"]
from render import bpy, dinosaur, material, reset, Vector

SPLIT = 0.47 if wide else 0.455  # where the scan ends and the print begins, across the picture


def linear(code):
    parts = [int(code[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    return tuple(c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in parts)


def half(m, left):
    """Makes a material see-through on the other half of the picture."""
    n, l = m.node_tree.nodes, m.node_tree.links
    where, split, side = n.new("ShaderNodeTexCoord"), n.new("ShaderNodeSeparateXYZ"), n.new("ShaderNodeMath")
    clear, mix = n.new("ShaderNodeBsdfTransparent"), n.new("ShaderNodeMixShader")
    side.operation = "LESS_THAN" if left else "GREATER_THAN"
    side.inputs[1].default_value = SPLIT
    l.new(where.outputs["Window"], split.inputs[0]); l.new(split.outputs["X"], side.inputs[0]); l.new(side.outputs[0], mix.inputs[0])
    l.new(clear.outputs[0], mix.inputs[1]); l.new(n["Principled BSDF"].outputs[0], mix.inputs[2])
    l.new(mix.outputs[0], n["Material Output"].inputs["Surface"])
    return m


def paint(o, m):
    o.data.materials.clear(); o.data.materials.append(m)


reset(*((1200, 720, (0.05, 0, 0.98)) if wide else (size, size, (0.16, 0, 1.0))), 12, 8, 14)
s = bpy.context.scene
s.render.film_transparent = False
s.render.image_settings.color_mode = "RGB"  # an App Store icon can't have see-through parts
s.cycles.transparent_max_bounces = 64
s.camera.data.type, s.camera.data.ortho_scale = "ORTHO", 4.1 if wide else 2.42
s.world.node_tree.nodes["Background"].inputs[1].default_value = 0.55
bpy.data.objects.remove(bpy.data.objects["floor"])
for o in [o for o in s.collection.objects if o.type == "LIGHT"]:
    bpy.data.objects.remove(o)
for place, power, wide in [((-4, -6, 6), 620, 2.5), ((5, -6, -1), 90, 4)]:
    light = bpy.data.objects.new("light", bpy.data.lights.new("light", "AREA"))
    light.data.energy, light.data.size, light.location = power, wide, place
    light.rotation_euler = (-Vector(place)).to_track_quat("-Z", "Y").to_euler()
    s.collection.objects.link(light)
bpy.ops.mesh.primitive_plane_add(size=60, location=(0, 1.3, 0), rotation=(math.pi / 2, 0, 0))
paint(bpy.context.object, material(linear("FF8A14"), 1, specular=0))

body, plates, eyes = dinosaur()
paint(body, half(material(linear("0086D6"), 0.35, 0.05), False))
for at, o in enumerate(plates):
    o.scale.y = 1 + 0.09 * (at % 3)  # plates that overlap must not share a face
    paint(o, half(material(linear("FFE14A"), 0.4), False))
for o, m in eyes:
    o.scale = (1.35,) * 3
    paint(o, m)

net, net_plates, net_eyes = dinosaur()
for o, _ in net_eyes:
    bpy.data.objects.remove(o)
fewer = net.modifiers.new("d", "DECIMATE"); fewer.ratio = 0.012
white = half(material((1, 1, 1), 1, specular=0), True)
for o in [net] + net_plates:
    w = o.modifiers.new("w", "WIREFRAME"); w.thickness, w.use_replace = 0.032, True
    paint(o, white)

s.render.filepath = file
bpy.ops.render.render(write_still=True)
