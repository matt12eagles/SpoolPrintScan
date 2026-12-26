"""Draws the app's rolls and printed objects with Blender, in white, so the app can tint them with any filament color.

    pip install bpy; python render.py OUTPUT_FOLDER [name ...]

Each picture becomes one opaque file with tiles side by side. The first tile is everything that keeps its own gray, with the
shadow. The others are the tintable zones. Red holds the brightness, green the highlights and blue how solid each spot is.
"""
import math, os, sys
import bpy
import bmesh  # only exists once bpy is loaded
import numpy as np
from mathutils import Vector, noise

out, only = os.path.abspath(sys.argv[1]), sys.argv[2:]
os.makedirs(out, exist_ok=True)


def reset(width, height, target, distance, elevation, turn, lens=70):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    s = bpy.context.scene
    s.render.engine = "CYCLES"
    s.cycles.device = "CPU"
    s.cycles.samples = int(os.environ.get("SAMPLES", 48))
    s.cycles.use_denoising = True
    s.cycles.max_bounces = 5
    s.render.film_transparent = True
    s.render.resolution_x, s.render.resolution_y = width, height
    s.view_settings.view_transform = "Standard"
    s.render.image_settings.file_format = "PNG"
    s.render.image_settings.color_mode = "RGBA"
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
    cam.data.lens = lens
    e, t = math.radians(elevation), math.radians(turn)
    cam.location = Vector(target) + distance * Vector((math.sin(t) * math.cos(e), -math.cos(t) * math.cos(e), math.sin(e)))
    cam.rotation_euler = (Vector(target) - cam.location).to_track_quat("-Z", "Y").to_euler()
    s.collection.objects.link(cam)
    s.camera = cam
    s.world = bpy.data.worlds.new("w")
    s.world.use_nodes = True
    s.world.node_tree.nodes["Background"].inputs[0].default_value = (1, 1, 1, 1)
    s.world.node_tree.nodes["Background"].inputs[1].default_value = 0.42
    for place, power, size in [((-3, -4, 6), 330, 2.2), ((5, -3, 3), 90, 3), ((1, 5, 4), 120, 2)]:
        light = bpy.data.objects.new("light", bpy.data.lights.new("light", "AREA"))
        light.data.energy, light.data.size, light.location = power, size, place
        light.rotation_euler = (-Vector(place)).to_track_quat("-Z", "Y").to_euler()
        s.collection.objects.link(light)
    bpy.ops.mesh.primitive_plane_add(size=40)
    floor = bpy.context.object
    floor.is_shadow_catcher = True
    floor.name = "floor"


def material(color, rough=0.4, lines=0.0, metal=0.0, specular=0.5):
    m = bpy.data.materials.new("m")
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1)
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal
    b.inputs["Specular IOR Level"].default_value = specular
    if lines:
        # The layers of a print: fine ridges, one above the other.
        n, l = m.node_tree.nodes, m.node_tree.links
        where, split, times, wave, bump = n.new("ShaderNodeNewGeometry"), n.new("ShaderNodeSeparateXYZ"), n.new("ShaderNodeMath"), n.new("ShaderNodeMath"), n.new("ShaderNodeBump")
        times.operation, wave.operation = "MULTIPLY", "SINE"
        times.inputs[1].default_value = 2 * math.pi / lines
        bump.inputs["Strength"].default_value = 0.22
        bump.inputs["Distance"].default_value = lines * 0.35
        l.new(where.outputs["Position"], split.inputs[0]); l.new(split.outputs["Z"], times.inputs[0]); l.new(times.outputs[0], wave.inputs[0])
        l.new(wave.outputs[0], bump.inputs["Height"]); l.new(bump.outputs[0], b.inputs["Normal"])
    return m


def add(name, points, faces, smooth=True):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(points, [], faces)
    o = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(o)
    if smooth:
        mesh.shade_smooth()
    return o


def lathe(name, profile, sides=128, shape=lambda r, a, z: (r, a), smooth=True):
    """Spins (radius, height) pairs around the z axis."""
    points, faces = [], []
    for r, z in profile:
        for i in range(sides):
            rr, a = shape(r, 2 * math.pi * i / sides, z)
            points.append((rr * math.cos(a), rr * math.sin(a), z))
    for k in range(len(profile) - 1):
        for i in range(sides):
            j = (i + 1) % sides
            faces.append((k * sides + i, k * sides + j, (k + 1) * sides + j, (k + 1) * sides + i))
    return add(name, points, faces, smooth)


def blob(name, balls, voxel=0.02):
    """Joins spheres and tapered limbs into one smooth body. Each ball is (x, y, z, radius)."""
    parts = []
    for x, y, z, r in balls:
        bpy.ops.mesh.primitive_uv_sphere_add(segments=32, ring_count=16, radius=r, location=(x, y, z))
        parts.append(bpy.context.object)
    with bpy.context.temp_override(active_object=parts[0], selected_editable_objects=parts, selected_objects=parts):
        bpy.ops.object.join()
    o = parts[0]
    o.name = name
    remesh = o.modifiers.new("r", "REMESH")
    remesh.mode, remesh.voxel_size, remesh.use_smooth_shade = "VOXEL", voxel, True
    soften = o.modifiers.new("s", "SMOOTH")
    soften.factor, soften.iterations = 0.5, 14
    return o


def limb(a, b, ra, rb, steps=14):
    return [tuple(a[k] + (b[k] - a[k]) * i / steps for k in range(3)) + (ra + (rb - ra) * i / steps,) for i in range(steps + 1)]


def path(points, steps=9):
    balls = []
    for p, q in zip(points, points[1:]):
        balls += limb(p[:3], q[:3], p[3], q[3], steps)
    return balls


def shoot(name, zones, rest, lines=0.022, rough=0.38):
    """Renders each zone alone, with everything else cut out of the picture."""
    s = bpy.context.scene
    floor = bpy.data.objects["floor"]
    everything = [o for group in zones for o in group] + [o for o, _ in rest]
    def picture(file, shown, floor_on):
        for o in everything:
            o.is_holdout = o not in shown
        floor.hide_render = not floor_on
        s.render.filepath = os.path.join(out, file + ".png")
        bpy.ops.render.render(write_still=True)
    for o, m in rest:
        o.data.materials.clear(); o.data.materials.append(m)
    white = [material((0.8, 0.8, 0.8), 1, lines, specular=0)] * len(zones)
    gloss = material((0, 0, 0), rough, lines)
    def paint(which):
        for at, group in enumerate(zones):
            for o in group:
                o.data.materials.clear(); o.data.materials.append(which if which else white[at])
    paint(None)
    picture(name + "-rest", [o for o, _ in rest], True)
    for at, group in enumerate(zones):
        picture(f"{name}-{at + 1}", group, False)
    paint(gloss)
    for at, group in enumerate(zones):
        picture(f"{name}-{at + 1}-gloss", group, False)
    pack(name, len(zones))


def read(file):
    image = bpy.data.images.load(os.path.join(out, file + ".png"))
    image.colorspace_settings.name = "Non-Color"
    data = np.array(image.pixels[:], dtype=np.float32).reshape(image.size[1], image.size[0], 4)
    os.remove(os.path.join(out, file + ".png"))
    return data


def pack(name, zones, wire=False):
    if wire:
        tiles = [read(name)]
    else:
        tiles = [read(name + "-rest")]
        for at in range(zones):
            tiles.append(np.dstack([read(f"{name}-{at + 1}"), read(f"{name}-{at + 1}-gloss")[..., 0]]))
    height, width = tiles[0].shape[:2]
    solid = np.clip(sum(t[..., 3] for t in tiles[1:]), 0, 1) if len(tiles) > 1 else 0
    packed = []
    for at, t in enumerate(tiles):
        alpha = t[..., 3].copy()
        if at == 0 and not wire:
            # The shadow fades out before the edge of the picture. It is the part that is black and see-through.
            x, y = np.meshgrid(np.linspace(-1, 1, width), np.linspace(-1, 1, height))
            edge = np.clip((1 - np.maximum(abs(x), abs(y))) / 0.35, 0, 1)
            shadow = (alpha < 0.75) & (t[..., 0] < 0.05) & (solid < 0.02)
            alpha = np.where(shadow, np.clip(alpha - 0.05, 0, 1) * edge ** 1.5, alpha)
        packed.append(np.dstack([t[..., 0], t[..., 4] if t.shape[2] > 4 else 0 * alpha, alpha, 0 * alpha + 1]))
    whole = np.concatenate(packed, axis=1)
    image = bpy.data.images.new(name, whole.shape[1], height)
    image.colorspace_settings.name = "Non-Color"
    image.pixels = whole.astype(np.float32).ravel()
    image.file_format, image.filepath_raw = "PNG", os.path.join(out, name + ".png")
    image.save()


def want(name):
    return not only or name in only


# A roll standing on its edge, seen a little from the side.
def spool(left):
    reset(420, 520, (0, 0, 0.98), 7.2, 9, 32)
    bpy.context.scene.camera.data.lens = 92
    dark = material((0.045, 0.052, 0.058), 0.42)
    parts, half = [], 0.33
    for side in (-1, 1):
        x = side * half
        rings, n = [], 144
        # A flange with six windows, as a flat ring of cells with some left out, then given a thickness.
        radii = [0.27, 0.36, 0.46, 0.6, 0.74, 0.84, 0.93, 1.0]
        points = [(x, r * math.cos(2 * math.pi * i / n), r * math.sin(2 * math.pi * i / n) + 1) for r in radii for i in range(n)]
        faces = []
        for k in range(len(radii) - 1):
            for i in range(n):
                spoke = i % 24
                if 2 <= k <= 4 and 4 <= spoke < 20:
                    continue
                j = (i + 1) % n
                faces.append((k * n + i, k * n + j, (k + 1) * n + j, (k + 1) * n + i))
        o = add("flange", points, faces, False)
        t = o.modifiers.new("t", "SOLIDIFY"); t.thickness, t.offset = 0.045, 0
        b = o.modifiers.new("b", "BEVEL"); b.width, b.segments = 0.01, 2
        parts.append((o, dark))
    hub = lathe("hub", [(0.44, -half), (0.44, half), (0.27, half), (0.27, -half), (0.44, -half)])
    hub.rotation_euler = (0, math.pi / 2, 0); hub.location = (0, 0, 1)
    parts.append((hub, dark))
    # Strands lying side by side. The last layer isn't quite even, as on a real roll.
    top, strands, profile = 0.46 + 0.47 * left, 30, []
    width = 2 * (half - 0.03)
    for i in range(strands):
        r = width / strands / 2
        lift = 0.004 * noise.noise(Vector((i * 0.7, left * 9, 0)))
        for k in range(7):
            a = math.pi * k / 6
            profile.append((top - r + lift + r * math.sin(a), -width / 2 + r * (2 * i + 1) - r * math.cos(a)))
    wound = lathe("wound", [(0.44, -width / 2)] + profile + [(0.44, width / 2)], 160)
    wound.rotation_euler = (0, math.pi / 2, 0); wound.location = (0, 0, 1)
    return [[wound]], parts


if want("spool"):
    for level in (100, 75, 50, 25):
        zones, rest = spool(level / 100)
        shoot(f"spool-{level}", zones, rest, lines=0, rough=0.3)

if want("vase"):
    reset(420, 520, (0, 0, 0.93), 7.2, 12, 0, 92)
    profile = [(0.0, 0.0)]
    for i in range(121):
        z = i / 120
        profile.append((0.38 + 0.27 * math.sin(math.pi * (0.12 + z * 0.92)) ** 2 + (0.16 * max(0, z - 0.8) / 0.2), 1.86 * z))
    profile += [(r - 0.05, z) for r, z in reversed(profile[60:])]
    vase = lathe("vase", profile, 288, lambda r, a, z: (r * (1 + 0.075 * math.cos(9 * a)), a + z * 0.75))
    shoot("vase", [[vase]], [], 0.026)

if want("cactus"):
    reset(420, 520, (0, 0, 0.93), 7.2, 12, 0, 92)
    pot = lathe("pot", [(0, 0), (0.42, 0), (0.58, 0.58), (0.66, 0.58), (0.68, 0.76), (0.58, 0.76), (0.56, 0.66), (0, 0.66)], 8, smooth=False)
    pot.rotation_euler = (0, 0, math.radians(12))
    def ribbed(name, height, radius, x, z, lean=0):
        profile = [(max(0.001, radius * math.sqrt(max(0, 1 - (max(0, k / 40 - 0.72) / 0.28) ** 2))), height * k / 40) for k in range(41)]
        o = lathe(name, profile, 220, lambda r, a, zz: (r * (1 + 0.12 * abs(math.cos(5 * a)) - 0.06), a))
        o.location, o.rotation_euler = (x, 0, z), (0, lean, 0)
        return o
    arms = blob("arms", path([(0.2, 0, 1.12, 0.1), (0.5, 0, 1.16, 0.115), (0.55, 0, 1.3, 0.12), (0.56, 0, 1.6, 0.11)]) + path([(-0.2, 0, 0.98, 0.1), (-0.46, 0, 1.0, 0.105), (-0.5, 0, 1.1, 0.11), (-0.5, 0, 1.34, 0.1)]), 0.016)
    shoot("cactus", [[pot], [ribbed("trunk", 1.2, 0.29, 0, 0.62), arms]], [], 0.026)


def dinosaur():
    """A small long-necked dinosaur with plates along its back."""
    spine = [(-1.42, 0.12, 0.26, 0.05), (-1.12, 0.1, 0.2, 0.11), (-0.8, 0.04, 0.34, 0.2), (-0.42, 0, 0.62, 0.36), (0.0, 0, 0.72, 0.43), (0.36, 0, 0.78, 0.34), (0.62, 0, 1.08, 0.2), (0.76, 0, 1.42, 0.165), (0.86, 0, 1.62, 0.2)]
    balls = path(spine) + limb((0.88, 0, 1.64, 0), (1.16, 0, 1.58, 0), 0.215, 0.14)
    for x, y in [(-0.36, 0.23), (-0.36, -0.23), (0.32, 0.22), (0.32, -0.22)]:
        balls += limb((x, y, 0.55), (x + 0.02, y * 1.15, 0.15), 0.2, 0.15)
    body = blob("body", balls, 0.02)
    plates = []
    for at in range(3, 27 * 2 + 9, 6):
        k = min(len(path(spine)) - 2, at + 4)
        p, q = path(spine)[k], path(spine)[k + 1]
        along = (Vector(q[:3]) - Vector(p[:3])).normalized()
        up = Vector((-along.z, 0, along.x)).normalized()
        size = 0.1 + 0.26 * math.sin(math.pi * min(1, max(0.06, at / 62)))
        base = Vector(p[:3]) + up * (p[3] - 0.03)
        shape = [base - along * size * 0.55, base - along * size * 0.42 + up * size * 0.62, base + up * size * 1.05, base + along * size * 0.42 + up * size * 0.62, base + along * size * 0.55]
        n, points = len(shape), [tuple(v + Vector((0, y, 0))) for y in (-0.045, 0.045) for v in shape]
        o = add("plate", points, [tuple(range(n)), tuple(reversed(range(n, 2 * n)))] + [(i, (i + n), (i + 1) % n + n, (i + 1) % n) for i in range(n)], False)
        # Every face has to point out, or it renders black.
        fix = bmesh.new(); fix.from_mesh(o.data); bmesh.ops.recalc_face_normals(fix, faces=fix.faces); fix.to_mesh(o.data); fix.free()
        b = o.modifiers.new("b", "BEVEL"); b.width, b.segments = 0.02, 3
        plates.append(o)
    eyes = []
    for y in (-0.165, 0.165):
        bpy.ops.mesh.primitive_uv_sphere_add(radius=0.042, location=(1.0, y, 1.7))
        eyes.append((bpy.context.object, material((0.01, 0.01, 0.01), 0.15)))
    return body, plates, eyes


if want("dino"):
    reset(660, 520, (-0.12, 0, 0.88), 7.4, 11, 14, 84)
    body, plates, eyes = dinosaur()
    shoot("dino", [[body], plates], eyes, 0.026)

if want("wire"):
    # The same dinosaur as the net of triangles a scan makes.
    reset(660, 520, (-0.12, 0, 0.88), 7.4, 11, 14, 84)
    body, plates, eyes = dinosaur()
    small = body.modifiers.new("d", "DECIMATE"); small.ratio = 0.028
    for o in [body] + plates:
        w = o.modifiers.new("w", "WIREFRAME"); w.thickness, w.use_replace = 0.012, True
    for o, _ in eyes:
        o.hide_render = True
    bpy.data.objects["floor"].hide_render = True
    ink = material((0.02, 0.03, 0.035), 1, specular=0)
    for o in [body] + plates:
        o.data.materials.clear(); o.data.materials.append(ink)
    bpy.context.scene.render.filepath = os.path.join(out, "wire.png")
    bpy.ops.render.render(write_still=True)
    pack("wire", 0, wire=True)

if want("nozzle"):
    # The hot end that the filament runs into. The brass is the tintable zone.
    reset(360, 420, (0, 0, 0.98), 7.2, 8, 18, 92)
    dark, steel = material((0.05, 0.057, 0.063), 0.4), material((0.55, 0.57, 0.58), 0.3)
    def block(size, z):
        bpy.ops.mesh.primitive_cube_add(size=1, location=(0, 0, z))
        o = bpy.context.object
        o.scale = size
        bpy.ops.object.transform_apply(location=False, scale=True)
        b = o.modifiers.new("b", "BEVEL"); b.width, b.segments = 0.03, 3
        return o
    fins = [(lathe("fin", [(0, z), (0.37, z), (0.37, z + 0.05), (0, z + 0.05)]), dark) for z in (1.12, 1.22, 1.32, 1.42, 1.52)]
    core = lathe("core", [(0.2, 0.9), (0.2, 1.62), (0.26, 1.62), (0.26, 1.74), (0.17, 1.78), (0.1, 1.78), (0.1, 1.6)])
    tip = lathe("tip", [(0.0, 0.2), (0.05, 0.2), (0.06, 0.22), (0.2, 0.42), (0.2, 0.46)], 96)
    nut = lathe("nut", [(0.27, 0.46), (0.27, 0.6), (0, 0.6)], 6, smooth=False)
    bpy.data.objects["floor"].location.z = -30
    shoot("nozzle", [[tip, nut]], fins + [(core, steel), (block((0.72, 0.6, 0.36), 0.78), steel)], lines=0, rough=0.22)
