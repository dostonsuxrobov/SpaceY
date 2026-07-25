"""Procedurally build the SpaceY launch vehicle + pad in Blender, export to glTF.

Run:  blender --background --python tools/build_rocket.py

Everything is modelled at TRUE SCALE in metres so the mesh lines up exactly with
the numbers the physics core uses (see scripts/physics/VesselConfig.gd):

    stage 1 tank   1.80 m dia, 7.0 m long
    stage 2 tank   1.50 m dia, 4.0 m long
    total height   ~14.0 m from nozzle exit to capsule tip

Blender is +Z up; glTF export converts to +Y up, which is what Godot wants, so
the vehicle's long axis becomes local +Y in the engine.

Exported node names matter -- the game shows/hides them on staging:
    Stage1, Stage2, Capsule
"""
import math
import pathlib
import sys

import bmesh
import bpy
from mathutils import Vector

ROOT = pathlib.Path(bpy.path.abspath("//")) if bpy.data.filepath else None
# When run head-less the .blend has no path, so resolve from the script location.
for arg in sys.argv:
    if arg.endswith("build_rocket.py"):
        ROOT = pathlib.Path(arg).resolve().parent.parent
if ROOT is None:
    ROOT = pathlib.Path.cwd()

TEX = ROOT / "game" / "assets" / "textures"
OUT = ROOT / "game" / "assets" / "models"
OUT.mkdir(parents=True, exist_ok=True)


# ---------------------------------------------------------------------------
# scene helpers
# ---------------------------------------------------------------------------
def wipe_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def mat(name, base, metallic=0.0, rough=0.5, emission=None, emit_strength=0.0):
    m = bpy.data.materials.get(name)
    if m:
        return m
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    bsdf = m.node_tree.nodes["Principled BSDF"]

    def setv(key, value):
        if key in bsdf.inputs:
            bsdf.inputs[key].default_value = value

    setv("Base Color", (*base, 1.0))
    setv("Metallic", metallic)
    setv("Roughness", rough)
    if emission is not None:
        setv("Emission Color", (*emission, 1.0))
        setv("Emission Strength", emit_strength)
    return m


def assign(obj, material):
    obj.data.materials.clear()
    obj.data.materials.append(material)


def smooth(obj, angle_deg=40.0):
    """Shade smooth with an auto-smooth angle (Blender 4.1+ API)."""
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.shade_smooth()
    try:
        bpy.ops.object.shade_smooth_by_angle(angle=math.radians(angle_deg))
    except Exception:
        pass


def cyl(name, r, h, z, verts=48, r_top=None):
    """Cylinder (or truncated cone) whose BASE sits at z."""
    if r_top is None or abs(r_top - r) < 1e-9:
        bpy.ops.mesh.primitive_cylinder_add(vertices=verts, radius=r, depth=h,
                                            location=(0, 0, z + h / 2.0))
    else:
        bpy.ops.mesh.primitive_cone_add(vertices=verts, radius1=r, radius2=r_top,
                                        depth=h, location=(0, 0, z + h / 2.0))
    o = bpy.context.active_object
    o.name = name
    return o


def bell(name, z_top, length, r_throat, r_exit, segments=14, verts=48):
    """A rocket nozzle built by spinning a bell-curve profile.

    Grows from r_throat at z_top down to r_exit at z_top - length, following a
    x^0.62 expansion which is roughly what a real parabolic bell looks like.
    """
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    profile = []
    for i in range(segments + 1):
        t = i / segments
        r = r_throat + (r_exit - r_throat) * (t ** 0.62)
        profile.append(bm.verts.new((r, 0.0, z_top - length * t)))
    edges = [bm.edges.new((profile[i], profile[i + 1])) for i in range(segments)]
    bmesh.ops.spin(bm, geom=profile + edges, axis=(0, 0, 1), cent=(0, 0, 0),
                   dvec=(0, 0, 0), angle=math.radians(360), steps=verts,
                   use_merge=True)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new(name, me)
    bpy.context.collection.objects.link(o)
    return o


def box(name, sx, sy, sz, loc):
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=loc)
    o = bpy.context.active_object
    o.name = name
    o.scale = (sx, sy, sz)
    bpy.context.view_layer.objects.active = o
    bpy.ops.object.transform_apply(scale=True)
    return o


def fin(name, root_chord, tip_chord, span, sweep, thickness, z_base):
    """A swept trapezoidal fin lying in the XZ plane, extruded along Y."""
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    pts = [
        (0.0, 0.0, z_base),                         # root leading edge
        (0.0, 0.0, z_base + root_chord),            # root trailing edge
        (span, 0.0, z_base + sweep + tip_chord),    # tip trailing edge
        (span, 0.0, z_base + sweep),                # tip leading edge
    ]
    vs = [bm.verts.new(p) for p in pts]
    f = bm.faces.new(vs)
    r = bmesh.ops.extrude_face_region(bm, geom=[f])
    moved = [e for e in r["geom"] if isinstance(e, bmesh.types.BMVert)]
    bmesh.ops.translate(bm, verts=moved, vec=(0, thickness, 0))
    bmesh.ops.translate(bm, verts=bm.verts, vec=(0, -thickness / 2.0, 0))
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new(name, me)
    bpy.context.collection.objects.link(o)
    return o


def join(objs, name):
    for o in bpy.context.selected_objects:
        o.select_set(False)
    for o in objs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    bpy.ops.object.join()
    j = bpy.context.active_object
    j.name = name
    return j


def uv_project(obj, scale=1.0):
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.02)
    bpy.ops.object.mode_set(mode="OBJECT")


# ---------------------------------------------------------------------------
# materials
# ---------------------------------------------------------------------------
def build_materials():
    return {
        "hull":    mat("Hull",    (0.88, 0.89, 0.92), 0.25, 0.34),
        "accent":  mat("Accent",  (0.10, 0.12, 0.16), 0.35, 0.42),
        "trim":    mat("Trim",    (0.79, 0.20, 0.13), 0.15, 0.45),
        "engine":  mat("Engine",  (0.28, 0.29, 0.32), 0.92, 0.28),
        "nozzle":  mat("Nozzle",  (0.16, 0.14, 0.13), 0.85, 0.35),
        "gold":    mat("GoldFoil", (0.83, 0.66, 0.24), 1.00, 0.30),
        "glass":   mat("Glass",   (0.06, 0.16, 0.26), 0.60, 0.08),
        "concrete": mat("Concrete", (0.42, 0.42, 0.40), 0.0, 0.92),
        "steel":   mat("Steel",   (0.36, 0.38, 0.42), 0.85, 0.42),
        "lamp":    mat("Lamp",    (1.0, 0.93, 0.72), 0.0, 0.4,
                       emission=(1.0, 0.88, 0.6), emit_strength=6.0),
    }


# ---------------------------------------------------------------------------
# the vehicle
# ---------------------------------------------------------------------------
S1_R, S1_LEN, S1_Z = 0.90, 7.00, 0.00      # stage-1 tank
INTER_LEN = 0.60
S2_R, S2_LEN = 0.75, 4.00
CAP_LEN = 2.00


def build_stage1(M):
    parts = []
    tank = cyl("s1_tank", S1_R, S1_LEN, S1_Z)
    assign(tank, M["hull"])
    smooth(tank)
    parts.append(tank)

    # Contrasting bands: purely visual, and they make roll rate readable in flight.
    for z, hgt in ((0.35, 0.30), (3.30, 0.22), (6.30, 0.30)):
        b = cyl(f"s1_band_{z}", S1_R + 0.012, hgt, z)
        assign(b, M["accent"])
        smooth(b)
        parts.append(b)
    stripe = cyl("s1_stripe", S1_R + 0.010, 0.14, 5.20)
    assign(stripe, M["trim"])
    smooth(stripe)
    parts.append(stripe)

    # Interstage adapter tapering to the stage-2 diameter.
    inter = cyl("s1_inter", S1_R, INTER_LEN, S1_LEN, r_top=S2_R + 0.03)
    assign(inter, M["accent"])
    smooth(inter)
    parts.append(inter)

    # Thrust structure + main nozzle.
    skirt = cyl("s1_skirt", S1_R - 0.02, 0.55, -0.55)
    assign(skirt, M["engine"])
    smooth(skirt)
    parts.append(skirt)

    noz = bell("s1_bell", z_top=-0.45, length=1.15, r_throat=0.17, r_exit=0.62)
    assign(noz, M["nozzle"])
    smooth(noz, 55)
    parts.append(noz)

    # Turbo-pump greebles around the engine so the tail isn't a bare cone.
    for i in range(4):
        a = math.radians(45 + i * 90)
        p = cyl(f"s1_pump_{i}", 0.085, 0.5, -0.5)
        p.location = (0.5 * math.cos(a), 0.5 * math.sin(a), p.location.z)
        assign(p, M["steel"])
        smooth(p)
        parts.append(p)

    # Four swept fins for aerodynamic stability (CoP aft of CoM).
    for i in range(4):
        f = fin(f"s1_fin_{i}", root_chord=1.55, tip_chord=0.75, span=1.05,
                sweep=0.70, thickness=0.08, z_base=0.12)
        f.rotation_euler = (0, 0, math.radians(i * 90))
        bpy.context.view_layer.objects.active = f
        bpy.ops.object.transform_apply(rotation=True)
        # push fin root out to the hull
        bmesh_move(f, Vector((math.cos(math.radians(i * 90)) * (S1_R - 0.05),
                              math.sin(math.radians(i * 90)) * (S1_R - 0.05), 0)))
        assign(f, M["trim"])
        parts.append(f)

    s1 = join(parts, "Stage1")
    uv_project(s1)
    return s1


def bmesh_move(obj, vec):
    for v in obj.data.vertices:
        v.co += vec


def build_stage2(M):
    z0 = S1_LEN + INTER_LEN
    parts = []
    tank = cyl("s2_tank", S2_R, S2_LEN, z0)
    assign(tank, M["hull"])
    smooth(tank)
    parts.append(tank)

    band = cyl("s2_band", S2_R + 0.012, 0.22, z0 + 3.35)
    assign(band, M["accent"])
    smooth(band)
    parts.append(band)

    foil = cyl("s2_foil", S2_R + 0.008, 0.55, z0 + 0.18)
    assign(foil, M["gold"])
    smooth(foil)
    parts.append(foil)

    # Vacuum nozzle, tucked up inside the interstage.
    noz = bell("s2_bell", z_top=z0 + 0.05, length=0.95, r_throat=0.12, r_exit=0.46)
    assign(noz, M["nozzle"])
    smooth(noz, 55)
    parts.append(noz)

    # RCS quads near the top of the stage.
    for i in range(4):
        a = math.radians(i * 90 + 45)
        r = box(f"s2_rcs_{i}", 0.16, 0.16, 0.20,
                (math.cos(a) * (S2_R + 0.05), math.sin(a) * (S2_R + 0.05),
                 z0 + S2_LEN - 0.45))
        assign(r, M["steel"])
        parts.append(r)

    s2 = join(parts, "Stage2")
    uv_project(s2)
    return s2


def build_capsule(M):
    z0 = S1_LEN + INTER_LEN + S2_LEN
    parts = []
    base = cyl("cap_base", S2_R, 0.35, z0)
    assign(base, M["steel"])
    smooth(base)
    parts.append(base)

    cone = cyl("cap_cone", S2_R - 0.02, 1.35, z0 + 0.35, r_top=0.16)
    assign(cone, M["hull"])
    smooth(cone)
    parts.append(cone)

    tip = cyl("cap_tip", 0.16, 0.30, z0 + 1.70, r_top=0.03)
    assign(tip, M["accent"])
    smooth(tip)
    parts.append(tip)

    win = cyl("cap_window", 0.19, 0.06, z0 + 0.62)
    win.rotation_euler = (math.radians(90), 0, 0)
    bpy.context.view_layer.objects.active = win
    bpy.ops.object.transform_apply(rotation=True)
    bmesh_move(win, Vector((0.0, S2_R - 0.10, 0.0)))
    assign(win, M["glass"])
    smooth(win)
    parts.append(win)

    cap = join(parts, "Capsule")
    uv_project(cap)
    return cap


# ---------------------------------------------------------------------------
# the pad
# ---------------------------------------------------------------------------
def build_pad(M):
    parts = []
    slab = cyl("pad_slab", 26.0, 1.2, -1.2, verts=64)
    assign(slab, M["concrete"])
    parts.append(slab)

    ring = cyl("pad_ring", 9.0, 0.35, 0.0, verts=64)
    assign(ring, M["steel"])
    parts.append(ring)

    # Flame trench opening beneath the engine.
    trench = cyl("pad_trench", 3.4, 0.9, -0.85, verts=48)
    assign(trench, M["accent"])
    parts.append(trench)

    # Four hold-down / support pylons.
    for i in range(4):
        a = math.radians(i * 90 + 45)
        p = box(f"pad_pylon_{i}", 0.5, 0.5, 2.2,
                (math.cos(a) * 3.1, math.sin(a) * 3.1, 1.1))
        assign(p, M["steel"])
        parts.append(p)

    # Service tower: a lattice mast with cross-bracing and platforms.
    tx, ty = -7.2, 0.0
    for i in range(4):
        dx = 1.5 * (1 if i in (0, 1) else -1)
        dy = 1.5 * (1 if i in (0, 3) else -1)
        leg = box(f"tower_leg_{i}", 0.30, 0.30, 30.0, (tx + dx, ty + dy, 15.0))
        assign(leg, M["steel"])
        parts.append(leg)
    for lvl in range(10):
        z = 2.0 + lvl * 3.0
        for (sx, sy, ox, oy) in ((3.3, 0.18, 0, 1.5), (3.3, 0.18, 0, -1.5),
                                 (0.18, 3.3, 1.5, 0), (0.18, 3.3, -1.5, 0)):
            b = box(f"tower_brace_{lvl}_{ox}_{oy}", sx, sy, 0.18,
                    (tx + ox, ty + oy, z))
            assign(b, M["steel"])
            parts.append(b)
    for lvl in (2, 5, 8):
        z = 2.0 + lvl * 3.0
        pf = box(f"tower_deck_{lvl}", 3.6, 3.6, 0.14, (tx, ty, z + 0.2))
        assign(pf, M["concrete"])
        parts.append(pf)
        # Swing arm reaching toward the vehicle.
        arm = box(f"tower_arm_{lvl}", 5.0, 0.5, 0.35, (tx + 3.4, ty, z + 0.5))
        assign(arm, M["steel"])
        parts.append(arm)

    # Floodlight masts around the pad.
    for i in range(4):
        a = math.radians(i * 90 + 30)
        mx, my = math.cos(a) * 21.0, math.sin(a) * 21.0
        mast = cyl(f"pad_mast_{i}", 0.22, 12.0, 0.0)
        mast.location = (mx, my, mast.location.z)
        assign(mast, M["steel"])
        parts.append(mast)
        head = box(f"pad_lamp_{i}", 1.4, 0.5, 0.5, (mx, my, 12.2))
        assign(head, M["lamp"])
        parts.append(head)

    # Lightning towers give the skyline some scale.
    for i in range(2):
        sgn = 1 if i == 0 else -1
        m = cyl(f"pad_lt_{i}", 0.35, 44.0, 0.0)
        m.location = (2.0, sgn * 24.0, m.location.z)
        assign(m, M["steel"])
        parts.append(m)

    pad = join(parts, "LaunchPad")
    return pad


# ---------------------------------------------------------------------------
def export(objs, filename):
    for o in bpy.context.selected_objects:
        o.select_set(False)
    for o in objs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    path = str(OUT / filename)
    bpy.ops.export_scene.gltf(
        filepath=path,
        export_format="GLB",
        use_selection=True,
        export_apply=True,
        export_yup=True,
        export_materials="EXPORT",
    )
    size = pathlib.Path(path + ".glb" if not path.endswith(".glb") else path)
    print(f"[ok] exported {filename}")


def main():
    wipe_scene()
    M = build_materials()

    s1 = build_stage1(M)
    s2 = build_stage2(M)
    cap = build_capsule(M)
    export([s1, s2, cap], "rocket.glb")

    wipe_scene()
    M = build_materials()
    pad = build_pad(M)
    export([pad], "launchpad.glb")

    print("\nModels written to", OUT)


main()
