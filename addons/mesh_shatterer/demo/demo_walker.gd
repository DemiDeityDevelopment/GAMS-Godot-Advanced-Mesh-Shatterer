extends CharacterBody3D
## Walks back and forth between two markers using the navigation mesh. It
## starts locked inside a yard behind the grey wall: shoot a hole into the
## wall (down to the floor) and the rebaked navmesh lets it out.

@export var speed := 2.5
@export var home: Marker3D
@export var goal: Marker3D

@onready var _agent: NavigationAgent3D = $NavigationAgent3D

var _to_goal := true


func _ready() -> void:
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
		velocity.x = 0.0
		velocity.z = 0.0
	else:
		var next := _agent.get_next_path_position()
		var dir := next - global_position
		dir.y = 0.0
		if dir.length() > 0.05:
			dir = dir.normalized()
			velocity.x = dir.x * speed
			velocity.z = dir.z * speed
			look_at(global_position + dir, Vector3.UP)
	move_and_slide()
