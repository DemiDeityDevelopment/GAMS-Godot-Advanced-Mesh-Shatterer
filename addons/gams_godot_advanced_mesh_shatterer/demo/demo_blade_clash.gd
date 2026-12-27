extends Node3D
## Demo: blade against blade. Three pairs of blades slide into each other,
## over and over: in the front pair both are equally sharp and edge meets
## edge (they clash and both go back); in the middle pair the left one is
## sharper and cuts the other blade apart; in the back pair both are equally
## sharp, but the right blade comes back first: the left edge hits its back
## and cuts it (a blade's back is only as hard as its material). Cut blades
## repair themselves, then the next stroke comes.
## Each blade is a [GAMSShatterableMesh3D] (a rigid body moved by this script)
## with a [GAMSShatterBlade] on its front edge.

@export var stroke_time := 0.8
@export var hold_time := 0.3
@export var pause_time := 1.2

const START := 1.5 # how far out each blade starts (centre, along local X)
const END := 0.15 # how far in it goes when nothing stops it
# Sharpness [left, right] per lane, and whether the right blade shows its back.
const LANES := [[5.0, 5.0, false], [8.0, 3.0, false], [5.0, 5.0, true]]

var _lanes: Array = [] # {left, right, t, back_from, pos, cuts, clashes}


## Counts per lane (for tests): [{cuts, clashes}].
func get_stats() -> Array:
	var out := []
	for l: Dictionary in _lanes:
		out.append({"cuts": l["cuts"], "clashes": l["clashes"]})
	return out


func _ready() -> void:
	for k in LANES.size():
		var z := k * 2.0
		var sharp: Array = LANES[k]
		var left := _make_blade(true, float(sharp[0]), z, Color(0.8, 0.82, 0.86))
		var back: bool = sharp[2]
		var right := _make_blade(false, float(sharp[1]), z, Color(0.72, 0.6, 0.35) if sharp[1] < sharp[0] or back else Color(0.8, 0.82, 0.86), back)
		var title := "equally sharp, edge on edge"
		if back:
			title = "equally sharp, edge on its back"
		elif sharp[1] < sharp[0]:
			title = "the sharper one cuts"
		right.set_meta(&"demo_title", "Blade vs blade: %s" % title)
		right.set_meta(&"demo_hint", "sharpness %.0f against %.0f" % [sharp[0], sharp[1]])
		var lane := {"left": left, "right": right, "t": -k * 0.4, "back_from": -1.0, "pos": 0.0, "cuts": 0, "clashes": 0}
		_lanes.append(lane)
		for m in [left, right]:
			var edge := m.get_node("Edge") as GAMSShatterBlade
			# Equally sharp: both stop and go back from where they met.
			edge.clashed.connect(func(_t: GAMSShatterableMesh3D, other: GAMSShatterBlade) -> void:
				if other.sharpness == edge.sharpness:
					lane["clashes"] = int(lane["clashes"]) + 1
					if lane["back_from"] < 0.0:
						lane["back_from"] = float(lane["pos"]))
			edge.cut.connect(func(_t: GAMSShatterableMesh3D, _p: Array[RigidBody3D], was_cut: bool) -> void:
				if was_cut:
					lane["cuts"] = int(lane["cuts"]) + 1)
		# Frame: a rail under each pair.
		var rail := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(START * 2.0 + 1.2, 0.05, 0.12)
		rail.mesh = bm
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.25, 0.27, 0.3)
		bm.material = mat
		rail.position = Vector3(0, 0.35, z)
		add_child(rail)


## A thin plate with its edge in front: the left one stands upright (cut plane
## across the rail), the right one lies flat (its edge meets the other's).
func _make_blade(left: bool, sharpness: float, z: float, color: Color, edge_behind := false) -> GAMSShatterableMesh3D:
	var m := GAMSShatterableMesh3D.new()
	m.name = "BladeL" if left else "BladeR"
	var box := BoxMesh.new()
	box.size = Vector3(0.8, 0.4, 0.05) if left else Vector3(0.8, 0.05, 0.4)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.metallic = 0.8
	mat.roughness = 0.3
	box.material = mat
	m.mesh = box
	m.body_mode = GAMSShatterableMesh3D.BodyMode.BODY_RIGID
	m.restorable = true
	m.auto_restore_delay = 1.2
	m.fragment_count = 6
	m.cut_resistance = sharpness
	m.position = Vector3(-START if left else START, 1.0, z)
	var edge := GAMSShatterBlade.new()
	edge.name = "Edge"
	edge.sharpness = sharpness
	edge.edge_length = 0.4
	edge.min_speed = 0.5
	edge.push = 0.0
	edge.push_when_blunt = false
	edge.hold_target = false
	if left:
		# Edge upright at the front (+X), cut plane across (normal Z).
		edge.basis = Basis(Vector3.UP, Vector3.FORWARD, Vector3.LEFT)
		edge.position = Vector3(0.4, 0, 0)
	elif edge_behind:
		# Edge at the far end (+X), cutting away from the other blade.
		edge.basis = Basis(Vector3.BACK, Vector3.UP, Vector3.LEFT)
		edge.position = Vector3(0.4, 0, 0)
	else:
		# Edge across the rail at the front (-X), the plate's plane (normal Y).
		edge.basis = Basis(Vector3.FORWARD, Vector3.UP, Vector3.RIGHT)
		edge.position = Vector3(-0.4, 0, 0)
	m.add_child(edge)
	add_child(m)
	edge.ignore = [m]
	return m


func _physics_process(delta: float) -> void:
	var cycle := stroke_time * 2.0 + hold_time + pause_time
	for lane: Dictionary in _lanes:
		lane["t"] = float(lane["t"]) + delta
		var t := fposmod(float(lane["t"]), cycle)
		var u := 0.0 # 0 = out, 1 = in
		if t < stroke_time:
			u = t / stroke_time
		elif t < stroke_time + hold_time:
			u = 1.0
		elif t < stroke_time * 2.0 + hold_time:
			u = 1.0 - (t - stroke_time - hold_time) / stroke_time
		if float(lane["back_from"]) >= 0.0:
			# Blocked: back out from where they met.
			u = minf(u, float(lane["back_from"]))
			if t >= stroke_time * 2.0 + hold_time:
				lane["back_from"] = -1.0
		lane["pos"] = u
		var x := lerpf(START, END, u)
		for side in [["left", -1.0], ["right", 1.0]]:
			var m := lane[side[0]] as GAMSShatterableMesh3D
			var rb := m.get_rigid_body()
			if rb == null or not is_instance_valid(rb):
				continue
			if not rb.freeze:
				rb.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
				rb.freeze = true
			var p := rb.position
			p.x = float(side[1]) * x
			rb.position = p
