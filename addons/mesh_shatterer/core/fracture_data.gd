@tool
class_name FractureData
extends Resource
## Baked fracture result: one mesh and collision hull per fragment.
## All arrays are indexed by fragment.

## Fragment meshes, centred on their own centre of mass.
@export var meshes: Array[ArrayMesh] = []
## Fragment centre of mass in the source mesh's local space.
@export var offsets := PackedVector3Array()
## Fragment volume in local units (used for mass).
@export var volumes := PackedFloat32Array()
## Convex collision hull per fragment (vertex points, centred like the mesh).
@export var hulls: Array[PackedVector3Array] = []
## Per fragment: source surface index for each mesh surface (-1 = interior).
@export var surface_maps: Array[PackedInt32Array] = []
## Mesh this data was baked from, to detect stale bakes.
@export var source_mesh: Mesh

## Per fragment: several convex hulls for concave pieces ([] = use the single
## hull), or null where not computed yet. Filled lazily or by
## [method compound_hulls] on a worker thread; not saved with a bake.
var collision_parts: Array = []


## Use the native C++ kernel (mesh_shatterer.gdextension) when it is
## loaded. Falls back to the GDScript implementation otherwise.
static var use_native := true


static func native_available() -> bool:
	return use_native and ClassDB.class_exists(&"ShatterKernel")


func get_fragment_count() -> int:
	return meshes.size()


## Fractures [param mesh] into roughly [param count] pieces (main thread).
## [param count_variance] randomly varies the count by up to that fraction
## (0.25 = +-25%). See [method VoronoiFracture.generate_seeds] for the rest.
static func build(mesh: Mesh, count: int, random_seed: int, uv_scale := 1.0,
		impact_point := Vector3.INF, impact_bias := 0.0, impact_radius := 0.0,
		count_variance := 0.0, uniformity := 0.0) -> FractureData:
	var cells := compute_cells(ShatterGeometry.from_mesh(mesh), count, random_seed, uv_scale,
			impact_point, impact_bias, impact_radius, count_variance, uniformity)
	return from_cells(mesh, cells)


## The expensive part of [method build]: pure geometry, safe on worker threads.
## Reading the mesh ([method ShatterGeometry.from_mesh]) and creating the
## resources ([method from_cells]) touch the RenderingServer and must stay on
## the main thread, otherwise waiting for the task can deadlock.
static func compute_cells(geom: ShatterGeometry, count: int, random_seed: int, uv_scale := 1.0,
		impact_point := Vector3.INF, impact_bias := 0.0, impact_radius := 0.0,
		count_variance := 0.0, uniformity := 0.0) -> Array[ShatterGeometry]:
	if geom.is_empty():
		return []
	var rng := RandomNumberGenerator.new()
	if random_seed != 0:
		rng.seed = random_seed
	else:
		rng.randomize()
	if count_variance > 0.0:
		count = roundi(count * (1.0 + rng.randf_range(-count_variance, count_variance)))
	count = maxi(2, count)
	var seeds := VoronoiFracture.generate_seeds(geom.get_aabb(), count, rng,
			impact_point, impact_bias, impact_radius, uniformity)
	if native_available():
		var dicts: Array = ClassDB.class_call_static(&"ShatterKernel", &"fracture", geom.to_dict(), seeds, uv_scale)
		var cells: Array[ShatterGeometry] = []
		for d: Dictionary in dicts:
			cells.append(ShatterGeometry.from_dict(d))
		return cells
	return VoronoiFracture.fracture(geom, seeds, uv_scale)


## Breaks only the region within [param radius] of [param impact_point]
## (local space) into [param count] pieces. Pure geometry, safe on worker
## threads. Returns {"cells": Array[ShatterGeometry] broken-off pieces,
## "remaining": ShatterGeometry that stays intact, or null}.
## Support: [param height_axis] maps a local point to its world height
## (height = height_axis.dot(p), up to a constant). Parts whose lowest point is
## above [param anchor_y] (the lowest height of the intact mesh) have lost their
## support and fall off. NAN = keep the biggest part. [param simplify] merges
## flat regions of what stays (off for dented, subdivided meshes).
static func compute_partial(geom: ShatterGeometry, impact_point: Vector3, radius: float,
		count: int, random_seed: int, uv_scale := 1.0, anchor_y := NAN,
		height_axis := Vector3.UP, simplify := true) -> Dictionary:
	if geom.is_empty():
		return {"cells": [] as Array[ShatterGeometry], "remaining": null}
	if native_available():
		var nres: Dictionary = ClassDB.class_call_static(&"ShatterKernel", &"compute_partial",
				geom.to_dict(), impact_point, radius, count, random_seed, uv_scale, anchor_y, height_axis, simplify)
		var ncells: Array[ShatterGeometry] = []
		for d: Dictionary in nres["cells"]:
			ncells.append(ShatterGeometry.from_dict(d))
		var nrem: Variant = nres["remaining"]
		return {"cells": ncells, "remaining": ShatterGeometry.from_dict(nrem) if nrem != null else null}
	var rng := RandomNumberGenerator.new()
	if random_seed != 0:
		rng.seed = random_seed
	else:
		rng.randomize()
	var outer := maxi(4, ceili(count * 0.6))
	var sp := VoronoiFracture.generate_partial_seeds(geom.get_aabb(), impact_point, radius,
			maxi(1, count), outer, rng)
	var crop := AABB(impact_point, Vector3.ZERO).grow(radius * 2.5)
	var res := VoronoiFracture.fracture_partial(geom, sp[0], sp[1], uv_scale, crop)
	var cells: Array[ShatterGeometry] = res[0]
	var remaining: ShatterGeometry = res[1]
	if remaining != null:
		remaining.weld()
		# Parts that lost their support fall off as fragments.
		var parts := split_components(remaining)
		var kept := _pick_supported(parts, cells, anchor_y, height_axis)
		if kept == null:
			return {"cells": cells, "remaining": null}
		# Without this the intact part gains many triangles with every hit.
		remaining = ShatterSimplify.merge_coplanar(kept, crop) if simplify else kept
		remaining.weld()
	return {"cells": cells, "remaining": remaining}


## [method compute_cells] with stretched pieces: [param grain] < 1 on an axis
## makes the pieces longer along it (the Voronoi metric is scaled).
static func compute_cells_grained(geom: ShatterGeometry, grain: Vector3, count: int, random_seed: int,
		uv_scale := 1.0, impact_point := Vector3.INF, impact_bias := 0.0, impact_radius := 0.0,
		count_variance := 0.0, uniformity := 0.0) -> Array[ShatterGeometry]:
	if grain.is_equal_approx(Vector3.ONE) or grain.x <= 0.0 or grain.y <= 0.0 or grain.z <= 0.0:
		return compute_cells(geom, count, random_seed, uv_scale, impact_point, impact_bias, impact_radius,
				count_variance, uniformity)
	var ip := impact_point if impact_point == Vector3.INF else impact_point * grain
	var cells := compute_cells(geom.scaled(grain), count, random_seed, uv_scale, ip, impact_bias, impact_radius,
			count_variance, uniformity)
	var back := Vector3.ONE / grain
	for i in cells.size():
		cells[i] = cells[i].scaled(back)
	return cells


## Which pieces hold which: face neighbours (pieces sharing part of a face)
## and anchors (pieces touching the ground, i.e. reaching down to
## [param anchor] along [param height_axis]). Returns
## {"neighbors": Array[PackedInt32Array], "anchored": PackedByteArray}.
static func support_graph(data: FractureData, height_axis: Vector3, anchor: float, tol: float) -> Dictionary:
	var n := data.get_fragment_count()
	var neighbors: Array[PackedInt32Array] = []
	var anchored := PackedByteArray()
	anchored.resize(n)
	var owners := {}
	for i in n:
		neighbors.append(PackedInt32Array())
		var low := INF
		var seen := {}
		for p in data.hulls[i]:
			var q := p + data.offsets[i]
			low = minf(low, height_axis.dot(q))
			var k := Vector3i(roundi(q.x * 1000.0), roundi(q.y * 1000.0), roundi(q.z * 1000.0))
			if seen.has(k):
				continue
			seen[k] = true
			if not owners.has(k):
				owners[k] = PackedInt32Array()
			var arr: PackedInt32Array = owners[k]
			arr.append(i)
			owners[k] = arr
		anchored[i] = 1 if low <= anchor + tol else 0
	var shared := {}
	for k in owners:
		var arr: PackedInt32Array = owners[k]
		for a in arr.size():
			for b in range(a + 1, arr.size()):
				var key := Vector2i(mini(arr[a], arr[b]), maxi(arr[a], arr[b]))
				if not shared.has(key):
					shared[key] = PackedVector3Array()
				var pts: PackedVector3Array = shared[key]
				pts.append(Vector3(k) / 1000.0)
				shared[key] = pts
	for key: Vector2i in shared:
		# A shared face, not just a shared edge.
		if ShatterableMesh3D._spans_area(shared[key], 2e-3):
			neighbors[key.x].append(key.y)
			neighbors[key.y].append(key.x)
	return {"neighbors": neighbors, "anchored": anchored}


## Cuts a closed mesh in two along [param plane]. Returns [behind, in front];
## an entry is null if the plane misses that side. Safe on worker threads.
static func slice_geometry(geom: ShatterGeometry, plane: Plane, uv_scale := 1.0) -> Array:
	if native_available():
		var r: Array = ClassDB.class_call_static(&"ShatterKernel", &"slice", geom.to_dict(), plane, uv_scale)
		return [ShatterGeometry.from_dict(r[0]) if r[0] != null else null,
				ShatterGeometry.from_dict(r[1]) if r[1] != null else null]
	var behind := ShatterSlicer.clip(geom, plane, uv_scale)
	var front := ShatterSlicer.clip(geom, Plane(-plane.normal, -plane.d), uv_scale)
	return [null if behind.is_empty() else behind, null if front.is_empty() else front]


## Splits [param parts] into what stays (returned, merged) and what falls
## (appended to [param cells]). Returns null if nothing stays.
static func _pick_supported(parts: Array[ShatterGeometry], cells: Array[ShatterGeometry], anchor_y: float,
		height_axis := Vector3.UP) -> ShatterGeometry:
	var stays: Array[bool] = []
	var any := false
	if not is_nan(anchor_y):
		for part in parts:
			var tol := maxf(1e-4, part.get_aabb().size.length() * 1e-3)
			var ok := lowest_height(part, height_axis) <= anchor_y + tol
			stays.append(ok)
			any = any or ok
		if not any:
			# The base is gone: every solid piece falls.
			for part in parts:
				if _is_solid(part):
					cells.append(part)
			return null
	else:
		var main := 0
		var best := -INF
		for i in parts.size():
			var v := parts[i].get_volume()
			if v > best:
				best = v
				main = i
		for i in parts.size():
			stays.append(i == main)
	var kept: ShatterGeometry = null
	for i in parts.size():
		if stays[i]:
			if kept == null:
				kept = parts[i]
			else:
				for t in parts[i].triangle_count():
					kept.copy_triangle(parts[i], t)
	for i in parts.size():
		if stays[i]:
			continue
		if _is_solid(parts[i]):
			cells.append(parts[i])
		else:
			# Sheet-like or inside-out: a connectivity glitch, not a real piece.
			for t in parts[i].triangle_count():
				kept.copy_triangle(parts[i], t)
	return kept


## Lowest point of [param g] along [param height_axis] (see compute_partial).
static func lowest_height(g: ShatterGeometry, height_axis: Vector3) -> float:
	var low := INF
	for p in g.positions:
		low = minf(low, height_axis.dot(p))
	return low


## A closed piece with real volume (not a sheet or an inside-out shell).
static func _is_solid(g: ShatterGeometry) -> bool:
	var area := 0.0
	for t in g.triangle_count():
		var i := t * 3
		area += (g.positions[i + 1] - g.positions[i]).cross(g.positions[i + 2] - g.positions[i]).length() * 0.5
	var box := g.get_aabb()
	var v := g.get_volume()
	# Volume must be positive and plausible for its surface and bounds.
	return v > 1e-6 and v > area * box.get_shortest_axis_size() * 0.05


## Splits a triangle soup into pieces that share no vertex. Points closer than
## [param tolerance] count as shared, so float noise doesn't split pieces.
static func split_components(g: ShatterGeometry, tolerance := 1e-4) -> Array[ShatterGeometry]:
	if native_available():
		var native_parts: Array[ShatterGeometry] = []
		for d: Dictionary in ClassDB.class_call_static(&"ShatterKernel", &"split_parts", g.to_dict(), tolerance):
			native_parts.append(ShatterGeometry.from_dict(d))
		return native_parts
	var n := g.positions.size()
	var parent := PackedInt32Array()
	parent.resize(n)
	for i in n:
		parent[i] = i
	var find := func(x: int) -> int:
		var r := x
		while parent[r] != r:
			r = parent[r]
		while parent[x] != r:
			var nx := parent[x]
			parent[x] = r
			x = nx
		return r
	var union := func(a: int, b: int) -> void:
		var ra: int = find.call(a)
		var rb: int = find.call(b)
		if ra != rb:
			parent[rb] = ra
	# Triangle corners belong together.
	for t in g.triangle_count():
		union.call(t * 3, t * 3 + 1)
		union.call(t * 3, t * 3 + 2)
	# Nearby points (grid hashing with neighbour cells) belong together.
	var inv := 1.0 / tolerance
	var grid := {}
	var exact := {}
	for i in n:
		var p := g.positions[i]
		# Fast path: welded geometry repeats exact positions.
		var same: Variant = exact.get(p)
		if same != null:
			union.call(i, same)
			continue
		exact[p] = i
		var c := Vector3i(floori(p.x * inv), floori(p.y * inv), floori(p.z * inv))
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for dz in range(-1, 2):
					var cell := c + Vector3i(dx, dy, dz)
					if grid.has(cell):
						for j: int in grid[cell]:
							if g.positions[j].distance_to(p) <= tolerance:
								union.call(i, j)
								break
		if not grid.has(c):
			grid[c] = PackedInt32Array()
		var arr: PackedInt32Array = grid[c]
		arr.append(i)
		grid[c] = arr
	var by_root := {}
	var parts: Array[ShatterGeometry] = []
	for t in g.triangle_count():
		var root: int = find.call(t * 3)
		if not by_root.has(root):
			by_root[root] = parts.size()
			parts.append(g.make_empty_like())
		parts[by_root[root]].copy_triangle(g, t)
	return parts


## Main-thread version of [method compute_partial] that reads the mesh and
## returns {"data": FractureData, "remaining": ShatterGeometry or null}.
static func build_partial(mesh: Mesh, impact_point: Vector3, radius: float, count: int,
		random_seed: int, uv_scale := 1.0) -> Dictionary:
	var res := compute_partial(ShatterGeometry.from_mesh(mesh), impact_point, radius, count, random_seed, uv_scale)
	var cells: Array[ShatterGeometry] = res["cells"]
	return {"data": from_cells(mesh, cells), "remaining": res["remaining"]}


## Turns cells from [method compute_cells] into fragment meshes (main thread).
static func from_cells(mesh: Mesh, cells: Array[ShatterGeometry]) -> FractureData:
	return from_prepared(mesh, prepare_cells(cells))


## Everything for building the fragment meshes that can run on a worker
## thread (with the native kernel: vertex/index/tangent arrays; otherwise the
## cells are passed through and the work happens in [method from_prepared]).
static func prepare_cells(cells: Array[ShatterGeometry]) -> Dictionary:
	if native_available():
		var dicts: Array = []
		for c in cells:
			dicts.append(c.to_dict())
		return {"native": ClassDB.class_call_static(&"ShatterKernel", &"prepare_fragments", dicts)}
	return {"cells": cells}


## Main-thread part: creates the ArrayMesh resources.
static func from_prepared(mesh: Mesh, prepared: Dictionary) -> FractureData:
	var data := FractureData.new()
	data.source_mesh = mesh
	if prepared.has("native"):
		for f: Dictionary in prepared["native"]:
			var m := ArrayMesh.new()
			for arrays: Array in f["surfaces"]:
				m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			var ids: PackedInt32Array = f["interior_ids"]
			if not ids.is_empty():
				m.set_meta(ShatterGeometry.INTERIOR_META, ids)
			data.meshes.append(m)
			data.surface_maps.append(f["surface_map"])
			data.offsets.append(f["offset"])
			data.volumes.append(f["volume"])
			data.hulls.append(f["hull"])
		return data
	var cells: Array[ShatterGeometry] = prepared["cells"]
	for cell in cells:
		var volume := cell.get_volume()
		if volume <= 1e-9:
			continue
		var center := cell.get_centroid()
		var local := cell.translated(-center)
		data.meshes.append(local.to_array_mesh())
		data.surface_maps.append(local.get_output_surface_map())
		data.offsets.append(center)
		data.volumes.append(volume)
		data.hulls.append(_hull_points(local))
	return data


## Compound collision hulls for every fragment [method from_prepared] makes
## from [param cells] (same order). Pure geometry, safe on worker threads.
static func compound_hulls(cells: Array[ShatterGeometry]) -> Array:
	var out: Array = []
	for cell in cells:
		if cell.get_volume() <= 1e-9:
			continue
		out.append(compound_hull_of(cell.translated(-cell.get_centroid())))
	return out


## Several convex hulls approximating a concave piece ([] if it is convex
## enough for one hull). [param geom] must be centred like the fragment mesh.
static func compound_hull_of(geom: ShatterGeometry, parts := 8) -> Array:
	if geom.triangle_count() < 8 or geom.is_roughly_convex():
		return []
	var sub := compute_cells(geom, parts, 4242, 1.0, Vector3.INF, 0.0, 0.0, 0.0, 0.8)
	if sub.size() < 2:
		return []
	var hulls: Array = []
	for c in sub:
		hulls.append(_hull_points(c))
	return hulls


static func _hull_points(geom: ShatterGeometry) -> PackedVector3Array:
	# Deduplicate; the physics engine builds the actual hull.
	var seen := {}
	var pts := PackedVector3Array()
	for p in geom.positions:
		var k := ShatterSlicer._weld_key(p)
		if not seen.has(k):
			seen[k] = true
			pts.append(p)
	return pts
