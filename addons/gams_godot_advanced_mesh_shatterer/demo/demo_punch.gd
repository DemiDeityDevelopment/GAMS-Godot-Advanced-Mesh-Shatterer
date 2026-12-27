extends Node3D
## Demo: sharp faces. A cube and a cylinder, each with a [GAMSShatterPunch]
## on its front face, are pushed through a wall, over and over: each leaves a
## hole in its own shape and pushes the plug out. They go back, the wall
## repairs itself, the next push comes.

@export var push_time := 1.6
@export var hold_time := 0.4
@export var pause_time := 3.5

const START := -2.2 # x where the pushers wait (the wall is at x = 0)
const END := 1.0 # x where they stop, through the wall

var _pushers: Array = [] # {body, t}
var _wall: GAMSShatterableMesh3D
var holes := 0


func _ready() -> void:
	_wall = GAMSShatterableMesh3D.new()
	_wall.name = "PunchWall"
	var wm := BoxMesh.new()
	wm.size = Vector3(0.3, 1.6, 2.8)
	var wmat := StandardMaterial3D.new()
	wmat.albedo_color = Color(0.68, 0.66, 0.62)
	wm.material = wmat
	_wall.mesh = wm
	_wall.cut_resistance = 3.0
	_wall.restorable = true
	_wall.auto_restore_delay = 3.5
	_wall.position = Vector3(0, 0.8, 0)
	_wall.set_meta(&"demo_title", "Sharp faces: punch a hole in their shape")
	_wall.set_meta(&"demo_hint", "GAMSShatterPunch on the front face of a cube and a cylinder")
	add_child(_wall)
	_pushers.append(_make_pusher(false, -0.7, 0.0))
	_pushers.append(_make_pusher(true, 0.7, -1.2))


func _make_pusher(round: bool, z: float, t0: float) -> Dictionary:
	var body := RigidBody3D.new()
	body.name = "Cylinder" if round else "Cube"
	body.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	body.freeze = true
	body.position = Vector3(START, 0.8, z)
	var mi := MeshInstance3D.new()
	var col := CollisionShape3D.new()
	var mat := StandardMaterial3D.new()
	mat.metallic = 0.7
	mat.roughness = 0.35
	if round:
		var cm := CylinderMesh.new()
		cm.top_radius = 0.2
		cm.bottom_radius = 0.2
		cm.height = 0.5
		cm.material = mat
		mat.albedo_color = Color(0.3, 0.55, 0.85)
		mi.mesh = cm
		var cs := CylinderShape3D.new()
		cs.radius = 0.2
		cs.height = 0.5
		col.shape = cs
		# The cylinder's axis along X.
		mi.rotation_degrees = Vector3(0, 0, 90)
		col.rotation_degrees = Vector3(0, 0, 90)
	else:
		var bm := BoxMesh.new()
		bm.size = Vector3(0.5, 0.4, 0.4)
		bm.material = mat
		mat.albedo_color = Color(0.85, 0.45, 0.2)
		mi.mesh = bm
		var bs := BoxShape3D.new()
		bs.size = bm.size
		col.shape = bs
	body.add_child(mi)
	body.add_child(col)
	var punch := GAMSShatterPunch.new()
	punch.name = "SharpFace"
	punch.shape = GAMSShatterPunch.FaceShape.FACE_CIRCLE if round else GAMSShatterPunch.FaceShape.FACE_RECTANGLE
	punch.face_size = Vector2(0.4, 0.4)
	punch.sides = 20
	punch.clearance = 0.02
	punch.push = 1.5
	# The face at the front (+X), cutting towards +X.
	punch.basis = Basis(Vector3.BACK, Vector3.UP, Vector3.LEFT)
	punch.position = Vector3(0.25, 0, 0)
	punch.show_face = true
	body.add_child(punch)
	add_child(body)
	punch.punched.connect(func(_t: GAMSShatterableMesh3D, _p: Array[RigidBody3D]) -> void:
		holes += 1)
	return {"body": body, "t": t0}


func _physics_process(delta: float) -> void:
	var cycle := push_time * 2.0 + hold_time + pause_time
	for p: Dictionary in _pushers:
		p["t"] = float(p["t"]) + delta
		var t := fposmod(float(p["t"]), cycle)
		var u := 0.0
		if t < push_time:
			u = t / push_time
		elif t < push_time + hold_time:
			u = 1.0
		elif t < push_time * 2.0 + hold_time:
			u = 1.0 - (t - push_time - hold_time) / push_time
		var body := p["body"] as RigidBody3D
		var pos := body.position
		pos.x = lerpf(START, END, smoothstep(0.0, 1.0, u) * 0.5 + u * 0.5)
		body.position = pos
