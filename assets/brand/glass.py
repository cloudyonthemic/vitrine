# Renders the glass mark. Blender -b --python glass.py -- OUT.png WIDTH HEIGHT SAMPLES SHOT
# SHOT is "hero" (standing on a dark floor) or "mark" (the mark alone, seen from the front).
import bpy, math, sys
from mathutils import Vector
out, W, H, N, shot = sys.argv[sys.argv.index("--") + 1:]
W, H, N = int(W), int(H), int(N)
bpy.ops.wm.read_factory_settings(use_empty=True)
s = bpy.context.scene
s.render.engine = "CYCLES"
p = bpy.context.preferences.addons["cycles"].preferences
p.compute_device_type = "METAL"; p.get_devices()
for d in p.devices: d.use = d.type == "METAL"
s.cycles.device = "GPU"; s.cycles.samples = N; s.cycles.use_denoising = True
s.cycles.max_bounces = 24; s.cycles.transmission_bounces = 20; s.cycles.glossy_bounces = 12
s.cycles.caustics_refractive = True; s.cycles.caustics_reflective = True; s.cycles.blur_glossy = 0.4
s.cycles.sample_clamp_indirect = 6
s.render.resolution_x, s.render.resolution_y = W, H
s.view_settings.view_transform = "AgX"; s.view_settings.look = "AgX - Medium High Contrast"
s.world = bpy.data.worlds.new("w"); s.world.use_nodes = True
s.world.node_tree.nodes["Background"].inputs[0].default_value = (0, 0, 0, 1)

def rounded(pts, radii, seg=10):
    out = []
    n = len(pts)
    for i in range(n):
        a, b, c = Vector(pts[i - 1]), Vector(pts[i]), Vector(pts[(i + 1) % n])
        u, v = (a - b).normalized(), (c - b).normalized()
        half = math.acos(max(-1, min(1, u.dot(v)))) / 2
        d = radii[i] / math.tan(half)
        p0, p1 = b + u * d, b + v * d
        m = (u + v).normalized() * (radii[i] / math.sin(half)) + b
        a0, a1 = math.atan2(*(p0 - m).yx), math.atan2(*(p1 - m).yx)
        da = (a1 - a0 + math.pi) % (2 * math.pi) - math.pi
        out += [(m.x + radii[i] * math.cos(a0 + da * k / seg), m.y + radii[i] * math.sin(a0 + da * k / seg)) for k in range(seg + 1)]
    return out

def mat_glass():
    m = bpy.data.materials.new("glass"); m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.97, 0.975, 0.98, 1)
    b.inputs["Transmission Weight"].default_value = 1
    b.inputs["Roughness"].default_value = 0.09
    b.inputs["IOR"].default_value = 1.47
    return m

def folded(half, depth, bevel, slope, material):
    """One piece of glass, creased down the middle in front and flat behind, so each half bends light its own way. `half` runs up its right side, from the seam to the seam."""
    n, seam = len(half), {0, len(half) - 1}
    verts, faces = [], []
    def layer(y, slope):
        base = len(verts)
        verts.extend((x, y + abs(x) * slope, z) for x, z in half)
        left = {}
        for i, (x, z) in enumerate(half):
            if i in seam: left[i] = base + i
            else: left[i] = len(verts); verts.append((-x, y + abs(x) * slope, z))
        return [base + i for i in range(n)], [left[i] for i in range(n)]
    (fr, fl), (br, bl) = layer(-depth / 2, slope), layer(depth / 2, 0)
    faces += [tuple(fr), tuple(reversed(fl)), tuple(reversed(br)), tuple(bl)]
    for i in range(n - 1):
        faces += [(fr[i + 1], fr[i], br[i], br[i + 1]), (fl[i], fl[i + 1], bl[i + 1], bl[i])]
    me = bpy.data.meshes.new("glass"); me.from_pydata(verts, [], faces); me.validate(); me.update()
    o = bpy.data.objects.new("glass", me); s.collection.objects.link(o); o.data.materials.append(material)
    b = o.modifiers.new("b", "BEVEL"); b.width = bevel; b.segments = 5; b.limit_method = "ANGLE"; b.angle_limit = math.radians(60); b.harden_normals = True
    bpy.context.view_layer.objects.active = o; o.select_set(True)
    bpy.ops.object.shade_smooth_by_angle(angle=math.radians(35)); o.select_set(False)
    return o

def lamp(loc, look, size, power, camera=False):
    l = bpy.data.lights.new("l", "AREA"); l.shape = "RECTANGLE"; l.size, l.size_y = size; l.energy = power
    o = bpy.data.objects.new("l", l); s.collection.objects.link(o); o.location = loc
    o.rotation_euler = (Vector(look) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()
    o.visible_camera = camera
    return o

tip, wing, notch = (0, -1.0), (0.88, 0.80), (0, 0.02)
outline = rounded([tip, wing, notch, (-wing[0], wing[1])], [0.09, 0.085, 0.03, 0.085], 12)
right = [p for p in outline if p[0] > 1e-4]
low = min(z for x, z in outline if abs(x) < 0.02 and z < -0.5)
high = min((z for x, z in outline if abs(x) < 0.02 and z > -0.5))
start = min(range(len(right)), key=lambda i: right[i][1])
right = right[start:] + right[:start]
root = folded([(0, low)] + right + [(0, high)], 0.46, 0.04, 0.36, mat_glass())

def panel(y, w, h, z, stops, strength, tilt=0.0):
    """A wall of light behind the glass that only the glass can see. `stops` go from its left to its right."""
    bpy.ops.mesh.primitive_plane_add(size=1, location=(0, y, z), rotation=(math.radians(90), math.radians(tilt), 0))
    o = bpy.context.object; o.scale = (w, h, 1)
    m = bpy.data.materials.new("light"); m.use_nodes = True; t = m.node_tree; t.nodes.clear()
    c, r, e, u = [t.nodes.new(n) for n in ("ShaderNodeTexCoord", "ShaderNodeValToRGB", "ShaderNodeEmission", "ShaderNodeOutputMaterial")]
    x = t.nodes.new("ShaderNodeSeparateXYZ")
    while len(r.color_ramp.elements) < len(stops): r.color_ramp.elements.new(0.5)
    for el, (at, v) in zip(r.color_ramp.elements, stops): el.position = at; el.color = (v, v, v, 1)
    r.color_ramp.interpolation = "EASE"
    t.links.new(c.outputs["Generated"], x.inputs[0]); t.links.new(x.outputs[0], r.inputs[0])
    t.links.new(r.outputs[0], e.inputs[0]); t.links.new(e.outputs[0], u.inputs[0]); e.inputs[1].default_value = strength
    o.data.materials.append(m); o.visible_camera = False; o.visible_diffuse = False
    return o

if shot == "hero":
    root.location = (0, 0, 1.06); root.rotation_euler = (math.radians(-5), math.radians(7), math.radians(-24))
    bpy.ops.mesh.primitive_plane_add(size=60, location=(0, 0, 0)); f = bpy.context.object
    m = bpy.data.materials.new("floor"); m.use_nodes = True; b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.02, 0.02, 0.021, 1); b.inputs["Roughness"].default_value = 0.2
    f.data.materials.append(m)
    # The room: a wall that a soft light grazes from above, and a spot on the floor.
    bpy.ops.mesh.primitive_plane_add(size=60, location=(0, 11, 0), rotation=(math.radians(90), 0, 0)); w = bpy.context.object
    m = bpy.data.materials.new("wall"); m.use_nodes = True; b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (0.05, 0.05, 0.053, 1); b.inputs["Roughness"].default_value = 0.9
    w.data.materials.append(m)
    lamp((0, 8.4, 7.2), (0, 11, 3.0), (3.4, 0.6), 300)
    k = bpy.data.lights.new("k", "SPOT"); k.energy = 1500; k.spot_size = math.radians(34); k.spot_blend = 1; k.shadow_soft_size = 0.35
    ko = bpy.data.objects.new("k", k); s.collection.objects.link(ko); ko.location = (-0.4, 0.9, 6.2); ko.rotation_euler = (Vector((0, 0.1, 0)) - Vector(ko.location)).to_track_quat("-Z", "Y").to_euler()
    only = bpy.data.collections.new("only"); only.objects.link(root)
    p = panel(4.0, 9, 14, 1.8, [(0.0, 0.0), (0.27, 0.02), (0.40, 0.55), (0.52, 0.03), (0.66, 1.0), (0.80, 0.25), (1.0, 0.0)], 1.7, 20)
    p.light_linking.receiver_collection = only
    for l in (lamp((-3.4, 0.2, 1.9), (0, 0, 1.0), (0.4, 3.4), 90), lamp((3.4, 0.4, 1.9), (0, 0, 1.0), (0.5, 3.2), 150), lamp((1.6, -4.4, 3.6), (0, 0, 1.0), (1.8, 0.5), 50)):
        l.light_linking.receiver_collection = only
    eye, look, lens = (0, -7.4, 1.5), (0, 0, 0.98), 62
else:
    s.render.film_transparent = True
    root.rotation_euler = (math.radians(-6), 0, 0)
    panel(4.0, 9, 14, 0.2, [(0.0, 0.0), (0.26, 0.02), (0.38, 0.30), (0.52, 0.02), (0.62, 0.9), (0.80, 0.55), (1.0, 0.1)], 1.7, 18)
    lamp((-3.4, 0.4, 0.6), (0, 0, 0), (0.5, 3.6), 120)
    lamp((3.4, 0.4, 0.8), (0, 0, 0), (0.6, 3.6), 220)
    lamp((0.0, 0.6, 4.2), (0, 0, 0), (2.6, 0.9), 160)
    lamp((1.8, -3.8, 3.2), (0, 0, 0), (1.8, 0.8), 70)
    eye, look, lens = (0, -7.4, 0.2), (0, 0, -0.1), 150
cam = bpy.data.cameras.new("c"); cam.lens = lens
co = bpy.data.objects.new("c", cam); s.collection.objects.link(co); s.camera = co
co.location = eye; co.rotation_euler = (Vector(look) - Vector(eye)).to_track_quat("-Z", "Y").to_euler()
cam.dof.use_dof = shot == "hero"; cam.dof.focus_distance = 6.55; cam.dof.aperture_fstop = 1.2
s.render.image_settings.file_format = "PNG"; s.render.image_settings.color_depth = "16"
s.render.filepath = out
bpy.ops.render.render(write_still=True)
