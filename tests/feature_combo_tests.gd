extends SceneTree
## Random mixes of the load and repair features, many rounds:
## godot --headless --fixed-fps 60 --path . --script res://tests/feature_combo_tests.gd
## Each round builds either a plank on 0-4 supports (load by position, break
## to support, overload delay, rigid or static) or a crate on a moving cart
## (walls in the way, keeping collision, fly back or rewind), switches the
## settings on at random, then weights, cuts, hits, notches, explosions and
## repairs it in random order. Checks: no engine or script errors, no NaN
## positions, a plank lying on the floor never breaks from weight, and a
## final repair makes it whole again where it belongs (no pieces left over).
## Options (after --): --rounds <n> (default 40), --seed <n>, --round <i>
## (replay one round of a seed), --verbose.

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


const ROUND_FRAMES := 60 * 9
const SLOW_FRAME_MS := 250.0

var _catcher := ErrCatcher.new()
var _rng := RandomNumberGenerator.new()
var _seed := 11
var _rounds := 40
var _only := -1
var _verbose := false
var _round := -1
var _frame := 0
var _area: Node3D
var _root: GAMSShatterableMesh3D
var _kind := ""
var _desc := ""
var _ops: Array = [] # [frame, op name]
var _weights: Array[RigidBody3D] = []
var _cart: AnimatableBody3D
var _home_local := Transform3D()
var _floor_plank := false
var _overloads := 0
var _problems: Array[String] = []
var _last_tick := 0
var _slowest := [0.0, ""]
var _restore_at := -1
var _check_at := -1
var _stats := {} # what happened, over all rounds


func _initialize() -> void:
	OS.add_logger(_catcher)
	var args := OS.get_cmdline_user_args()
	if args.has("--rounds"):
		_rounds = int(args[args.find("--rounds") + 1])
	if args.has("--seed"):
		_seed = int(args[args.find("--seed") + 1])
	if args.has("--round"):
		_only = int(args[args.find("--round") + 1])
	_verbose = args.has("--verbose")
	var ground := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(800, 1, 60)
	col.shape = box
	ground.add_child(col)
	ground.position = Vector3(380, -0.5, 0)
	root.add_child(ground)


func _physics_process(_delta: float) -> bool:
	var now := Time.get_ticks_usec()
	if _last_tick > 0 and _round >= 0:
		var ms := (now - _last_tick) / 1000.0
		if ms > _slowest[0]:
			_slowest = [ms, "round %d %s" % [_round, _desc]]
	_last_tick = now
	if _area == null:
		_round += 1
		if _only >= 0:
			if _round > _only:
				return _finish()
			_round = _only # (each round seeds its own random numbers)
		elif _round >= _rounds:
			return _finish()
		_build_round()
		_frame = 0
		return false
	_frame += 1
	for e in _catcher.take():
		_problem("error: " + e)
	for k in _ops.size():
		var op: Array = _ops[k]
		if op[0] == _frame and not OS.get_environment("SKIP_OPS").split(",").has(str(k)):
			_do(op[1])
	if _frame == _restore_at:
		_clear_weights()
		_root.restore()
	if OS.get_environment("DEBUG_RESTORE") != "" and _frame > _restore_at and (_frame - _restore_at) % 30 == 0 and _check_at < 0:
		print("  +%d restoring %s shattered %s visible %s parts %d" % [_frame - _restore_at, _root._restoring, _root.is_shattered(), _root.visible, _live_parts().size()])
	# The repair is done when it says so (rewind replays the recorded flight,
	# so it can take longer than restore_duration); 20 s at most.
	if _check_at < 0 and _frame > _restore_at + 5 and not _root._busy_restoring():
		_check_at = _frame + 10
	if _check_at < 0 and _frame > _restore_at + 60 * 20:
		_problem("the repair did not finish within 20 s")
		_check_at = _frame
	if _frame == _check_at:
		_check_whole()
	if _check_at >= 0 and _frame >= _check_at + 5:
		_area.queue_free()
		_area = null
		_weights.clear()
	return false


func _finish() -> bool:
	for e in _catcher.take():
		_problems.append("error after the last round: " + e)
	print("slowest frame: %.0f ms (%s)" % _slowest)
	print("happened: ", _stats)
	if _slowest[0] > SLOW_FRAME_MS:
		_problems.append("slow frame: %.0f ms (%s)" % _slowest)
	for p in _problems:
		print("  PROBLEM  " + p)
	print("%d rounds (seed %d), %d problems" % [_round if _only < 0 else 1, _seed, _problems.size()])
	return true


func _problem(text: String) -> void:
	var line := "round %d [%s]: %s" % [_round, _desc, text]
	if not _problems.has(line):
		_problems.append(line)


# --- Building -----------------------------------------------------------------

func _build_round() -> void:
	_rng.seed = hash([_seed, _round])
	_area = Node3D.new()
	_area.position = Vector3(20.0 * (_round % 30), 0, 0)
	root.add_child(_area)
	_ops.clear()
	_weights.clear()
	_cart = null
	_overloads = 0
	_kind = "plank" if _rng.randf() < 0.6 else "cart"
	if _kind == "plank":
		_build_plank()
	else:
		_build_cart()
	# Random actions, then a full repair and the check.
	var at := 40
	var names := ["weight", "weight", "weight", "slice", "hit", "notch", "blast", "restore", "unload"] if _kind == "plank" \
			else ["blast", "hit", "slice", "restore", "walls", "shatter"]
	for k in _rng.randi_range(4, 10):
		at += _rng.randi_range(10, 50)
		_ops.append([at, names[_rng.randi() % names.size()]])
	_restore_at = maxi(at + 60, ROUND_FRAMES - 240)
	_check_at = -1
	if _verbose:
		print("round %d: %s, ops %s" % [_round, _desc, str(_ops)])


func _settings(m: GAMSShatterableMesh3D) -> void:
	m.restorable = true
	m.restore_style = GAMSShatterableMesh3D.RestoreStyle.RESTORE_REWIND if _rng.randf() < 0.5 \
			else GAMSShatterableMesh3D.RestoreStyle.RESTORE_FLY_BACK
	m.restore_duration = _rng.randf_range(0.5, 2.0)
	m.restore_keeps_collision = _rng.randf() < 0.5
	m.restore_blocked = _rng.randi_range(0, 2) as GAMSShatterableMesh3D.RestoreBlocked
	m.restore_wait_limit = _rng.randf_range(1.0, 3.0)
	m.auto_restore_delay = 0.0 if _rng.randf() < 0.6 else _rng.randf_range(1.0, 3.0)
	m.fragment_count = _rng.randi_range(6, 16)
	m.hit_points = _rng.randf_range(1.0, 4.0)
	m.cut_resistance = 0.0
	_desc += " %s%s%s %s" % [
		"rewind" if m.restore_style == GAMSShatterableMesh3D.RestoreStyle.RESTORE_REWIND else "fly",
		" keepcol" if m.restore_keeps_collision else "",
		" auto" if m.auto_restore_delay > 0.0 else "",
		["pass", "wait", "over"][m.restore_blocked]]


func _support(pos: Vector3, height: float) -> void:
	var sb := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(0.5, height, 0.8)
	col.shape = box
	sb.add_child(col)
	_area.add_child(sb)
	sb.position = pos + Vector3(0, height * 0.5, 0)


func _build_plank() -> void:
	var length := _rng.randf_range(2.5, 8.0)
	var count: int = [0, 1, 2, 2, 3, 3, 4][_rng.randi() % 7]
	var yaw := _rng.randf() * TAU if _rng.randf() < 0.4 else 0.0
	var dir := Vector3(cos(yaw), 0, -sin(yaw))
	var height := 0.0 if count == 0 else 1.0
	var spots: Array[float] = []
	if count == 1:
		spots.append(_rng.randf_range(-0.45, 0.0) * length)
	elif count >= 2:
		for k in count:
			var t := -0.5 + 0.06 + 0.88 * float(k) / (count - 1)
			spots.append(t * length + _rng.randf_range(-0.1, 0.1))
	for s in spots:
		_support(dir * s, 1.0)
	var m := GAMSShatterableMesh3D.new()
	m.name = "Plank"
	var box := BoxMesh.new()
	box.size = Vector3(length, 0.12, 0.7)
	m.mesh = box
	m.max_load = [60.0, 120.0, 250.0][_rng.randi() % 3]
	m.load_leverage = _rng.randf() < 0.8
	m.break_to_support = _rng.randf() < 0.6
	m.overload_delay = 0.0 if _rng.randf() < 0.5 else 0.5
	m.body_mode = GAMSShatterableMesh3D.BodyMode.BODY_RIGID if _rng.randf() < 0.15 else GAMSShatterableMesh3D.BodyMode.BODY_STATIC
	_desc = "plank %.1fm %d supports%s%s%s%s" % [length, count, " lever" if m.load_leverage else "",
			" to-support" if m.break_to_support else "", " rigid" if m.body_mode == GAMSShatterableMesh3D.BodyMode.BODY_RIGID else "",
			" yaw" if yaw != 0.0 else ""]
	_settings(m)
	_area.add_child(m)
	m.transform = Transform3D(Basis(Vector3.UP, yaw), Vector3(0, height + 0.06, 0))
	_root = m
	_watch(m)
	_floor_plank = count == 0 and m.load_leverage and m.body_mode == GAMSShatterableMesh3D.BodyMode.BODY_STATIC
	m.broke.connect(func(kind: StringName, _p: Vector3, _s: float, _f: Array[RigidBody3D]) -> void:
		if kind == &"overload":
			_overloads += 1)
	_home_local = m.transform


func _build_cart() -> void:
	_cart = AnimatableBody3D.new()
	_cart.name = "Cart"
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2.0, 0.2, 2.0)
	col.shape = box
	_cart.add_child(col)
	_area.add_child(_cart)
	_cart.position = Vector3(0, 0.1, 0)
	var moving := _rng.randf() < 0.7
	if moving:
		var tw := _cart.create_tween().set_loops()
		tw.tween_property(_cart, "position:x", 5.0, 3.0)
		tw.tween_property(_cart, "position:x", 0.0, 3.0)
	var m := GAMSShatterableMesh3D.new()
	m.name = "Crate"
	var look := BoxMesh.new()
	look.size = Vector3.ONE * 0.9
	m.mesh = look
	m.explosion_speed = _rng.randf_range(2.0, 6.0)
	_desc = "cart%s" % (" moving" if moving else "")
	_settings(m)
	_cart.add_child(m)
	m.position = Vector3(0, 0.55, 0)
	_root = m
	_watch(m)
	_floor_plank = false
	_home_local = m.transform


func _count(what: String) -> void:
	_stats[what] = int(_stats.get(what, 0)) + 1


func _watch(m: GAMSShatterableMesh3D) -> void:
	m.broke.connect(func(kind: StringName, _p: Vector3, _s: float, _f: Array[RigidBody3D]) -> void:
		_count(str(kind)))
	m.restored.connect(func() -> void: _count("restored"))


# --- Actions --------------------------------------------------------------------

func _world_point() -> Vector3:
	var aabb := _root.global_transform * _root.mesh.get_aabb()
	return aabb.position + aabb.size * Vector3(_rng.randf(), 1.0, _rng.randf())


func _live_parts() -> Array[GAMSShatterableMesh3D]:
	var out: Array[GAMSShatterableMesh3D] = []
	for n in root.find_children("*", "GAMSShatterableMesh3D", true, false):
		var sm := n as GAMSShatterableMesh3D
		if (sm == _root or sm._restore_root == _root) and sm.is_visible_in_tree() and not sm.is_shattered() and sm.mesh != null:
			out.append(sm)
	return out


func _do(op: String) -> void:
	_count("op " + op)
	var parts := _live_parts()
	var target: GAMSShatterableMesh3D = parts[_rng.randi() % parts.size()] if not parts.is_empty() else null
	match op:
		"weight":
			var w := RigidBody3D.new()
			w.mass = [25.0, 50.0, 100.0, 150.0][_rng.randi() % 4]
			var col := CollisionShape3D.new()
			var box := BoxShape3D.new()
			box.size = Vector3(0.35, 0.3, 0.35)
			col.shape = box
			w.add_child(col)
			_area.add_child(w)
			var p := _world_point()
			w.global_position = p + Vector3(0, 0.3, 0)
			_weights.append(w)
		"unload":
			_clear_weights()
		"slice":
			if target != null:
				var c := target.global_transform * target.mesh.get_aabb().get_center()
				var n := Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-0.3, 0.3), _rng.randf_range(-1, 1)).normalized()
				target.slice(Plane(n, c + n * _rng.randf_range(-0.3, 0.3)))
		"hit":
			if target != null:
				target.hit(target.global_transform * target.mesh.get_aabb().get_center(), Vector3(0, -5, 0), _rng.randf_range(0.5, 3.0))
		"notch":
			if target != null:
				var c := target.global_transform * target.mesh.get_aabb().get_center()
				target.notch(Plane(target.global_basis.x.normalized(), c), c + Vector3(0, 0.3, 0), Vector3.DOWN, 0.1, 0.5)
		"blast":
			var p := _root.global_position + Vector3(_rng.randf_range(-1, 1), 0.3, _rng.randf_range(-1, 1))
			GAMSShatterableMesh3D.explode_at(_area, p, _rng.randf_range(1.0, 2.5), _rng.randf_range(1.0, 4.0), _rng.randf_range(4.0, 9.0))
		"shatter":
			if not _root.is_shattered():
				_root.shatter()
		"restore":
			_root.restore()
		"walls":
			# Walls come up around the crate (the pieces may have to wait or climb).
			for k in 4:
				var wall := StaticBody3D.new()
				var col := CollisionShape3D.new()
				var box := BoxShape3D.new()
				box.size = Vector3(2.8, 0.9, 0.15)
				col.shape = box
				wall.add_child(col)
				_area.add_child(wall)
				var a := k * PI * 0.5
				wall.global_position = _root.global_position + Vector3(sin(a), 0, cos(a)) * 1.3 + Vector3(0, 0.45, 0)
				wall.global_basis = Basis(Vector3.UP, a)
				# Gone again before the final repair.
				wall.get_tree().create_timer(2.0, true, true).timeout.connect(wall.queue_free)


func _clear_weights() -> void:
	for w in _weights:
		if is_instance_valid(w):
			w.queue_free()
	_weights.clear()


# --- Checks ---------------------------------------------------------------------

func _check_whole() -> void:
	if _floor_plank and _overloads > 0:
		_problem("a plank lying on the floor broke from weight")
	for n in root.find_children("*", "RigidBody3D", true, false):
		var b := n as RigidBody3D
		var p := b.global_position
		if not (is_finite(p.x) and is_finite(p.y) and is_finite(p.z)):
			_problem("a body has a NaN position (%s)" % b.name)
	if _root.is_shattered() or not _root.is_visible_in_tree():
		_problem("not whole after the repair (shattered %s, visible %s)" % [_root.is_shattered(), _root.is_visible_in_tree()])
		_root.restore(0.0)
		return
	var left := 0
	for n in root.find_children("*", "GAMSShatterableMesh3D", true, false):
		var sm := n as GAMSShatterableMesh3D
		if sm != _root and sm._restore_root == _root and sm.is_visible_in_tree():
			left += 1
	var pieces := 0
	for n in root.find_children("*", "RigidBody3D", true, false):
		var b := n as RigidBody3D
		if not b.has_meta(&"ms_fragment") or not b.is_visible_in_tree() or not b.has_meta(&"ms_owner"):
			continue
		var owner_node: Variant = b.get_meta(&"ms_owner")
		if owner_node == _root or (is_instance_valid(owner_node) and owner_node is GAMSShatterableMesh3D \
				and (owner_node as GAMSShatterableMesh3D)._restore_root == _root):
			pieces += 1
	if left > 0 or pieces > 0:
		_problem("left over after the repair: %d cut parts, %d pieces" % [left, pieces])
	# Home: a static plank where it was; the crate where it was on the cart.
	var now := _root.transform
	if _root.body_mode == GAMSShatterableMesh3D.BodyMode.BODY_STATIC and now.origin.distance_to(_home_local.origin) > 0.05:
		_problem("not back home: %.2f m off" % now.origin.distance_to(_home_local.origin))
