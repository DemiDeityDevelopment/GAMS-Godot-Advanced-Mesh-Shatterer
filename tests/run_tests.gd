extends SceneTree
## Automated checks for the Mesh Shatterer addon.
## Run: godot --headless --path <project> --script res://tests/run_tests.gd
## Exits with code 1 if any check fails. Runs with the native kernel if it is
## loaded, and always with the GDScript fallback too.

var _failures := 0
var _checks := 0


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("  ok    ", what)
	else:
		_failures += 1
		printerr("  FAIL  ", what)


func _initialize() -> void:
	print("Mesh Shatterer tests (native kernel loaded: %s)" % ClassDB.class_exists(&"GAMSShatterKernel"))
	var modes: Array[bool] = [false]
	if ClassDB.class_exists(&"GAMSShatterKernel"):
		modes.append(true)
	for native in modes:
		GAMSFractureData.use_native = native
		print("-- %s" % ("C++ kernel" if native else "GDScript"))
		_test_fracture_volume()
		_test_slicing()
		_test_partial_wall()
		_test_support()
	GAMSFractureData.use_native = true
	print("%d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _test_fracture_volume() -> void:
	for m: Mesh in [BoxMesh.new(), SphereMesh.new(), TorusMesh.new(), CylinderMesh.new()]:
		var g := GAMSShatterGeometry.from_mesh(m)
		var cells := GAMSFractureData.compute_cells(g, 12, 99)
		var v := 0.0
		for c in cells:
			v += c.get_volume()
		_check(cells.size() >= 6 and absf(v - g.get_volume()) < g.get_volume() * 0.002,
				"fracture %s keeps its volume (%d pieces)" % [m.get_class(), cells.size()])
	var grained := GAMSFractureData.compute_cells_grained(GAMSShatterGeometry.from_mesh(BoxMesh.new()), Vector3(1, 0.25, 1), 14, 5)
	var ratio := 0.0
	for c in grained:
		var b := c.get_aabb()
		ratio += b.size.y / maxf(0.001, (b.size.x + b.size.z) * 0.5)
	_check(ratio / grained.size() > 1.6, "wood grain makes pieces longer along Y")


func _test_slicing() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	for m: Mesh in [TorusMesh.new(), SphereMesh.new(), PrismMesh.new()]:
		var g := GAMSShatterGeometry.from_mesh(m)
		var bad := 0
		for k in 8:
			var n := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
			var halves := GAMSFractureData.slice_geometry(g, Plane(n, Vector3(rng.randf_range(-0.2, 0.2), 0, 0)))
			if halves[0] == null or halves[1] == null:
				continue
			var v: float = halves[0].get_volume() + halves[1].get_volume()
			if absf(v - g.get_volume()) > g.get_volume() * 0.002:
				bad += 1
		_check(bad == 0, "slicing %s keeps its volume" % m.get_class())
	_check(not GAMSShatterGeometry.from_mesh(TorusMesh.new()).is_roughly_convex(), "torus is detected as concave")
	_check(GAMSShatterGeometry.from_mesh(BoxMesh.new()).is_roughly_convex(), "box is detected as convex")


func _first_hit_backfacing(g: GAMSShatterGeometry, from: Vector3, dir: Vector3) -> bool:
	var best := INF
	var back := false
	for t in g.triangle_count():
		var i := t * 3
		var hit: Variant = Geometry3D.ray_intersects_triangle(from, dir, g.positions[i], g.positions[i + 1], g.positions[i + 2])
		if hit == null:
			continue
		var d := from.distance_to(hit)
		if d < best:
			best = d
			var fn := (g.positions[i + 1] - g.positions[i]).cross(g.positions[i + 2] - g.positions[i]) * g.winding_sign
			back = fn.dot(dir) >= 0.0
	return back


func _test_partial_wall() -> void:
	var bm := BoxMesh.new()
	bm.size = Vector3(5, 2.5, 0.4)
	var g := GAMSShatterGeometry.from_mesh(bm)
	var consistent := true
	for h in [Vector3(2.3, 0.95, 0.2), Vector3(2.35, -0.25, 0.2), Vector3(0, 0, 0.2), Vector3(1.4, 1.05, 0.2)]:
		var before := g.get_volume()
		var res := GAMSFractureData.compute_partial(g, h, 0.6, 10, 2)
		var cut := 0.0
		for c in res["cells"]:
			cut += c.get_volume()
		if res["remaining"] == null:
			break
		g = res["remaining"]
		if absf(before - cut - g.get_volume()) > before * 0.03:
			consistent = false
	_check(consistent, "partial breaks keep the wall volume consistent")
	var bad := 0
	for iy in 10:
		for iz in 4:
			if _first_hit_backfacing(g, Vector3(4.0, -1.1 + iy * 0.24, -0.15 + iz * 0.1), Vector3.LEFT):
				bad += 1
	_check(bad == 0, "remaining wall is closed (no see-through faces)")


func _test_support() -> void:
	var bm := BoxMesh.new()
	bm.size = Vector3(5, 2.5, 0.4)
	var g := GAMSShatterGeometry.from_mesh(bm)
	var anchor := -1.25
	for h in [Vector3(1.0, 1.1, 0.2), Vector3(1.0, 0.6, 0.2), Vector3(1.0, 0.1, 0.2), Vector3(1.0, -0.4, 0.2),
			Vector3(1.6, -0.4, 0.2), Vector3(2.2, -0.4, 0.2)]:
		var res := GAMSFractureData.compute_partial(g, h, 0.45, 10, 4, 1.0, anchor, Vector3.UP)
		if res["remaining"] == null:
			break
		g = res["remaining"]
	var corner := 0
	for t in g.triangle_count():
		var c := (g.positions[t * 3] + g.positions[t * 3 + 1] + g.positions[t * 3 + 2]) / 3.0
		if c.x > 1.7 and c.y > 0.3:
			corner += 1
	_check(corner == 0, "a corner cut off from the ground falls")
