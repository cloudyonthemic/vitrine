# Renders the person in the sample recording's camera. Blender -b --python person.py -- OUT.png SIZE SAMPLES
import bpy, math, sys
from mathutils import Vector
out, size, n = sys.argv[sys.argv.index("--") + 1:]
bpy.ops.wm.read_factory_settings(use_empty=True)
s = bpy.context.scene; s.render.engine = "CYCLES"
p = bpy.context.preferences.addons["cycles"].preferences; p.compute_device_type = "METAL"; p.get_devices()
for d in p.devices: d.use = d.type == "METAL"
s.cycles.device = "GPU"; s.cycles.samples = int(n); s.cycles.use_denoising = True
s.render.resolution_x = s.render.resolution_y = int(size); s.render.film_transparent = True
s.view_settings.view_transform = "AgX"; s.view_settings.look = "AgX - Medium High Contrast"
s.world = bpy.data.worlds.new("w"); s.world.use_nodes = True; s.world.node_tree.nodes["Background"].inputs[0].default_value = (0.16, 0.165, 0.18, 1)

def mat(name, rgb, rough=0.55, sss=0.0, sheen=0.0):
    m = bpy.data.materials.new(name); m.use_nodes = True; b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*rgb, 1); b.inputs["Roughness"].default_value = rough
    b.inputs["Subsurface Weight"].default_value = sss; b.inputs["Subsurface Radius"].default_value = (0.12, 0.05, 0.03); b.inputs["Sheen Weight"].default_value = sheen
    return m
skin, hair, wool, dark, blush = mat("skin", (0.62, 0.34, 0.215), 0.48, 0.25), mat("hair", (0.022, 0.016, 0.013), 0.42), mat("wool", (0.30, 0.31, 0.33), 0.9, 0, 0.6), mat("dark", (0.008, 0.008, 0.009), 0.18), mat("blush", (0.62, 0.25, 0.17), 0.5, 0.25)

def ball(loc, scale, m, rot=(0, 0, 0)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=96, ring_count=48, location=loc, rotation=rot); o = bpy.context.object
    o.scale = scale; o.data.materials.append(m); bpy.ops.object.shade_smooth(); return o
def blend(objs, m, size=0.028, smooth=14):
    """Melts shapes into one, like clay."""
    bpy.ops.object.select_all(action="DESELECT")
    for o in objs: o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]; bpy.ops.object.join(); o = bpy.context.object
    r = o.modifiers.new("r", "REMESH"); r.mode = "VOXEL"; r.voxel_size = size
    k = o.modifiers.new("s", "SMOOTH"); k.factor = 0.8; k.iterations = smooth
    bpy.ops.object.modifier_apply(modifier="r"); bpy.ops.object.modifier_apply(modifier="s"); bpy.ops.object.shade_smooth()
    return o

# Head, ears and neck are one piece.
blend([ball((0, 0, 0.02), (0.60, 0.60, 0.70), skin), ball((0, -0.05, -0.30), (0.46, 0.48, 0.42), skin), ball((-0.60, 0.04, -0.06), (0.09, 0.12, 0.16), skin), ball((0.60, 0.04, -0.06), (0.09, 0.12, 0.16), skin),
       ball((0, 0.06, -0.82), (0.235, 0.235, 0.42), skin)], skin, 0.022, 10)
ball((0, -0.655, -0.115), (0.075, 0.075, 0.07), blush)
for x in (-0.22, 0.22):
    ball((x, -0.568, 0.045), (0.046, 0.030, 0.062), dark)
# A smile
c = bpy.data.curves.new("smile", "CURVE"); c.dimensions = "3D"; c.bevel_depth = 0.015; c.bevel_resolution = 6; c.use_fill_caps = True
sp = c.splines.new("BEZIER"); sp.bezier_points.add(4)
for q, (x, y, z) in zip(sp.bezier_points, [(-0.125, -0.520, -0.300), (-0.07, -0.534, -0.343), (0, -0.540, -0.358), (0.07, -0.534, -0.343), (0.125, -0.520, -0.300)]): q.co = (x, y, z); q.handle_left_type = q.handle_right_type = "AUTO"
o = bpy.data.objects.new("smile", c); s.collection.objects.link(o); c.materials.append(dark)
# Eyebrows
for x in (-1, 1):
    c = bpy.data.curves.new("brow", "CURVE"); c.dimensions = "3D"; c.bevel_depth = 0.021; c.bevel_resolution = 6; c.use_fill_caps = True
    sp = c.splines.new("BEZIER"); sp.bezier_points.add(2)
    for q, (a, y, z) in zip(sp.bezier_points, [(0.13, -0.572, 0.215), (0.225, -0.550, 0.245), (0.32, -0.500, 0.215)]): q.co = (a * x, y, z); q.handle_left_type = q.handle_right_type = "AUTO"
    o = bpy.data.objects.new("brow", c); s.collection.objects.link(o); c.materials.append(hair)
# Hair: soft locks melted together
locks = [ball((0, 0.12, 0.30), (0.665, 0.60, 0.56), hair), ball((-0.18, -0.30, 0.60), (0.36, 0.30, 0.20), hair, (0, math.radians(-16), 0)), ball((0.22, -0.27, 0.62), (0.40, 0.30, 0.22), hair, (0, math.radians(14), 0)),
         ball((0.42, -0.10, 0.52), (0.26, 0.32, 0.24), hair), ball((-0.44, -0.08, 0.48), (0.24, 0.32, 0.26), hair), ball((0.02, -0.02, 0.76), (0.40, 0.36, 0.20), hair), ball((-0.585, 0.10, 0.18), (0.095, 0.24, 0.26), hair), ball((0.585, 0.10, 0.18), (0.095, 0.24, 0.26), hair)]
blend(locks, hair, 0.026, 6)
# A roll-neck and shoulders
blend([ball((0, 0.10, -1.78), (0.98, 0.50, 0.70), wool), ball((-0.52, 0.10, -1.60), (0.50, 0.44, 0.42), wool), ball((0.52, 0.10, -1.60), (0.50, 0.44, 0.42), wool), ball((0, 0.08, -1.18), (0.46, 0.38, 0.26), wool)], wool, 0.03, 16)
for z, r in ((-0.86, 0.300), (-0.95, 0.318), (-1.04, 0.342)):
    bpy.ops.mesh.primitive_torus_add(location=(0, 0.06, z), major_radius=r - 0.03, minor_radius=0.072, major_segments=96, minor_segments=32); o = bpy.context.object; o.data.materials.append(wool); bpy.ops.object.shade_smooth()

def lamp(loc, look, sz, e, rgb=(1, 1, 1)):
    l = bpy.data.lights.new("l", "AREA"); l.shape = "RECTANGLE"; l.size, l.size_y = sz; l.energy = e; l.color = rgb
    o = bpy.data.objects.new("l", l); s.collection.objects.link(o); o.location = loc; o.rotation_euler = (Vector(look) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()
lamp((-2.6, -3.0, 2.4), (0, 0, -0.1), (2.2, 2.2), 190, (1, 0.96, 0.92))
lamp((3.2, -1.6, 0.8), (0, 0, -0.2), (1.2, 3.0), 45, (0.90, 0.95, 1))
lamp((2.4, 2.8, 2.6), (0, 0, 0), (0.9, 2.6), 260); lamp((-2.8, 2.4, 1.4), (0, 0, 0), (0.6, 2.6), 130)
cam = bpy.data.cameras.new("c"); cam.lens = 85; o = bpy.data.objects.new("c", cam); s.collection.objects.link(o); s.camera = o
o.location = (0.35, -7.0, 0.1); o.rotation_euler = (Vector((0, 0, -0.42)) - Vector(o.location)).to_track_quat("-Z", "Y").to_euler()
s.render.image_settings.file_format = "PNG"; s.render.filepath = out
bpy.ops.render.render(write_still=True)
