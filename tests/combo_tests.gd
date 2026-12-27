extends SceneTree
## Every kind of cut and damage after every other one, on every kind of body:
## godot --headless --fixed-fps 60 --path . --script res://tests/combo_tests.gd
## Checks after each step: the meshes stay valid (finite positions, normals
## and UVs, no faces without UVs or material, closed where they should be, not
## too many triangles or surfaces), loose pieces have collision, no step or
## frame takes long, and restore makes every body whole again.
## Options (after --): --pairs (only the 36 pairs), --chain (only the long
## chain of 25 steps on the same bodies), --round slice,hit (one round),
## --only sphere (one kind of body), --step-frames <n>, --verbose (step
## times; with a .work folder it also saves what a failing step started from).
## Environment COMBO_OPEN=1 prints open edges, doubled edges and volume of
## every changed mesh after each step.

const OPS := ["slice", "notch", "punch", "pocket", "hit", "restore"]
const ALL_TYPES := ["two_materials", "rigid", "deformable", "sphere", "wall_chunks", "wall_precise", "rebar_wall"]
var TYPES: Array = ALL_TYPES.duplicate() # --only <kind> limits it
const STEP_FRAMES := 4
var _step_frames := STEP_FRAMES # --step-frames <n>
const SETTLE_FRAMES := 40
const CHAIN_OPS := 25
const SLOW_STEP_MS := 120.0
const SLOW_FRAME_MS := 120.0

var _root: Node3D
var _rng := RandomNumberGenerator.new()
var _pairs: Array = [] # [op a, op b] per round, then "chain"
var _round := -1
var _bases: Array[GAMSShatterableMesh3D] = []
var _plan: Array = [] # ops for this round
var _step := 0
var _wait := 0
var _volumes := {} # base -> intact volume
var _errors: Array[String] = []
var _error_keys := {}
var _worst_step := [0.0, ""]
var _worst_frame := [0.0, ""]
var _last_tick := 0
var _current := ""
var _steps_done := 0
var _mats: Array[Material] = []
var _interior: Material
var _dumps := 0


func _initialize() -> void:
	_rng.seed = 7
	var args := OS.get_cmdline_user_args()
	if args.has("--step-frames"):
		_step_frames = int(args[args.find("--step-frames") + 1])
	if args.has("--only") and args.find("--only") + 1 < args.size():
		TYPES = Array(args[args.find("--only") + 1].split(","))
	_root = Node3D.new()
	root.add_child(_root)
	var g := StaticBody3D.new()
	var gc := CollisionShape3D.new()
	var gb := BoxShape3D.new()
	gb.size = Vector3(400, 1, 60)
	gc.shape = gb
	g.add_child(gc)
	g.position = Vector3(100, -0.5, 0)
	_root.add_child(g)
	for c in [Color(0.8, 0.3, 0.2), Color(0.2, 0.5, 0.8)]:
		var m := StandardMaterial3D.new()
		m.albedo_color = c
		_mats.append(m)
	_interior = StandardMaterial3D.new()
	for a in OPS:
		for b in OPS:
			_pairs.append([a, b])
	if OS.get_cmdline_user_args().has("--chain"):
		_pairs.clear()
	if args.has("--round") and args.find("--round") + 1 < args.size():
		_pairs = [Array(args[args.find("--round") + 1].split(","))]
	elif not args.has("--pairs"):
		_pairs.append("chain")




func _physics_process(_delta: float) -> bool:
	var now := Time.get_ticks_usec()
	if _last_tick > 0 and _round >= 0:
		var ms := (now - _last_tick) / 1000.0
		if ms > _worst_frame[0]:
			_worst_frame = [ms, _current]
	if _wait > 0:
		_wait -= 1
		_last_tick = Time.get_ticks_usec()
		return false
	_run_pending_checks()
	if _round < 0 or _step >= _plan.size():
		if _round >= 0:
			_finish_round()
		_round += 1
		if _round >= _pairs.size():
			_report()
			return true
		_start_round()
		printerr("round %d/%d %s" % [_round + 1, _pairs.size(), str(_pairs[_round])])
		_last_tick = Time.get_ticks_usec()
		return false
	var op: String = _plan[_step]
	_step += 1
	for i in _bases.size():
		_do(_bases[i], op, TYPES[i])
	_wait = SETTLE_FRAMES if op == "restore" else _step_frames
	_last_tick = Time.get_ticks_usec()
	return false


func _start_round() -> void:
	for b in _root.get_children():
		if b is GAMSShatterableMesh3D or b is RigidBody3D:
			b.queue_free()
	_bases.clear()
	_volumes.clear()
	var p: Variant = _pairs[_round]
	_plan = []
	if p is Array:
		_plan = [p[0], p[1], "restore"]
	else:
		for k in CHAIN_OPS:
			_plan.append(OPS[_rng.randi() % (OPS.size() - 1)])
		_plan.append("restore")
	_step = 0
	for i in TYPES.size():
		_bases.append(_make(TYPES[i], Vector3(i * 12.0, 0, 0)))
	_wait = SETTLE_FRAMES # background preparation (chunks, rebar)


func _make(kind: String, at: Vector3) -> GAMSShatterableMesh3D:
	var m := GAMSShatterableMesh3D.new()
	m.name = kind
	m.restorable = true
	m.restore_duration = 0.2
	m.cut_resistance = 1.0
	m.fragment_count = 8
	m.interior_material = _interior
	m.mesh = _two_material_box(Vector3(1.2, 0.9, 0.7))
	m.position = at + Vector3(0, 0.45, 0)
	match kind:
		"rigid":
			m.body_mode = GAMSShatterableMesh3D.BodyMode.BODY_RIGID
		"deformable":
			m.deformable = true
		"sphere":
			var s := SphereMesh.new()
			s.material = _mats[0]
			m.mesh = s
			m.position = at + Vector3(0, 0.5, 0)
		"wall_chunks", "wall_precise", "rebar_wall":
			m.mesh = _two_material_box(Vector3(2.4, 1.8, 0.3))
			m.position = at + Vector3(0, 0.9, 0)
			m.break_radius = 0.35
			m.fragment_count = 60
			m.support_check = true
			m.partial_mode = GAMSShatterableMesh3D.PartialMode.PARTIAL_PRECISE if kind != "wall_chunks" \
					else GAMSShatterableMesh3D.PartialMode.PARTIAL_CHUNKS
			if kind == "rebar_wall":
				m.rebar = true
	_root.add_child(m)
	_volumes[m] = GAMSShatterGeometry.from_mesh(m.mesh).get_volume()
	return m


## A closed box with its top on a second surface (two materials).
func _two_material_box(size: Vector3) -> ArrayMesh:
	var bm := BoxMesh.new()
	bm.size = size
	var arr := bm.get_mesh_arrays()
	var pos: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var nor: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
	var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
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
				st.set_uv(uv[idx[t + k]])
				st.add_vertex(pos[idx[t + k]])
		st.set_material(_mats[1 if top else 0])
		st.commit(am)
	return am


## The live meshes of the family [param base] belongs to (itself and its pieces).
func _family(base: GAMSShatterableMesh3D) -> Array[GAMSShatterableMesh3D]:
	var out: Array[GAMSShatterableMesh3D] = []
	for n in _root.find_children("*", "GAMSShatterableMesh3D", true, false):
		var m := n as GAMSShatterableMesh3D
		if (m == base or m._origin == base) and m.is_inside_tree() and not m.is_shattered() and m.mesh != null:
			out.append(m)
	return out


func _do(base: GAMSShatterableMesh3D, op: String, kind: String) -> void:
	_current = "%s on %s (round %s)" % [op, kind, str(_pairs[_round])]
	if not is_instance_valid(base):
		return
	var t0 := Time.get_ticks_usec()
	if op == "restore":
		base.restore(0.0)
	else:
		var fam := _family(base)
		if fam.is_empty():
			return
		# The biggest piece (cuts on crumbs prove little).
		var m := fam[0]
		for f in fam:
			if f.get_aabb().get_volume() > m.get_aabb().get_volume():
				m = f
		var box := m.global_transform * m.get_aabb()
		if args_verbose():
			_last_input[base] = {"geom": m._cuttable_geometry().to_dict(), "xf": m.global_transform, "op": op,
					"base_geom": m._base_geom.to_dict() if m._base_geom != null else {},
					"needs_repair": m._geom_needs_repair, "region": m._repair_region, "rng": _rng.state}
		var c := box.get_center() + Vector3(_rng.randf_range(-0.15, 0.15), _rng.randf_range(-0.15, 0.15), _rng.randf_range(-0.15, 0.15)) * box.size
		var n := Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1)).normalized()
		var size := box.size.length()
		match op:
			"slice":
				m.slice(Plane(n, c), n * 0.5)
			"notch":
				var fwd := n.cross(Vector3(n.y, n.z, n.x)).normalized()
				m.notch(Plane(n, c), c - fwd * size, fwd, size * _rng.randf_range(0.5, 1.1), size, 0.04)
			"punch", "pocket":
				var axes := [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
				var d: Vector3 = axes[_rng.randi() % 3] * (1.0 if _rng.randf() < 0.5 else -1.0)
				var half := (box.size * d.abs()).length() * 0.5
				var r := minf(box.size[box.size.min_axis_index()], 0.6) * 0.3
				var u := d.cross(Vector3(d.y, d.z, d.x)).normalized()
				var v := d.cross(u)
				var face := PackedVector3Array()
				var corners := 4 if _rng.randf() < 0.5 else 7
				for k in corners:
					var a := TAU * k / corners
					face.append(c - d * (half + 0.02) + (u * cos(a) + v * sin(a)) * r)
				m.punch(face, d, INF if op == "punch" else half * 0.6, d * 2.0, 0.01)
			"hit":
				m.hit(c, -n * 8.0, 3.0)
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	if OS.get_cmdline_user_args().has("--verbose"):
		var tris := 0
		for f in _family(base):
			tris += f.mesh.get_faces().size() / 3
		printerr("%s: %.1f ms, family %d meshes %d tris" % [_current, ms, _family(base).size(), tris])
	_steps_done += 1
	if ms > _worst_step[0]:
		_worst_step = [ms, _current]
	if ms > SLOW_STEP_MS:
		_error("slow step %.0f ms" % ms, _current)
	# Checked once the step has settled (just before the next one): the
	# shown mesh is repaired in the background a frame or two later.
	_pending_checks.append([base, kind, _current])




var _pending_checks: Array = []
func _run_pending_checks() -> void:
	var keep := _current
	for pc: Array in _pending_checks:
		if is_instance_valid(pc[0]):
			_current = pc[2]
			# (Headless frames are much shorter than real ones: let a
			# background repair still running finish first.)
			for m in _family(pc[0]):
				if m._shown_repair_task >= 0:
					m._finish_shown_repair()
			_check_family(pc[0], pc[1])
	_pending_checks.clear()
	_current = keep


var _bad := {} # meshes already reported (by instance id)
var _last_input := {} # base -> what the last step started from (--verbose)
var _fail_dumps := 0
func _check_family(base: GAMSShatterableMesh3D, kind: String) -> void:
	for m in _family(base):
		# A mesh only changes when a step touches it: check new or changed ones.
		var sig := m.mesh.get_instance_id()
		if m.get_meta(&"combo_sig", -1) == sig:
			continue
		m.set_meta(&"combo_sig", sig)
		var e := _mesh_error(m)
		if OS.get_environment("COMBO_OPEN") != "" and m._chunk_data == null and not m.deformable:
			var gg := GAMSShatterGeometry.from_mesh(m.mesh)
			var de := {}
			var dbl := 0
			for t in gg.triangle_count():
				for k in 3:
					var key := [gg.positions[t * 3 + k], gg.positions[t * 3 + (k + 1) % 3]]
					if de.has(key):
						dbl += 1
					de[key] = true
			printerr("    %s tris %d open %.4f odd %d vol %.5f dbl %d" % [m.name, gg.triangle_count(), _hole_length(gg), _odd_rays(gg, 32), gg.get_volume(), dbl])
		if e != "":
			var first := not _bad.has(m.get_instance_id())
			_bad[m.get_instance_id()] = true
			if first:
				_error(e, "%s (%s)" % [_current, m.name])
				if args_verbose() and _last_input.has(base) and _fail_dumps < 6 and not e.ends_with("duplicate triangles") \
						and DirAccess.dir_exists_absolute("res://.work"):
					var f := FileAccess.open("res://.work/fail_%d.bin" % _fail_dumps, FileAccess.WRITE)
					f.store_var({"input": _last_input[base], "error": e, "where": _current, "mesh": GAMSShatterGeometry.from_mesh(m.mesh).to_dict()})
					f.close()
					printerr("dumped fail_%d: %s %s" % [_fail_dumps, e, _current])
					_fail_dumps += 1
		var rb := m.get_rigid_body()
		if m != base and rb != null and is_instance_valid(rb) and rb.find_children("*", "CollisionShape3D", true, false).is_empty() \
				and not rb.freeze:
			_error("loose piece without collision", _current)


func _mesh_error(m: GAMSShatterableMesh3D) -> String:
	var mesh := m.mesh
	if mesh.get_surface_count() > 256:
		return "more than 256 surfaces"
	# The same triangle twice. Copies lying exactly on each other with the same surface, normals and
	# UVs draw identically (same depth, same colour): invisible, not counted.
	# Copies that differ in any of these can flicker.
	var seen := {}
	var dups := 0
	for s in mesh.get_surface_count():
		var sa := mesh.surface_get_arrays(s)
		var sp: PackedVector3Array = sa[Mesh.ARRAY_VERTEX]
		var sn: PackedVector3Array = sa[Mesh.ARRAY_NORMAL] if sa[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
		var su: PackedVector2Array = sa[Mesh.ARRAY_TEX_UV] if sa[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
		var si: PackedInt32Array = sa[Mesh.ARRAY_INDEX] if sa[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var n_idx := si.size() if not si.is_empty() else sp.size()
		for t in n_idx / 3:
			var ids := [si[t * 3], si[t * 3 + 1], si[t * 3 + 2]] if not si.is_empty() else [t * 3, t * 3 + 1, t * 3 + 2]
			var a0 := sp[ids[0]]
			var a1 := sp[ids[1]]
			var a2 := sp[ids[2]]
			# (Slivers that close tiny gaps can look alike at this precision.)
			var longest := maxf(a0.distance_to(a1), maxf(a1.distance_to(a2), a2.distance_to(a0)))
			if (a1 - a0).cross(a2 - a0).length() < longest * 1e-3: # height under 1 mm
				continue
			# Corners sorted by position, each with its normal and UV.
			var corners := []
			for k in 3:
				corners.append([sp[ids[k]].snapped(Vector3.ONE * 1e-4), sn[ids[k]] if not sn.is_empty() else Vector3.ZERO,
						su[ids[k]] if not su.is_empty() else Vector2.ZERO])
			corners.sort_custom(func(x: Array, y: Array) -> bool: return str(x[0]) < str(y[0]))
			var key := str([corners[0][0], corners[1][0], corners[2][0]])
			var nrm := (a1 - a0).cross(a2 - a0).normalized()
			if seen.has(key):
				var other: Array = seen[key]
				# A front and back pair is a thin fin (closed, invisible from
				# outside); only the same side twice can show.
				if (other[0] as Vector3).dot(nrm) > 0.0:
					var same: bool = other[1] == s
					for k in 3:
						# (Float noise from different cuts: far below a texel.)
						same = same and (other[2][k][1] as Vector3).distance_to(corners[k][1]) < 0.01 \
								and (other[2][k][2] as Vector2).distance_to(corners[k][2]) < 0.002
					if not same:
						dups += 1
			seen[key] = [nrm, s, corners]

	var tris := 0
	for s in mesh.get_surface_count():
		var arr := mesh.surface_get_arrays(s)
		var pos: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var nor: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var count := idx.size() if not idx.is_empty() else pos.size()
		if count % 3 != 0:
			return "index count not a multiple of 3"
		tris += count / 3
		if arr[Mesh.ARRAY_TEX_UV] == null:
			return "surface %d without UVs" % s
		var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
		if uv.size() != pos.size():
			return "surface %d: UV count differs" % s
		var lo := Vector2(INF, INF)
		var hi := -lo
		for k in pos.size():
			if not pos[k].is_finite() or not uv[k].is_finite() or absf(uv[k].x) > 1e4 or absf(uv[k].y) > 1e4:
				return "surface %d: NaN/huge position or UV" % s
			if nor.size() == pos.size() and (not nor[k].is_finite() or nor[k].length_squared() < 0.25):
				return "surface %d: bad normal" % s
			lo = lo.min(uv[k])
			hi = hi.max(uv[k])
		if count >= 6 and (hi - lo).length() < 1e-6:
			return "surface %d: all UVs the same (no texture)" % s
		if m.get_active_material(s) == null:
			return "surface %d without material" % s
	if tris > 20000:
		return "%d triangles" % tris
	if m._chunk_data == null and not m.deformable:
		var g := GAMSShatterGeometry.from_mesh(mesh)
		var gap := _hole_length(g)
		if gap > 0.01:
			# Open edges can still be hairline T-junctions: rays through the
			# mesh tell. Through a closed shell each ray crosses it an even
			# number of times; through a real hole often an odd number.
			var odd := _odd_rays(g, 64)
			if odd < 3:
				gap = 0.0
			else:
				gap = -odd
		if gap < 0.0 and _dumps < 4 and DirAccess.dir_exists_absolute("res://.work"):
			_dumps += 1
			ResourceSaver.save(mesh, "res://.work/hole_case_%d.res" % _dumps)
			printerr("dumped hole_case_%d: %s on %s" % [_dumps, _current, m.name])
		if gap < 0.0:
			return "mesh has holes (%d of 64 rays see through it)" % int(-gap)
		if g.get_volume() <= 0.0:
			return "volume %.5f" % g.get_volume()
	if dups > 0:
		return "%d duplicate triangles" % dups
	return ""


## Open edge length that is a real gap: T-junctions (no visible gap) are
## split first, then edges without a partner are summed.
func _hole_length(g: GAMSShatterGeometry) -> float:
	var raw := _open_length(g, 1e-4)
	if raw < 0.01:
		return raw
	var tol := maxf(1e-6, g.get_aabb().size.length() * 1e-5)
	var gg := g.duplicate_geometry()
	gg.fix_t_junctions(tol)
	return minf(raw, _open_length(gg, 1e-4))






func _odd_rays(g: GAMSShatterGeometry, n: int) -> int:
	var box := g.get_aabb()
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var odd := 0
	var r := box.size.length()
	for i in n:
		var target := box.position + Vector3(rng.randf(), rng.randf(), rng.randf()) * box.size
		var dir := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized()
		var from := target - dir * r
		var hits := 0
		for t in g.triangle_count():
			if Geometry3D.segment_intersects_triangle(from, target + dir * r, g.positions[t * 3], g.positions[t * 3 + 1], g.positions[t * 3 + 2]) != null:
				hits += 1
		if hits % 2 == 1:
			odd += 1
	return odd


func _open_length(gg: GAMSShatterGeometry, snap: float) -> float:
	var count := {}
	var ends := {}
	for t in gg.triangle_count():
		for k in 3:
			var a := gg.positions[t * 3 + k]
			var b := gg.positions[t * 3 + (k + 1) % 3]
			var sa := str(a.snapped(Vector3.ONE * snap))
			var sb := str(b.snapped(Vector3.ONE * snap))
			var key := sa + sb if sa < sb else sb + sa
			count[key] = int(count.get(key, 0)) + 1
			ends[key] = a.distance_to(b)
	var gap := 0.0
	for key in count:
		if int(count[key]) == 1:
			gap += float(ends[key])
	return gap


func _finish_round() -> void:
	# After restore: each body whole and back to its full volume.
	for i in _bases.size():
		var b := _bases[i]
		if not is_instance_valid(b):
			continue
		var where := "restore after %s on %s" % [str(_pairs[_round]), TYPES[i]]
		if b.is_shattered() or b.mesh == null:
			_error("not whole after restore", where)
			continue
		if b._chunk_data == null:
			var v := GAMSShatterGeometry.from_mesh(b.mesh).get_volume()
			if absf(v - float(_volumes[b])) > float(_volumes[b]) * 0.01:
				_error("volume %.4f after restore, was %.4f" % [v, float(_volumes[b])], where)
		elif b._chunk_nodes.any(func(c: Variant) -> bool: return c == null):
			_error("chunks missing after restore", where)
		var loose := 0
		for f in _family(b):
			if f != b:
				loose += 1
		if loose > 0:
			_error("%d pieces left after restore" % loose, where)
			if args_verbose():
				for f in _family(b):
					if f != b:
						var body := f.get_parent() as RigidBody3D
						printerr("  left: %s root %s origin_ok %s body %s frozen %s parent %s" % [f.name, f._restore_root, f._origin == b, body, body.freeze if body else false, body.get_parent() if body else null])


func args_verbose() -> bool:
	return OS.get_cmdline_user_args().has("--verbose")


func _error(what: String, where: String) -> void:
	# The same problem once per kind of body and step.
	var re := RegEx.create_from_string("[0-9.]+")
	var key := re.sub(what, "#", true) + where.get_slice(" (", 0)
	if _error_keys.has(key):
		_error_keys[key] += 1
		return
	_error_keys[key] = 1
	_errors.append("%s: %s" % [where, what])


func _report() -> void:
	print("combo tests: %d rounds, %d steps on %d kinds of body" % [_pairs.size(), _steps_done, TYPES.size()])
	print("worst step %.1f ms (%s)" % _worst_step)
	print("worst frame %.1f ms (%s)" % _worst_frame)
	if _worst_frame[0] > SLOW_FRAME_MS:
		_errors.append("slow frame %.0f ms after %s" % _worst_frame)
	for e in _errors:
		print("  FAIL  ", e)
	print("%d problems" % _errors.size())
