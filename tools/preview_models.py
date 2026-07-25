"""Render turntable previews of the exported GLB models for visual QA."""
import math
import pathlib
import sys

import bpy

ROOT = None
for arg in sys.argv:
    if arg.endswith("preview_models.py"):
        ROOT = pathlib.Path(arg).resolve().parent.parent
ROOT = ROOT or pathlib.Path.cwd()
MODELS = ROOT / "game" / "assets" / "models"
OUT = ROOT / "out"
OUT.mkdir(exist_ok=True)


def render(glb, name, cam_loc, look_at, ortho_scale=None):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=str(glb))

    scene = bpy.context.scene
    engines = scene.render.bl_rna.properties["engine"].enum_items.keys()
    for cand in ("BLENDER_EEVEE_NEXT", "BLENDER_EEVEE", "CYCLES"):
        if cand in engines:
            scene.render.engine = cand
            break
    scene.render.resolution_x = 900
    scene.render.resolution_y = 1200
    scene.render.film_transparent = False

    world = bpy.data.worlds.new("W")
    scene.world = world
    world.use_nodes = True
    bg = world.node_tree.nodes["Background"]
    bg.inputs[0].default_value = (0.05, 0.07, 0.11, 1.0)
    bg.inputs[1].default_value = 1.0

    # Key + fill + rim
    for loc, energy, color in (((14, -18, 20), 9.0, (1.0, 0.96, 0.9)),
                               ((-16, -8, 8), 3.0, (0.6, 0.72, 1.0)),
                               ((0, 20, 14), 4.0, (1.0, 0.85, 0.7))):
        d = bpy.data.lights.new("L", type="AREA")
        d.energy = energy * 400
        d.size = 12
        d.color = color
        ob = bpy.data.objects.new("L", d)
        ob.location = loc
        cons = ob.constraints.new("TRACK_TO")
        bpy.context.collection.objects.link(ob)
        empty = bpy.data.objects.new("T", None)
        empty.location = look_at
        bpy.context.collection.objects.link(empty)
        cons.target = empty

    cam_data = bpy.data.cameras.new("C")
    if ortho_scale:
        cam_data.type = "ORTHO"
        cam_data.ortho_scale = ortho_scale
    cam = bpy.data.objects.new("C", cam_data)
    cam.location = cam_loc
    bpy.context.collection.objects.link(cam)
    t = bpy.data.objects.new("CT", None)
    t.location = look_at
    bpy.context.collection.objects.link(t)
    c = cam.constraints.new("TRACK_TO")
    c.target = t
    scene.camera = cam

    scene.render.filepath = str(OUT / name)
    bpy.ops.render.render(write_still=True)
    print(f"[ok] {name}.png")


render(MODELS / "rocket.glb", "preview_rocket",
       cam_loc=(16, -22, 9), look_at=(0, 0, 7), ortho_scale=19)
render(MODELS / "launchpad.glb", "preview_pad",
       cam_loc=(45, -55, 30), look_at=(0, 0, 12), ortho_scale=75)
