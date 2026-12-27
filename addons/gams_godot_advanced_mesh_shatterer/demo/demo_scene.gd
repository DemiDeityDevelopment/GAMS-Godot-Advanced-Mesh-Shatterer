@tool
extends Node3D
## Demo level helper: builds the procedural test meshes (door frame, rock,
## two-material box), writes a label with the settings above every test body
## (in the editor too) and bakes the navigation mesh when the game starts.

const LABEL_HEIGHT := 0.45

var _labels := {}


func _enter_tree() -> void:
	# Before the children's _ready(), so they start with their mesh.
	_build_procedural_meshes()
	if not Engine.is_editor_hint():
		_build_blast_tests()
		_build_bridge_test()
		_build_breach_test()
		_open_yard_b()


## Yard B (behind grey wall B) gets a narrow back exit: the long way round.
## While rubble blocks the hole in the wall, walker B takes it; once there is
## a way through the hole (low rubble is stepped over), it takes the short one.
## Done here so the scene file stays as it is; only in the game.
func _open_yard_b() -> void:
	var yard := get_node_or_null("Targets/Yard2") as StaticBody3D
	if yard == null or yard.has_meta(&"demo_opened"):
		return
	yard.set_meta(&"demo_opened", true)
	var back := yard.get_node_or_null("Back") as CollisionShape3D
	var back_mesh := yard.get_node_or_null("BackMesh") as MeshInstance3D
	if back == null or back_mesh == null or not (back.shape is BoxShape3D):
		return
	const GAP := 1.3
	var size := (back.shape as BoxShape3D).size
	var shape := BoxShape3D.new() # (own copies: yard A shares the old ones)
	shape.size = Vector3(size.x - GAP, size.y, size.z)
	back.shape = shape
	back.position.x += GAP * 0.5
	var box := (back_mesh.mesh as BoxMesh).duplicate() as BoxMesh
	box.size = shape.size
	back_mesh.mesh = box
	back_mesh.position.x += GAP * 0.5
	var wall := get_node_or_null("Targets/DebrisWall")
	if wall != null:
		wall.set_meta(&"demo_hint", "walker B uses the back exit; through the hole only past tall rubble (low rubble is stepped over)")


## A row of boxes that differ only in their own burst (Explosion Speed: minus
## = implosion, plus = explosion). An outside explosion (explosive ammo,
## grenade) is weighed against it piece by piece: where the blast (weaker
## further out) is stronger, the piece flies off; elsewhere it implodes.
## Built here (not in the scene file) and only in the game.
func _build_blast_tests() -> void:
	var targets := get_node_or_null("Targets")
	if targets == null or targets.has_node("BlastTests"):
		return
	var row := Node3D.new()
	row.name = "BlastTests"
	targets.add_child(row)
	row.position = Vector3(6, 0, 27.5)
	var kinds := [
		[-8.0, "Blast vs strong implosion (-8)", "F: explosive ammo, E: grenade; it still implodes", Color(0.35, 0.45, 0.9)],
		[-3.0, "Blast vs weak implosion (-3)", "near the blast pieces fly off, the rest implodes", Color(0.45, 0.7, 0.95)],
		[0.0, "Blast vs no own burst (0)", "pieces move only as the blast pushes them", Color(0.75, 0.75, 0.72)],
		[4.0, "Blast vs own explosion (+4)", "blast and own burst add up", Color(0.95, 0.55, 0.3)],
	]
	for k in kinds.size():
		var kind: Array = kinds[k]
		var m := GAMSShatterableMesh3D.new()
		m.name = "BlastBox%d" % k
		var box := BoxMesh.new()
		box.size = Vector3(1.2, 1.2, 1.2)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = kind[3]
		box.material = mat
		m.mesh = box
		m.fragment_count = 18
		m.explosion_speed = kind[0]
		m.implosion_time = 0.45
		m.restorable = true
		m.auto_restore_delay = 4.0
		m.set_meta(&"demo_title", kind[1])
		m.set_meta(&"demo_hint", kind[2])
		row.add_child(m)
		m.position = Vector3(-k * 4.0, 0.6, 0) # left to right as seen from the start


## A walker that has to cross a breakable bridge between two raised
## platforms. Break the bridge and the rebaked navmesh sends it the long way
## round (down a ramp, across the floor, up the other ramp); once the bridge
## is repaired it takes the bridge again. Built here and only in the game.
func _build_bridge_test() -> void:
	var targets := get_node_or_null("Targets")
	if targets == null or targets.has_node("BridgeTest"):
		return
	var root := Node3D.new()
	root.name = "BridgeTest"
	targets.add_child(root)
	root.position = Vector3(-26, 0, -18)
	const H := 1.2 # platform height
	var stone := StandardMaterial3D.new()
	stone.albedo_color = Color(0.5, 0.47, 0.42)
	# Platforms (4 x 4 m) on both sides of a 4 m gap.
	for side in [-1, 1]:
		var plat := StaticBody3D.new()
		plat.name = "Platform%s" % ("A" if side < 0 else "B")
		root.add_child(plat)
		plat.position = Vector3(0, H * 0.5, side * 4.0)
		var shape := BoxShape3D.new()
		shape.size = Vector3(4, H, 4)
		var col := CollisionShape3D.new()
		col.shape = shape
		plat.add_child(col)
		var box := BoxMesh.new()
		box.size = shape.size
		box.material = stone
		var mi := MeshInstance3D.new()
		mi.mesh = box
		plat.add_child(mi)
		# Ramp down from the outer edge (the long way round).
		var z0: float = side * 6.0
		var z1: float = side * 10.0
		var pts := PackedVector3Array([
			Vector3(-1, 0, z1), Vector3(1, 0, z1), Vector3(-1, 0, z0), Vector3(1, 0, z0),
			Vector3(-1, H, z0), Vector3(1, H, z0)])
		var ramp := StaticBody3D.new()
		ramp.name = "Ramp%s" % ("A" if side < 0 else "B")
		root.add_child(ramp)
		var hull := ConvexPolygonShape3D.new()
		hull.points = pts
		var rcol := CollisionShape3D.new()
		rcol.shape = hull
		ramp.add_child(rcol)
		var rmi := MeshInstance3D.new()
		rmi.mesh = _wedge_mesh(pts, stone)
		ramp.add_child(rmi)
		# Side walls: the ramp can only be entered from its low end (a walker
		# can't step onto its side).
		for wx in [-1.1, 1.1]:
			var wall_shape := BoxShape3D.new()
			wall_shape.size = Vector3(0.2, H + 0.4, 4.0)
			var wcol := CollisionShape3D.new()
			wcol.shape = wall_shape
			wcol.position = Vector3(wx, (H + 0.4) * 0.5, (z0 + z1) * 0.5)
			ramp.add_child(wcol)
			var wbox := BoxMesh.new()
			wbox.size = wall_shape.size
			wbox.material = stone
			var wmi := MeshInstance3D.new()
			wmi.mesh = wbox
			wmi.position = wcol.position
			ramp.add_child(wmi)
	# The bridge: breaks as a whole and repairs itself after a while.
	var bridge := GAMSShatterableMesh3D.new()
	bridge.name = "NavBridge"
	var plank := BoxMesh.new()
	plank.size = Vector3(1.6, 0.2, 4.0)
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.55, 0.38, 0.22)
	plank.material = wood
	bridge.mesh = plank
	bridge.fragment_count = 8
	bridge.restorable = true
	bridge.auto_restore_delay = 8.0
	bridge.navigation_rebake_delay = 0.1
	bridge.set_meta(&"demo_title", "Bridge on the navmesh")
	bridge.set_meta(&"demo_hint", "break it: the walker takes the long way round; it comes back after 8 s")
	root.add_child(bridge)
	bridge.position = Vector3(0, H - 0.1, 0)
	# Walker C goes from platform A to platform B and back.
	var home := Marker3D.new()
	home.name = "BridgeWalkerHome"
	root.add_child(home)
	home.position = Vector3(0, H, -4.5)
	var goal := Marker3D.new()
	goal.name = "BridgeWalkerGoal"
	root.add_child(goal)
	goal.position = Vector3(0, H, 4.5)
	_make_walker("BridgeWalker", "demo_walker.gd", Color(0.3, 0.85, 0.4), home, goal, root.position)


## A capsule walker (CharacterBody3D + NavigationAgent3D) going back and forth
## between [param home] and [param goal]. Not under the navigation region: it
## must not be baked into the navmesh.
func _make_walker(walker_name: String, script_file: String, color: Color, home: Marker3D, goal: Marker3D, origin: Vector3) -> CharacterBody3D:
	var walker := CharacterBody3D.new()
	walker.name = walker_name
	walker.set_script(load("res://addons/gams_godot_advanced_mesh_shatterer/demo/" + script_file))
	walker.set("home", home)
	walker.set("goal", goal)
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.2
	capsule.height = 0.9
	var ccol := CollisionShape3D.new()
	ccol.shape = capsule
	ccol.position.y = 0.45
	walker.add_child(ccol)
	var body := CapsuleMesh.new()
	body.radius = 0.2
	body.height = 0.9
	var wmat := StandardMaterial3D.new()
	wmat.albedo_color = color
	body.material = wmat
	var wmi := MeshInstance3D.new()
	wmi.name = "Mesh"
	wmi.mesh = body
	wmi.position.y = 0.45
	walker.add_child(wmi)
	var agent := NavigationAgent3D.new()
	agent.name = "NavigationAgent3D"
	agent.path_desired_distance = 0.5
	agent.target_desired_distance = 0.6
	agent.height = 0.9
	agent.radius = 0.22
	walker.add_child(agent)
	add_child(walker)
	walker.position = origin + home.position + Vector3(0, 0.1, 0) # (the demo scene sits at the origin)
	return walker


## A walker locked in a room whose one way out is a breakable wall. It notices
## that its target can't be reached, walks up to the wall and shoots a hole
## into it until the rebaked navmesh lets it through. The wall repairs itself
## after a while, so it has to shoot its way back in, too.
func _build_breach_test() -> void:
	var targets := get_node_or_null("Targets")
	if targets == null or targets.has_node("BreachTest"):
		return
	var root := Node3D.new()
	root.name = "BreachTest"
	targets.add_child(root)
	root.position = Vector3(-26.5, 0, 4.5)
	var grey := StandardMaterial3D.new()
	grey.albedo_color = Color(0.42, 0.44, 0.48)
	var room := StaticBody3D.new()
	room.name = "Room"
	root.add_child(room)
	# Back and side walls (the front, toward +x, is the breakable one).
	for w in [[Vector3(-3.1, 1.1, 0), Vector3(0.2, 2.2, 4.0)], [Vector3(-0.5, 1.1, -2.0), Vector3(5.4, 2.2, 0.2)],
			[Vector3(-0.5, 1.1, 2.0), Vector3(5.4, 2.2, 0.2)]]:
		var shape := BoxShape3D.new()
		shape.size = w[1]
		var col := CollisionShape3D.new()
		col.shape = shape
		col.position = w[0]
		room.add_child(col)
		var box := BoxMesh.new()
		box.size = w[1]
		box.material = grey
		var mi := MeshInstance3D.new()
		mi.mesh = box
		mi.position = w[0]
		room.add_child(mi)
	var wall := GAMSShatterableMesh3D.new()
	wall.name = "BreachWall"
	var plate := BoxMesh.new()
	plate.size = Vector3(0.25, 2.2, 3.8)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.72, 0.66, 0.55)
	plate.material = mat
	wall.mesh = plate
	wall.fragment_count = 8
	wall.break_radius = 0.45
	wall.partial_mode = GAMSShatterableMesh3D.PartialMode.PARTIAL_PRECISE
	wall.restorable = true
	wall.auto_restore_delay = 10.0
	wall.navigation_rebake_delay = 0.1
	# Rubble taller than a step blocks the navmesh, and it can be shot to
	# bits too (the walker clears the hole); splinters vanish after a while.
	wall.debris_blocks_navigation = true
	wall.fragment_shatter_depth = 1
	wall.refracture_count = 3
	wall.small_fragment_volume = 0.004
	wall.small_fragment_lifetime = 3.0
	wall.fragment_lifetime = 15.0 # (rubble does not pile up in the room)
	wall.set_meta(&"demo_title", "Walker shoots its way out")
	wall.set_meta(&"demo_hint", "its goal is behind this wall: it walks up and shoots until the navmesh has a way through")
	root.add_child(wall)
	wall.position = Vector3(2.2, 1.1, 0)
	var home := Marker3D.new()
	home.name = "BreachHome"
	root.add_child(home)
	home.position = Vector3(-1.0, 0, 0)
	var goal := Marker3D.new()
	goal.name = "BreachGoal"
	root.add_child(goal)
	goal.position = Vector3(7.0, 0, 0)
	_make_walker("BreachWalker", "demo_breacher.gd", Color(0.9, 0.3, 0.3), home, goal, root.position)


static func _wedge_mesh(pts: PackedVector3Array, mat: Material) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_material(mat)
	# 0,1 bottom far; 2,3 bottom near; 4,5 top near. Faces wound outward.
	var faces := [[0, 2, 4], [1, 5, 3], [0, 4, 5], [0, 5, 1], [0, 1, 3], [0, 3, 2], [2, 3, 5], [2, 5, 4]]
	for f in faces:
		for i in f:
			st.add_vertex(pts[i])
	st.generate_normals()
	return st.commit()


func _ready() -> void:
	_make_labels.call_deferred()
	if Engine.is_editor_hint():
		return
	var region := get_node_or_null("Targets") as NavigationRegion3D
	if region != null:
		GAMSShatterableMesh3D.rebake_navigation(region, 0.0)
	_build_help()
	# The HUD only shows things: it must never take the mouse (with the mouse
	# captured, the cursor sits in the screen centre, and a panel that grew
	# there would swallow looking and the sword).
	var hud := get_node_or_null("HUD")
	if hud != null:
		for c in hud.find_children("*", "Control", true, false):
			(c as Control).mouse_filter = Control.MOUSE_FILTER_IGNORE
	var timer := Timer.new()
	timer.wait_time = 0.25
	timer.autostart = true
	timer.timeout.connect(_refresh_labels)
	add_child(timer)


## Every test in the demo has a fixed number (shown as "T12" on its label), so
## it can be named in a bug report. Keep the numbers: a new test gets the next
## free one at the end (tests not in this list are numbered after it).
const TEST_NUMBERS := {
	&"Stairs": 1,
	&"Bridge2Plank1": 2,
	&"MortarWall": 3,
	&"Pipe": 4,
	&"Bowl": 5,
	&"Arch": 6,
	&"Gear": 7,
	&"TableTop": 8,
	&"HollowBox": 9,
	&"BridgePlank1": 10,
	&"GAMSShatterable": 11,
	&"PatternBricks": 12,
	&"InverseWindow": 13,
	&"SpiderWindow": 14,
	&"StoneSlab": 15,
	&"WoodBoard": 16,
	&"MetalSign": 17,
	&"HingedDoor": 18,
	&"ShockLabel": 19,
	&"CarveBlock": 20,
	&"BladeClash": 21,
	&"ConveyorKnives": 22,
	&"PatternSphere": 23,
	&"GlassPane": 24,
	&"WoodPost": 25,
	&"DoorFrame": 26,
	&"TwoMaterialBox": 27,
	&"SkewedBox": 28,
	&"MorphCube": 29,
	&"PatternLayers": 30,
	&"SharpFaces": 31,
	&"DebrisWall": 32,
	&"ImpactWall": 33,
	&"ChunkWall": 34,
	&"Block0": 35,
	&"Block1": 36,
	&"Block2": 37,
	&"Block3": 38,
	&"Block4": 39,
	&"DemolitionTower": 40,
	&"RestoreStatue": 41,
	&"Pillar": 42,
	&"Sphere": 43,
	&"Cylinder": 44,
	&"Torus": 45,
	&"Crate": 46,
	&"Rock": 47,
	&"AnchorShelf": 48,
	&"AnchorBar": 49,
	&"ImplosionOrb": 50,
	&"DropBall": 51,
	&"CrateA": 52,
	&"CrateB": 53,
	&"CrateC": 54,
	&"StyledBlock": 55,
	&"ConveyorGang": 56,
	&"MobiusThin": 57,
	&"MobiusThick": 58,
	&"StyledWall": 59,
	&"SteelPlate": 60,
	&"IceBlock": 61,
	&"ArmoredGlass": 62,
	&"CutBeam": 63,
	&"LaserBar": 64,
	&"LodTower": 65,
	&"MetalDoor": 66,
	&"RubberBlock": 67,
	&"ConveyorBlade": 68,
	&"WeightsLabel": 69,
	&"LightCrate": 70,
	&"HeavyCrate": 71,
	&"SteelBlock": 72,
	&"ConveyorFactory": 73,
	&"RebarWall": 74,
	&"WeakWall": 75,
	&"Plank": 76,
	&"ConveyorHammer": 77,
	&"BlastBox3": 78,
	&"BlastBox2": 79,
	&"BlastBox1": 80,
	&"BlastBox0": 81,
	&"ConveyorNotch": 82,
	&"NavBridge": 83,
	&"BreachWall": 84,
}

## Tests without a shatterable of their own get a numbered sign of their own.
const SIGNS := {
	&"ConveyorBlade": "Conveyor: swinging blade",
	&"ConveyorHammer": "Conveyor: sledgehammer",
	&"ConveyorNotch": "Conveyor: notch chopper",
	&"ConveyorGang": "Conveyor: three-blade chopper",
	&"ConveyorFactory": "Conveyor: factory stations",
	&"ConveyorKnives": "Conveyor: knives into a beam",
	&"BladeClash": "Blade against blade",
	&"SharpFaces": "Sharp faces (punch through a wall)",
}

var _next_number := 0


## The test number of [param n] ("T12"), from [constant TEST_NUMBERS].
func test_number(n: Node) -> String:
	if not TEST_NUMBERS.has(n.name):
		if not n.has_meta(&"demo_number"):
			if _next_number == 0:
				_next_number = TEST_NUMBERS.values().max() + 1
			n.set_meta(&"demo_number", _next_number)
			_next_number += 1
		return "T%d" % int(n.get_meta(&"demo_number"))
	return "T%d" % int(TEST_NUMBERS[n.name])


const CONTROLS := [
	["WASD / Space", "move / jump"],
	["Mouse", "look"],
	["Left click", "shoot (throws a carried body)"],
	["F", "normal / heavy / explosive ammo"],
	["B", "ammo break style (meshes with styles)"],
	["Right click", "sword, wheel tilts the cut"],
	["Q / R", "sword sharpness down / up"],
	["C", "sword: cut through / carve notches"],
	["Z / X", "carve depth down / up"],
	["E", "grenade"],
	["T", "pick up / drop any loose body"],
	["G", "restore everything"],
	["V", "show / hide weak points"],
	["H", "support graph of walls"],
	["N", "navigation mesh + where the walkers are heading"],
	["K / L", "save / load destruction"],
	["P", "stress test: wall of 200 pieces + timings"],
	["F1", "hide / show this help"],
	["Esc", "release the mouse"],
]


## Fills the help panel: one row per key, so it fits small windows too.
func _build_help() -> void:
	var box := get_node_or_null("HUD/HelpPanel/Help") as VBoxContainer
	if box == null:
		return
	var title := Label.new()
	title.text = "Controls"
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", Color(1, 0.85, 0.4))
	box.add_child(title)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 0)
	box.add_child(grid)
	for row: Array in CONTROLS:
		var key := Label.new()
		key.text = row[0]
		key.add_theme_font_size_override("font_size", 13)
		key.add_theme_color_override("font_color", Color(0.6, 0.85, 1))
		grid.add_child(key)
		var action := Label.new()
		action.text = row[1]
		action.add_theme_font_size_override("font_size", 13)
		grid.add_child(action)
	var note := Label.new()
	note.text = "Labels above the test bodies show their settings.
More tests in the rows behind you."
	note.add_theme_font_size_override("font_size", 12)
	note.add_theme_color_override("font_color", Color(0.8, 0.8, 0.8))
	box.add_child(note)
	var panel := box.get_parent() as Control
	panel.reset_size()


func _shatterables() -> Array[GAMSShatterableMesh3D]:
	var out: Array[GAMSShatterableMesh3D] = []
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is GAMSShatterableMesh3D and not (n.get_parent() is RigidBody3D and n.get_parent().has_meta(&"ms_fragment")):
			if n.has_meta(&"demo_title"):
				out.append(n)
		for c in n.get_children():
			if not (c is RigidBody3D and c.has_meta(&"ms_fragment")):
				stack.append(c)
	return out


func _make_labels() -> void:
	for sm in _shatterables():
		var label := Label3D.new()
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		label.font_size = 36
		label.outline_size = 10
		label.pixel_size = 0.0042
		label.modulate = Color(1, 1, 1)
		label.outline_modulate = Color(0, 0, 0, 0.85)
		label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
		label.text = _describe(sm)
		add_child(label) # not owned: never saved with the scene
		_labels[sm] = label
		_place(sm, label)
	_make_signs()


## Numbers the tests that have no shatterable label: the conveyors and blade
## demos get a sign, the scene's own text labels get the number in front.
func _make_signs() -> void:
	for key: StringName in SIGNS:
		var node := find_child(String(key), true, false) as Node3D
		if node == null:
			continue
		var sign := Label3D.new()
		sign.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		sign.font_size = 48
		sign.outline_size = 12
		sign.pixel_size = 0.0042
		sign.outline_modulate = Color(0, 0, 0, 0.85)
		sign.text = "%s  [%s]" % [test_number(node), SIGNS[key]]
		add_child(sign) # not owned: never saved with the scene
		var at := node.global_position + Vector3.UP * 2.6
		if "belt_length" in node:
			at += node.global_transform.basis.x * float(node.get("belt_length")) * 0.5
		sign.global_position = at
	for key in [&"WeightsLabel", &"ShockLabel"]:
		var text_label := get_node_or_null(String(key)) as Label3D
		if text_label != null and not text_label.text.begins_with("T"):
			text_label.text = "%s  %s" % [test_number(text_label), text_label.text]


func _place(sm: GAMSShatterableMesh3D, label: Label3D) -> void:
	var m := sm.mesh if sm.mesh != null else sm._source_mesh()
	if m == null:
		return
	var box := sm.global_transform * m.get_aabb()
	label.global_position = Vector3(box.get_center().x, box.end.y + LABEL_HEIGHT, box.get_center().z)


## Stress test (key P): puts a wall of 200 pieces in front of the player and
## shows frame times with rendering (the headless tests/stress_test.gd can't
## see the rendering cost). Press again to remove the wall.
func toggle_stress_test(player: Node3D) -> void:
	if _stress_active:
		if is_instance_valid(_stress_wall):
			_stress_wall.queue_free()
		_stress_wall = null
		_stress_active = false
		return
	_stress_active = true
	var sm := MeshInstance3D.new()
	sm.set_script(load("res://addons/gams_godot_advanced_mesh_shatterer/nodes/gams_shatterable_mesh_3d.gd"))
	_stress_wall = sm as GAMSShatterableMesh3D
	_stress_wall.profile = load("res://addons/gams_godot_advanced_mesh_shatterer/demo/profiles/chunk_wall.tres")
	_stress_wall.profile_overrides = PackedStringArray(["fragment_count", "restorable"])
	_stress_wall.fragment_count = 200
	_stress_wall.restorable = false
	sm.name = "StressWall"
	var ahead := -player.global_basis.z
	ahead.y = 0.0
	ahead = ahead.normalized() if ahead.length_squared() > 0.01 else Vector3.FORWARD
	var pos := player.global_position + ahead * 4.0
	sm.transform = global_transform.affine_inverse() * Transform3D(Basis.looking_at(-ahead), Vector3(pos.x, 1.25, pos.z))
	add_child(sm)
	_frame_times.clear()


var _stress_wall: GAMSShatterableMesh3D
var _stress_active := false
var _frame_times := PackedFloat32Array()


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		return
	if _path_view != null:
		_draw_agent_paths()
	if not _stress_active:
		return
	_frame_times.append(delta * 1000.0)
	if _frame_times.size() > 120:
		_frame_times.remove_at(0)


func _stress_line() -> String:
	if not _stress_active or _frame_times.is_empty():
		return ""
	var worst := 0.0
	var sum := 0.0
	for t in _frame_times:
		worst = maxf(worst, t)
		sum += t
	var avg := sum / _frame_times.size()
	return "
Stress test: %d FPS   frame %.1f ms (worst %.1f)   physics %.1f ms   draw calls %d%s" % [
			Engine.get_frames_per_second(), avg, worst,
			Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
			("" if is_instance_valid(_stress_wall) and not _stress_wall.is_shattered() else "   (wall gone, P = new one)")
			+ "\n   pool: %d waiting, %d made, %d reused" % [GAMSShatterPool.get_stats()["free"], GAMSShatterPool.get_stats()["created"], GAMSShatterPool.get_stats()["reused"]]]


func _refresh_labels() -> void:
	var stats := get_node_or_null("HUD/StatusPanel/Lines/Stats") as Label
	if stats != null:
		var far := 0
		for b: Variant in GAMSShatterableMesh3D._active_fragments:
			if is_instance_valid(b) and (b as Node).has_meta(&"ms_far"):
				far += 1
		stats.text = "Loose pieces: %d    simplified by LOD (far away): %d" % [GAMSShatterableMesh3D.get_active_fragment_count(), far] 				+ _stress_line()
	for sm: Variant in _labels.keys():
		var label: Label3D = _labels[sm]
		if not is_instance_valid(sm):
			label.text = "(gone)"
			continue
		label.text = _describe(sm)
		if not sm.is_shattered():
			_place(sm, label)


static func _num(v: float) -> String:
	return ("%.1f" % v).trim_suffix(".0")


## A short summary of what this test body does.
func _describe(n: GAMSShatterableMesh3D) -> String:
	var lines: Array[String] = []
	lines.append("%s  [%s]" % [test_number(n), String(n.get_meta(&"demo_title", n.name))])
	var bits: Array[String] = ["%d pieces" % n.fragment_count]
	if n.shatter_material != null:
		bits.append("material " + n.shatter_material.resource_path.get_file())
	if n.preset != GAMSShatterableMesh3D.Preset.PRESET_CUSTOM:
		bits.append(String(GAMSShatterableMesh3D.Preset.keys()[n.preset]).trim_prefix("PRESET_").capitalize())
	if not n.fracture_grain.is_equal_approx(Vector3.ONE):
		bits.append("grain %s" % n.fracture_grain)
	lines.append(", ".join(bits))
	if n.link_strength > 0.0 or n.piece_hit_points > 0.0:
		lines.append("mortar %s kg per link, %s hit points per piece" % [_num(n.link_strength), _num(n.piece_hit_points)])
	if n.break_radius > 0.0:
		lines.append("breaks locally (r %.1f, %s)" % [n.break_radius,
				"chunks" if n.partial_mode == GAMSShatterableMesh3D.PartialMode.PARTIAL_CHUNKS else "precise"])
	if n.body_mode == GAMSShatterableMesh3D.BodyMode.BODY_RIGID:
		lines.append("rigid body" + (", breaks on impact > %.0f m/s" % n.break_impact_speed if n.break_impact_speed > 0.0 else ""))
	if n.hit_points > 1.0:
		lines.append("hit points %s / %s (cracks)" % [_num(n.get_remaining_hit_points()), _num(n.hit_points)])
	if n.explosion_speed < 0.0:
		lines.append("implosion" + (" + rebound" if n.implosion_rebound > 0.0 else "") +
				(" to axis" if n.explosion_origin == GAMSShatterableMesh3D.ExplosionOrigin.ORIGIN_MESH_AXIS else ""))
	elif n.explosion_origin == GAMSShatterableMesh3D.ExplosionOrigin.ORIGIN_MESH_CENTER:
		lines.append("explodes from centre (%.0f m/s)" % n.explosion_speed)
	if n.fragment_shatter_depth > 0:
		lines.append("pieces break again (%d levels)" % n.fragment_shatter_depth)
	if n.restorable:
		var r := "restore: " + ("rewind" if n.restore_style == GAMSShatterableMesh3D.RestoreStyle.RESTORE_REWIND else "fly back")
		for c in n.get_children():
			if c is GAMSShatterMorph:
				r = "restore: pieces morph into the next shape (%d shapes)" % (c as GAMSShatterMorph).shapes.size()
		if n.auto_restore_delay > 0.0:
			r += ", self-repair after %.0f s" % n.auto_restore_delay
		lines.append(r)
	if n.return_to_home:
		lines.append("G brings it back to its place")
	lines.append("cut resistance %.0f" % n.cut_resistance if n.cut_resistance > 0.0 else "any blade cuts it")
	var dmg: Array[String] = []
	for k in ["blunt", "sharp", "piercing", "explosive", "impact"]:
		var m: float = n.get(k + "_multiplier")
		var r: float = n.get(k + "_resistance")
		var txt := ""
		if m <= 0.0:
			txt = "%s immune" % k
		else:
			if not is_equal_approx(m, 1.0):
				txt = "%s x%s" % [k, _num(m)]
			if r > 0.0:
				txt = (txt if txt != "" else k) + " (needs strength %s)" % _num(r)
		if txt != "":
			dmg.append(txt)
	if not dmg.is_empty():
		lines.append("damage: " + ", ".join(dmg))
	if n.fracture_pattern >= GAMSShatterableMesh3D.FracturePattern.PATTERN_GRID:
		var kind: String = ["grid", "layers", "bricks"][n.fracture_pattern - GAMSShatterableMesh3D.FracturePattern.PATTERN_GRID]
		lines.append("pattern: " + kind + (" (cells %.2f)" % n.pattern_cell_size if n.pattern_cell_size > 0.0 else " %s" % n.pattern_cells))
	elif n.fracture_pattern != GAMSShatterableMesh3D.FracturePattern.PATTERN_RANDOM:
		lines.append(("inverse spider web" if n.fracture_pattern == GAMSShatterableMesh3D.FracturePattern.PATTERN_RADIAL_INVERSE else "spider web")
				+ " (%d rings x %d)" % [n.radial_rings, n.radial_rays]
				+ (", shards fall within %s s" % _num(n.crack_hold_time) if n.crack_hold_time > 0.0 else ""))
	if n.bullet_holes:
		lines.append("bullet holes")
	var hinges := n.get_children().filter(func(c: Node) -> bool: return c is GAMSShatterHinge)
	if not hinges.is_empty():
		lines.append("%d hinges (%d holding)" % [hinges.size(), hinges.filter(func(h: GAMSShatterHinge) -> bool: return h.is_attached()).size()])
	if n.max_load > 0.0 and n.overload_delay > 0.0:
		lines.append("creaks %s s before it gives way" % _num(n.overload_delay))
	if n.rebar:
		lines.append("rebar: %s, every %s m" % [String(GAMSShatterRebar.Pattern.keys()[n.rebar_pattern]).trim_prefix("PATTERN_").to_lower(), _num(n.rebar_spacing.x)])
	if n.max_load > 0.0:
		lines.append("load %.0f / %.0f kg" % [n.get_current_load(), n.get_load_capacity()])
	lines.append("weight %s kg" % _num(snappedf(n.get_total_mass(), 0.1)))
	if n.deformable:
		lines.append("dents (tears after %s damage on one spot)" % _num(n.tear_damage) if n.tear_damage > 0.0 else "dents")
	if n.cut_marks:
		lines.append("cut marks" + (" (glowing)" if n.cut_glow_energy > 0.0 else ""))
	if n.lod_distance > 0.0:
		lines.append("LOD beyond %.0f m" % n.lod_distance)
	if n.has_meta(&"demo_hint"):
		lines.append(String(n.get_meta(&"demo_hint")))
	return "\n".join(lines)


#region Navigation mesh view

var _nav_view: MeshInstance3D
var _path_view: MeshInstance3D


## Draws the baked navigation mesh (Godot's own debug view only appears when
## "Visible Navigation" is enabled before the game starts).
func toggle_navmesh_view() -> void:
	var region := get_node_or_null("Targets") as NavigationRegion3D
	if region == null:
		return
	if _nav_view != null:
		_nav_view.queue_free()
		_nav_view = null
		_path_view = null
		return
	_nav_view = MeshInstance3D.new()
	_nav_view.name = "NavmeshView"
	_nav_view.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.vertex_color_use_as_albedo = true
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_nav_view.material_override = mat
	add_child(_nav_view)
	# Where the agents are heading: their current path and target, drawn on
	# top of everything (redrawn every frame while the view is on).
	_path_view = MeshInstance3D.new()
	_path_view.name = "AgentPathView"
	_path_view.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pmat := mat.duplicate() as StandardMaterial3D
	pmat.no_depth_test = true
	pmat.render_priority = 1
	_path_view.material_override = pmat
	_nav_view.add_child(_path_view)
	_draw_navmesh(region)
	if not region.bake_finished.is_connected(_draw_navmesh.bind(region)):
		region.bake_finished.connect(_draw_navmesh.bind(region))


func _draw_navmesh(region: NavigationRegion3D) -> void:
	if _nav_view == null or region.navigation_mesh == null:
		return
	var nm := region.navigation_mesh
	var verts := nm.get_vertices()
	var im := ImmediateMesh.new()
	var lift := Vector3(0, 0.04, 0)
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in nm.get_polygon_count():
		var poly := nm.get_polygon(i)
		for k in range(1, poly.size() - 1):
			for v in [poly[0], poly[k], poly[k + 1]]:
				im.surface_set_color(Color(0.1, 0.8, 1.0, 0.28))
				im.surface_add_vertex(region.global_transform * verts[v] + lift)
	im.surface_end()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for i in nm.get_polygon_count():
		var poly := nm.get_polygon(i)
		for k in poly.size():
			im.surface_set_color(Color(0.1, 0.9, 1.0, 0.9))
			im.surface_add_vertex(region.global_transform * verts[poly[k]] + lift)
			im.surface_set_color(Color(0.1, 0.9, 1.0, 0.9))
			im.surface_add_vertex(region.global_transform * verts[poly[(k + 1) % poly.size()]] + lift)
	im.surface_end()
	_nav_view.mesh = im

## Each agent's current path (in the colour of its body) and its target (a
## post with a ring).
func _draw_agent_paths() -> void:
	var im := ImmediateMesh.new()
	var lift := Vector3(0, 0.12, 0)
	var any := false
	for a in find_children("*", "NavigationAgent3D", true, false):
		var agent := a as NavigationAgent3D
		var owner_body := agent.get_parent() as Node3D
		if owner_body == null or not owner_body.is_inside_tree():
			continue
		var col := Color(1.0, 0.85, 0.1)
		var body_mesh := owner_body.get_node_or_null("Mesh") as MeshInstance3D
		if body_mesh != null and body_mesh.mesh != null and body_mesh.mesh.surface_get_material(0) is StandardMaterial3D:
			col = (body_mesh.mesh.surface_get_material(0) as StandardMaterial3D).albedo_color
		col.a = 1.0
		if not any:
			im.surface_begin(Mesh.PRIMITIVE_LINES)
			any = true
		var path := agent.get_current_navigation_path()
		var prev := owner_body.global_position + lift
		var from := agent.get_current_navigation_path_index()
		for i in range(from, path.size()):
			var p: Vector3 = path[i] + lift
			# Three side by side: lines are only a pixel wide.
			for off in [Vector3.ZERO, Vector3(0.03, 0, 0.03), Vector3(-0.03, 0, -0.03)]:
				im.surface_set_color(col)
				im.surface_add_vertex(prev + off)
				im.surface_set_color(col)
				im.surface_add_vertex(p + off)
			prev = p
		# Target: a post and a ring; red when it can't be reached.
		var t := agent.target_position
		var tcol := col if agent.is_target_reachable() else Color(1, 0.2, 0.2)
		im.surface_set_color(tcol)
		im.surface_add_vertex(t)
		im.surface_set_color(tcol)
		im.surface_add_vertex(t + Vector3(0, 1.6, 0))
		for k in 16:
			var a0 := TAU * k / 16.0
			var a1 := TAU * (k + 1) / 16.0
			im.surface_set_color(tcol)
			im.surface_add_vertex(t + lift + Vector3(cos(a0), 0, sin(a0)) * 0.4)
			im.surface_set_color(tcol)
			im.surface_add_vertex(t + lift + Vector3(cos(a1), 0, sin(a1)) * 0.4)
	if any:
		im.surface_end()
	_path_view.mesh = im

#endregion


#region Procedural test meshes

func _build_procedural_meshes() -> void:
	for sm in _shatterables():
		if sm.mesh != null or not sm.has_meta(&"demo_procedural"):
			continue
		match String(sm.get_meta(&"demo_procedural")):
			"door_frame":
				sm.mesh = extrude_polygon(PackedVector2Array([Vector2(-1.3, 0), Vector2(-0.6, 0), Vector2(-0.6, 2.2),
						Vector2(0.6, 2.2), Vector2(0.6, 0), Vector2(1.3, 0), Vector2(1.3, 3.0), Vector2(-1.3, 3.0)]), 0.5)
			"two_materials":
				sm.mesh = _two_material_box()
			"rock":
				sm.mesh = _rock()
			"mobius_thick":
				sm.mesh = mobius_mesh(MOBIUS_RADIUS, MOBIUS_HALF_WIDTH, MOBIUS_HALF_THICKNESS)
			"mobius_thin":
				sm.mesh = mobius_mesh(MOBIUS_RADIUS, MOBIUS_HALF_WIDTH, 0.0)
			"pipe":
				sm.mesh = lathe_mesh(PackedVector2Array([Vector2(0.32, 0), Vector2(0.4, 0), Vector2(0.4, 1.6), Vector2(0.32, 1.6)]), 40)
			"bowl":
				sm.mesh = lathe_mesh(PackedVector2Array([Vector2(0.0, 0.0), Vector2(0.3, 0.0), Vector2(0.55, 0.25),
						Vector2(0.62, 0.55), Vector2(0.55, 0.55), Vector2(0.48, 0.3), Vector2(0.25, 0.08), Vector2(0.0, 0.08)]), 40)
			"stairs":
				var steps := PackedVector2Array([Vector2(0, 0), Vector2(1.75, 0), Vector2(1.75, 1.25)])
				for k in range(4, -1, -1):
					steps.append(Vector2(0.35 * k, 0.25 * (k + 1)))
					if k > 0:
						steps.append(Vector2(0.35 * k, 0.25 * k))
				sm.mesh = extrude_polygon(steps, 1.0)
			"arch":
				var arch := PackedVector2Array()
				for k in 17:
					var a := PI * k / 16.0
					arch.append(Vector2(cos(a) * 1.4, 1.2 + sin(a) * 1.4))
				arch.append(Vector2(-1.4, 0.0))
				arch.append(Vector2(-0.95, 0.0))
				for k in 17:
					var a := PI - PI * k / 16.0
					arch.append(Vector2(cos(a) * 0.95, 1.2 + sin(a) * 0.95))
				arch.append(Vector2(0.95, 0.0))
				arch.append(Vector2(1.4, 0.0))
				sm.mesh = extrude_polygon(arch, 0.5)
			"gear":
				var gear := PackedVector2Array()
				var teeth := 14
				for k in teeth * 4:
					var a := TAU * k / (teeth * 4)
					var r := 0.62 if (k % 4) in [1, 2] else 0.48
					gear.append(Vector2(cos(a), sin(a)) * r)
				sm.mesh = extrude_polygon(gear, 0.2)
			"hollow_box":
				sm.mesh = hollow_box_mesh(Vector3(1, 1, 1), 0.1)


const MOBIUS_RADIUS := 0.9
const MOBIUS_HALF_WIDTH := 0.28
const MOBIUS_HALF_THICKNESS := 0.06
const MOBIUS_SEGMENTS := 96


## Frame of the Möbius band at angle [param u]: [centre, width dir, thickness dir, tangent].
static func mobius_frame(u: float, radius: float) -> Array[Vector3]:
	var er := Vector3(cos(u), 0.0, sin(u))
	var up := Vector3.UP
	var w := er * cos(u * 0.5) + up * sin(u * 0.5)
	var h := -er * sin(u * 0.5) + up * cos(u * 0.5)
	var t := Vector3(-sin(u), 0.0, cos(u))
	return [er * radius, w, h, t]


## A Möbius band lying flat (ring in the XZ plane). With [param half_thickness]
## 0 it is an open one-sided surface (needs a double-sided material);
## otherwise a solid, closed band with a twisted rectangular cross-section.
static func mobius_mesh(radius: float, half_width: float, half_thickness: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var n := MOBIUS_SEGMENTS
	var corners := [Vector2(1, 1), Vector2(-1, 1), Vector2(-1, -1), Vector2(1, -1)]
	var rings: Array = []
	for i in n + 1:
		var u := TAU * i / n
		var fr := mobius_frame(u, radius)
		var ring: Array[Vector3] = []
		if half_thickness <= 0.0:
			ring = [fr[0] + fr[1] * half_width, fr[0] - fr[1] * half_width]
		else:
			for c: Vector2 in corners:
				ring.append(fr[0] + fr[1] * half_width * c.x + fr[2] * half_thickness * c.y)
		rings.append(ring)
	# After a full turn the cross-section is rotated by 180 degrees, so the
	# last ring is the first one with its corners shifted: rebuild it that way
	# so the band closes exactly.
	var first: Array[Vector3] = rings[0]
	var k := first.size()
	var closing: Array[Vector3] = []
	for j in k:
		closing.append(first[(j + k / 2) % k])
	rings[n] = closing
	for i in n:
		var a: Array[Vector3] = rings[i]
		var b: Array[Vector3] = rings[i + 1]
		var centre: Vector3 = (mobius_frame(TAU * (i + 0.5) / n, radius))[0]
		if half_thickness <= 0.0:
			var nrm: Vector3 = (mobius_frame(TAU * (i + 0.5) / n, radius))[2]
			_tri(st, a[0], b[0], b[1], nrm)
			_tri(st, a[0], b[1], a[1], nrm)
			continue
		for j in k:
			var j2 := (j + 1) % k
			var out := ((a[j] + a[j2] + b[j] + b[j2]) * 0.25 - centre).normalized()
			_tri(st, a[j], b[j], b[j2], out)
			_tri(st, a[j], b[j2], a[j2], out)
	st.generate_tangents()
	return st.commit()


## Cuts both Möbius bands along their middle line, one notch per frame:
## the classic result is one band twice as long, not two bands.
func cut_mobius_bands() -> void:
	for path in ["Targets/MobiusThick", "Targets/MobiusThin"]:
		var sm := get_node_or_null(path) as GAMSShatterableMesh3D
		if sm != null and not sm.is_shattered():
			_cut_mobius(sm)


## Notches for the Moebius cut (tests may change these).
var mobius_notches := 48
var mobius_overlap := 1.15
var mobius_width := 0.04


func _cut_mobius(sm: GAMSShatterableMesh3D) -> void:
	var n := mobius_notches
	for i in n:
		if not is_instance_valid(sm) or sm.is_shattered():
			return
		var u := TAU * (i + 0.5) / n
		var fr := mobius_frame(u, MOBIUS_RADIUS)
		var gt := sm.global_transform
		var centre: Vector3 = gt * fr[0]
		var width_dir: Vector3 = (gt.basis * fr[1]).normalized()
		var thick_dir: Vector3 = (gt.basis * fr[2]).normalized()
		var seg := TAU * MOBIUS_RADIUS / n * mobius_overlap
		# The cut plane contains the band's tangent and its thickness; the
		# blade goes in through the whole thickness.
		var start := centre - thick_dir * 0.2
		sm.notch(Plane(width_dir, centre), start, thick_dir, 0.4, seg, mobius_width)
		await get_tree().physics_frame


## A solid of revolution around Y: [param profile] is a closed outline in
## (radius, height), counter-clockwise; points on the axis (radius 0) close
## the shape there.
static func lathe_mesh(profile: PackedVector2Array, segments: int) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var n := profile.size()
	for k in segments:
		var a0 := TAU * k / segments
		var a1 := TAU * (k + 1) / segments
		var d0 := Vector3(cos(a0), 0, sin(a0))
		var d1 := Vector3(cos(a1), 0, sin(a1))
		var dm := Vector3(cos((a0 + a1) * 0.5), 0, sin((a0 + a1) * 0.5))
		for i in n:
			var p := profile[i]
			var q := profile[(i + 1) % n]
			# Outward normal of this profile edge (counter-clockwise outline:
			# the outside is on the right).
			var e := (q - p).normalized()
			var n2 := Vector2(e.y, -e.x)
			var nrm := (dm * n2.x + Vector3.UP * n2.y).normalized()
			var p0 := d0 * p.x + Vector3.UP * p.y
			var p1 := d1 * p.x + Vector3.UP * p.y
			var q0 := d0 * q.x + Vector3.UP * q.y
			var q1 := d1 * q.x + Vector3.UP * q.y
			if p.x > 1e-6:
				_tri(st, p0, p1, q1, nrm)
			if q.x > 1e-6:
				_tri(st, p0, q1, q0, nrm)
	st.generate_tangents()
	return st.commit()


## A box with a closed hollow inside (walls [param wall] thick): two shells.
static func hollow_box_mesh(size: Vector3, wall: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for shell in 2:
		var h := size * 0.5 - Vector3.ONE * wall * shell
		var flip := -1.0 if shell == 1 else 1.0 # inner faces look into the hollow
		for axis in 3:
			for sgn in [-1.0, 1.0]:
				var nrm := Vector3.ZERO
				nrm[axis] = sgn
				var u := Vector3.ZERO
				u[(axis + 1) % 3] = h[(axis + 1) % 3]
				var v := Vector3.ZERO
				v[(axis + 2) % 3] = h[(axis + 2) % 3]
				var c := nrm * h[axis]
				_tri(st, c - u - v, c + u - v, c + u + v, nrm * flip)
				_tri(st, c - u - v, c + u + v, c - u + v, nrm * flip)
	st.generate_tangents()
	return st.commit()


## A closed prism: [param outline] (counter-clockwise, XY plane) extruded
## along Z by [param depth]. One surface, flat normals.
static func extrude_polygon(outline: PackedVector2Array, depth: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var idx := Geometry2D.triangulate_polygon(outline)
	var zf := depth * 0.5
	for k in range(0, idx.size(), 3):
		var a := outline[idx[k]]
		var b := outline[idx[k + 1]]
		var c := outline[idx[k + 2]]
		_tri(st, Vector3(a.x, a.y, zf), Vector3(b.x, b.y, zf), Vector3(c.x, c.y, zf), Vector3.BACK)
		_tri(st, Vector3(a.x, a.y, -zf), Vector3(b.x, b.y, -zf), Vector3(c.x, c.y, -zf), Vector3.FORWARD)
	for i in outline.size():
		var p := outline[i]
		var q := outline[(i + 1) % outline.size()]
		var n := Vector3(q.y - p.y, p.x - q.x, 0).normalized() # outward for CCW outlines
		var p0 := Vector3(p.x, p.y, zf)
		var p1 := Vector3(q.x, q.y, zf)
		var p2 := Vector3(q.x, q.y, -zf)
		var p3 := Vector3(p.x, p.y, -zf)
		_tri(st, p0, p1, p2, n)
		_tri(st, p0, p2, p3, n)
	st.generate_tangents()
	return st.commit()


## Adds a triangle facing [param n] with Godot's clockwise winding.
static func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, n: Vector3) -> void:
	if (b - a).cross(c - a).dot(n) > 0.0:
		var t := b
		b = c
		c = t
	var u := n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized()
	var v := n.cross(u)
	for p in [a, b, c]:
		st.set_normal(n)
		st.set_uv(Vector2(p.dot(u), p.dot(v)))
		st.add_vertex(p)


## Box with wooden sides (surface 0) and metal caps (surface 1).
func _two_material_box() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var h := 0.55
	var faces := {
		Vector3.RIGHT: 0, Vector3.LEFT: 0, Vector3.BACK: 0, Vector3.FORWARD: 0, Vector3.UP: 1, Vector3.DOWN: 1,
	}
	for surface in 2:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for n: Vector3 in faces:
			if faces[n] != surface:
				continue
			var u := n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized()
			var v := n.cross(u)
			var c := n * h
			var p0 := c + (u + v) * h
			var p1 := c + (u - v) * h
			var p2 := c + (-u - v) * h
			var p3 := c + (-u + v) * h
			_tri(st, p0, p1, p2, n)
			_tri(st, p0, p2, p3, n)
		st.generate_tangents()
		st.commit(mesh)
	return mesh


## A lumpy rock: a sphere pushed in and out by noise (still watertight).
func _rock() -> ArrayMesh:
	var sphere := SphereMesh.new()
	sphere.radius = 0.7
	sphere.height = 1.2
	sphere.radial_segments = 24
	sphere.rings = 12
	var arrays := sphere.get_mesh_arrays()
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var noise := FastNoiseLite.new()
	noise.seed = 11
	noise.frequency = 1.6
	for i in verts.size():
		var p := verts[i]
		verts[i] = p * (1.0 + noise.get_noise_3dv(p) * 0.35)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = null
	arrays[Mesh.ARRAY_TANGENT] = null
	var st := SurfaceTool.new()
	st.create_from_arrays(arrays)
	st.generate_normals()
	st.generate_tangents()
	return st.commit()

#endregion
