extends SceneTree
## Headless checks for GAMSShatterBlade, GAMSShatterHammer and the demo conveyor belts:
## godot --headless --fixed-fps 60 --path . --script res://tests/tool_tests.gd

var _f := 0
var _failed := 0
var _checks := 0
var _root: Node3D
var _movers: Array[Node3D] = [] # moved each frame by their meta "v" (m/s)
var _events := {} # lane name -> Array of [kind, target, parts, was_cut]
var _lanes := {} # lane name -> target
var _plain: RigidBody3D
var _belt_hits := [0, 0, 0, 0, 0, 0]
var _knife_notches: Array = [] # [knife blade length, measured depth]
var _knife_blocked := 0
var _knife_through := 0
var _beam_restores := 0
var _belts: Array[Node3D] = []
var _gang_parts := 0
var _products: Array = []
var _notch_slip := 0.0
var _gang_slip := 0.0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failed += 1
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])


func _box(size: Vector3, pos: Vector3, rigid: bool, resistance := 3.0) -> GAMSShatterableMesh3D:
	var m := GAMSShatterableMesh3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	m.mesh = bm
	m.body_mode = GAMSShatterableMesh3D.BodyMode.BODY_RIGID if rigid else GAMSShatterableMesh3D.BodyMode.BODY_STATIC
	m.cut_resistance = resistance
	m.fragment_count = 6
	m.position = pos
	_root.add_child(m)
	return m


## A blade on its own moving arm: edge along [param edge], cut plane normal
## [param normal], cutting towards [param cut_dir]; the arm moves with [param v].
func _blade(lane: String, pos: Vector3, edge: Vector3, normal: Vector3, cut_dir: Vector3, v: Vector3) -> GAMSShatterBlade:
	var arm := Node3D.new()
	_root.add_child(arm)
	arm.position = pos
	arm.set_meta(&"v", v)
	_movers.append(arm)
	var b := GAMSShatterBlade.new()
	b.edge_length = 1.0
	b.edge_reach = 0.1
	b.min_speed = 1.0
	b.basis = Basis(edge, normal, -cut_dir)
	arm.add_child(b)
	_events[lane] = []
	b.cut.connect(func(t: GAMSShatterableMesh3D, parts: Array[RigidBody3D], was_cut: bool) -> void:
		_events[lane].append([&"cut", t, parts.size(), was_cut]))
	return b


func _hammer(lane: String, pos: Vector3, face: Vector3, v: Vector3) -> GAMSShatterHammer:
	var head := Node3D.new()
	_root.add_child(head)
	head.position = pos
	head.set_meta(&"v", v)
	_movers.append(head)
	var h := GAMSShatterHammer.new()
	h.head_radius = 0.2
	h.damage = 3.0
	h.basis = Basis.looking_at(face, Vector3.UP if absf(face.y) < 0.9 else Vector3.BACK)
	head.add_child(h)
	_events[lane] = []
	h.struck.connect(func(t: GAMSShatterableMesh3D, speed: float, parts: Array[RigidBody3D]) -> void:
		_events[lane].append([&"blow", t, parts.size(), speed]))
	return h


func _setup() -> void:
	_root = Node3D.new()
	root.add_child(_root)
	var ground := StaticBody3D.new()
	var gc := CollisionShape3D.new()
	var gb := BoxShape3D.new()
	gb.size = Vector3(60, 1, 60)
	gc.shape = gb
	ground.add_child(gc)
	ground.position = Vector3(0, -0.5, 0)
	_root.add_child(ground)
	# Lane "cut": a blade sweeps through a crate: one cut, two halves.
	_lanes["cut"] = _box(Vector3(0.5, 0.5, 0.5), Vector3(0, 0.25, 0), false)
	_blade("cut", Vector3(0, 0.25, 1.5), Vector3.UP, Vector3.RIGHT, Vector3.FORWARD, Vector3(0, 0, -3))
	# Lane "blunt": too blunt for a loose steel block: a blow, then it shoves it.
	var steel := _box(Vector3(0.5, 0.5, 0.5), Vector3(4, 0.25, 0), true, 9.0)
	steel.hit_points = 1e6
	steel.set_meta(&"start", steel.global_position)
	_lanes["blunt"] = steel
	_blade("blunt", Vector3(4, 0.25, 1.5), Vector3.UP, Vector3.RIGHT, Vector3.FORWARD, Vector3(0, 0, -3))
	# Lane "rest": a blade standing in a crate does nothing.
	_lanes["rest"] = _box(Vector3(0.5, 0.5, 0.5), Vector3(8, 0.25, 0), false)
	_blade("rest", Vector3(8, 0.25, 0), Vector3.UP, Vector3.RIGHT, Vector3.FORWARD, Vector3.ZERO)
	# Lane "notch": a blade with a limited depth comes down 0.3 into a block
	# and stops: one notch that deep, the block stays whole.
	var block := _box(Vector3(0.5, 0.8, 0.5), Vector3(12, 0.4, 0), false)
	_lanes["notch"] = block
	var nb := _blade("notch", Vector3(12, 1.4, 0), Vector3.BACK, Vector3.RIGHT, Vector3.DOWN, Vector3(0, -3, 0))
	nb.cut_depth = 0.6
	nb.edge_reach = 0.05
	nb.get_parent().set_meta(&"stop_y", 0.5)
	# Lane "hammer": a hammer falls onto a crate.
	var crate := _box(Vector3(0.5, 0.5, 0.5), Vector3(-4, 0.25, 0), false)
	crate.hit_points = 2.0
	_lanes["hammer"] = crate
	_hammer("hammer", Vector3(-4, 2.0, 0), Vector3.DOWN, Vector3(0, -5, 0)).get_parent().set_meta(&"stop_y", 0.5)
	# Lane "tough": a loose box the hammer can't break flies off.
	var tough := _box(Vector3(0.4, 0.4, 0.4), Vector3(-8, 0.2, 0), true)
	tough.hit_points = 1e6
	tough.blunt_resistance = 1e6
	_lanes["tough"] = tough
	_hammer("tough", Vector3(-8, 0.2, 1.5), Vector3.FORWARD, Vector3(0, 0, -5))
	# Lane "plain": a plain rigid ball (not shatterable) flies off too.
	_plain = RigidBody3D.new()
	_plain.mass = 5.0
	var pc := CollisionShape3D.new()
	var ps := SphereShape3D.new()
	ps.radius = 0.2
	pc.shape = ps
	_plain.add_child(pc)
	_plain.position = Vector3(-12, 0.2, 0)
	_root.add_child(_plain)
	_hammer("plain", Vector3(-12, 0.2, 1.5), Vector3.FORWARD, Vector3(0, 0, -5))


func _move(delta: float) -> void:
	for m in _movers:
		var v: Vector3 = m.get_meta(&"v")
		var p := m.position + v * delta
		if m.has_meta(&"stop_y") and p.y <= float(m.get_meta(&"stop_y")):
			p.y = m.get_meta(&"stop_y")
			m.set_meta(&"v", Vector3.ZERO)
		m.position = p
		# Stop the sweeping arms after they are through.
		if p.z < -1.5:
			m.set_meta(&"v", Vector3.ZERO)


func _physics_process(delta: float) -> bool:
	_f += 1
	if _f == 1:
		_setup()
	elif _f > 20 and _f < 100:
		_move(delta)
	elif _f == 110:
		_verify_tools()
		_start_belts()
		_blade_clash()
		_punch_station()
	elif _f > 110 and _f < 2400:
		_watch_belts()
	elif _f == 2400:
		_check(_belt_hits[0] >= 4, "belt 1: the swinging blade cuts objects on the belt (%d)" % _belt_hits[0])
		_check(_belt_hits[1] >= 4, "belt 2: the sledgehammer hits objects on the belt (%d)" % _belt_hits[1])
		_check(_belt_hits[2] >= 4, "belt 3: the chopper carves notches into objects on the belt (%d)" % _belt_hits[2])
		_check(_notch_slip < 0.03, "belt 3: the belt can't carry an object on while the blade is in it (slipped %.3f m)" % _notch_slip)
		_check(_belt_hits[3] >= 6 and _gang_parts >= 6, "belt 4: three blades at once cut objects into slices (%d cuts, %d parts)" % [_belt_hits[3], _gang_parts])
		_check(_gang_slip < 0.03, "belt 4: the slices don't ride on while the blades are in the cuts (%.3f m)" % _gang_slip)
		_check(_knife_notches.size() >= 2, "belt 6: short knives on the belt notch the beam (%s)" % [_knife_notches])
		var deep_ok := not _knife_notches.is_empty()
		for kn: Array in _knife_notches:
			deep_ok = deep_ok and absf(float(kn[1]) - float(kn[0])) < 0.04
		_check(deep_ok, "... each notch as deep as that knife's blade is long ([length, depth] %s)" % [_knife_notches])
		_check(_knife_blocked >= 3 and _knife_through >= 1, "... a blunt knife or a blade's back stops a knife (%d), a long one cuts the end off the beam (%d)" % [_knife_blocked, _knife_through])
		_check(_beam_restores >= 1, "... and the beam repairs itself (%d times)" % _beam_restores)
		_check(_belt_hits[4] >= 9, "belt 5: the factory stations cut one after the other (%d cuts)" % _belt_hits[4])
		var same := _products.size() >= 2
		for p in _products:
			same = same and (p as Vector3).distance_to(_products[0]) < 0.02
		_check(same, "belt 5: every product comes out the same shape (%s)" % [_products])
		_blade_clash_check()
		_punch_check()
		_mixed_cuts()
		_restore_while_breaking()
		_big_chunk_cut()
		_components()
	elif _f == 2460:
		_components_check()
	elif _f == 2700:
		var m := _busy_mesh
		_check(is_instance_valid(m) and not m.is_breaking() and not m.is_shattered() and m.mesh is SphereMesh,
				"... and when that break is done, the mesh stays whole (%s %s %s %s)" % [is_instance_valid(m), m.is_breaking(), m.is_shattered(), m.mesh])
		print("%d checks, %d failed" % [_checks, _failed])
		quit(1 if _failed > 0 else 0)
	return false


func _verify_tools() -> void:
	var cut: Array = _events["cut"]
	_check(cut.size() == 1 and cut[0][3] and cut[0][2] == 2,
			"a moving blade cuts a crate once, into two halves (%s)" % [cut.map(func(e: Array) -> String: return "%s parts" % e[2])])
	var blunt: Array = _events["blunt"]
	var steel: GAMSShatterableMesh3D = _lanes["blunt"]
	var sb := steel.get_rigid_body()
	var moved := (sb.global_position - (steel.get_meta(&"start") as Vector3)).z if sb != null else 0.0
	_check(blunt.size() == 1 and not blunt[0][3], "a blade too blunt for steel gives one blow (%d events)" % blunt.size())
	_check(moved < -0.5, "... and then shoves the steel block along instead of passing through it (%.2f m)" % moved)
	_check((_events["rest"] as Array).is_empty(), "a blade at rest does not cut what touches it")
	var notch: Array = _events["notch"]
	var block: GAMSShatterableMesh3D = _lanes["notch"]
	_check(notch.size() == 1 and notch[0][3] and notch[0][2] == 0 and not block.is_shattered(),
			"a blade with a cut depth carves one notch and the block stays whole (%d events)" % notch.size())
	var geom := GAMSShatterGeometry.from_mesh(block.mesh)
	_check(geom.triangle_count() > 12, "the notch is in the mesh (%d triangles)" % geom.triangle_count())
	# Depth: the top is open over the notch, 0.3 down it is still closed.
	var space := _root.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(Vector3(12, 0.95, 0), Vector3(12, 0.0, 0))
	var hit := space.intersect_ray(q)
	var y: float = hit["position"].y if hit else 0.0
	_check(y < 0.75 and y > 0.35, "the notch is as deep as the blade went in (bottom at y = %.2f, expected about 0.5)" % y)
	_check(not (_events["hammer"] as Array).is_empty(), "a falling hammer strikes the crate below it")
	var tough: GAMSShatterableMesh3D = _lanes["tough"]
	var tb := tough.get_rigid_body()
	_check(not (_events["tough"] as Array).is_empty() and not tough.is_shattered() and tb != null
			and tb.global_position.z < -0.5,
			"a box the hammer can't break is knocked away (z = %.2f)" % (tb.global_position.z if tb else 0.0))
	_check(not (_events["plain"] as Array).is_empty() and _plain.global_position.z < -0.5,
			"a plain rigid body is knocked away too (z = %.2f)" % _plain.global_position.z)


func _start_belts() -> void:
	var script := load("res://addons/gams_godot_advanced_mesh_shatterer/demo/demo_conveyor.gd")
	for k in 6:
		var c := Node3D.new()
		c.set_script(script)
		c.set("tool", k)
		if k == 4:
			c.set("spawn_interval", 4.0)
		c.position = Vector3(0, 0, 10 + k * 6)
		_root.add_child(c)
		_belts.append(c)
		if k == 5:
			(c.get("_beam") as GAMSShatterableMesh3D).restored.connect(func() -> void: _beam_restores += 1)
			c.child_entered_tree.connect(func(n: Node) -> void:
				if n is RigidBody3D and n.has_node("Blade"):
					_watch_knife(n.get_node("Blade") as GAMSShatterBlade, c))
			continue
		if k == 1:
			for h in c.find_children("Hammer*", "GAMSShatterHammer", true, false):
				(h as GAMSShatterHammer).struck.connect(func(_t: GAMSShatterableMesh3D, _s: float, _p: Array[RigidBody3D]) -> void: _belt_hits[1] += 1)
			continue
		for b in c.find_children("*", "GAMSShatterBlade", true, false):
			(b as GAMSShatterBlade).cut.connect(func(t: GAMSShatterableMesh3D, p: Array[RigidBody3D], was_cut: bool) -> void:
				if not was_cut:
					return
				_belt_hits[k] += 1
				if k == 3:
					_gang_parts += p.size()
					# The slices stay put while the blades are still in the cuts.
					for rb in p:
						var at := rb.global_position
						var piece := GAMSShatterableMesh3D.find_from_collider(rb)
						var shape := piece.mesh if piece != null else null
						create_timer(0.4, true, true).timeout.connect(func() -> void:
							# (Not when another blade cut it again meanwhile.)
							if is_instance_valid(rb) and is_instance_valid(piece) and piece.mesh == shape:
								_gang_slip = maxf(_gang_slip, absf(rb.global_position.x - at.x)))
				if k == 2 and p.is_empty():
					# Notch: how far does the object move while the blade is in it?
					var rb := t.get_rigid_body()
					var at := rb.global_position
					create_timer(0.25, true, true).timeout.connect(func() -> void:
						if is_instance_valid(rb):
							_notch_slip = maxf(_notch_slip, Vector2(rb.global_position.x - at.x, rb.global_position.z - at.z).length())))


## Factory: the shape (size) of what passes the end of the belt.
func _watch_belts() -> void:
	var f := _belts[4]
	for n in f.find_children("*", "GAMSShatterableMesh3D", true, false) + _root.find_children("*", "GAMSShatterableMesh3D", true, false):
		var m := n as GAMSShatterableMesh3D
		if m.is_shattered() or not m.is_inside_tree() or m.has_meta(&"measured"):
			continue
		var box := m.global_transform * m.get_aabb()
		var lp := f.to_local(box.get_center())
		if lp.x > 5.0 and lp.x < 7.5 and absf(lp.z) < 0.5 and lp.y > 0.6:
			m.set_meta(&"measured", true)
			_products.append(box.size.snapped(Vector3.ONE * 0.01))


## Through-cuts and notches in turn on the same bodies, many times: no holes
## pile up and the triangle count stays small.
func _mixed_cuts() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var bodies: Array[GAMSShatterableMesh3D] = []
	for k in 2:
		bodies.append(_box(Vector3(1.0, 0.8, 0.6), Vector3(30 + k * 3, 0.4, -10), k == 1))
	var worst := 0.0
	var most := 0
	for op in 80:
		var live: Array[GAMSShatterableMesh3D] = []
		for m in _root.find_children("*", "GAMSShatterableMesh3D", true, false):
			var sm := m as GAMSShatterableMesh3D
			var b := sm.global_transform * sm.get_aabb()
			if not sm.is_shattered() and sm.is_inside_tree() and b.position.x > 25 and b.size.length() > 0.15:
				live.append(sm)
		if live.is_empty():
			break
		var m: GAMSShatterableMesh3D = live[rng.randi() % live.size()]
		var box := m.global_transform * m.get_aabb()
		var n := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized()
		var c := box.get_center() + Vector3(rng.randf_range(-0.1, 0.1), rng.randf_range(-0.1, 0.1), rng.randf_range(-0.1, 0.1)) * box.size
		var t0 := Time.get_ticks_usec()
		if rng.randf() < 0.45:
			m.slice(Plane(n, c))
		else:
			var fwd := n.cross(Vector3(n.y, n.z, n.x)).normalized()
			m.notch(Plane(n, c), c - fwd * box.size.length(), fwd, box.size.length() * rng.randf_range(0.3, 1.2), box.size.length(), 0.04)
		worst = maxf(worst, (Time.get_ticks_usec() - t0) / 1000.0)
	for m in _root.find_children("*", "GAMSShatterableMesh3D", true, false):
		var sm := m as GAMSShatterableMesh3D
		if not sm.is_shattered() and sm.mesh != null:
			most = maxi(most, GAMSShatterGeometry.from_mesh(sm.mesh).triangle_count())
	_check(most < 10000, "80 through-cuts and notches mixed: no piece grows past 10000 triangles (%d)" % most)
	_check(worst < 500.0, "... and no single cut takes long (worst %.0f ms)" % worst)


## Knife belt: a notch's depth (ray from the knife's side of the beam) and
## what stops the knives.
func _watch_knife(blade: GAMSShatterBlade, belt: Node3D) -> void:
	blade.blocked.connect(func(_t: GAMSShatterableMesh3D) -> void: _knife_blocked += 1)
	blade.cut.connect(func(t: GAMSShatterableMesh3D, parts: Array[RigidBody3D], was_cut: bool) -> void:
		if not was_cut:
			return
		_belt_hits[5] += 1
		if not parts.is_empty():
			_knife_through += 1
			return
		var edge := blade.global_position
		var face_x := belt.to_global(Vector3(belt_length_of(belt) * 0.5 - 2.0 - 0.2, 0, 0)).x
		# (The beam is a rigid body: its collision is a hull, so the depth is
		# measured on the mesh.)
		var depth := _ray_on_mesh(t, Vector3(face_x - 0.3, edge.y, edge.z), Vector3.RIGHT) - 0.3
		_knife_notches.append([snappedf(blade.cut_depth, 0.01), snappedf(depth, 0.01)]))


func belt_length_of(belt: Node3D) -> float:
	return float(belt.get("belt_length"))


## Distance along [param dir] from [param from] to the first triangle of the mesh.
func _ray_on_mesh(m: GAMSShatterableMesh3D, from: Vector3, dir: Vector3) -> float:
	var faces := m.mesh.get_faces()
	var xf := m.global_transform
	var best := INF
	for i in range(0, faces.size(), 3):
		var hit: Variant = Geometry3D.ray_intersects_triangle(from, dir, xf * faces[i], xf * faces[i + 1], xf * faces[i + 2])
		if hit != null:
			best = minf(best, from.distance_to(hit))
	return best


## G while a precise break is still being computed: restore doesn't wait for
## it (that was a long stall), and its late result doesn't break the mesh again.
var _busy_mesh: GAMSShatterableMesh3D
func _restore_while_breaking() -> void:
	var m := GAMSShatterableMesh3D.new()
	var sm := SphereMesh.new()
	sm.radius = 1.0
	sm.height = 2.0
	sm.radial_segments = 48
	sm.rings = 24
	m.mesh = sm
	m.partial_mode = GAMSShatterableMesh3D.PartialMode.PARTIAL_PRECISE
	m.break_radius = 0.5
	m.fragment_count = 30
	m.restorable = true
	m.position = Vector3(40, 1.5, -10)
	_root.add_child(m)
	m.hit(m.global_position + Vector3(0, 0, 1), Vector3(0, 0, -20), 100.0)
	m.hit(m.global_position + Vector3(0.5, 0, 0.8), Vector3(0, 0, -20), 100.0)
	var busy := m.is_breaking()
	var t0 := Time.get_ticks_usec()
	m.restore(0.0)
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	_check(not busy or ms < 20.0, "G while a precise break is computing doesn't wait for it (%.1f ms, computing: %s)" % [ms, busy])
	_busy_mesh = m


## A cut low through a chunked wall (here the demo's rebar wall): the part
## above is one body made of many chunks. Its mesh keeps one surface per
## material (a mesh holds at most 256: it was missing, invisible).
func _big_chunk_cut() -> void:
	var path := "res://addons/gams_godot_advanced_mesh_shatterer/demo/profiles/rebar_wall.tres"
	if not ResourceLoader.exists(path):
		return
	var m := GAMSShatterableMesh3D.new()
	m.profile = load(path)
	m.position = Vector3(50, 1.25, -10)
	_root.add_child(m)
	var box := m.global_transform * m.get_aabb()
	var parts := m.slice(Plane(Vector3(0.1, 1, 0).normalized(), box.get_center() - Vector3(0, box.size.y * 0.42, 0)))
	var most := 0
	var tris := 0
	for rb in parts:
		var mi := rb.get_node_or_null("Mesh") as MeshInstance3D
		if mi != null and mi.mesh != null:
			most = maxi(most, mi.mesh.get_surface_count())
			tris = maxi(tris, mi.mesh.get_faces().size() / 3)
	_check(not parts.is_empty() and tris > 5000 and most <= 4, "a low cut through the rebar wall: the part above is one visible mesh (%d triangles, %d surfaces)" % [tris, most])


## GAMSShatterable under a user's own MeshInstance3D (with its own script), static
## and under the user's own RigidBody3D.
var _own_static: MeshInstance3D
var _own_body: RigidBody3D
var _comp_static: GAMSShatterable
var _comp_rigid: GAMSShatterable
func _components() -> void:
	var user_script := GDScript.new()
	user_script.source_code = "extends MeshInstance3D\nvar hp := 7\nfunc user_hello() -> String:\n\treturn 'hello %d' % hp\n"
	user_script.reload()
	var bm := BoxMesh.new()
	_own_static = MeshInstance3D.new()
	_own_static.mesh = bm
	_own_static.set_script(user_script)
	_own_static.position = Vector3(60, 0.5, -10)
	_root.add_child(_own_static)
	_comp_static = GAMSShatterable.new()
	_comp_static.restorable = true
	_own_static.add_child(_comp_static)
	_own_body = RigidBody3D.new()
	var uc := CollisionShape3D.new()
	uc.shape = BoxShape3D.new()
	_own_body.add_child(uc)
	var m := MeshInstance3D.new()
	m.mesh = bm
	m.set_script(user_script)
	_own_body.add_child(m)
	_own_body.position = Vector3(63, 0.5, -10)
	_root.add_child(_own_body)
	_comp_rigid = GAMSShatterable.new()
	_comp_rigid.body_mode = GAMSShatterableMesh3D.BodyMode.BODY_RIGID
	_comp_rigid.restorable = true
	m.add_child(_comp_rigid)


func _components_check() -> void:
	_check(_comp_static.mesh == _own_static.mesh and _own_static.call("user_hello") == "hello 7" and _comp_static.get_parent() == _own_static,
			"GAMSShatterable takes the shape of the user's mesh, which keeps its own script and place")
	_check(_comp_rigid.get_rigid_body() == _own_body, "... under the user's own RigidBody3D it uses that body")
	var a := _comp_static.shatter()
	var b := _comp_rigid.shatter()
	_check(a.size() > 1 and b.size() > 1 and _own_body.collision_layer == 0, "... it breaks (%d, %d pieces) and the user's body stops colliding" % [a.size(), b.size()])
	_comp_static.restore(0.0)
	_comp_rigid.restore(0.0)
	_check(not _comp_static.is_shattered() and not _comp_rigid.is_shattered() and _own_body.collision_layer == 1,
			"... restore makes both whole again and gives the body its collision back")


## Blade against blade (demo station): equal sharpness clashes, sharper cuts.
var _clash: Node3D
func _blade_clash() -> void:
	_clash = Node3D.new()
	_clash.set_script(load("res://addons/gams_godot_advanced_mesh_shatterer/demo/demo_blade_clash.gd"))
	_clash.position = Vector3(70, 0, -20)
	_root.add_child(_clash)


func _blade_clash_check() -> void:
	var st: Array = _clash.call("get_stats")
	_check(int(st[0]["clashes"]) >= 20 and int(st[0]["cuts"]) == 0,
			"blade vs blade, equally sharp: they clash every stroke, nothing is cut (%d clashes)" % int(st[0]["clashes"]))
	_check(int(st[1]["cuts"]) >= 10 and int(st[1]["clashes"]) == 0,
			"blade vs blade: the sharper one cuts the other blade every stroke (%d cuts)" % int(st[1]["cuts"]))
	_check(int(st[2]["cuts"]) >= 10 and int(st[2]["clashes"]) == 0,
			"blade vs blade, equally sharp: an edge that hits the other blade's back cuts it (%d cuts)" % int(st[2]["cuts"]))


## Sharp faces (demo station) and punch() itself.
var _punch: Node3D
func _punch_station() -> void:
	_punch = Node3D.new()
	_punch.set_script(load("res://addons/gams_godot_advanced_mesh_shatterer/demo/demo_punch.gd"))
	_punch.position = Vector3(70, 0, -30)
	_root.add_child(_punch)


func _punch_check() -> void:
	_check(int(_punch.get("holes")) >= 10, "sharp faces: a cube and a cylinder punch holes through the wall every push (%d holes)" % int(_punch.get("holes")))
	var w := GAMSShatterableMesh3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(2, 2, 0.3)
	w.mesh = bm
	w.position = Vector3(80, 1, -30)
	_root.add_child(w)
	var c := w.global_position + Vector3(0, 0, 0.15)
	var face := PackedVector3Array([c + Vector3(-0.25, -0.25, 0), c + Vector3(0.25, -0.25, 0), c + Vector3(0.25, 0.25, 0), c + Vector3(-0.25, 0.25, 0)])
	var parts := w.punch(face, Vector3.FORWARD, INF, Vector3(0, 0, -2))
	var vol := GAMSShatterGeometry.from_mesh(w.mesh).get_volume()
	var plug := GAMSShatterableMesh3D.find_from_collider(parts[0]) if parts.size() == 1 else null
	var plug_vol := GAMSShatterGeometry.from_mesh(plug.mesh).get_volume() if plug != null else 0.0
	_check(absf(vol - 1.125) < 0.002 and absf(plug_vol - 0.075) < 0.002,
			"punch(): a square hole right through, the plug comes out (wall %.4f, plug %.4f)" % [vol, plug_vol])
	var hexa := PackedVector3Array()
	for k in 6:
		hexa.append(w.global_position + Vector3(0.6 + 0.2 * cos(TAU * k / 6.0), 0.5 + 0.2 * sin(TAU * k / 6.0), 0.15))
	w.punch(hexa, Vector3.FORWARD, 0.1)
	var pocket := vol - GAMSShatterGeometry.from_mesh(w.mesh).get_volume()
	_check(absf(pocket - 2.598 * 0.04 * 0.1) < 0.002, "punch(): any convex face, only as deep as asked (%.4f m3 out)" % pocket)
