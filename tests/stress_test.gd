extends SceneTree
## Stress test: measures where the time goes in heavy situations, so we know
## what is worth moving to the native kernel. Not a pass/fail test.
## Run: godot --headless --fixed-fps 60 --path <project> --script res://tests/stress_test.gd
## Optional: -- --quick (fewer hits, for a fast check)
##
## Scenarios
##  1. Wall with 200 pieces, shot to bits piece by piece (support check).
##  2. Same wall with rebar.
##  3. Metal door under 30 s of fire (10 shots/s, dents).
##  4. Explosion and shockwave among all the loose pieces.
## Every row shows total, average and worst time of one function or step.

const SCRIPT := "res://addons/gams_godot_advanced_mesh_shatterer/nodes/gams_shatterable_mesh_3d.gd"
const PROFILES := "res://addons/gams_godot_advanced_mesh_shatterer/demo/profiles/"

var _times := {} # label -> [total_us, count, max_us]
var _frames := {} # scenario -> [total_us, count, max_us]
var _scene: Node3D
var _quick := false


func _initialize() -> void:
	_quick = OS.get_cmdline_user_args().has("--quick")
	_scene = Node3D.new()
	root.add_child(_scene)
	current_scene = _scene
	_add_floor()
	await _wall_scenario("wall 200", false)
	await _wall_scenario("rebar wall 200", true)
	await _door_scenario()
	await _explosion_scenario()
	_report()
	quit()


# --- Scenarios ---------------------------------------------------------------

func _wall_scenario(tag: String, with_rebar: bool) -> void:
	var wall := _make(PROFILES + ("rebar_wall.tres" if with_rebar else "chunk_wall.tres"), Vector3(0, 1.25, 0))
	wall.fragment_count = 200
	await _frames_wait(3)
	wall.repair_pieces = false
	_time("%s: fracture 200 pieces, no repair (once)" % tag, func() -> Variant: return wall._build(Vector3.INF))
	wall.repair_pieces = true
	GAMSFractureData.repair_stats = {"pieces": 0, "holes_filled": 0, "usec": 0}
	var data: GAMSFractureData = _time("%s: fracture 200 pieces (once)" % tag, func() -> Variant: return wall._build(Vector3.INF))
	print("%s: watertight repair of %d pieces took %.1f ms, %d holes filled" % [tag, GAMSFractureData.repair_stats["pieces"],
			GAMSFractureData.repair_stats["usec"] / 1000.0, GAMSFractureData.repair_stats["holes_filled"]])
	wall.fracture_data = data
	# In a game the fracture is ready shortly after loading; the wall then
	# prepares its first hit over a few frames.
	await _frames_wait(10, tag + " (preparing)")
	_time("%s: support graph (once)" % tag, func() -> Variant: wall._build_chunk_graph(data); return null)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var box := wall.global_transform * wall.mesh.get_aabb()
	var shots := 20 if _quick else 80
	for k in shots:
		if wall.is_shattered():
			break
		var p := Vector3(rng.randf_range(box.position.x, box.end.x), rng.randf_range(box.position.y + 0.2, box.end.y),
				box.end.z)
		_time("%s: hit() total" % tag, func() -> Variant: return wall.hit(p, Vector3(0, 0, -20), 1.0))
		if wall._chunk_data != null and not wall.is_shattered():
			# Measured again on their own (no side effects) to split up hit().
			_time("%s: support check" % tag, func() -> Variant: return wall._unsupported_chunks())
			if wall.topple_check:
				_time("%s: topple check" % tag, func() -> Variant: return wall._toppling_chunks([] as Array[int], wall._height_axis()))
			if with_rebar:
				_time("%s: rebar support" % tag, func() -> Variant: wall._update_rebar_support(); return null)
		await _frames_wait(2, tag)
	await _frames_wait(60, tag)
	print("%s: %d loose pieces" % [tag, GAMSShatterableMesh3D.get_active_fragment_count()])


func _door_scenario() -> void:
	var tag := "door 30 s fire"
	var door := _make(PROFILES + "metal_door.tres", Vector3(10, 1.1, 0))
	door.hit_points = 1000000.0 # only dents, never breaks
	door.tear_damage = 1000000.0
	await _frames_wait(3)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var box := door.global_transform * door.mesh.get_aabb()
	# 10 shots per second for 30 s, 60 physics frames per second.
	var shots := 60 if _quick else 300
	for k in shots:
		var p := Vector3(rng.randf_range(box.position.x, box.end.x), rng.randf_range(box.position.y, box.end.y), box.end.z)
		_time("%s: hit() total (dent)" % tag, func() -> Variant: return door.hit(p, Vector3(0, 0, -20), 1.0, GAMSShatterableMesh3D.DamageType.DAMAGE_BLUNT))
		_time("%s: dent -> geometry (only before a cut)" % tag, func() -> Variant:
				door._dent_dirty = true
				door._sync_dent_geom(); return null)
		_time("%s: dent collision" % tag, func() -> Variant: door._update_dent_collision(); return null)
		await _frames_wait(6, tag)
	print("%s: %d dents" % [tag, door._dent_spots.size() if door.get("_dent_spots") != null else -1])


func _explosion_scenario() -> void:
	var tag := "explosion"
	# A fresh wall broken completely: many loose pieces close together.
	var wall := _make(PROFILES + "chunk_wall.tres", Vector3(-10, 1.25, 0))
	wall.fragment_count = 200
	await _frames_wait(3)
	wall.fracture_data = wall._build(Vector3.INF)
	GAMSFractureData.repair_stats = {"pieces": 0, "holes_filled": 0, "usec": 0}
	_time("%s: shatter() 200 pieces" % tag, func() -> Variant: return wall.shatter(wall.global_position, Vector3(0, 0, -5)))
	await _frames_wait(30, tag)
	var n := GAMSShatterableMesh3D.get_active_fragment_count()
	for k in 5:
		_time("%s: shockwave (%d pieces around)" % [tag, n], func() -> Variant:
				GAMSShatterableMesh3D.shockwave(_scene, wall.global_position, 4.0, 8.0)
				return null)
		_time("%s: explode_at" % tag, func() -> Variant:
				return GAMSShatterableMesh3D.explode_at(_scene, wall.global_position + Vector3(0, 0.5, 0), 4.0, 3.0, 8.0))
		await _frames_wait(10, tag)
	await _frames_wait(60, tag)


# --- Helpers -----------------------------------------------------------------

func _make(profile_path: String, pos: Vector3) -> GAMSShatterableMesh3D:
	var mi := MeshInstance3D.new()
	mi.set_script(load(SCRIPT))
	var sm := mi as GAMSShatterableMesh3D
	sm.profile = load(profile_path)
	sm.profile_overrides = PackedStringArray(["fragment_count", "hit_points", "tear_damage", "precompute_on_ready"])
	sm.precompute_on_ready = false
	sm.auto_restore_delay = 0.0
	sm.position = pos
	_scene.add_child(sm)
	return sm


func _add_floor() -> void:
	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(80, 1, 80)
	col.shape = shape
	body.add_child(col)
	body.position = Vector3(0, -0.5, 0)
	_scene.add_child(body)


func _time(label: String, f: Callable) -> Variant:
	var t := Time.get_ticks_usec()
	var r: Variant = f.call()
	_add(_times, label, Time.get_ticks_usec() - t)
	return r


func _frames_wait(count: int, tag := "") -> void:
	for k in count:
		# With --fixed-fps the engine never idles, so wall time = work per frame.
		var t := Time.get_ticks_usec()
		await physics_frame
		await process_frame
		if tag != "":
			_add(_frames, tag, Time.get_ticks_usec() - t)


func _add(d: Dictionary, label: String, us: int) -> void:
	var e: Array = d.get(label, [0, 0, 0])
	e[0] += us
	e[1] += 1
	e[2] = maxi(e[2], us)
	d[label] = e


func _report() -> void:
	print("watertight repair overall: ", GAMSFractureData.repair_stats)
	print("")
	print("=== Stress test: where the time goes (sorted by total) ===")
	print("%-58s %10s %7s %9s %9s" % ["step", "total ms", "calls", "avg ms", "max ms"])
	var keys := _times.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return _times[a][0] > _times[b][0])
	for k: String in keys:
		var e: Array = _times[k]
		print("%-58s %10.1f %7d %9.3f %9.2f" % [k, e[0] / 1000.0, e[1], e[0] / 1000.0 / e[1], e[2] / 1000.0])
	print("")
	print("=== Frames (physics + process, headless, no rendering) ===")
	print("%-58s %10s %7s %9s %9s" % ["scenario", "total ms", "frames", "avg ms", "max ms"])
	for k: String in _frames:
		var e: Array = _frames[k]
		print("%-58s %10.1f %7d %9.3f %9.2f" % [k, e[0] / 1000.0, e[1], e[0] / 1000.0 / e[1], e[2] / 1000.0])
	print("native kernel: ", ClassDB.class_exists(&"GAMSShatterKernel"))
