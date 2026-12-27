extends "res://addons/gams_godot_advanced_mesh_shatterer/demo/demo_walker.gd"
## A walker that shoots its way through. When its target can't be reached,
## it looks along the line to the target for a breakable mesh in the way,
## walks up to it and shoots holes into it (low down, where it wants to walk)
## until the rebaked navmesh has a way through. Rubble in the way (pieces
## that block the navmesh) is shot to bits the same way. Something in the way that
## can't break: it gives up and turns round, like the plain walker.

const PROJECTILE := preload("res://addons/gams_godot_advanced_mesh_shatterer/demo/demo_projectile.tscn")

@export var shot_interval := 0.35
@export var projectile_speed := 40.0
## Shoots only from this close to the obstacle (it walks up first).
@export var shoot_range := 3.0
## Further away (rubble beyond the hole), it shoots only from where its path
## ends, as close as it gets.
@export var max_range := 10.0

## What it shoots at: a breakable mesh, or a loose piece of rubble that
## can't break any more (the bullets knock it out of the way).
var _blocker: Node3D
var _aim_at := Vector3.ZERO
var _aim_normal := Vector3.ZERO
var _next_shot := 0.0
var _shot_index := 0
## [thing, spot] pairs found by the last look.
var _targets: Array = []
## Instance id -> time (ms) until which it is left out.
var _ignored := {}
var _last_key := ""
var _same_shots := 0
var _bump_point := Vector3.ZERO
var _gun: MeshInstance3D
## > 0: shooting at what it bumped into (the navmesh has a way, but the body
## doesn't fit: a lip of wall at the bottom of the hole, jammed rubble).
var _clear_time := 0.0

## The rays it looks along (sideways, height above the floor).
const RAYS := [Vector2(0, 0.2), Vector2(0, 0.6), Vector2(0, 1.0), Vector2(-0.35, 0.3), Vector2(0.35, 0.3),
		Vector2(-0.35, 0.9), Vector2(0.35, 0.9), Vector2(-0.6, 0.5), Vector2(0.6, 0.5)]


func _ready() -> void:
	super()
	_gun = MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(0.08, 0.08, 0.5)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.15, 0.15, 0.17)
	box.material = mat
	_gun.mesh = box
	_gun.position = Vector3(0.22, 0.65, -0.2)
	add_child(_gun)


func _physics_process(delta: float) -> void:
	_clear_time -= delta
	if _clear_time <= 0.0 and _stuck_time > 0.8:
		_check_bump()
	if (_agent.is_target_reachable() and _clear_time <= 0.0) or not is_on_floor():
		_blocker = null
		super(delta)
		return
	# Out of reach: something is in the way.
	if not _blocker_ok():
		_find_blocker()
		if _blocker == null:
			_clear_time = 0.0
			super(delta) # nothing to shoot: the plain walker gives up after a while
			return
	var to_wall := _aim_at - global_position
	to_wall.y = 0.0
	if to_wall.length() > shoot_range and (to_wall.length() > max_range or not _agent.is_navigation_finished()):
		super(delta) # walk up to it (the path ends as close as it gets)
		return
	look_at(global_position + to_wall, Vector3.UP)
	if to_wall.length() < 1.3:
		# Too close (the wall came back while it walked through): step back
		# first, or the bullets start inside the wall.
		var back := -to_wall.normalized() * speed * 0.6
		velocity.x = back.x
		velocity.z = back.z
		velocity += get_gravity() * delta
		move_and_slide()
		_stuck_time = 0.0
		return
	velocity.x = 0.0
	velocity.z = 0.0
	velocity += get_gravity() * delta
	move_and_slide()
	_stuck_time = 0.0
	_next_shot -= delta
	if _next_shot <= 0.0:
		_next_shot = shot_interval
		_shoot()


## Breakable things (the wall, or rubble lying in the hole) on a bundle of
## rays toward the target, as wide and high as the walker needs to get
## through. Each hit is remembered with the exact spot, so the shots go where
## something really is in the way (not at holes already there). Things that
## didn't change after several shots are left out for a while.
func _find_blocker() -> void:
	_targets.clear()
	var ahead := _agent.target_position - global_position
	ahead.y = 0.0
	var side := Vector3.UP.cross(ahead).normalized() if ahead.length() > 0.01 else Vector3.RIGHT
	var now := Time.get_ticks_msec()
	for id in _ignored.keys():
		if now > int(_ignored[id]):
			_ignored.erase(id)
	var best := INF
	_blocker = null
	for off in RAYS:
		var shift: Vector3 = side * off.x + Vector3(0, off.y, 0)
		var from := global_position + shift
		var to := _agent.target_position + shift
		var exclude: Array[RID] = [get_rid()]
		# Look past things left out (up to a few of them).
		for _try in 4:
			var q := PhysicsRayQueryParameters3D.create(from, to)
			q.exclude = exclude
			var hit := get_world_3d().direct_space_state.intersect_ray(q)
			if hit.is_empty():
				break
			var target := _breakable(hit["collider"])
			if target != null and _ignored.has(target.get_instance_id()):
				exclude.append((hit["collider"] as CollisionObject3D).get_rid())
				continue
			if target != null:
				var d := from.distance_to(hit["position"])
				_targets.append([target, hit["position"]])
				if d < best:
					best = d
					_blocker = target
					_aim_normal = hit["normal"]
					_aim_at = hit["position"]
					_aim_at.y = global_position.y
			break


## The breakable thing [param collider] belongs to: a breakable mesh, or a
## loose piece of rubble (the bullets knock it away). Null if none.
func _breakable(collider: Object) -> Node3D:
	var sm := GAMSShatterableMesh3D.find_from_collider(collider)
	if sm != null and sm.shatterable and not sm.is_shattered():
		return sm
	var rb := collider as RigidBody3D
	if rb != null and rb.has_meta(&"ms_fragment"):
		return rb
	return null


func _shoot() -> void:
	# Look again before each shot: the hole may be open by now and the
	# rubble in it what is in the way.
	var bumped := _blocker if _clear_time > 0.0 and _blocker_ok() else null
	_find_blocker()
	if _targets.is_empty() and bumped != null:
		_blocker = bumped
		_targets.append([bumped, _bump_point])
	if _targets.is_empty():
		_blocker = null
		return # nothing breakable in the way: walk on (or give up)
	var pick: Array = _targets[_shot_index % _targets.size()]
	_shot_index += 1
	var thing: Node3D = pick[0]
	var target: Vector3 = pick[1]
	if thing is RigidBody3D:
		var rb := thing as RigidBody3D
		# Settled rubble is frozen; the bullet has to be able to knock it away.
		if rb.freeze and rb.freeze_mode == RigidBody3D.FREEZE_MODE_STATIC:
			rb.freeze = false
	# Shooting the same spot of the same thing again and again without any
	# change: leave it out for a while.
	var key := "%d|%s" % [thing.get_instance_id(), str(target.snapped(Vector3.ONE * 0.1))]
	_same_shots = _same_shots + 1 if key == _last_key else 0
	_last_key = key
	if _same_shots >= 4:
		_same_shots = 0
		_ignored[thing.get_instance_id()] = Time.get_ticks_msec() + 6000
	var muzzle := _gun.global_position - _gun.global_basis.z * 0.3
	var p := PROJECTILE.instantiate() as RigidBody3D
	# Short range: a miss must not fly on into the other tests.
	p.set("lifetime", 0.35)
	get_tree().current_scene.add_child(p)
	p.add_collision_exception_with(self)
	p.global_position = muzzle
	p.linear_velocity = (target - muzzle).normalized() * projectile_speed


func _blocker_ok() -> bool:
	if _blocker == null or not is_instance_valid(_blocker) or not _blocker.is_inside_tree():
		return false
	return not (_blocker is GAMSShatterableMesh3D and (_blocker as GAMSShatterableMesh3D).is_shattered())


## Stuck although the navmesh shows a way: shoot what it keeps bumping into,
## if that can break or be knocked away.
func _check_bump() -> void:
	for i in get_slide_collision_count():
		var hit := get_slide_collision(i)
		if hit.get_normal().y > 0.7:
			continue # the floor
		var col := hit.get_collider()
		var sm := GAMSShatterableMesh3D.find_from_collider(col)
		var target: Node3D = null
		if sm != null and sm.shatterable and not sm.is_shattered():
			target = sm
		elif col is RigidBody3D and (col as Node).has_meta(&"ms_fragment"):
			target = col
		if target == null:
			continue
		_blocker = target
		_aim_normal = Vector3(hit.get_normal().x, 0.0, hit.get_normal().z).normalized()
		_aim_at = hit.get_position()
		_bump_point = hit.get_position()
		_aim_at.y = global_position.y
		_shot_index = 0
		_clear_time = 1.5
		_stuck_time = 0.0
		return

