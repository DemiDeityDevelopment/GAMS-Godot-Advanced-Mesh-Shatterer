extends CharacterBody3D
## Walks back and forth between two markers using the navigation mesh. It
## starts locked inside a yard behind the grey wall: shoot a hole into the
## wall (down to the floor) and the rebaked navmesh lets it out.

@export var speed := 2.5
## Highest ledge (rubble) it steps onto.
@export var step_height := 0.32
@export var home: Marker3D
@export var goal: Marker3D

@onready var _agent: NavigationAgent3D = $NavigationAgent3D

var _to_goal := true
var _idle := 0.0
var _stuck_time := 0.0
var _corner := 0
var _wall_normal := Vector3.ZERO
var _last_pos := Vector3.INF


func _ready() -> void:
	_agent.path_changed.connect(func() -> void: _corner = 0)
	_agent.target_position = goal.global_position
	NavigationServer3D.map_changed.connect(func(_m: RID) -> void: _retarget())


func _retarget() -> void:
	# A tiny jitter forces a new path even if the target point didn't change.
	var jitter := Vector3(randf_range(-0.01, 0.01), 0.0, randf_range(-0.01, 0.01))
	_agent.target_position = (goal if _to_goal else home).global_position + jitter


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity += get_gravity() * delta
	if _agent.is_navigation_finished():
		if global_position.distance_to(_agent.target_position) < 1.0:
			_to_goal = not _to_goal
			_retarget()
		else:
			# Finished without arriving (fell off a broken bridge, or the
			# target was out of reach): ask again now and then.
			_idle += delta
			if _idle > 0.5:
				_idle = 0.0
				_retarget()
		velocity.x = 0.0
		velocity.z = 0.0
	else:
		_agent.get_next_path_position() # (keeps the agent's path up to date)
		var next := _next_corner()
		var dir := next - global_position
		dir.y = 0.0
		if dir.length() > 0.05:
			dir = dir.normalized()
			# Pressed against a wall corner (the coarse navmesh cuts corners
			# a little): step along the wall to get round it.
			if _stuck_time > 0.5 and _wall_normal != Vector3.ZERO and dir.dot(_wall_normal) < -0.3:
				var along := _wall_normal.cross(Vector3.UP).normalized()
				dir = along if along.dot(dir) >= 0.0 else -along
			velocity.x = dir.x * speed
			velocity.z = dir.z * speed
			look_at(global_position + dir, Vector3.UP)
	var wanted := Vector3(velocity.x, 0.0, velocity.z)
	move_and_slide()
	_step_up(wanted, delta)
	_wall_normal = Vector3.ZERO
	for i in get_slide_collision_count():
		var n := get_slide_collision(i).get_normal()
		if absf(n.y) < 0.5:
			_wall_normal = Vector3(n.x, 0.0, n.z).normalized()
	# No headway for 3 s (rubble lies on the target, or it blocks the way and
	# can't be shoved): give up and head for the other marker.
	_stuck_time = _stuck_time + delta if global_position.distance_to(_last_pos) < 0.3 else 0.0
	if _stuck_time == 0.0:
		_last_pos = global_position
	elif _stuck_time > 3.0:
		_stuck_time = 0.0
		_to_goal = not _to_goal
		_retarget()
	# Shove loose debris aside instead of getting stuck on it.
	for i in get_slide_collision_count():
		var hit := get_slide_collision(i)
		var rb := hit.get_collider() as RigidBody3D
		if rb != null and rb.freeze and rb.freeze_mode == RigidBody3D.FREEZE_MODE_STATIC and rb.has_meta(&"ms_fragment") and rb.collision_layer != 0:
			# Rubble that has settled is frozen: kick it loose again (it
			# freezes again once it rests), so a walker hemmed in by rubble
			# can still shove its way out.
			rb.freeze = false
		if rb != null and not rb.freeze:
			var push := -hit.get_normal()
			push.y = 0.0
			rb.apply_central_impulse(push * minf(rb.mass, 20.0) * 0.08)


## The navmesh lets agents walk over low rubble (see the mesh's Navigation
## Debris Min Height), but a CharacterBody3D can't climb even a small ledge on
## its own: blocked by something low, it steps up onto it.
func _step_up(wanted: Vector3, delta: float) -> void:
	if wanted.length() < 0.1 or not is_on_wall():
		return
	var ahead := wanted.normalized() * maxf(wanted.length() * delta, 0.08)
	var start := global_transform
	if not test_move(start, ahead):
		return # (not blocked straight ahead)
	var up := Vector3(0, step_height, 0)
	if test_move(start, up):
		return
	var raised := start.translated(up)
	if test_move(raised, ahead):
		return # too high to step onto
	global_position = raised.origin + ahead
	# Back down onto the step.
	var down := KinematicCollision3D.new()
	if test_move(global_transform, -up, down):
		global_position += down.get_travel()


## The next corner of the path not reached yet. Walks right up to each corner
## (measured flat: the navmesh floats a bit above the floor) before turning;
## the agent's own next point turns early and cuts corners, running into
## the end of a wall there (the ramp side walls of the bridge test).
func _next_corner() -> Vector3:
	var path := _agent.get_current_navigation_path()
	if path.is_empty():
		return global_position
	while _corner < path.size() - 1:
		var d := path[_corner] - global_position
		d.y = 0.0
		if d.length() > 0.2:
			break
		_corner += 1
	return path[mini(_corner, path.size() - 1)]

