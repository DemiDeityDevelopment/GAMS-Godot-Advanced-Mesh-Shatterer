extends SceneTree
## Bugs found by the matrix test, each kept as a fixed check:
## godot --headless --fixed-fps 60 --path . --script res://tests/regression_tests.gd
## 1. A state saved during a repair and loaded goes on with the repair (no
##    pieces left lying around), for flying back, rewind and the wall modes.
## 2. Loading during a morph calls the morph off; the next restore works.
## 3. The piece pool skips pieces that were freed with their scene.
## 4. "Go around" pieces whose home is covered give up and pass through.
## 5. A cut that leaves a sliver too thin for a mesh adds no chunk.
## 6. A carved shape is fractured in the background before the next break.
## 7. Loaded pieces keep their settings list (a second save is fast).
## 8. A held piece that is cut gets a clean hull (corners only).

var _frame := 0
var _area: Node3D
var _case := 0
var _m: GAMSShatterableMesh3D
var _fails := 0
var _checks := 0
const CASES := [
	{"style": 0, "blocked": 0}, {"style": 1, "blocked": 0}, {"style": 0, "blocked": 1}, {"style": 0, "blocked": 2},
	{"morph": true}, {"pool": true}, {"covered": true}, {"sliver": true}, {"refracture": true},
	{"resave": true}, {"held_hull": true},
]


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])


func _pieces() -> int:
	return root.find_children("*", "RigidBody3D", true, false).filter(func(b: Node) -> bool:
		return b.has_meta(&"ms_fragment") and (b as Node3D).is_visible_in_tree() and b.get_meta(&"ms_owner", null) == _m).size()


func _build() -> void:
	_area = Node3D.new()
	root.add_child(_area)
	var g := StaticBody3D.new()
	var c := CollisionShape3D.new()
	var b := BoxShape3D.new()
	b.size = Vector3(40, 1, 40)
	c.shape = b
	g.add_child(c)
	g.position.y = -0.5
	_area.add_child(g)
	_m = GAMSShatterableMesh3D.new()
	_m.name = "Box"
	var cube := BoxMesh.new()
	_m.mesh = cube
	_m.restorable = true
	_m.fragment_count = 10
	var spec: Dictionary = CASES[_case]
	_m.restore_style = spec.get("style", 0)
	_m.restore_blocked = spec.get("blocked", 0)
	if spec.get("covered", false):
		_m.restore_blocked = GAMSShatterableMesh3D.RestoreBlocked.BLOCKED_GO_AROUND
		_m.restore_wait_limit = 1.0
	if spec.get("refracture", false) or spec.get("sliver", false):
		_m.mesh = _box(Vector3(1.2, 0.9, 0.7))
		_m.profile = load("res://addons/gams_godot_advanced_mesh_shatterer/profiles/concrete_wall.tres")
	if spec.get("morph", false):
		var ball := SphereMesh.new()
		var morph := GAMSShatterMorph.new()
		morph.shapes = [cube, ball] as Array[Mesh]
		_m.add_child(morph)
	_area.add_child(_m)
	_m.position.y = 0.5


func _physics_process(_delta: float) -> bool:
	if _case >= CASES.size():
		print("%d checks, %d failed" % [_checks, _fails])
		return true
	var spec: Dictionary = CASES[_case]
	_frame += 1
	if _frame == 1:
		_build()
	if spec.get("covered", false):
		# Something static is put where the mesh stood: the pieces can't
		# come down onto their home and must give up and pass through.
		if _frame == 10:
			_m.shatter()
		if _frame == 60:
			var lid := StaticBody3D.new()
			var lc := CollisionShape3D.new()
			var lb := BoxShape3D.new()
			lb.size = Vector3(0.6, 0.6, 0.6)
			lc.shape = lb
			lid.add_child(lc)
			_area.add_child(lid)
			lid.position = Vector3(0, 0.5, 0)
			_m.restore()
		if _frame > 60 and _m._busy_restoring() and _frame < 60 + 60 * 20:
			return false
		if _frame > 60:
			_check(not _m.is_shattered() and _pieces() == 0, "go around: home covered, the repair still ends (after %.1f s)" % ((_frame - 60) / 60.0))
			_next()
		return false
	if spec.get("sliver", false):
		if _frame == 10:
			_m.hit(_m.global_position + Vector3(0.5, 0, 0), Vector3.LEFT * 8.0, 2.0)
		if _frame == 30:
			var before := _m._chunk_nodes.size()
			var empty := GAMSShatterGeometry.new()
			var got := _m._add_chunk(empty) if _m._chunk_data != null else -1
			_check(got == -1 and _m._chunk_nodes.size() == before, "chunk wall: a sliver too thin for a mesh adds no chunk")
			_next()
		return false
	if spec.get("refracture", false):
		if _frame == 10:
			_pocket(Vector3.RIGHT)
		# (Wait in real time: the background work takes wall time.)
		if _frame > 10 and _frame < 3000 and (_m._refrac_task < 0 or not WorkerThreadPool.is_task_completed(_m._refrac_task)):
			return false
		if _frame > 10 and _wait_tick < 0:
			_check(_m._refrac_for != null and _m._refrac_for == _m._base_geom, "carved wall: its fracture is worked out in the background")
			_wait_tick = _frame
			GAMSShatterableMesh3D.explode_at(_area, _m.global_position + Vector3(0.9, 0, 0), 1.5)
			_check(_m._chunk_data != null and _m._refrac_for == null, "carved wall: the blast used the background fracture")
		if _wait_tick >= 0 and _frame >= _wait_tick + 10:
			_wait_tick = -1
			_next()
		return false
	if spec.get("resave", false):
		if _frame == 10:
			_m.shatter()
		if _frame == 30:
			GAMSShatterableMesh3D.load_scene_state(_area, GAMSShatterableMesh3D.save_scene_state(_area))
			var loaded := root.find_children("*", "GAMSShatterableMesh3D", true, false).filter(func(n: Node) -> bool:
					return n != _m and n.get_parent() is RigidBody3D)
			_check(not loaded.is_empty() and loaded.all(func(n: GAMSShatterableMesh3D) -> bool: return not n._settings_cache.is_empty()),
					"loaded pieces keep their settings list (%d pieces)" % loaded.size())
			_next()
		return false
	if spec.get("held_hull", false):
		if _frame == 2:
			var body := RigidBody3D.new()
			var mi := MeshInstance3D.new()
			body.add_child(mi)
			var col := CollisionShape3D.new()
			body.add_child(col)
			_area.add_child(body)
			var am := ArrayMesh.new()
			am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
			GAMSShatterableMesh3D._set_piece_mesh(body, mi, am, [])
			var n := (col.shape as ConvexPolygonShape3D).points.size()
			_check(n == 8, "a held piece that is cut gets the hull's corners only (%d points, the box mesh has %d vertices)" % [
					n, am.surface_get_array_len(0)])
			_next()
		return false
	if spec.get("pool", false):
		# Pieces go back to the pool, then their scene is freed with them
		# parked; the next break must not pick up a dead piece.
		if _frame == 10:
			_m.shatter()
		if _frame == 40:
			_m.restore(0.0) # pieces back to the pool
			GAMSShatterPool.prewarm(4)
		if _frame == 45:
			for p in GAMSShatterPool._free:
				if is_instance_valid(p) and p.get_parent() != null:
					p.get_parent().remove_child(p)
				if is_instance_valid(p):
					_area.add_child(p) # (as if parked inside the level)
			_area.queue_free()
		if _frame == 50:
			_build()
		if _frame == 60:
			var made := _m.shatter()
			_check(made.size() > 0 and made.all(func(b: RigidBody3D) -> bool: return is_instance_valid(b)),
					"pool: breaking after the level was freed takes only live pieces")
			_next()
		return false
	if _frame == 10:
		_m.shatter()
	if _frame == 50:
		_m.restore()
	if _frame == 60:
		var state := GAMSShatterableMesh3D.save_scene_state(_area)
		GAMSShatterableMesh3D.load_scene_state(_area, state)
	# (A morph works out its blends in the background, in real time, while
	# these frames run faster: wait until the repair says it is done.)
	if _frame >= 600 and _m._busy_restoring() and _frame < 20000:
		return false
	if _frame >= 600:
		_check(not _m.is_shattered() and _pieces() == 0, "%s: loaded during a repair, it ends whole with no pieces left (%d left)" % [
				"morph" if spec.get("morph", false) else ["fly", "rewind"][spec["style"]] + " " + ["pass", "wait", "over"][spec["blocked"]], _pieces()])
		_next()
	return false


var _wait_tick := -1


func _box(size: Vector3) -> BoxMesh:
	var b := BoxMesh.new()
	b.size = size
	return b


func _pocket(d: Vector3) -> void:
	var half := 0.6
	var u := d.cross(Vector3(d.y, d.z, d.x)).normalized()
	var v := d.cross(u)
	var face := PackedVector3Array()
	for k in 5:
		var a := TAU * k / 5
		face.append(_m.global_position + d * (half + 0.02) + (u * cos(a) + v * sin(a)) * 0.2)
	_m.punch(face, -d, half * 0.6, -d * 2.0, 0.01)


func _next() -> void:
	if is_instance_valid(_area):
		_area.queue_free()
	_case += 1
	_frame = 0
