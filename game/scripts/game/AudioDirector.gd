class_name AudioDirector
extends Node

## Sound. The engine loop is driven continuously by throttle and by ambient
## density -- in vacuum there is no air to carry the roar, so it thins out to a
## faint structural rumble rather than cutting off abruptly.

var engine: AudioStreamPlayer
var music: AudioStreamPlayer
var sfx: AudioStreamPlayer

var _engine_streams: Dictionary = {}
var _clips: Dictionary = {}
var _current_engine: String = ""
var _engine_gain: float = 0.0
var music_enabled: bool = true


func build() -> void:
	engine = AudioStreamPlayer.new()
	engine.bus = "Master"
	engine.volume_db = -80.0
	add_child(engine)

	music = AudioStreamPlayer.new()
	music.volume_db = -16.0
	add_child(music)

	sfx = AudioStreamPlayer.new()
	sfx.volume_db = -6.0
	add_child(sfx)

	for name in ["engine_stage1", "engine_stage2", "music_menu", "music_flight",
				 "ignition", "staging", "orbit_chime", "click", "warning"]:
		var s: AudioStream = _load("res://assets/audio/%s.ogg" % name)
		if s == null:
			s = _load("res://assets/audio/%s.mp3" % name)
		if s == null:
			continue
		if name.begins_with("engine_") or name.begins_with("music_"):
			_set_loop(s, true)
			_engine_streams[name] = s
		_clips[name] = s

	if _clips.has("music_flight"):
		music.stream = _clips["music_flight"]
		if music_enabled:
			music.play()


static func _load(path: String) -> AudioStream:
	if not ResourceLoader.exists(path):
		return null
	return load(path)


static func _set_loop(s: AudioStream, on: bool) -> void:
	# Ogg and MP3 streams both expose `loop`, but not through a common base
	# class, so go through the generic property setter.
	if s == null:
		return
	for p in s.get_property_list():
		if p["name"] == "loop":
			s.set("loop", on)
			return


func play(name: String, volume_db: float = -6.0) -> void:
	if not _clips.has(name):
		return
	sfx.stream = _clips[name]
	sfx.volume_db = volume_db
	sfx.play()


## Continuous engine sound.
func update_engine(v: Vessel, dt: float) -> void:
	var stage: Dictionary = v.active_stage()
	var lit: bool = not stage.is_empty() and v.throttle > 0.01 \
		and v.state.fuel > 0.0 and v.engine_enabled

	var want: String = ""
	if lit:
		want = "engine_stage1" if v.stage_index == 0 else "engine_stage2"
	if want != _current_engine:
		_current_engine = want
		if want == "" :
			pass
		elif _engine_streams.has(want):
			engine.stream = _engine_streams[want]
			engine.play()

	# Target loudness: mostly throttle, tapering with air density so the vacuum
	# stage sounds thin and distant.
	var target: float = 0.0
	if lit:
		var dens: float = clampf(CelestialBody.density(v.altitude()) / 1.225, 0.0, 1.0)
		target = clampf(v.throttle, 0.0, 1.0) * (0.30 + 0.70 * pow(dens, 0.35))
	_engine_gain = lerpf(_engine_gain, target, clampf(dt * 4.0, 0.0, 1.0))

	if _engine_gain < 0.004:
		engine.volume_db = -80.0
		if engine.playing and not lit:
			engine.stop()
	else:
		if not engine.playing and engine.stream != null:
			engine.play()
		engine.volume_db = linear_to_db(_engine_gain * 0.85)
		engine.pitch_scale = 0.82 + 0.30 * clampf(v.throttle, 0.0, 1.0)


func set_music(name: String) -> void:
	if not _clips.has(name):
		return
	if music.stream == _clips[name] and music.playing:
		return
	music.stream = _clips[name]
	if music_enabled:
		music.play()


func toggle_music() -> void:
	music_enabled = not music_enabled
	if music_enabled:
		music.play()
	else:
		music.stop()
