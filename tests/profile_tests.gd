extends SceneTree
## The ready-made profiles in addons/.../profiles: each one is linked to a
## mesh, hit, cut, blown up and repaired without errors:
## godot --headless --fixed-fps 60 --path . --script res://tests/profile_tests.gd
var f := 0
var meshes: Array = []
func _initialize() -> void:
	var g := StaticBody3D.new(); var c := CollisionShape3D.new(); var b := BoxShape3D.new(); b.size = Vector3(200, 1, 20); c.shape = b; g.add_child(c); g.position.y = -0.5; root.add_child(g)
	var i := 0
	for fn in DirAccess.get_files_at("res://addons/gams_godot_advanced_mesh_shatterer/profiles"):
		if not fn.ends_with(".tres"): continue
		var m := GAMSShatterableMesh3D.new()
		m.name = fn.get_basename()
		var bm := BoxMesh.new(); bm.size = Vector3(1.2, 1.0, 0.3) if not fn.begins_with("wooden_plank") else Vector3(3, 0.12, 0.7)
		m.mesh = bm
		m.profile = load("res://addons/gams_godot_advanced_mesh_shatterer/profiles/" + fn)
		m.restorable = true
		m.profile_overrides = PackedStringArray(["restorable"])
		root.add_child(m)
		m.position = Vector3(i * 4.0, 0.6, 0)
		meshes.append(m)
		i += 1
func _physics_process(_d: float) -> bool:
	f += 1
	if f == 20:
		for m in meshes:
			m.hit(m.global_position + Vector3(0, 0, 0.2), Vector3(0, 0, -10), 2.0)
	if f == 60:
		for m in meshes:
			if not m.is_shattered():
				m.slice(Plane(Vector3(1, 0.2, 0).normalized(), m.global_position))
	if f == 120:
		for m in meshes:
			GAMSShatterableMesh3D.explode_at(m, m.global_position, 1.5, 20.0, 8.0)
	if f == 200:
		for m in meshes:
			m.set_meta(&"broke", m.is_shattered())
			m.restore(0.0)
	if f == 260:
		var bad := meshes.filter(func(m): return m.is_shattered() or not m.visible)
		var unbroken := meshes.filter(func(m): return not m.get_meta(&"broke", false))
		for m in unbroken: print("  FAIL  %s did not break" % m.name)
		for m in bad: print("  FAIL  %s is not whole after restore" % m.name)
		print("%d profiles, %d failed" % [meshes.size(), bad.size() + unbroken.size()])
	return f > 260
