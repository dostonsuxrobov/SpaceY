extends Node

## Visual QA harness. Loads the real game, fast-forwards the real flight model
## to a list of mission times, and writes a screenshot at each one.
##
##   godot --path game res://scenes/Capture.tscn
##
## The simulation is advanced by calling the same guidance + step code the game
## uses, just without waiting in real time, so the screenshots show genuine
## flight states rather than posed ones.

const OUT_DIR := "res://../out"
const STEP: float = 1.0 / 120.0

var main: Node
var _pending_dt: float = 0.0


func _ready() -> void:
	var scene: PackedScene = load("res://scenes/Main.tscn")
	main = scene.instantiate()
	add_child(main)
	await get_tree().process_frame
	await get_tree().process_frame
	main.hud.message = ""
	_run()


func _advance(seconds: float) -> void:
	_pending_dt += seconds
	var n: int = int(seconds / STEP)
	for _i in range(n):
		# Main._update_guidance now takes the stick axes plus the sub-step; this
		# harness always flies the autopilot, so the axes are zero.
		main._update_guidance(Vec3d.zero(), STEP)
		main.vessel.step(STEP)
		main._check_events()
		if main.vessel.status == Vessel.Status.CRASHED:
			return


func _refresh() -> void:
	# Feed the real elapsed sim time so time-based visuals (drifting debris,
	# message timeouts) are where they would be in a live session.
	var dt: float = maxf(_pending_dt, 0.016)
	_pending_dt = 0.0
	main.flight.update(main.vessel, dt)
	if main.map_mode:
		main.map.update(main.vessel)
	main._update_hud(dt, 1, false)


func _shot(name: String) -> void:
	_refresh()
	# Two frames: one to apply transforms, one for the SubViewport navball.
	await RenderingServer.frame_post_draw
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	var path: String = "%s/%s.png" % [OUT_DIR, name]
	img.save_png(path)
	print("[shot] %s   MET=%.1f  alt=%.0f m  Ap=%.1f km  Pe=%.1f km" % [
		name, main.vessel.mission_time, main.vessel.altitude(),
		main.vessel.orbit().apoapsis / 1000.0,
		main.vessel.orbit().periapsis / 1000.0])


## Capture without touching the flight model -- for the assembly screen, which
## has no simulation to advance.
func _shot_static(name: String) -> void:
	await RenderingServer.frame_post_draw
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("%s/%s.png" % [OUT_DIR, name])
	print("[shot] %s" % name)


func _run() -> void:
	# --- assembly building (the game opens here) --------------------------
	await _shot_static("shot_00_assembly")

	# The rest of this harness is about flight.
	main.skip_to_flight()
	main.paused = true                 ## we drive the sim ourselves
	main.hud.message = ""

	var v: Vessel = main.vessel

	# --- on the pad ------------------------------------------------------
	main.flight.cam_mode = FlightView.CAM_PAD
	await _shot("shot_01_pad")

	main.flight.cam_mode = FlightView.CAM_ORBIT
	main.flight.cam_dist = 42.0
	await _shot("shot_02_prelaunch")

	# --- fly the autopilot ascent ---------------------------------------
	main.autopilot_on = true
	main._do_stage()                    ## release the clamp

	_advance(6.0)
	main.flight.cam_mode = FlightView.CAM_PAD
	await _shot("shot_03_liftoff")

	main.flight.cam_mode = FlightView.CAM_ORBIT
	main.flight.cam_dist = 60.0
	_advance(34.0)
	await _shot("shot_04_gravity_turn")

	_advance(60.0)
	main.flight.cam_dist = 80.0
	await _shot("shot_05_high_ascent")

	# Diagnostic: is the planet actually being submitted for drawing up here?
	var g: MeshInstance3D = main.flight.ground
	var p: MeshInstance3D = main.flight.planet
	print("   ground  visible=%s  aabb=%s  origin=%s" % [
		g.visible, g.get_aabb().size, g.global_transform.origin])
	print("   planet  visible=%s  aabb=%s  origin=%s" % [
		p.visible, p.get_aabb().size, p.global_transform.origin])
	print("   camera  pos=%s  far=%.0f  alt=%.0f" % [
		main.flight.camera.global_transform.origin, main.flight.camera.far,
		main.vessel.altitude()])
	# Look straight down: the ground must fill the frame from here.
	var up_v: Vec3d = CelestialBody.up_at(main.vessel.state.r)
	var up3 := Vector3(up_v.x, up_v.y, up_v.z)
	main.flight.camera.position = up3 * 40.0
	main.flight.camera.look_at(Vector3.ZERO, Vector3(up3.z, up3.x, up3.y))
	await RenderingServer.frame_post_draw
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(OUT_DIR + "/diag_nadir.png")
	print("[shot] diag_nadir")

	_advance(110.0)
	await _shot("shot_06_upper_stage")

	# --- run to orbit ----------------------------------------------------
	var guard: int = 0
	while main.autopilot.phase != Autopilot.Phase.DONE \
			and main.autopilot.phase != Autopilot.Phase.FAILED \
			and v.status != Vessel.Status.CRASHED and guard < 200:
		_advance(2.0)
		guard += 1
	main.flight.cam_dist = 55.0
	await _shot("shot_07_orbit")

	# --- map view --------------------------------------------------------
	main._set_map(true)
	await _shot("shot_08_map")
	main._set_map(false)

	# --- help overlay ----------------------------------------------------
	main.hud.show_help = true
	await _shot("shot_09_help")
	main.hud.show_help = false

	var el: Orbit.Elements = v.orbit()
	print("\nFINAL  Ap=%.2f km  Pe=%.2f km  e=%.5f  inc=%.3f deg  status=%d" % [
		el.apoapsis / 1000.0, el.periapsis / 1000.0, el.eccentricity,
		rad_to_deg(el.inclination), v.status])
	get_tree().quit()
