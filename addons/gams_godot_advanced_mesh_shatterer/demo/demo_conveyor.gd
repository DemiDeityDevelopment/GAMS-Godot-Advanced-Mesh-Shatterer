extends Node3D
## Demo: a conveyor belt that keeps bringing new shatterable objects (along
## local +X) to a machine:
## - BLADE: a swinging blade that cuts through ([GAMSShatterBlade]);
## - HAMMER: a swinging sledgehammer ([GAMSShatterHammer]) that knocks things off;
## - NOTCH: a chopper that only goes in as far as its blade is high (notches);
## - GANG: a chopper with three blades that cuts every object into slices at once;
## - FACTORY: a long belt with stations one after the other that cut every
##   crate into the same shape (top off, both top edges chamfered, a groove
##   stamped in) and throw the offcuts off the belt;
## - KNIVES: the other way round: the belt carries knives ([GAMSShatterBlade] on a
##   rigid sled) into a wooden beam lying across it. Short knives notch it as
##   deep as their blade is long and stop there, a long one cuts it in two,
##   a blunt one only knocks on it; they stay stuck where they stopped. The
##   beam repairs itself, and the knives stuck in it are taken away.
## Everything is built in code; new objects are timed so they reach the middle
## exactly when the machine comes down. What reaches the end of the belt is
## removed. Loose pieces use the piece pool ([GAMSShatterPool]): pieces that come
## off and are removed again go back to the pool and are reused.

enum Tool { BLADE, HAMMER, NOTCH, GANG, FACTORY, KNIVES }

@export var tool := Tool.BLADE
@export var belt_length := 9.0
@export var belt_width := 1.4
@export var belt_speed := 0.8
## Seconds between two new objects (rounded to whole swings).
@export var spawn_interval := 3.0
## Objects to put on the belt (rigid copies of these profiles).
@export var profiles: Array[GAMSShatterProfile] = []
## Hammer belt: every n-th object is a plain rigid ball (nothing to break,
## it only gets knocked away). 0 = never.
@export var plain_body_every := 4
## Take plain loose pieces from the shared [GAMSShatterPool] and give them back
## when they are removed.
@export var use_pool := true
## Most objects at once (older ones are removed first).
@export var max_objects := 8
## Seconds for one swing of the pendulum back and forth (notch belt: one chop).
@export var cycle_time := 2.4
## Notch belt: lowest point of the chopping edge above the belt.
@export var chop_low := 0.3

const BELT_HEIGHT := 0.6
const PIVOT_HEIGHT := 2.8
## Chopper: part of the cycle it falls, holds at the bottom, rises.
const CHOP_FALL := 0.1
const CHOP_HOLD := 0.3
const CHOP_HIGH := 1.6
## Chopper: height of its blade plate = how deep it can cut.
const CHOP_DEPTH := 0.45
## Gang chopper: where its blades are along the belt.
const GANG_BLADES := [-0.2, 0.0, 0.2]
## Factory: the crates' cut shape (heights above the belt) and the stations.
const FACTORY_TOP := 0.42
const FACTORY_CHAMFER := 0.12
const FACTORY_GROOVE := 0.1

var _next_spawn := 0.0
var _spawned := 0
var _time := 0.0
var _swing: Node3D
var _objects: Array[Node3D] = []
## Chopper: height it bounced back at from something too hard, and the cycle.
var _rebound_h := -INF
var _rebound_cycle := -1
var _chop_low := 0.3
## Factory stamping station: time into its stroke (-1 = waiting), its slider.
var _stamp_t := -1.0
var _stamp: Node3D
const STAMP_X := 3.0
## Knife belt: the beam (its bottom above the belt, size) and the knives in
## turn: [blade length (INF = cuts through), sharp, lane across the belt].
const BEAM_BOTTOM := 0.2
const BEAM_SIZE := Vector3(0.4, 0.5, 1.9)
const KNIVES := [[0.12, true, -0.45], [0.28, true, -0.15], [0.2, false, 0.15], [INF, true, 0.45], []]
var _beam: GAMSShatterableMesh3D
var _knives: Array[RigidBody3D] = []
## How many pieces went back to / came from the pool on this belt's watch.
var pool_stats := {"to_pool": 0, "freed": 0}


func _ready() -> void:
	if tool == Tool.FACTORY and belt_length < 14.0:
		belt_length = 16.0
	if profiles.is_empty():
		var names := ["light_crate", "crate_a", "crate_b", "skewed_box", "two_material_box", "ice_block", "steel_block", "sphere"]
		if tool == Tool.HAMMER:
			names = ["light_crate", "crate_a", "steel_block", "two_material_box", "ice_block", "heavy_crate"]
		elif tool == Tool.FACTORY:
			names = ["crate_a", "crate_b"] # (the same size: the same product)
		for p in names:
			var path := "res://addons/gams_godot_advanced_mesh_shatterer/demo/profiles/%s.tres" % p
			if not ResourceLoader.exists(path):
				continue
			var prof: GAMSShatterProfile = load(path)
			# Only things that fit on the belt.
			var mesh: Mesh = prof.get_value(&"mesh")
			if mesh != null and mesh.get_aabb().size[mesh.get_aabb().get_longest_axis_index()] <= 1.1:
				profiles.append(prof)
	_build_belt()
	_build_kill_zone()
	match tool:
		Tool.NOTCH:
			_chop_low = chop_low
			_build_chopper([0.0], CHOP_DEPTH)
		Tool.GANG:
			_chop_low = 0.02
			_build_chopper(GANG_BLADES, INF)
		Tool.FACTORY:
			_build_factory()
		Tool.KNIVES:
			_build_beam()
		_:
			_build_pendulum()
	_next_spawn = _arrival_aligned(0.5)


## A new object needs this long from the start of the belt to the middle.
func _travel_time() -> float:
	return (belt_length * 0.5 - 0.6) / maxf(belt_speed, 0.01) + 0.15


## Time between two strokes through the middle: the pendulum passes it every
## half swing, the chopper comes down once per cycle.
func _stroke_period() -> float:
	if tool == Tool.FACTORY or tool == Tool.KNIVES:
		return spawn_interval # the stations wait for their objects
	return cycle_time if _is_chopper() else cycle_time * 0.5


func _is_chopper() -> bool:
	return tool == Tool.NOTCH or tool == Tool.GANG


## Time within a period when the stroke passes the middle.
func _stroke_offset() -> float:
	return cycle_time * CHOP_FALL * 0.6 if _is_chopper() else 0.0


## First spawn time at or after [param t] that brings the object to the middle
## just when the tool comes through.
func _arrival_aligned(t: float) -> float:
	var period := _stroke_period()
	var arrive := ceilf((t + _travel_time() - _stroke_offset()) / period) * period + _stroke_offset()
	return arrive - _travel_time()


func _build_belt() -> void:
	var belt := StaticBody3D.new()
	belt.name = "Belt"
	# Bodies resting on it are carried along (Godot moves them for us).
	belt.constant_linear_velocity = global_basis.x * belt_speed
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(belt_length, 0.2, belt_width)
	col.shape = box
	belt.add_child(col)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = box.size
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.12, 0.12, 0.14)
	mat.roughness = 0.9
	bm.material = mat
	mi.mesh = bm
	belt.add_child(mi)
	add_child(belt)
	belt.position = Vector3(0, BELT_HEIGHT - 0.1, 0)
	# Rails and legs, only for looks.
	for z in [-1, 1]:
		var rail := MeshInstance3D.new()
		var rm := BoxMesh.new()
		rm.size = Vector3(belt_length, 0.12, 0.08)
		var rmat := StandardMaterial3D.new()
		rmat.albedo_color = Color(0.85, 0.6, 0.1)
		rmat.metallic = 0.6
		rm.material = rmat
		rail.mesh = rm
		add_child(rail)
		rail.position = Vector3(0, BELT_HEIGHT + 0.02, z * (belt_width * 0.5 + 0.04))
		for x in [-1, 1]:
			var leg := MeshInstance3D.new()
			var lm := BoxMesh.new()
			lm.size = Vector3(0.1, BELT_HEIGHT - 0.2, 0.1)
			lm.material = rmat
			leg.mesh = lm
			add_child(leg)
			leg.position = Vector3(x * (belt_length * 0.5 - 0.2), (BELT_HEIGHT - 0.2) * 0.5, z * (belt_width * 0.5))


## At the far end of the belt everything is removed.
func _build_kill_zone() -> void:
	var area := Area3D.new()
	area.name = "End"
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1.5, 3.0, belt_width + 3.0)
	col.shape = box
	area.add_child(col)
	add_child(area)
	area.position = Vector3(belt_length * 0.5 + 0.9, 0.5, 0)
	area.body_entered.connect(func(body: Node3D) -> void:
		if body is RigidBody3D and not body.is_queued_for_deletion() and _is_ours(body):
			_remove(body as RigidBody3D))


## Only what this belt brought (its objects and their pieces) is cleared at
## its end: pieces of other things next to the belt fall there untouched.
func _is_ours(body: Node) -> bool:
	if is_ancestor_of(body):
		return true
	if not body.has_meta(&"ms_owner"):
		return false
	var owner_node: Variant = body.get_meta(&"ms_owner")
	return is_instance_valid(owner_node) and owner_node is Node and is_ancestor_of(owner_node)


## Removes a body: a pooled piece goes back to the pool, the rest is freed.
func _remove(body: RigidBody3D) -> void:
	if GAMSShatterPool.release(body):
		pool_stats["to_pool"] += 1
	else:
		pool_stats["freed"] += 1
		body.queue_free()


func _metal(color: Color, metallic := 0.9, rough := 0.25) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.metallic = metallic
	m.roughness = rough
	return m


func _box_mesh(parent: Node3D, size: Vector3, pos: Vector3, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	bm.material = mat
	mi.mesh = bm
	parent.add_child(mi)
	mi.position = pos
	return mi


## A pendulum above the middle of the belt, swinging across it (local Z);
## at its end a blade (cut or notch) or a sledgehammer.
func _build_pendulum() -> void:
	var metal := _metal(Color(0.75, 0.78, 0.82))
	var pivot := Node3D.new()
	pivot.name = "Pendulum"
	add_child(pivot)
	pivot.position = Vector3(0, PIVOT_HEIGHT, 0)
	_swing = pivot
	_box_mesh(pivot, Vector3(0.06, 1.6, 0.06), Vector3(0, -0.8, 0), metal)
	if tool == Tool.HAMMER:
		# Sledgehammer: a heavy head at the end, striking across the belt.
		var head := AnimatableBody3D.new()
		head.name = "HammerHead"
		head.sync_to_physics = false
		var col := CollisionShape3D.new()
		var hb := BoxShape3D.new()
		hb.size = Vector3(0.4, 0.4, 0.7)
		col.shape = hb
		head.add_child(col)
		pivot.add_child(head)
		head.position = Vector3(0, -1.95, 0)
		_box_mesh(head, hb.size, Vector3.ZERO, _metal(Color(0.3, 0.32, 0.35), 0.8, 0.4))
		for side in [-1, 1]:
			var hammer := GAMSShatterHammer.new()
			hammer.name = "Hammer" if side == 1 else "HammerBack"
			hammer.head_radius = 0.3
			hammer.damage = 2.0
			hammer.reference_speed = 5.0
			hammer.min_speed = 2.0
			hammer.hammer_mass = 40.0
			hammer.bounce = 0.5
			hammer.hit_interval = 0.5
			# Each face strikes outwards along the swing (local -Z = its face).
			hammer.basis = Basis.looking_at(Vector3(0, 0, side), Vector3.UP)
			head.add_child(hammer)
			hammer.position = Vector3(0, 0, side * 0.3)
	else:
		# A thin plate in the swing plane, its lower part sweeps through the
		# objects. The edge is vertical (local X of the blade = up) and cuts
		# in the swing plane (its normal = belt direction), both ways.
		_box_mesh(pivot, Vector3(0.02, 0.9, 0.7), Vector3(0, -1.95, 0), metal)
		var blade := GAMSShatterBlade.new()
		blade.name = "Blade"
		blade.edge_length = 0.9
		blade.edge_reach = 0.35
		blade.sharpness = 5.0
		blade.min_speed = 1.5
		blade.cuts_both_ways = true
		blade.push = 0.05
		blade.blunt_damage = 0.5
		blade.rearm_time = 0.3
		blade.basis = Basis(Vector3.UP, Vector3.RIGHT, Vector3.FORWARD)
		pivot.add_child(blade)
		blade.position = Vector3(0, -1.95, 0)
	# Frame the pendulum hangs from.
	for z in [-1, 1]:
		_box_mesh(self, Vector3(0.12, PIVOT_HEIGHT + 0.1, 0.12), Vector3(0, (PIVOT_HEIGHT + 0.1) * 0.5, z * (belt_width * 0.5 + 1.0)), metal)
	_box_mesh(self, Vector3(0.12, 0.12, belt_width + 2.1), Vector3(0, PIVOT_HEIGHT + 0.05, 0), metal)


## A chopping blade above the belt: falls fast, stops [member chop_low] above
## the belt (it doesn't go through), rises slowly. Its edge runs across the belt.
## A chopper above the middle of the belt: falls fast, stops [member chop_low]
## above the belt, rises slowly. One blade per entry of [param blade_xs]
## (along the belt), edges across the belt; [param depth] = how deep the
## blades can go in (INF: right through).
func _build_chopper(blade_xs: Array, depth: float) -> void:
	var metal := _metal(Color(0.75, 0.78, 0.82))
	var slider := Node3D.new()
	slider.name = "Chopper"
	add_child(slider)
	_swing = slider
	# A blade that cuts right through is higher than any object on the belt.
	var plate := depth if depth < INF else 1.3
	for bx: float in blade_xs:
		# The plate is as high as the blade can cut (cut_depth); the thick
		# back above it stops on the object.
		_box_mesh(slider, Vector3(0.02, plate, belt_width - 0.2), Vector3(bx, plate * 0.5, 0), metal)
		var blade := _make_blade(belt_width - 0.2, depth)
		blade.name = "Blade" if bx == 0.0 else "Blade%d" % blade_xs.find(bx)
		# Edge across the belt (local X = Z), cut plane normal = belt
		# direction, cutting down (local -Z = down).
		blade.basis = Basis(Vector3.BACK, Vector3.RIGHT, Vector3.UP)
		blade.position = Vector3(bx, 0, 0)
		# Too hard to cut (steel, ice), or the blade's back reaches the
		# object: the chopper stops on it and goes back up instead of going
		# through or pressing it into the belt.
		blade.blocked.connect(func(_t: GAMSShatterableMesh3D) -> void:
			_rebound_h = _swing.position.y - BELT_HEIGHT
			_rebound_cycle = int(_time / cycle_time))
		slider.add_child(blade)
	var span := absf(blade_xs[0]) + absf(blade_xs[blade_xs.size() - 1]) + 0.2
	_box_mesh(slider, Vector3(span, 0.12, belt_width + 0.3), Vector3(0, plate + 0.06, 0), _metal(Color(0.3, 0.32, 0.35), 0.8, 0.4))
	_place_chopper()
	for z in [-1, 1]:
		var post := BELT_HEIGHT + CHOP_HIGH + plate + 0.3
		_box_mesh(self, Vector3(0.12, post, 0.12), Vector3(0, post * 0.5, z * (belt_width * 0.5 + 0.3)), metal)


func _make_blade(length: float, depth: float) -> GAMSShatterBlade:
	var blade := GAMSShatterBlade.new()
	blade.edge_length = length
	blade.edge_reach = 0.05
	blade.sharpness = 5.0
	blade.min_speed = 1.0
	blade.cut_depth = depth
	blade.notch_width = 0.05
	blade.push = 0.0
	blade.blunt_damage = 0.5
	blade.rearm_time = 0.3
	blade.push_when_blunt = false
	return blade


## The factory: a fixed saw takes the top off, two fixed saws chamfer the top
## edges (the crates run into them on the belt), a stamping press notches a
## groove across the top. Offcuts are thrown off the belt.
func _build_factory() -> void:
	var metal := _metal(Color(0.75, 0.78, 0.82))
	var dark := _metal(Color(0.3, 0.32, 0.35), 0.8, 0.4)
	var top := BELT_HEIGHT + FACTORY_TOP
	# 1: the top off. Edge across the belt, cut plane horizontal, cutting
	# against the belt (the crates run into it).
	var s1 := _make_blade(belt_width, INF)
	s1.name = "Blade"
	s1.min_speed = 0.4
	s1.basis = Basis(Vector3.FORWARD, Vector3.UP, Vector3.RIGHT)
	s1.position = Vector3(-4.0, top, 0)
	add_child(s1)
	_box_mesh(self, Vector3(0.6, 0.02, belt_width), Vector3(-3.7, top, 0), metal)
	_station_frame(-3.7, top + 0.05, dark)
	s1.cut.connect(_throw_offcuts.bind(s1))
	# 2: chamfers on both top edges (planes at 45 degrees along the belt).
	for side in [-1, 1]:
		var n := Vector3(0, 1, side).normalized()
		var s2 := _make_blade(0.6, INF)
		s2.name = "Chamfer%s" % ("L" if side < 0 else "R")
		s2.min_speed = 0.4
		var z := Vector3.RIGHT
		s2.basis = Basis(n.cross(z), n, z)
		# Through the line FACTORY_CHAMFER below the top, FACTORY_CHAMFER in
		# from the side (the crates are 0.8 wide).
		s2.position = Vector3(-0.5, top - FACTORY_CHAMFER * 0.5, side * (0.4 - FACTORY_CHAMFER * 0.5))
		add_child(s2)
		_box_mesh(s2, Vector3(0.6, 0.02, 0.6), Vector3(0, 0, 0.3), metal)
		s2.cut.connect(_throw_offcuts.bind(s2))
	_station_frame(-0.5, top + 0.2, dark)
	# 3: a press that comes down when a crate is under it and stamps a groove
	# FACTORY_GROOVE deep (its blade is only that high).
	_stamp = Node3D.new()
	_stamp.name = "Press"
	add_child(_stamp)
	_box_mesh(_stamp, Vector3(0.02, FACTORY_GROOVE, belt_width - 0.2), Vector3(0, FACTORY_GROOVE * 0.5, 0), metal)
	_box_mesh(_stamp, Vector3(0.3, 0.12, belt_width + 0.2), Vector3(0, FACTORY_GROOVE + 0.06, 0), dark)
	var s3 := _make_blade(belt_width - 0.2, FACTORY_GROOVE)
	s3.name = "Press blade"
	s3.basis = Basis(Vector3.BACK, Vector3.RIGHT, Vector3.UP)
	_stamp.add_child(s3)
	s3.blocked.connect(func(_t: GAMSShatterableMesh3D) -> void:
		# The back is on the crate: the groove is done, go back up.
		if _stamp_t >= 0.0 and _stamp_t < 0.3:
			_stamp_t = 0.3)
	_station_frame(STAMP_X, BELT_HEIGHT + 1.6, dark)
	_place_stamp()


func _station_frame(x: float, h: float, mat: Material) -> void:
	for z in [-1, 1]:
		_box_mesh(self, Vector3(0.1, h, 0.1), Vector3(x, h * 0.5, z * (belt_width * 0.5 + 0.25)), mat)
	_box_mesh(self, Vector3(0.1, 0.1, belt_width + 0.6), Vector3(x, h, 0), mat)


## Factory saws: what is on the far side of the cut is an offcut: it is
## thrown off the belt and removed a little later; the rest rides on.
func _throw_offcuts(_target: GAMSShatterableMesh3D, parts: Array[RigidBody3D], was_cut: bool, blade: GAMSShatterBlade) -> void:
	if not was_cut:
		return
	var plane := Plane(blade.global_basis.y.normalized(), blade.global_position)
	# The part furthest on the back side of the cut stays (the product); the
	# others are offcuts. (Box centres: a corner offcut's box centre lies
	# right on the cut, so compare the parts with each other.)
	var keep: RigidBody3D = null
	var keep_d := INF
	var centres := {}
	for b in parts:
		var m := GAMSShatterableMesh3D.find_from_collider(b)
		var centre := (m.global_transform * m.get_aabb()).get_center() if m != null else b.global_position
		centres[b] = centre
		if plane.distance_to(centre) < keep_d:
			keep_d = plane.distance_to(centre)
			keep = b
	for b in parts:
		if b == keep:
			continue
		var centre: Vector3 = centres[b]
		var away := Vector3(0, 0, signf(centre.z - global_position.z + 0.001))
		if absf(plane.normal.z) > 0.3:
			away = Vector3(0, 0, signf(plane.normal.z))
		# (Next frame: the new body gets its own speed when it is set up.)
		var kick := global_basis * (away * 2.5 + Vector3(0, 1.5, 0))
		# (Held weakly: the piece may be gone by then.)
		var ref := weakref(b)
		get_tree().physics_frame.connect(func() -> void:
			var body := ref.get_ref() as RigidBody3D
			if body != null:
				body.linear_velocity = kick, CONNECT_ONE_SHOT)
		get_tree().create_timer(2.5).timeout.connect(func() -> void:
			var body := ref.get_ref() as RigidBody3D
			if body != null and not body.is_queued_for_deletion():
				_remove(body))


## Stamping press: waits at the top until a crate is under it.
func _place_stamp() -> void:
	const FALL := 0.18
	const HOLD := 0.3
	const RISE := 0.8
	var high := BELT_HEIGHT + 1.3
	var low := BELT_HEIGHT + 0.05
	var y := high
	if _stamp_t >= 0.0:
		if _stamp_t < FALL:
			var f := _stamp_t / FALL
			y = lerpf(high, low, f * f)
		elif _stamp_t < HOLD:
			y = _stamp.position.y # stays where it stopped
		else:
			y = minf(high, _stamp.position.y + (high - low) / RISE / Engine.physics_ticks_per_second)
	_stamp.position = Vector3(STAMP_X, y, 0)


func _update_stamp(delta: float) -> void:
	if _stamp_t < 0.0:
		# A crate under the press (its middle)?
		var from := global_transform * Vector3(STAMP_X, BELT_HEIGHT + 1.2, 0)
		var to := global_transform * Vector3(STAMP_X, BELT_HEIGHT + 0.05, 0)
		var hit := get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(from, to))
		var m := GAMSShatterableMesh3D.find_from_collider(hit["collider"]) if not hit.is_empty() else null
		if m != null and absf(to_local((m.global_transform * m.get_aabb()).get_center()).x - STAMP_X) < 0.06:
			_stamp_t = 0.0
	else:
		_stamp_t += delta
		if _stamp_t > 0.3 and _stamp.position.y >= BELT_HEIGHT + 1.3 - 1e-3:
			_stamp_t = -1.0
	_place_stamp()


func _place_chopper() -> void:
	var p := fposmod(_time, cycle_time) / cycle_time
	var h: float
	if p < CHOP_FALL:
		var f := p / CHOP_FALL
		h = lerpf(CHOP_HIGH, _chop_low, f * f)
	elif p < CHOP_FALL + CHOP_HOLD:
		h = _chop_low
	else:
		h = lerpf(_chop_low, CHOP_HIGH, (p - CHOP_FALL - CHOP_HOLD) / (1.0 - CHOP_FALL - CHOP_HOLD))
	if _rebound_cycle == int(_time / cycle_time):
		h = maxf(h, _rebound_h)
	_swing.position = Vector3(0, BELT_HEIGHT + h, 0)


func _physics_process(delta: float) -> void:
	_time += delta
	if _is_chopper():
		_place_chopper()
	elif tool == Tool.FACTORY:
		_update_stamp(delta)
	elif _swing != null:
		_swing.rotation.x = sin(_time * TAU / cycle_time) * 1.1
	if _time >= _next_spawn:
		var period := _stroke_period()
		_next_spawn += maxf(1.0, roundf(spawn_interval / period)) * period
		_spawn()


func _spawn() -> void:
	var alive: Array[Node3D] = []
	for o in _objects:
		if is_instance_valid(o) and o.is_inside_tree() and not (o is GAMSShatterableMesh3D and (o as GAMSShatterableMesh3D).is_shattered()):
			alive.append(o)
	_objects = alive
	while _objects.size() >= max_objects:
		var old: Node3D = _objects.pop_front()
		var body: Node = (old as GAMSShatterableMesh3D).get_rigid_body() if old is GAMSShatterableMesh3D else old
		if body is RigidBody3D:
			_remove(body as RigidBody3D)
		else:
			old.queue_free()
	_spawned += 1
	if tool == Tool.KNIVES:
		_spawn_knife(KNIVES[(_spawned - 1) % KNIVES.size()])
		return
	if tool == Tool.HAMMER and plain_body_every > 0 and _spawned % plain_body_every == 0:
		_spawn_plain()
		return
	if profiles.is_empty():
		return
	var m := GAMSShatterableMesh3D.new()
	m.name = "BeltObject"
	# Everything from the profile except what a belt object needs to differ in.
	m.profile_overrides = PackedStringArray(["body_mode", "restorable", "return_to_home",
			"fragment_lifetime", "use_piece_pool", "auto_restore_delay", "precompute_on_ready",
			"fragments_sliceable", "min_refracture_volume"] + (["fragment_shatter_depth"] if tool == Tool.HAMMER else []))
	m.profile = profiles.pick_random()
	m.body_mode = GAMSShatterableMesh3D.BodyMode.BODY_RIGID
	m.restorable = false
	m.return_to_home = false
	m.auto_restore_delay = 0.0
	# (Factory: the cut parts are the product, they stay until the belt ends.)
	m.fragment_lifetime = 0.0 if tool == Tool.FACTORY else 6.0
	m.precompute_on_ready = true
	# Blade belts: every part must be cuttable again (full meshes). Hammer
	# belt: the shards are plain bodies from the shared piece pool, and go
	# back to it when they are removed (see _remove): no new nodes per blow.
	m.fragments_sliceable = tool != Tool.HAMMER
	m.use_piece_pool = use_pool
	m.min_refracture_volume = 0.002 if tool != Tool.HAMMER else 1e9
	if tool == Tool.HAMMER:
		m.fragment_shatter_depth = 0
	var size := m.mesh.get_aabb().size if m.mesh != null else Vector3.ONE * 0.5
	# Placed before it enters the tree: there it gets its rigid body.
	m.position = Vector3(-belt_length * 0.5 + 0.6, BELT_HEIGHT + size.y * 0.5 + 0.05, randf_range(-0.15, 0.15))
	m.rotation.y = randf_range(-0.3, 0.3)
	if tool == Tool.FACTORY:
		# Lined up, so every crate gets the same shape.
		m.position.z = 0.0
		m.rotation.y = 0.0
	add_child(m)
	_objects.append(m)


## A plain rubber ball: nothing to break, the hammer only knocks it away.
func _spawn_plain() -> void:
	var ball := RigidBody3D.new()
	ball.name = "PlainBall"
	ball.mass = 8.0
	var col := CollisionShape3D.new()
	var sh := SphereShape3D.new()
	sh.radius = 0.25
	col.shape = sh
	ball.add_child(col)
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.25
	sm.height = 0.5
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.85, 0.2, 0.15)
	sm.material = mat
	mi.mesh = sm
	ball.add_child(mi)
	ball.position = Vector3(-belt_length * 0.5 + 0.6, BELT_HEIGHT + 0.3, 0)
	add_child(ball)
	_objects.append(ball)


## Knife belt: a wooden beam across the belt, resting on two posts; the
## knives pass under it with their sleds, their blades go into it.
func _build_beam() -> void:
	var x := belt_length * 0.5 - 2.0
	var post_h := BELT_HEIGHT + BEAM_BOTTOM
	var dark := _metal(Color(0.3, 0.32, 0.35), 0.8, 0.4)
	for side in [-1, 1]:
		var post := StaticBody3D.new()
		post.name = "Post"
		var col := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(BEAM_SIZE.x, post_h, 0.25)
		col.shape = box
		post.add_child(col)
		add_child(post)
		post.position = Vector3(x, post_h * 0.5, side * (BEAM_SIZE.z * 0.5 - 0.1))
		_box_mesh(post, box.size, Vector3.ZERO, dark)
	var m := GAMSShatterableMesh3D.new()
	m.name = "Beam"
	var prof_path := "res://addons/gams_godot_advanced_mesh_shatterer/demo/profiles/crate_a.tres"
	var look: Material = null
	if ResourceLoader.exists(prof_path):
		m.profile_overrides = PackedStringArray(["mesh", "body_mode", "restorable", "return_to_home",
				"auto_restore_delay", "fragments_sliceable", "fragment_lifetime", "precompute_on_ready",
				"free_standing_halves", "anchor_mode", "anchor_regions", "support_check"])
		m.profile = load(prof_path)
		var pm: Mesh = m.profile.get_value(&"mesh")
		if pm != null and pm.get_surface_count() > 0:
			look = pm.surface_get_material(0)
	var bm := BoxMesh.new()
	bm.size = BEAM_SIZE
	bm.material = look
	m.mesh = bm
	# Fixed on its posts: cut in two, both halves stay where they are (and so
	# do the knives stuck in them).
	m.body_mode = GAMSShatterableMesh3D.BodyMode.BODY_STATIC
	# Held by its left post only: what a knife cuts off on the right falls,
	# the rest stays put (and so do the knives stuck in it).
	m.support_check = true
	m.anchor_mode = GAMSShatterableMesh3D.AnchorMode.ANCHOR_REGIONS
	m.anchor_regions = [AABB(Vector3(-BEAM_SIZE.x, -BEAM_SIZE.y, -BEAM_SIZE.z * 0.5 - 0.1), Vector3(BEAM_SIZE.x * 2.0, BEAM_SIZE.y * 2.0, 0.4))] as Array[AABB]
	m.free_standing_halves = false
	m.restorable = true
	m.auto_restore_delay = 3.5
	m.fragments_sliceable = true
	m.fragment_lifetime = 0.0
	m.precompute_on_ready = true
	m.position = Vector3(x, post_h + BEAM_SIZE.y * 0.5, 0)
	add_child(m)
	_beam = m
	# Whole again: the knives that are stuck in it go.
	m.restored.connect(func() -> void:
		for k in _knives:
			if is_instance_valid(k) and not k.is_queued_for_deletion() and k.position.x > x - 1.5:
				_remove(k))


## A knife on a sled: the sled (and the blade's back) collide, the blade
## itself doesn't, it goes into the beam until its back meets it.
## [param kind]: [blade length (INF = cuts through), sharp, lane]; empty = a gap
## (the beam gets time to repair itself).
func _spawn_knife(kind: Array) -> void:
	if kind.is_empty():
		return
	var length: float = kind[0]
	var sharp: bool = kind[1]
	var lane: float = kind[2]
	var through := length == INF
	var plate := 0.6 if through else length
	var metal := _metal(Color(0.75, 0.78, 0.82))
	var dark := _metal(Color(0.3, 0.32, 0.35), 0.8, 0.4)
	var body := RigidBody3D.new()
	body.name = "Knife"
	body.mass = 4.0
	body.center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	body.center_of_mass = Vector3(-0.2, 0.03, 0)
	# Stays upright and straight (the cut plane must not turn).
	body.axis_lock_angular_x = true
	body.axis_lock_angular_y = true
	body.axis_lock_angular_z = true
	var top := 0.6 # blade height above the sled's bottom
	var parts := [[Vector3(0.45, 0.06, 0.22), Vector3(-0.225, 0.03, 0)]]
	if not through:
		parts.append([Vector3(0.05, top - 0.06, 0.05), Vector3(-0.025, (top + 0.06) * 0.5, 0)]) # the back
	for part: Array in parts:
		var col := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = part[0]
		col.shape = box
		col.position = part[1]
		body.add_child(col)
		_box_mesh(body, part[0], part[1], dark)
	if through:
		_box_mesh(body, Vector3(0.05, top - 0.06, 0.05), Vector3(-0.025, (top + 0.06) * 0.5, 0), dark)
	_box_mesh(body, Vector3(plate, top - 0.06, 0.012), Vector3(plate * 0.5, (top + 0.06) * 0.5, 0), metal if sharp else dark)
	var blade := _make_blade(top - 0.06, length)
	blade.name = "Blade"
	blade.min_speed = 0.4
	blade.sharpness = 5.0 if sharp else 0.05
	blade.ignore = [body]
	# Edge upright at the blade's front, cut plane across the belt (normal
	# Z), cutting along the belt (+X = local -Z).
	blade.basis = Basis(Vector3.UP, Vector3.FORWARD, Vector3.LEFT)
	blade.position = Vector3(plate, (top + 0.06) * 0.5, 0)
	body.add_child(blade)
	# Each knife in its own lane: the ones stuck in the beam don't block the next.
	body.position = Vector3(-belt_length * 0.5 + 0.6, BELT_HEIGHT + 0.01, lane)
	add_child(body)
	var alive: Array[RigidBody3D] = []
	for k in _knives:
		if is_instance_valid(k) and not k.is_queued_for_deletion():
			alive.append(k)
	_knives = alive
	_knives.append(body)
	_objects.append(body)
