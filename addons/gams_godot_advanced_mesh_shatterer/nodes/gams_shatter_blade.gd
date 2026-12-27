@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterBlade
extends Node3D
## A cutting edge in the world (a saw, a swinging axe trap, a guillotine, a
## sharp edge of any body). Put it under the moving body (or anywhere) and
## place it on the edge: the edge runs along this node's local X axis
## ([member edge_length] long, centred), the blade cuts towards local -Z
## and the cut plane is the local XZ plane. Only the edge cuts: a
## [GAMSShatterableMesh3D] that touches the edge while blade and target move
## against each other in the cutting direction faster than
## [member min_speed] is cut with [method GAMSShatterableMesh3D.strike].
## The rest of the body doesn't cut; add a [GAMSShatterImpactSource] to it for
## blunt hits with its faces.
##
## [b]Blade against blade:[/b] where this edge meets the edge of a blade on
## the target (a GAMSShatterBlade under its mesh or its body, e.g. two
## swords), the sharper edge cuts the other blade (whatever its
## cut_resistance); equally sharp (or blunter), the blades clash, both are
## [signal blocked] and loose bodies bounce apart ([member clash_bounce]).
## Elsewhere on the other blade (its back, its flat) only its material
## counts, like on any target: an edge as sharp as the other's cuts through
## its back if it beats the blade's cut_resistance.

## Length of the edge (local X, centred on this node).
@export var edge_length := 1.0:
	set(value):
		edge_length = maxf(0.01, value)
		_update_gizmo()
## How far in front of and behind the edge (local Z) a target still counts
## as touching it (the edge itself is thin: only targets the cut plane
## goes through count).
@export var edge_reach := 0.05
## Blade sharpness compared with the target's [member GAMSShatterableMesh3D.cut_resistance]:
## blunter than that = a blow instead of a cut.
@export var sharpness := 5.0
## Slower relative motion along the cutting direction does nothing.
@export var min_speed := 1.0
## Also cut when blade and target move against each other backwards (+Z).
@export var cuts_both_ways := false
## Push given to the parts along the cutting direction (per unit of relative speed).
@export var push := 0.3
## Damage when the blade is too blunt for the target (a blow).
@export var blunt_damage := 1.0
## How deep the blade can go in (its height behind the edge, shown in the
## editor): INF = right through. Otherwise the blade carves a notch as deep
## as its edge actually goes in during the stroke; the notch is made when
## the edge stops going in (end of the stroke) or leaves the target. Where
## the blade's back reaches the target it can't go deeper: the notch is made
## that deep, [signal blocked] is emitted and the blade shoves the target
## along ([member push_when_blunt]).
@export var cut_depth := INF:
	set(value):
		cut_depth = value
		_update_gizmo()
## Width of a notch cut (see [member cut_depth]).
@export var notch_width := 0.03
## Each pass cuts a target once: it (and the parts the cut made) can only be
## cut again after the edge has left it, and at the earliest after this
## many seconds.
@export var rearm_time := 0.3
## Too blunt for the target: after the blow the edge pushes it along
## (rigid targets) instead of passing through it.
@export var push_when_blunt := true
## While the blade is stuck in a target (carving a notch, or resting in the
## notch it made), the target can't move along the cut plane (a belt or
## gravity can't carry it away); it moves with the blade.
@export var hold_target := true
## Blade against an equally sharp blade: how hard the other body is pushed
## back (part of the relative speed; 0 = it just stops).
@export var clash_bounce := 0.6
## Bodies the blade never cuts (e.g. the body it belongs to).
@export var ignore: Array[Node] = []
## Shows the edge as a line (in the editor always).
@export var show_edge := false:
	set(value):
		show_edge = value
		_update_gizmo()

## Emitted after a cut ([param target] is the cut mesh, [param parts] the new
## bodies; a blow from a blade too blunt for the target is reported too, with
## [param was_cut] false).
signal cut(target: GAMSShatterableMesh3D, parts: Array[RigidBody3D], was_cut: bool)
## Emitted when the blade can't go further into [param target]: too blunt for
## it, or its back reached it ([member cut_depth]). A machine can stop or
## reverse its stroke here.
signal blocked(target: GAMSShatterableMesh3D)
## Emitted when this blade meets [param other_blade] (on [param target]) and
## doesn't cut it: equally sharp or blunter. [signal blocked] follows.
signal clashed(target: GAMSShatterableMesh3D, other_blade: GAMSShatterBlade)

var _prev_points: Array[Vector3] = []
## Target -> {frame, until (msec), mode (&"done", &"blunt", &"carve",
## &"stuck"), and for a notch: plane, dir, entry (target-local), depth}.
var _engaged := {}
var _frame := 0
var _line: MeshInstance3D
const SAMPLES := 5


func _ready() -> void:
	_update_gizmo()
	if Engine.is_editor_hint():
		set_physics_process(false)


func _physics_process(delta: float) -> void:
	_frame += 1
	var points := _edge_points()
	var velocity := Vector3.ZERO
	if _prev_points.size() == points.size() and delta > 0.0:
		for i in points.size():
			velocity += (points[i] - _prev_points[i]) / delta
		velocity /= points.size()
	_prev_points = points
	if not is_inside_tree():
		return
	var now := _now()
	var touching := _touching()
	# A trimesh collision only counts its surface: the edge deep inside a
	# target it is carving or shoving is still in it.
	for k in _engaged:
		if is_instance_valid(k) and not touching.has(k) and (_engaged[k] as Dictionary)["mode"] != &"done" \
				and _edge_inside(k as GAMSShatterableMesh3D):
			touching.append(k)
	for target in touching:
		var e: Variant = _engaged.get(target)
		if e == null:
			_try_cut(target, velocity, now)
			continue
		var d: Dictionary = e
		d["frame"] = _frame
		match d["mode"]:
			&"blunt":
				_push_along(target, velocity)
			&"carve":
				_carve(target, d, velocity)
				_hold(target, velocity, d)
			&"stuck":
				_hold(target, velocity, d)
			&"kerf":
				# Cut right through, but the blade is still in the cut: the
				# parts can't slide through it.
				_hold(target, velocity, d)
	# The edge has left a target (a few frames, so new parts count as touching).
	for k in _engaged.keys():
		var d: Dictionary = _engaged[k]
		if not is_instance_valid(k):
			_release(d)
			_engaged.erase(k)
		elif d.get("shove", false) and _edge_inside(k as GAMSShatterableMesh3D, 0.3):
			# Too blunt, still shoved along just ahead of the edge: the same
			# pass (no second blow).
			d["frame"] = _frame
		elif _frame - int(d["frame"]) > 3:
			if d["mode"] == &"carve":
				_finish_notch(k, d, velocity)
			if d["mode"] == &"stuck" or d["mode"] == &"kerf":
				d["mode"] = &"done"
				_release(d)
			if now >= int(d["until"]):
				_release(d)
				_engaged.erase(k)


## Game time in msec (physics frames: the same at any frame rate or speed).
func _now() -> int:
	return int(Engine.get_physics_frames() * 1000 / maxi(1, Engine.physics_ticks_per_second))


## Edge sample points in world space (both ends and between).
func _edge_points() -> Array[Vector3]:
	var out: Array[Vector3] = []
	for i in SAMPLES:
		var x := (float(i) / (SAMPLES - 1) - 0.5) * edge_length
		out.append(global_transform * Vector3(x, 0, 0))
	return out


## GAMSShatterableMesh3D nodes whose collision overlaps the edge.
func _touching() -> Array[GAMSShatterableMesh3D]:
	var shape := BoxShape3D.new()
	var s := global_basis.get_scale().abs()
	shape.size = Vector3(edge_length * s.x, 0.01, edge_reach * 2.0 * s.z)
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = shape
	query.transform = Transform3D(global_basis.orthonormalized(), global_position)
	query.collide_with_areas = false
	var exclude: Array[RID] = []
	for n in ignore + [get_parent()]:
		if n is CollisionObject3D:
			exclude.append((n as CollisionObject3D).get_rid())
	query.exclude = exclude
	var out: Array[GAMSShatterableMesh3D] = []
	for hit in get_world_3d().direct_space_state.intersect_shape(query, 32):
		var t := GAMSShatterableMesh3D.find_from_collider(hit["collider"])
		if t != null and not out.has(t) and not ignore.has(t):
			out.append(t)
	return out


## Direction the edge moves against [param target] (zero if too slow).
func _cut_direction(target: GAMSShatterableMesh3D, blade_velocity: Vector3) -> Vector3:
	var forward := -global_basis.z.normalized()
	var rb := target.get_rigid_body()
	var relative := blade_velocity - (rb.linear_velocity if rb != null else Vector3.ZERO)
	var along := relative.dot(forward)
	if cuts_both_ways and along < 0.0:
		forward = -forward
		along = -along
	return forward * along if along >= min_speed else Vector3.ZERO


func _edge_inside(target: GAMSShatterableMesh3D, margin := 0.0) -> bool:
	if not target.is_inside_tree():
		return false
	var box := (target.global_transform * target.get_aabb()).grow(edge_reach + margin)
	return box.has_point(_nearest_edge_point(box.get_center()))


func _nearest_edge_point(p: Vector3) -> Vector3:
	var a := global_transform * Vector3(-edge_length * 0.5, 0, 0)
	var b := global_transform * Vector3(edge_length * 0.5, 0, 0)
	var ab := b - a
	return a + ab * clampf((p - a).dot(ab) / maxf(ab.length_squared(), 1e-9), 0.0, 1.0)


func _try_cut(target: GAMSShatterableMesh3D, blade_velocity: Vector3, now: int) -> void:
	if target.is_shattered():
		return # Another blade cut it apart in this frame; its parts come next.
	var motion := _cut_direction(target, blade_velocity)
	if motion == Vector3.ZERO:
		return # Too slow (or the wrong way): it may still be cut later in this pass.
	var dir := motion.normalized()
	var plane := Plane(global_basis.y.normalized(), global_position)
	var edge_point := _nearest_edge_point(plane.project(target.global_position))
	var sharp := sharpness >= target.cut_resistance and target.sliceable
	var until := now + int(rearm_time * 1000.0)
	var cut_sharpness := sharpness
	var other := _blade_of(target)
	if other != null and _edges_meet(other):
		if sharpness <= other.sharpness:
			# Blade against a blade as sharp or sharper: they clash.
			_engaged[target] = {"frame": _frame, "until": until, "mode": &"done"}
			if sharpness == other.sharpness:
				_bounce(target, motion)
			clashed.emit(target, other)
			blocked.emit(target)
			return
		# The sharper blade goes through the other one.
		sharp = target.sliceable
		cut_sharpness = maxf(sharpness, target.cut_resistance)
	if sharp and cut_depth < INF:
		# A notch: follow the edge in and carve when it stops.
		var entry := _surface_entry(target, edge_point, dir)
		var inv := target.global_transform.affine_inverse()
		# Kept in the target's own space: it may move while the edge is in it.
		_engaged[target] = {"frame": _frame, "until": until, "mode": &"carve", "plane": inv * plane,
				"dir": (inv.basis * dir).normalized(), "entry": inv * entry, "depth": 0.0, "speed": motion.length()}
		_carve(target, _engaged[target], blade_velocity)
		return
	# (Right away: the blade holds the parts it cut.)
	var parts: Array[RigidBody3D] = []
	parts.assign(GAMSShatterableMesh3D.cut_right_away(func() -> Array[RigidBody3D]:
		return target.strike(plane, edge_point, cut_sharpness, motion * push, blunt_damage, dir)))
	var blunt := not sharp and push_when_blunt
	if is_instance_valid(target):
		_engaged[target] = {"frame": _frame, "until": until, "mode": &"blunt" if blunt else &"done", "shove": blunt}
	_engage_parts(parts, until, dir if sharp and hold_target else Vector3.ZERO)
	if blunt:
		_push_along(target, blade_velocity)
	cut.emit(target, parts, sharp)
	if not sharp:
		blocked.emit(target)


## A blade that belongs to [param target] (under its mesh or its body), if any.
func _blade_of(target: GAMSShatterableMesh3D) -> GAMSShatterBlade:
	var holders: Array[Node] = [target]
	var rb := target.get_rigid_body()
	if rb != null and is_instance_valid(rb):
		holders.append(rb)
	for h in holders:
		for b in h.find_children("*", "GAMSShatterBlade", true, false):
			if b != self and (b as Node).is_inside_tree():
				return b as GAMSShatterBlade
	return null


## True if this edge touches [param other]'s edge (not its back or flat).
func _edges_meet(other: GAMSShatterBlade) -> bool:
	var a := global_transform * Vector3(-edge_length * 0.5, 0, 0)
	var b := global_transform * Vector3(edge_length * 0.5, 0, 0)
	var c := other.global_transform * Vector3(-other.edge_length * 0.5, 0, 0)
	var d := other.global_transform * Vector3(other.edge_length * 0.5, 0, 0)
	var pts := Geometry3D.get_closest_points_between_segments(a, b, c, d)
	# (Found a frame late at speed: a few cm of slack.)
	return pts[0].distance_to(pts[1]) <= maxf(edge_reach, other.edge_reach) + 0.05


## Equal blades: the other body is pushed back (its own blade pushes ours).
func _bounce(target: GAMSShatterableMesh3D, motion: Vector3) -> void:
	var rb := target.get_rigid_body()
	if rb == null or not is_instance_valid(rb) or rb.freeze or clash_bounce <= 0.0:
		return
	var dir := motion.normalized()
	var speed := motion.length()
	var missing := speed * clash_bounce - rb.linear_velocity.dot(dir)
	if missing > 0.0:
		rb.apply_central_impulse(dir * missing * rb.mass)


## The parts a cut made: not cut again in this pass. With [param kerf_dir]
## (the cut direction) they are held while the blade rests in the cut.
func _engage_parts(parts: Array[RigidBody3D], until: int, kerf_dir := Vector3.ZERO) -> void:
	for p in parts:
		var m := GAMSShatterableMesh3D.find_from_collider(p)
		if m == null:
			continue
		var d := {"frame": _frame, "until": until, "mode": &"done"}
		if kerf_dir != Vector3.ZERO:
			d["mode"] = &"kerf"
			d["dir"] = (m.global_transform.basis.inverse() * kerf_dir).normalized()
		_engaged[m] = d


## While carving: track how deep the edge got; carve when it stops going in
## (or the blade's back reaches the target).
func _carve(target: GAMSShatterableMesh3D, d: Dictionary, blade_velocity: Vector3) -> void:
	var xf := target.global_transform
	var dir := (xf.basis * (d["dir"] as Vector3)).normalized()
	var plane: Plane = xf * (d["plane"] as Plane)
	var edge_point := _nearest_edge_point(plane.project(target.global_position))
	d["depth"] = maxf(float(d["depth"]), (edge_point - xf * (d["entry"] as Vector3)).dot(dir))
	var going_in := _cut_direction(target, blade_velocity).normalized().dot(dir) > 0.5
	if not going_in or float(d["depth"]) >= cut_depth:
		_finish_notch(target, d, blade_velocity)


## Where the edge entered [param target]: its surface behind [param edge_point]
## (against the cut direction). From its mesh (a rigid body's collision is a
## hull with a margin, a few centimetres off), else from its collision.
func _surface_entry(target: GAMSShatterableMesh3D, edge_point: Vector3, dir: Vector3) -> Vector3:
	var box := target.global_transform * target.get_aabb()
	var from := edge_point - dir * (box.size.length() + 0.5)
	if target.mesh != null:
		var xf := target.global_transform
		var faces := target.mesh.get_faces()
		var length := from.distance_to(edge_point)
		# The first surface on the way in; when the edge isn't in yet (it
		# touches the collision's margin first), the surface ahead of it.
		var behind := INF
		var ahead := INF
		for i in range(0, faces.size(), 3):
			var a := xf * faces[i]
			var b := xf * faces[i + 1]
			var c := xf * faces[i + 2]
			var hit: Variant = Geometry3D.ray_intersects_triangle(from, dir, a, b, c)
			if hit == null:
				continue
			var t := from.distance_to(hit)
			if t <= length:
				behind = minf(behind, t)
			else:
				ahead = minf(ahead, t)
		if behind < INF:
			return from + dir * behind
		if ahead < length + 1.0:
			return from + dir * ahead
	var q := PhysicsRayQueryParameters3D.create(from, edge_point)
	q.hit_from_inside = false
	var exclude: Array[RID] = []
	for i in 6:
		q.exclude = exclude
		var hit := get_world_3d().direct_space_state.intersect_ray(q)
		if hit.is_empty():
			break
		if GAMSShatterableMesh3D.find_from_collider(hit["collider"]) == target:
			return hit["position"]
		exclude.append(hit["rid"])
	# Not found (the edge is already past the surface): the box face.
	var b: Variant = box.intersects_segment(from, edge_point)
	return b if b != null else edge_point


func _finish_notch(target: GAMSShatterableMesh3D, d: Dictionary, blade_velocity: Vector3) -> void:
	var until := _now() + int(rearm_time * 1000.0)
	# (Within 2 cm: the back pressed on the target, its collision stopped it
	# a little early.)
	var too_deep := float(d["depth"]) >= cut_depth - 0.02
	d["mode"] = &"stuck"
	d["until"] = until
	var depth := minf(float(d["depth"]), cut_depth)
	if depth < 0.01:
		d["mode"] = &"done"
		return
	var xf := target.global_transform
	var dir := (xf.basis * (d["dir"] as Vector3)).normalized()
	var parts: Array[RigidBody3D] = []
	parts.assign(GAMSShatterableMesh3D.cut_right_away(func() -> Array[RigidBody3D]:
		return target.strike(xf * (d["plane"] as Plane), xf * (d["entry"] as Vector3), sharpness,
				dir * float(d["speed"]) * push, blunt_damage, dir, depth,
				edge_length * absf(global_basis.get_scale().x), notch_width)))
	_engage_parts(parts, until)
	cut.emit(target, parts, true)
	if too_deep and is_instance_valid(target):
		# The blade's back is at the target: it goes no deeper.
		blocked.emit(target)
		if push_when_blunt:
			d["mode"] = &"blunt"
			_release(d)
			_push_along(target, blade_velocity)


## The blade is in the target (or between the parts it cut): the blade's
## sides keep it from moving through the blade (along the cut plane's
## normal) other than with the blade, and from turning. Along the edge and
## the cut direction it is free (it can fall, slide along the edge).
func _hold(target: GAMSShatterableMesh3D, blade_velocity: Vector3, d: Dictionary) -> void:
	if not hold_target or not is_instance_valid(target):
		return
	var rb := target.get_rigid_body()
	if rb == null or not is_instance_valid(rb) or rb.freeze:
		return
	var n := global_basis.y.normalized()
	if not d.has("locks"):
		d["locks"] = [rb.axis_lock_linear_x, rb.axis_lock_linear_y, rb.axis_lock_linear_z,
				rb.axis_lock_angular_x, rb.axis_lock_angular_y, rb.axis_lock_angular_z]
		d["body"] = rb
	# A blade still across a world axis: lock that axis (stronger than
	# setting the speed: a belt's friction can't drag the target on).
	var still := blade_velocity.dot(n)
	rb.axis_lock_linear_x = absf(n.x) > 0.9 and absf(still) < 0.05
	rb.axis_lock_linear_y = absf(n.y) > 0.9 and absf(still) < 0.05
	rb.axis_lock_linear_z = absf(n.z) > 0.9 and absf(still) < 0.05
	rb.axis_lock_angular_x = true
	rb.axis_lock_angular_y = true
	rb.axis_lock_angular_z = true
	var v := rb.linear_velocity
	rb.linear_velocity = v - n * v.dot(n) + n * still
	rb.angular_velocity = Vector3.ZERO


## Gives a held target its freedom back.
func _release(d: Dictionary) -> void:
	if not d.has("locks"):
		return
	var rb: Variant = d["body"]
	var l: Array = d["locks"]
	d.erase("locks")
	if not is_instance_valid(rb):
		return
	var b := rb as RigidBody3D
	b.axis_lock_linear_x = l[0]
	b.axis_lock_linear_y = l[1]
	b.axis_lock_linear_z = l[2]
	b.axis_lock_angular_x = l[3]
	b.axis_lock_angular_y = l[4]
	b.axis_lock_angular_z = l[5]


## A target the edge can't cut is shoved along by it.
func _push_along(target: GAMSShatterableMesh3D, blade_velocity: Vector3) -> void:
	var rb := target.get_rigid_body()
	if rb == null or not is_instance_valid(rb) or rb.freeze:
		return
	var forward := -global_basis.z.normalized()
	var along := blade_velocity.dot(forward)
	if cuts_both_ways and along < 0.0:
		forward = -forward
		along = -along
	if along <= 0.0:
		return
	# At least as fast as the edge (a bit faster, so it gets out of its way).
	var missing := along * 1.15 - rb.linear_velocity.dot(forward)
	if missing > 0.0:
		rb.apply_central_impulse(forward * missing * rb.mass)


func _update_gizmo() -> void:
	if not is_inside_tree():
		return
	var want := Engine.is_editor_hint() or show_edge
	if not want:
		if _line != null:
			_line.queue_free()
			_line = null
		return
	if _line == null:
		_line = MeshInstance3D.new()
		_line.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = Color(1.0, 0.25, 0.2)
		mat.no_depth_test = true
		_line.material_override = mat
		add_child(_line, false, Node.INTERNAL_MODE_BACK)
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	var h := edge_length * 0.5
	im.surface_add_vertex(Vector3(-h, 0, 0))
	im.surface_add_vertex(Vector3(h, 0, 0))
	# Ticks pointing the cutting way (-Z).
	for x in [-h, 0.0, h]:
		im.surface_add_vertex(Vector3(x, 0, 0))
		im.surface_add_vertex(Vector3(x, 0, -edge_reach * 2.0 - 0.05))
	if cut_depth < INF:
		# The blade's back: it can't go deeper than this.
		var back := cut_depth
		for seg in [[Vector3(-h, 0, 0), Vector3(-h, 0, back)], [Vector3(h, 0, 0), Vector3(h, 0, back)],
				[Vector3(-h, 0, back), Vector3(h, 0, back)]]:
			im.surface_add_vertex(seg[0])
			im.surface_add_vertex(seg[1])
	im.surface_end()
	_line.mesh = im
