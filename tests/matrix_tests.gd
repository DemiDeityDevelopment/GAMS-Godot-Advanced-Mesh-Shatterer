extends SceneTree
## Everything on everything: every kind of body, with settings from all
## groups switched on at random, gets a random mix of every kind of edit and
## damage, then is repaired:
## godot --headless --fixed-fps 60 --path . --script res://tests/matrix_tests.gd
## Bodies: box, rigid box, deformable box, sphere, chunk wall, precise wall,
## rebar wall, plank on supports, hinged door, two planks on a joint, the
## component under an own MeshInstance3D (static and in an own RigidBody3D),
## a morphing cube, and a box linked to a random ready-made profile.
## Edits: slice, strike, notch, punch, pocket, hit (every damage type),
## explosion, weights, shatter, save/load, restore (flying or instant).
## Checks: no engine or script errors, no NaN positions or broken meshes,
## and the final repair makes every body whole again where it belongs,
## with no pieces left over.
## Options (after --): --rounds <n> (default 60), --seed <n>, --round <i>,
## --only <kind>[,<kind>], --verbose. Environment SKIP_OPS=0,3 skips actions.

class ErrCatcher extends Logger:
	var lines: Array[String] = []
	var mutex := Mutex.new()

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_WARNING:
			return
		mutex.lock()
		lines.append("%s (%s:%d %s)" % [rationale if rationale != "" else code, file.get_file(), line, function])
		mutex.unlock()

	func take() -> Array[String]:
		mutex.lock()
		var out := lines.duplicate()
		lines.clear()
		mutex.unlock()
		return out


const KINDS := ["box", "rigid", "deformable", "sphere", "wall_chunks", "wall_precise", "rebar_wall",
		"plank", "hinged_door", "joint_bridge", "component", "component_rigid", "morph", "profile"]
const OPS := ["slice", "strike", "notch", "punch", "pocket", "hit", "hit", "blast", "weight", "shatter",
		"save_load", "restore", "restore_now"]
const PROFILE_DIR := "res://addons/gams_godot_advanced_mesh_shatterer/profiles"
const SLOW_FRAME_MS := 300.0
const M := preload("res://addons/gams_godot_advanced_mesh_shatterer/nodes/gams_shatterable_mesh_3d.gd")

var _catcher := ErrCatcher.new()
var _rng := RandomNumberGenerator.new()
var _seed := 3
var _rounds := 60
var _only_round := -1
var _kinds: Array = KINDS.duplicate()
var _verbose := false
var _timing := false
var _round := -1
var _frame := 0
var _area: Node3D
var _bodies: Array[GAMSShatterableMesh3D] = [] # the roots under test
var _homes: Array[Transform3D] = []
var _kind := ""
var _desc := ""
var _ops: Array = []
var _restore_at := -1
var _check_at := -1
var _problems: Array[String] = []
var _stats := {}
var _last_tick := 0
var _slowest := [0.0, ""]
# Per operation (and kind of body): the longest frame it ran in.
var _op_ms := {}
var _ran_last: Array[String] = []
var _profiles: Array[String] = []
var _mats: Array[Material] = []
var _saved := {}
var _restore_ms := 0


func _initialize() -> void:
	OS.add_logger(_catcher)
	var args := OS.get_cmdline_user_args()
	if args.has("--rounds"):
		_rounds = int(args[args.find("--rounds") + 1])
	if args.has("--seed"):
		_seed = int(args[args.find("--seed") + 1])
	if args.has("--round"):
		_only_round = int(args[args.find("--round") + 1])
	if args.has("--only"):
		_kinds = Array(args[args.find("--only") + 1].split(","))
	_verbose = args.has("--verbose")
	_timing = args.has("--timing")
	for f in DirAccess.get_files_at(PROFILE_DIR):
		if f.ends_with(".tres"):
			_profiles.append(PROFILE_DIR + "/" + f)
	for c in [Color(0.8, 0.3, 0.2), Color(0.2, 0.5, 0.8)]:
		var m := StandardMaterial3D.new()
		m.albedo_color = c
		_mats.append(m)
	var ground := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1000, 1, 60)
	col.shape = box
	ground.add_child(col)
	ground.position = Vector3(480, -0.5, 0)
	root.add_child(ground)


func _physics_process(_delta: float) -> bool:
	var now := Time.get_ticks_usec()
	if _last_tick > 0 and _area != null:
		var ms := (now - _last_tick) / 1000.0
		if ms > _slowest[0]:
			_slowest = [ms, "round %d [%s] frame %d" % [_round, _desc, _frame]]
		for op in _ran_last:
			var key := "%s on %s" % [op, _kind]
			if ms > float((_op_ms.get(key, [0.0]) as Array)[0]):
				_op_ms[key] = [ms, "round %d frame %d" % [_round, _frame]]
	_ran_last = []
	_last_tick = now
	if _area == null:
		_round += 1
		if _only_round >= 0:
			if _round > _only_round:
				return _finish()
			_round = _only_round
		elif _round >= _rounds:
			return _finish()
		_build_round()
		_frame = 0
		return false
	_frame += 1
	for e in _catcher.take():
		_problem("error: " + e)
	var skip := OS.get_environment("SKIP_OPS").split(",")
	for k in _ops.size():
		if _ops[k][0] == _frame and not skip.has(str(k)):
			_do(_ops[k][1])
			_ran_last.append(_ops[k][1])
	if _frame == _restore_at:
		for w in _area.get_children():
			if w.has_meta(&"test_weight"):
				w.queue_free()
		for b in _bodies:
			if is_instance_valid(b):
				b.restore()
		_restore_ms = Time.get_ticks_msec()
		_ran_last.append("final restore")
	if _check_at < 0 and _frame > _restore_at + 5 and not _bodies.any(func(b: GAMSShatterableMesh3D) -> bool:
			return is_instance_valid(b) and b._busy_restoring()):
		_check_at = _frame + 15
	# (Wall time: background work such as a morph's blends takes real time,
	# while the frames here run faster than real time.)
	if _check_at < 0 and _frame > _restore_at + 60 * 25 and Time.get_ticks_msec() - _restore_ms > 25000:
		_problem("the repair did not finish within 25 s")
		_check_at = _frame
	if _frame == _check_at:
		_check_whole()
	if _check_at >= 0 and _frame >= _check_at + 3:
		_area.queue_free()
		_area = null
	return false


func _finish() -> bool:
	for e in _catcher.take():
		_problems.append("error after the last round: " + e)
	print("slowest frame: %.0f ms (%s)" % _slowest)
	if _slowest[0] > SLOW_FRAME_MS:
		_problems.append("slow frame: %.0f ms (%s)" % _slowest)
	if _verbose:
		print("happened: ", _stats)
	if _timing:
		var keys := _op_ms.keys()
		keys.sort_custom(func(a: String, b: String) -> bool: return _op_ms[a][0] > _op_ms[b][0])
		for key: String in keys.slice(0, 40):
			print("  %6.0f ms  %s (%s)" % [_op_ms[key][0], key, _op_ms[key][1]])
	for p in _problems:
		print("  PROBLEM  " + p)
	print("%d rounds (seed %d), %d problems" % [(_round if _only_round < 0 else 1), _seed, _problems.size()])
	return true


func _problem(text: String) -> void:
	var line := "round %d [%s]: %s" % [_round, _desc, text]
	if not _problems.has(line):
		_problems.append(line)


func _count(what: String) -> void:
	_stats[what] = int(_stats.get(what, 0)) + 1


# --- Building -------------------------------------------------------------------

func _build_round() -> void:
	_rng.seed = hash([_seed, _round])
	_area = Node3D.new()
	_area.position = Vector3(25.0 * (_round % 36), 0, 0)
	root.add_child(_area)
	_bodies.clear()
	_homes.clear()
	_ops.clear()
	_saved = {}
	_check_at = -1
	_kind = _kinds[_rng.randi() % _kinds.size()]
	_desc = _kind
	_build(_kind)
	var at := 30
	for k in _rng.randi_range(4, 10):
		at += _rng.randi_range(8, 45)
		_ops.append([at, OPS[_rng.randi() % OPS.size()]])
	_restore_at = at + 60
	if _verbose:
		print("round %d: %s ops %s" % [_round, _desc, str(_ops)])


## A closed box with its top on a second surface (two materials).
func _box_mesh(size: Vector3) -> ArrayMesh:
	var bm := BoxMesh.new()
	bm.size = size
	var arr := bm.get_mesh_arrays()
	var nor: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
	var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
	var am := ArrayMesh.new()
	for top in [false, true]:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for t in range(0, idx.size(), 3):
			if (nor[idx[t]].y > 0.5) != top:
				continue
			for k in 3:
				st.set_normal(nor[idx[t + k]])
				st.set_uv((arr[Mesh.ARRAY_TEX_UV] as PackedVector2Array)[idx[t + k]])
				st.add_vertex((arr[Mesh.ARRAY_VERTEX] as PackedVector3Array)[idx[t + k]])
		st.set_material(_mats[1 if top else 0])
		st.commit(am)
	return am


func _static_box(pos: Vector3, size: Vector3) -> StaticBody3D:
	var sb := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	col.shape = box
	sb.add_child(col)
	_area.add_child(sb)
	sb.position = pos
	return sb


## Settings from every group, each switched on now and then.
func _random_settings(m: GAMSShatterableMesh3D) -> void:
	var on: Array[String] = []
	var maybe := func(p: float) -> bool: return _rng.randf() < p
	m.restorable = true
	m.cut_resistance = 0.0 if maybe.call(0.7) else _rng.randf_range(0.5, 3.0)
	if maybe.call(0.5):
		m.restore_style = M.RestoreStyle.RESTORE_REWIND
		on.append("rewind")
	m.restore_duration = _rng.randf_range(0.3, 1.5)
	if maybe.call(0.4):
		m.restore_keeps_collision = true
		on.append("keepcol")
	if maybe.call(0.4):
		m.restore_blocked = _rng.randi_range(1, 2) as M.RestoreBlocked
		m.restore_wait_limit = _rng.randf_range(0.5, 2.0)
		on.append(["", "wait", "over"][m.restore_blocked])
	if maybe.call(0.2):
		m.auto_restore_delay = _rng.randf_range(1.0, 3.0)
		on.append("auto")
	if maybe.call(0.3):
		m.fracture_pattern = _rng.randi_range(0, 3) as M.FracturePattern
		on.append("pattern%d" % m.fracture_pattern)
	if maybe.call(0.4):
		m.explosion_speed = _rng.randf_range(-6.0, 9.0)
		on.append("expl%.0f" % m.explosion_speed)
	if maybe.call(0.3):
		m.fragment_shatter_depth = _rng.randi_range(1, 2)
		on.append("depth%d" % m.fragment_shatter_depth)
	if maybe.call(0.3):
		m.fragments_sliceable = false
		on.append("pieces-unsliceable")
	if maybe.call(0.4):
		m.hit_points = _rng.randf_range(1.0, 6.0)
		on.append("hp%.0f" % m.hit_points)
	if maybe.call(0.3):
		m.max_load = [60.0, 120.0, 250.0][_rng.randi() % 3]
		m.load_leverage = maybe.call(0.7)
		m.break_to_support = maybe.call(0.5)
		m.overload_delay = 0.0 if maybe.call(0.5) else 0.4
		on.append("load%s%s" % [" lever" if m.load_leverage else "", " to-support" if m.break_to_support else ""])
	if maybe.call(0.3):
		m.cut_marks = true
		m.bullet_holes = true
		m.show_cracks = true
		on.append("marks")
	if maybe.call(0.2):
		m.topple_check = true
		on.append("topple")
	if maybe.call(0.2):
		m.freeze_after_rest = true
		on.append("freeze")
	if maybe.call(0.2):
		m.blunt_multiplier = _rng.randf_range(0.0, 2.0)
		m.piercing_resistance = _rng.randf_range(0.0, 3.0)
		on.append("damage-types")
	if maybe.call(0.15):
		m.return_to_home = true
		on.append("home")
	if maybe.call(0.15):
		m.crumble_gravity = true
		on.append("crumble")
	if maybe.call(0.15):
		m.total_mass = _rng.randf_range(5.0, 200.0)
		on.append("mass")
	if not on.is_empty():
		_desc += " (" + ", ".join(on) + ")"


func _add(m: GAMSShatterableMesh3D, parent: Node, pos: Vector3) -> GAMSShatterableMesh3D:
	parent.add_child(m)
	if m.get_parent() is Node3D and m.get_parent() != _area:
		pass
	else:
		m.position = pos
	_bodies.append(m)
	return m


func _new_mesh(kind_name: String) -> GAMSShatterableMesh3D:
	var m := GAMSShatterableMesh3D.new()
	m.name = kind_name
	m.fragment_count = _rng.randi_range(6, 14)
	m.mesh = _box_mesh(Vector3(1.2, 0.9, 0.7))
	_random_settings(m)
	return m


func _build(kind: String) -> void:
	match kind:
		"box", "rigid", "deformable":
			var m := _new_mesh(kind)
			if kind == "rigid":
				m.body_mode = M.BodyMode.BODY_RIGID
			if kind == "deformable":
				m.deformable = true
			_add(m, _area, Vector3(0, 0.45, 0))
		"sphere":
			var m := _new_mesh(kind)
			var s := SphereMesh.new()
			s.material = _mats[0]
			m.mesh = s
			_add(m, _area, Vector3(0, 0.5, 0))
		"wall_chunks", "wall_precise", "rebar_wall":
			var m := _new_mesh(kind)
			m.mesh = _box_mesh(Vector3(2.4, 1.8, 0.3))
			m.break_radius = 0.35
			m.fragment_count = 60
			m.support_check = true
			m.partial_mode = M.PartialMode.PARTIAL_CHUNKS if kind == "wall_chunks" else M.PartialMode.PARTIAL_PRECISE
			m.rebar = kind == "rebar_wall"
			_add(m, _area, Vector3(0, 0.9, 0))
		"plank":
			var m := _new_mesh(kind)
			var length := _rng.randf_range(2.5, 6.0)
			m.mesh = _box_mesh(Vector3(length, 0.12, 0.7))
			var count := _rng.randi_range(1, 3)
			for k in count:
				var x := (-0.5 + 0.1 + 0.8 * (float(k) / maxi(1, count - 1))) * length if count > 1 else -0.3 * length
				_static_box(Vector3(x, 0.5, 0), Vector3(0.5, 1.0, 0.8))
			_add(m, _area, Vector3(0, 1.06, 0))
		"hinged_door":
			var post := _static_box(Vector3(-0.65, 1.1, 0), Vector3(0.1, 2.2, 0.1))
			var m := _new_mesh(kind)
			m.mesh = _box_mesh(Vector3(1.0, 2.0, 0.08))
			m.body_mode = M.BodyMode.BODY_RIGID
			_add(m, _area, Vector3(0, 1.05, 0))
			for y in [0.7, -0.7]:
				var h := GAMSShatterHinge.new()
				m.add_child(h)
				h.position = Vector3(-0.52, y, 0)
				h.attach_to = h.get_path_to(post)
		"joint_bridge":
			_static_box(Vector3(-1.6, 0.5, 0), Vector3(0.4, 1.0, 0.8))
			_static_box(Vector3(1.6, 0.5, 0), Vector3(0.4, 1.0, 0.8))
			var a := _new_mesh("plank_a")
			a.mesh = _box_mesh(Vector3(1.6, 0.12, 0.7))
			a.body_mode = M.BodyMode.BODY_RIGID
			_add(a, _area, Vector3(-0.8, 1.06, 0))
			var b := _new_mesh("plank_b")
			b.mesh = _box_mesh(Vector3(1.6, 0.12, 0.7))
			b.body_mode = M.BodyMode.BODY_RIGID
			_add(b, _area, Vector3(0.8, 1.06, 0))
			var j := GAMSShatterJoint.new()
			_area.add_child(j)
			j.position = Vector3(0, 1.06, 0)
			j.node_a = j.get_path_to(a)
			j.node_b = j.get_path_to(b)
		"component", "component_rigid":
			var mi := MeshInstance3D.new()
			mi.name = "OwnMesh"
			mi.mesh = _box_mesh(Vector3(1.0, 0.8, 0.6))
			var c := GAMSShatterable.new()
			c.name = "Shatterable"
			c.fragment_count = _rng.randi_range(6, 12)
			_random_settings(c)
			if kind == "component_rigid":
				var rb := RigidBody3D.new()
				var col := CollisionShape3D.new()
				var shape := BoxShape3D.new()
				shape.size = Vector3(1.0, 0.8, 0.6)
				col.shape = shape
				rb.add_child(col)
				rb.add_child(mi)
				_area.add_child(rb)
				rb.position = Vector3(0, 0.45, 0)
				c.body_mode = M.BodyMode.BODY_RIGID
			else:
				_area.add_child(mi)
				mi.position = Vector3(0, 0.4, 0)
			mi.add_child(c)
			_bodies.append(c)
		"morph":
			var m := _new_mesh(kind)
			var cube := BoxMesh.new()
			cube.size = Vector3.ONE * 0.8
			var ball := SphereMesh.new()
			ball.radius = 0.5
			ball.height = 1.0
			var morph := GAMSShatterMorph.new()
			morph.shapes = [cube, ball] as Array[Mesh]
			m.mesh = cube
			m.add_child(morph)
			_add(m, _area, Vector3(0, 0.5, 0))
		"profile":
			var m := GAMSShatterableMesh3D.new()
			m.name = "profiled"
			m.mesh = _box_mesh(Vector3(1.2, 0.9, 0.7))
			var path := _profiles[_rng.randi() % _profiles.size()]
			m.profile = load(path)
			# Keep these from the test, the rest comes from the profile.
			m.profile_overrides = PackedStringArray(["restorable", "restore_duration"])
			m.restorable = true
			m.restore_duration = 0.8
			_desc = "profile " + path.get_file().get_basename()
			_add(m, _area, Vector3(0, 0.45, 0))
	for b in _bodies:
		_homes.append(b.global_transform if b.is_inside_tree() else Transform3D())


# --- Actions ----------------------------------------------------------------------

func _family(base: GAMSShatterableMesh3D) -> Array[GAMSShatterableMesh3D]:
	var out: Array[GAMSShatterableMesh3D] = []
	for n in _area.get_tree().root.find_children("*", "GAMSShatterableMesh3D", true, false):
		var m := n as GAMSShatterableMesh3D
		if (m == base or m._restore_root == base) and m.is_inside_tree() and not m.is_shattered() \
				and m.mesh != null and m.is_visible_in_tree():
			out.append(m)
	return out


func _do(op: String) -> void:
	_count(op)
	var base: GAMSShatterableMesh3D = _bodies[_rng.randi() % _bodies.size()]
	if not is_instance_valid(base):
		return
	match op:
		"restore":
			base.restore()
			return
		"restore_now":
			base.restore(0.0)
			return
		"shatter":
			if not base.is_shattered():
				base.shatter()
			return
		"save_load":
			var t0 := Time.get_ticks_usec()
			var state := GAMSShatterableMesh3D.save_scene_state(_area)
			var t1 := Time.get_ticks_usec()
			GAMSShatterableMesh3D.load_scene_state(_area, state)
			var t2 := Time.get_ticks_usec()
			if _verbose:
				print("  save %d ms, load %d ms" % [(t1 - t0) / 1000, (t2 - t1) / 1000])
			return
		"blast":
			var p := base.global_position + Vector3(_rng.randf_range(-0.8, 0.8), 0.2, _rng.randf_range(-0.8, 0.8))
			GAMSShatterableMesh3D.explode_at(_area, p, _rng.randf_range(0.8, 2.5), _rng.randf_range(1.0, 5.0), _rng.randf_range(3.0, 10.0))
			return
		"weight":
			var w := RigidBody3D.new()
			w.set_meta(&"test_weight", true)
			w.mass = [25.0, 80.0, 150.0][_rng.randi() % 3]
			var col := CollisionShape3D.new()
			var box := BoxShape3D.new()
			box.size = Vector3(0.3, 0.3, 0.3)
			col.shape = box
			w.add_child(col)
			_area.add_child(w)
			var aabb := base.global_transform * base.get_aabb()
			w.global_position = aabb.position + aabb.size * Vector3(_rng.randf(), 1.0, _rng.randf()) + Vector3(0, 0.3, 0)
			return
	var fam := _family(base)
	if fam.is_empty():
		return
	var m := fam[_rng.randi() % fam.size()]
	var box := m.global_transform * m.get_aabb()
	var c := box.get_center() + Vector3(_rng.randf_range(-0.2, 0.2), _rng.randf_range(-0.2, 0.2), _rng.randf_range(-0.2, 0.2)) * box.size
	var n := Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1)).normalized()
	var size := box.size.length()
	match op:
		"slice":
			m.slice(Plane(n, c), n * 0.5)
		"strike":
			m.strike(Plane(n, c), c, _rng.randf_range(0.0, 5.0), n * 0.5)
		"notch":
			var fwd := n.cross(Vector3(n.y, n.z, n.x)).normalized()
			m.notch(Plane(n, c), c - fwd * size, fwd, size * _rng.randf_range(0.3, 0.9), size, 0.04)
		"punch", "pocket":
			var axes := [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
			var d: Vector3 = axes[_rng.randi() % 3] * (1.0 if _rng.randf() < 0.5 else -1.0)
			var half := (box.size * d.abs()).length() * 0.5
			var r := minf(box.size[box.size.min_axis_index()], 0.6) * 0.3
			var u := d.cross(Vector3(d.y, d.z, d.x)).normalized()
			var v := d.cross(u)
			var face := PackedVector3Array()
			for k in 5:
				var a := TAU * k / 5
				face.append(c - d * (half + 0.02) + (u * cos(a) + v * sin(a)) * r)
			m.punch(face, d, INF if op == "punch" else half * 0.6, d * 2.0, 0.01)
		"hit":
			var type := _rng.randi_range(0, M.DamageType.size() - 1) as M.DamageType
			m.hit(c, -n * 8.0, _rng.randf_range(0.5, 4.0), type, _rng.randf_range(0.0, 5.0))


# --- Checks -------------------------------------------------------------------------

func _check_whole() -> void:
	for n in root.find_children("*", "Node3D", true, false):
		var p := (n as Node3D).global_position
		if not (is_finite(p.x) and is_finite(p.y) and is_finite(p.z)):
			_problem("NaN position (%s)" % n.name)
			break
	for i in _bodies.size():
		var b := _bodies[i]
		if not is_instance_valid(b):
			_problem("a body was freed")
			continue
		var whole := not b.is_shattered() and b.mesh != null
		if not whole:
			_problem("%s not whole after the repair (shattered %s, visible %s)" % [b.name, b.is_shattered(), b.is_visible_in_tree()])
			b.restore(0.0)
			continue
		var aabb := b.mesh.get_aabb()
		if not aabb.size.is_finite() or aabb.size.length() <= 0.0:
			_problem("%s has an empty or broken mesh after the repair" % b.name)
		var left := _family(b).filter(func(f: GAMSShatterableMesh3D) -> bool: return f != b).size()
		var pieces := 0
		for n in root.find_children("*", "RigidBody3D", true, false):
			var rb := n as RigidBody3D
			if not rb.has_meta(&"ms_fragment") or not rb.is_visible_in_tree() or not rb.has_meta(&"ms_owner"):
				continue
			var owner_node: Variant = rb.get_meta(&"ms_owner")
			if owner_node == b or (is_instance_valid(owner_node) and owner_node is GAMSShatterableMesh3D \
					and (owner_node as GAMSShatterableMesh3D)._restore_root == b):
				pieces += 1
		if left > 0 or pieces > 0:
			_problem("%s: left over after the repair: %d cut parts, %d pieces" % [b.name, left, pieces])
		if b.body_mode == M.BodyMode.BODY_STATIC and b.global_position.distance_to(_homes[i].origin) > 0.05:
			_problem("%s not back home: %.2f m off" % [b.name, b.global_position.distance_to(_homes[i].origin)])
