"""Renders assets/AppIcon.png, the Claudock icon, with Blender (Cycles).

    blender -b --factory-startup -P scripts/render-app-icon.py -- assets/AppIcon.png [size] [samples]

A spark of glazed ceramic rods seated in a cream plate, one of them pulled out: the account you are switching to. The
colours stand for the accounts. The spark is our own shape, not Anthropic's mark. The plate fills the macOS icon grid
(824 of 1024 units); the drop shadow under it is added by scripts/make-app-icon.swift.
"""
import math
import sys

import bmesh
import bpy
from mathutils import Vector

args = sys.argv[sys.argv.index("--") + 1:]
OUT = args[0]
SIZE = int(args[1]) if len(args) > 1 else 1024
SAMPLES = int(args[2]) if len(args) > 2 else 512

PLATE, CLAY, TEAL, AMBER = 0xEFE7DB, 0xD9704A, 0x17A08F, 0xF0AE2E

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene


def linear(value):
    def channel(c):
        c /= 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return (channel((value >> 16) & 255), channel((value >> 8) & 255), channel(value & 255), 1.0)


def material(name, color, metal=0.0, rough=0.4, coat=0.0, bump=0.0, scale=60.0, aniso=0.0, brushed=False):
    result = bpy.data.materials.new(name)
    result.use_nodes = True
    tree = result.node_tree
    shader = tree.nodes["Principled BSDF"]
    shader.inputs["Base Color"].default_value = linear(color)
    shader.inputs["Metallic"].default_value = metal
    shader.inputs["Roughness"].default_value = rough
    shader.inputs["Coat Weight"].default_value = coat
    shader.inputs["Coat Roughness"].default_value = 0.06
    shader.inputs["Anisotropic"].default_value = aniso
    if bump:
        coords = tree.nodes.new("ShaderNodeTexCoord")
        mapping = tree.nodes.new("ShaderNodeMapping")
        if brushed:  # long thin streaks
            mapping.inputs["Scale"].default_value = (0.04, 1.6, 1.0)
        noise = tree.nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = scale
        noise.inputs["Detail"].default_value = 3
        relief = tree.nodes.new("ShaderNodeBump")
        relief.inputs["Strength"].default_value = bump
        relief.inputs["Distance"].default_value = 0.02
        tree.links.new(coords.outputs["Object"], mapping.inputs["Vector"])
        tree.links.new(mapping.outputs["Vector"], noise.inputs["Vector"])
        tree.links.new(noise.outputs["Fac"], relief.inputs["Height"])
        tree.links.new(relief.outputs["Normal"], shader.inputs["Normal"])
    return result


def prism(name, points, bottom, top, paint, bevel, segments, hard=True):
    """A flat outline pushed up from `bottom` to `top`, its edges rounded."""
    mesh = bpy.data.meshes.new(name)
    builder = bmesh.new()
    face = builder.faces.new([builder.verts.new((x, y, bottom)) for x, y in points])
    extruded = bmesh.ops.extrude_face_region(builder, geom=[face])
    for vert in [g for g in extruded["geom"] if isinstance(g, bmesh.types.BMVert)]:
        vert.co.z = top
    bmesh.ops.recalc_face_normals(builder, faces=builder.faces)
    builder.to_mesh(mesh)
    builder.free()
    result = bpy.data.objects.new(name, mesh)
    scene.collection.objects.link(result)
    mesh.materials.append(paint)
    mesh.update()
    for polygon in mesh.polygons:
        polygon.use_smooth = abs(polygon.normal.z) < 0.99  # the flat caps stay flat
    rounding = result.modifiers.new("bevel", "BEVEL")
    rounding.width = bevel
    rounding.segments = segments
    rounding.limit_method = "ANGLE"
    rounding.angle_limit = math.radians(40)
    rounding.harden_normals = hard
    return result


def cut(target, cutter):
    """Mills `cutter` out of `target`; the faces left behind take the cutter's material."""
    boolean = target.modifiers.new("cut", "BOOLEAN")
    boolean.operation = "DIFFERENCE"
    boolean.object = cutter
    boolean.solver = "EXACT"
    boolean.material_mode = "TRANSFER"
    cutter.hide_render = True
    cutter.hide_viewport = True


def circle(x, y, radius, count=192):
    return [(x + radius * math.cos(2 * math.pi * i / count), y + radius * math.sin(2 * math.pi * i / count))
            for i in range(count)]


def squircle(half=4.12, power=5.0, count=320):
    """A superellipse with its points evenly spaced along the edge, so the rounding stays smooth."""
    dense = []
    for i in range(8000):
        angle = 2 * math.pi * i / 8000
        c, s = math.cos(angle), math.sin(angle)
        dense.append((half * math.copysign(abs(c) ** (2 / power), c), half * math.copysign(abs(s) ** (2 / power), s)))
    lengths = [0.0]
    for i in range(1, len(dense) + 1):
        lengths.append(lengths[-1] + math.dist(dense[i - 1], dense[i % len(dense)]))
    points, at = [], 0
    for i in range(count):
        goal = lengths[-1] * i / count
        while lengths[at + 1] < goal:
            at += 1
        (ax, ay), (bx, by) = dense[at], dense[(at + 1) % len(dense)]
        share = (goal - lengths[at]) / (lengths[at + 1] - lengths[at])
        points.append((ax + (bx - ax) * share, ay + (by - ay) * share))
    return points


def rod(angle, start, end, width, cap=24):
    """A straight rod with round ends, pointing away from the middle at `angle` degrees."""
    a, half = math.radians(angle), width / 2
    ux, uy = math.cos(a), math.sin(a)
    points = []
    for centre, turn in ((end - half, -math.pi / 2), (start + half, math.pi / 2)):
        for i in range(cap + 1):
            t = turn + math.pi * i / cap
            points.append((ux * centre + half * (math.cos(t) * ux - math.sin(t) * uy),
                           uy * centre + half * (math.cos(t) * uy + math.sin(t) * ux)))
    return points


face = material("plate", PLATE, rough=0.52, bump=0.3, scale=45)
clay = material("clay", CLAY, rough=0.19, coat=0.8)
teal = material("teal", TEAL, rough=0.19, coat=0.8)
amber = material("amber", AMBER, rough=0.19, coat=0.8)

plate = prism("plate", squircle(), -0.9, 0.0, face, 0.16, 10)
# Eight rays, counted from the top and going left. Two belong to a second account; the last is the third, pulled out.
for ray in range(8):
    angle = ray * 45 + 90
    out = ray == 7
    length = 3.12 if ray % 2 == 0 or out else 2.55
    cut(plate, prism("seat", rod(angle, 0.54, length + 0.07, 0.90), -0.20, 0.5, face, 0.05, 4, hard=False))
    paint = teal if out else (amber if ray in (3, 4) else clay)
    start, end = (1.36, 3.66) if out else (0.60, length)
    prism("ray", rod(angle, start, end, 0.78), 0.40 if out else -0.20, 1.26 if out else 0.50, paint, 0.33, 16)

# A fine break on the cut edges. It comes after the cuts and stays narrower than the outline's steps, so it is smooth.
rim = plate.modifiers.new("rim", "BEVEL")
rim.width, rim.segments, rim.limit_method, rim.angle_limit = 0.025, 3, "ANGLE", math.radians(40)
rim.harden_normals = False

# Straight down with a slight lean, so the sides of things show.
view = bpy.data.cameras.new("camera")
view.type = "ORTHO"
view.ortho_scale = 10.24
camera = bpy.data.objects.new("camera", view)
scene.collection.objects.link(camera)
scene.camera = camera
lean = math.radians(14)
camera.location = (0, -20 * math.sin(lean), 20 * math.cos(lean))
camera.rotation_euler = (lean, 0, 0)


def softbox(name, position, size, power, tint=(1, 1, 1)):
    light = bpy.data.lights.new(name, "AREA")
    light.shape = "DISK"
    light.size = size
    light.energy = power
    light.color = tint
    holder = bpy.data.objects.new(name, light)
    scene.collection.objects.link(holder)
    holder.location = position
    holder.rotation_euler = (-Vector(position)).to_track_quat("-Z", "Y").to_euler()


softbox("key", (-6, 6.5, 8), 5.0, 1250, (1.0, 0.97, 0.94))
softbox("fill", (8, -2, 5), 7.0, 330, (0.88, 0.92, 1.0))
softbox("rim", (3, 9, 3), 2.0, 260)

world = bpy.data.worlds.new("studio")
scene.world = world
world.use_nodes = True
tree = world.node_tree
coords = tree.nodes.new("ShaderNodeTexCoord")
split = tree.nodes.new("ShaderNodeSeparateXYZ")
ramp = tree.nodes.new("ShaderNodeValToRGB")
tree.links.new(coords.outputs["Generated"], split.inputs[0])
tree.links.new(split.outputs["Y"], ramp.inputs["Fac"])
stops = ramp.color_ramp.elements
stops[0].position, stops[0].color = 0.0, (0.06, 0.06, 0.07, 1)
stops[1].position, stops[1].color = 0.45, (0.22, 0.22, 0.23, 1)
for position, color in ((0.62, (1.1, 1.1, 1.12, 1)), (0.80, (0.35, 0.35, 0.37, 1))):
    ramp.color_ramp.elements.new(position).color = color
tree.links.new(ramp.outputs["Color"], tree.nodes["Background"].inputs["Color"])

scene.render.engine = "CYCLES"
try:
    preferences = bpy.context.preferences.addons["cycles"].preferences
    preferences.compute_device_type = "METAL"
    preferences.get_devices()
    for device in preferences.devices:
        device.use = True
    scene.cycles.device = "GPU"
except Exception as problem:  # no Metal device: render on the processor
    print("rendering on the processor:", problem)
scene.cycles.samples = SAMPLES
scene.cycles.use_denoising = True
scene.render.film_transparent = True
scene.render.resolution_x = scene.render.resolution_y = SIZE
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGBA"
scene.view_settings.view_transform = "Khronos PBR Neutral"
scene.render.filepath = OUT
bpy.ops.render.render(write_still=True)
