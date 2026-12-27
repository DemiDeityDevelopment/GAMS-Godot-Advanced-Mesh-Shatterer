@tool
class_name GAMSFractureData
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
## Collision shapes per piece and scale, built on first use and shared by all
## pieces made from this fracture (not saved).
var shape_cache := {}


## Use the native C++ kernel (mesh_shatterer.gdextension) when it is
## loaded. Falls back to the GDScript implementation otherwise.
static var use_native := true


static func native_available() -> bool:
	return use_native and ClassDB.class_exists(&"GAMSShatterKernel")


func get_fragment_count() -> int:
	return meshes.size()


## Fractures [param mesh] into roughly [param count] pieces (main thread).
## [param count_variance] randomly varies the count by up to that fraction
## (0.25 = +-25%). See [method GAMSVoronoiFracture.generate_seeds] for the rest.
static func build(mesh: Mesh, count: int, random_seed: int, uv_scale := 1.0,
		impact_point := Vector3.INF, impact_bias := 0.0, impact_radius := 0.0,
		count_variance := 0.0, uniformity := 0.0) -> GAMSFractureData:
	var cells := compute_cells(GAMSShatterGeometry.from_mesh(mesh), count, random_seed, uv_scale,
			impact_point, impact_bias, impact_radius, count_variance, uniformity)
	return from_cells(mesh, cells)


## The expensive part of [method build]: pure geometry, safe on worker threads.
## Reading the mesh ([method GAMSShatterGeometry.from_mesh]) and creating the
## resources ([method from_cells]) touch the RenderingServer and must stay on
## the main thread, otherwise waiting for the task can deadlock.
static func compute_cells(geom: GAMSShatterGeometry, count: int, random_seed: int, uv_scale := 1.0,
		impact_point := Vector3.INF, impact_bias := 0.0, impact_radius := 0.0,
		count_variance := 0.0, uniformity := 0.0) -> Array[GAMSShatterGeometry]:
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
	var seeds := GAMSVoronoiFracture.generate_seeds(geom.get_aabb(), count, rng,
			impact_point, impact_bias, impact_radius, uniformity)
	return cells_from_seeds(geom, seeds, uv_scale)


## Voronoi cells of [param seeds] (native kernel when possible).
static func cells_from_seeds(geom: GAMSShatterGeometry, seeds: PackedVector3Array, uv_scale := 1.0) -> Array[GAMSShatterGeometry]:
	if native_available() and not geom.open_surface:
		var dicts: Array = ClassDB.class_call_static(&"GAMSShatterKernel", &"fracture", geom.to_dict(), seeds, uv_scale)
		var cells: Array[GAMSShatterGeometry] = []
		for d: Dictionary in dicts:
			cells.append(GAMSShatterGeometry.from_dict(d))
		return cells
	return GAMSVoronoiFracture.fracture(geom, seeds, uv_scale)


## Breaks only the region within [param radius] of [param impact_point]
## (local space) into [param count] pieces. Pure geometry, safe on worker
## threads. Returns {"cells": Array[GAMSShatterGeometry] broken-off pieces,
## "remaining": GAMSShatterGeometry that stays intact, or null}.
## Support: [param height_axis] maps a local point to its world height
## (height = height_axis.dot(p), up to a constant). Parts whose lowest point is
## above [param anchor_y] (the lowest height of the intact mesh) have lost their
## support and fall off. NAN = keep the biggest part. [param simplify] merges
## flat regions of what stays (off for dented, subdivided meshes).
static func compute_partial(geom: GAMSShatterGeometry, impact_point: Vector3, radius: float,
		count: int, random_seed: int, uv_scale := 1.0, anchor_y := NAN,
		height_axis := Vector3.UP, simplify := true, regions: Array[AABB] = []) -> Dictionary:
	if geom.is_empty():
		return {"cells": [] as Array[GAMSShatterGeometry], "remaining": null}
	# (The native kernel knows only the ground; anchor regions use this path.)
	if native_available() and regions.is_empty():
		var nres: Dictionary = ClassDB.class_call_static(&"GAMSShatterKernel", &"compute_partial",
				geom.to_dict(), impact_point, radius, count, random_seed, uv_scale, anchor_y, height_axis, simplify)
		var ncells: Array[GAMSShatterGeometry] = []
		for d: Dictionary in nres["cells"]:
			ncells.append(GAMSShatterGeometry.from_dict(d))
		var nrem: Variant = nres["remaining"]
		return {"cells": ncells, "remaining": GAMSShatterGeometry.from_dict(nrem) if nrem != null else null}
	var rng := RandomNumberGenerator.new()
	if random_seed != 0:
		rng.seed = random_seed
	else:
		rng.randomize()
	var outer := maxi(4, ceili(count * 0.6))
	var sp := GAMSVoronoiFracture.generate_partial_seeds(geom.get_aabb(), impact_point, radius,
			maxi(1, count), outer, rng)
	var crop := AABB(impact_point, Vector3.ZERO).grow(radius * 2.5)
	var res := GAMSVoronoiFracture.fracture_partial(geom, sp[0], sp[1], uv_scale, crop)
	var cells: Array[GAMSShatterGeometry] = res[0]
	var remaining: GAMSShatterGeometry = res[1]
	if remaining != null:
		remaining.weld()
		# Parts that lost their support fall off as fragments.
		var parts := split_components(remaining)
		var kept := _pick_supported(parts, cells, anchor_y, height_axis, regions)
		if kept == null:
			return {"cells": cells, "remaining": null}
		# Without this the intact part gains many triangles with every hit.
		remaining = GAMSShatterSimplify.merge_coplanar(kept, crop) if simplify else kept
		remaining.weld()
	return {"cells": cells, "remaining": remaining}


## [method compute_cells] with stretched pieces: [param grain] < 1 on an axis
## makes the pieces longer along it (the Voronoi metric is scaled).
static func compute_cells_grained(geom: GAMSShatterGeometry, grain: Vector3, count: int, random_seed: int,
		uv_scale := 1.0, impact_point := Vector3.INF, impact_bias := 0.0, impact_radius := 0.0,
		count_variance := 0.0, uniformity := 0.0) -> Array[GAMSShatterGeometry]:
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
static func support_graph(data: GAMSFractureData, height_axis: Vector3, anchor: float, tol: float,
		regions: Array[AABB] = [], face_contacts := false) -> Dictionary:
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
		var held := low <= anchor + tol
		if not held and not regions.is_empty():
			var pts := PackedVector3Array()
			for p in data.hulls[i]:
				pts.append(p + data.offsets[i])
			held = points_in_regions(pts, regions, tol)
		anchored[i] = 1 if held else 0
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
	var linked := {}
	for key: Vector2i in shared:
		# A shared face, not just a shared edge.
		if GAMSShatterableMesh3D._spans_area(shared[key], 2e-3):
			neighbors[key.x].append(key.y)
			neighbors[key.y].append(key.x)
			linked[key] = true
	if not face_contacts:
		return {"neighbors": neighbors, "anchored": anchored}
	# Pieces cut with straight planes (bricks, slabs) touch on part of a
	# face without sharing corners (the brick above sits across two below):
	# link boxes that touch over an area.
	var boxes: Array[AABB] = []
	for i in n:
		var box := AABB(data.offsets[i], Vector3.ZERO)
		for p in data.hulls[i]:
			box = box.expand(p + data.offsets[i])
		boxes.append(box)
	var gap := maxf(tol * 3.0, 1e-4)
	for i in n:
		var a := boxes[i].grow(gap)
		for j in range(i + 1, n):
			if linked.has(Vector2i(i, j)) or not a.intersects(boxes[j]):
				continue
			var touch := a.intersection(boxes[j].grow(gap))
			var sz := touch.size
			var dims := [sz.x, sz.y, sz.z]
			dims.sort()
			var smallest := minf(boxes[i].size[boxes[i].size.min_axis_index()], boxes[j].size[boxes[j].size.min_axis_index()])
			# Thin contact (a face) over a real area, not a corner or an edge.
			if dims[0] <= gap * 4.0 and dims[1] >= smallest * 0.15 and dims[2] >= smallest * 0.15:
				neighbors[i].append(j)
				neighbors[j].append(i)
	return {"neighbors": neighbors, "anchored": anchored}


## Cuts a closed mesh in two along [param plane]. Returns [behind, in front];
## an entry is null if the plane misses that side. Safe on worker threads.
static func slice_geometry(geom: GAMSShatterGeometry, plane: Plane, uv_scale := 1.0) -> Array:
	if geom.open_surface:
		# Open surfaces: cut without closing the cut.
		var b := GAMSShatterSlicer.clip(geom, plane, uv_scale, -1, false)
		var f := GAMSShatterSlicer.clip(geom, Plane(-plane.normal, -plane.d), uv_scale, -1, false)
		return [null if b.is_empty() else b, null if f.is_empty() else f]
	if native_available():
		var r: Array = ClassDB.class_call_static(&"GAMSShatterKernel", &"slice", geom.to_dict(), plane, uv_scale)
		return [GAMSShatterGeometry.from_dict(r[0]) if r[0] != null else null,
				GAMSShatterGeometry.from_dict(r[1]) if r[1] != null else null]
	var behind := GAMSShatterSlicer.clip(geom, plane, uv_scale)
	var front := GAMSShatterSlicer.clip(geom, Plane(-plane.normal, -plane.d), uv_scale)
	return [null if behind.is_empty() else behind, null if front.is_empty() else front]


## Brick pieces: [param geom] cut into rows along Y, every row into bricks
## along X (every other row shifted by half a brick) and, with cells.z > 1,
## into layers along Z. Straight cuts, so the pieces are real boxes (Voronoi
## cells of shifted rows would be hexagons). [param cell_size] > 0: bricks
## are cell_size high and twice as long. [param jitter] moves the cuts by up
## to that share of a brick, [param rotation] (degrees) turns the layout.
## Pure geometry, safe on worker threads.
static func cells_from_bricks(geom: GAMSShatterGeometry, cells: Vector3i, cell_size: float, jitter: float,
		rotation: Vector3, seed_value: int, uv_scale := 1.0, frame := AABB()) -> Array[GAMSShatterGeometry]:
	var rng := RandomNumberGenerator.new()
	if seed_value != 0:
		rng.seed = seed_value
	else:
		rng.randomize()
	var rot := Basis.from_euler(rotation * (PI / 180.0))
	var axes: Array[Vector3] = [rot.x, rot.y, rot.z]
	# [param frame]: the box the layout is laid out in (the original mesh's,
	# so cut-off parts get the same bricks); empty = this geometry's own box.
	var box := frame if frame.has_volume() else geom.get_aabb()
	var lo := Vector3(INF, INF, INF)
	var hi := -lo
	for k in 8:
		var p := box.get_endpoint(k)
		for a in 3:
			var d := axes[a].dot(p)
			lo[a] = minf(lo[a], d)
			hi[a] = maxf(hi[a], d)
	var ext := hi - lo
	var n := Vector3i(maxi(1, cells.x), maxi(1, cells.y), maxi(1, cells.z))
	var size := Vector3(ext.x / n.x, ext.y / n.y, ext.z / n.z)
	if cell_size > 0.0:
		size = Vector3(cell_size * 2.0, cell_size, ext.z / n.z)
		n = Vector3i(maxi(1, ceili(ext.x / size.x)), maxi(1, ceili(ext.y / size.y)), n.z)
	var rows := _cut_along(geom, axes[1], lo.y, size.y, n.y, 0.0, jitter, rng, uv_scale)
	var out: Array[GAMSShatterGeometry] = []
	for r in rows.size():
		var shift := 0.5 if r % 2 == 1 else 0.0
		var bricks := _cut_along(rows[r], axes[0], lo.x, size.x, n.x + (1 if shift > 0.0 else 0), shift, jitter, rng, uv_scale)
		for b in bricks:
			for layer in _cut_along(b, axes[2], lo.z, size.z, n.z, 0.0, jitter, rng, uv_scale):
				out.append_array(split_components(layer))
	return out


# Cuts [param geom] with planes along [param axis] every [param step] from
# [param start] (shifted by [param shift] steps); returns the pieces in order.
static func _cut_along(geom: GAMSShatterGeometry, axis: Vector3, start: float, step: float, count: int, shift: float,
		jitter: float, rng: RandomNumberGenerator, uv_scale: float) -> Array[GAMSShatterGeometry]:
	var out: Array[GAMSShatterGeometry] = []
	var rest := geom
	for i in range(1, count):
		var at := start + (i - shift) * step
		if jitter > 0.0:
			at += rng.randf_range(-0.5, 0.5) * step * jitter * 0.8
		var halves := slice_geometry(rest, Plane(axis, at), uv_scale)
		if halves[0] != null and not (halves[0] as GAMSShatterGeometry).is_empty():
			out.append(halves[0])
		if halves[1] == null or (halves[1] as GAMSShatterGeometry).is_empty():
			return out
		rest = halves[1]
	out.append(rest)
	return out


## Splits [param parts] into what stays (returned, merged) and what falls
## (appended to [param cells]). Returns null if nothing stays.
static func _pick_supported(parts: Array[GAMSShatterGeometry], cells: Array[GAMSShatterGeometry], anchor_y: float,
		height_axis := Vector3.UP, regions: Array[AABB] = []) -> GAMSShatterGeometry:
	var stays: Array[bool] = []
	var any := false
	if not is_nan(anchor_y) or not regions.is_empty():
		for part in parts:
			var tol := maxf(1e-4, part.get_aabb().size.length() * 1e-3)
			var ok := is_supported(part, anchor_y, height_axis, regions, tol)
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
	var kept: GAMSShatterGeometry = null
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


## True if [param g] is held: it reaches down to [param anchor_y] (the
## ground; NAN = no ground) or touches one of [param regions] (anchor boxes,
## mesh space).
static func is_supported(g: GAMSShatterGeometry, anchor_y: float, height_axis: Vector3, regions: Array[AABB],
		tol: float) -> bool:
	if not is_nan(anchor_y) and lowest_height(g, height_axis) <= anchor_y + tol:
		return true
	return not regions.is_empty() and points_in_regions(g.positions, regions, tol)


## [method is_supported] for a set of points (e.g. a piece's hull).
static func points_supported(pts: PackedVector3Array, anchor_y: float, height_axis: Vector3, regions: Array[AABB],
		tol: float) -> bool:
	if not is_nan(anchor_y):
		var low := INF
		for p in pts:
			low = minf(low, height_axis.dot(p))
		if low <= anchor_y + tol:
			return true
	return not regions.is_empty() and points_in_regions(pts, regions, tol)


## True if any point lies in one of the boxes (grown by [param tol]).
static func points_in_regions(pts: PackedVector3Array, regions: Array[AABB], tol: float) -> bool:
	for r in regions:
		var g := r.grow(tol)
		for p in pts:
			if g.has_point(p):
				return true
	return false


## Lowest point of [param g] along [param height_axis] (see compute_partial).
static func lowest_height(g: GAMSShatterGeometry, height_axis: Vector3) -> float:
	var low := INF
	for p in g.positions:
		low = minf(low, height_axis.dot(p))
	return low


## A closed piece with real volume (not a sheet or an inside-out shell).
static func _is_solid(g: GAMSShatterGeometry) -> bool:
	if g.open_surface:
		return g.get_area() > 1e-6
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
static func split_components(g: GAMSShatterGeometry, tolerance := 1e-4) -> Array[GAMSShatterGeometry]:
	var parts := _split_raw(g, tolerance)
	if parts.size() < 2 or g.open_surface:
		return parts
	# A shell facing inwards (negative volume) is the inside of a pocket or
	# tunnel that only touches the rest at T-junctions (no shared corner):
	# alone it would be an inside-out piece and leave a hole in the rest.
	# It goes back to the piece around it.
	var kept: Array[GAMSShatterGeometry] = []
	var inward: Array[GAMSShatterGeometry] = []
	for part in parts:
		if part.get_volume() < 0.0:
			inward.append(part)
		else:
			kept.append(part)
	if inward.is_empty() or kept.is_empty():
		return parts
	for shell in inward:
		var sb := shell.get_aabb()
		var best: GAMSShatterGeometry = null
		var best_score := -1.0
		for k in kept:
			var kb := k.get_aabb().grow(tolerance * 10.0)
			if not kb.intersects(sb.grow(tolerance * 10.0)):
				continue
			var score := kb.intersection(sb.grow(tolerance * 10.0)).get_volume() + (1.0 if kb.encloses(sb) else 0.0)
			if score > best_score:
				best_score = score
				best = k
		if best == null:
			continue # nothing around it: dropped
		for t in shell.triangle_count():
			best.copy_triangle(shell, t)
	return kept


static func _split_raw(g: GAMSShatterGeometry, tolerance := 1e-4) -> Array[GAMSShatterGeometry]:
	if native_available():
		var native_parts: Array[GAMSShatterGeometry] = []
		for d: Dictionary in ClassDB.class_call_static(&"GAMSShatterKernel", &"split_parts", g.to_dict(), tolerance):
			var part := GAMSShatterGeometry.from_dict(d)
			part.open_surface = g.open_surface
			native_parts.append(part)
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
	var parts: Array[GAMSShatterGeometry] = []
	for t in g.triangle_count():
		var root: int = find.call(t * 3)
		if not by_root.has(root):
			by_root[root] = parts.size()
			parts.append(g.make_empty_like())
		parts[by_root[root]].copy_triangle(g, t)
	return parts


## Main-thread version of [method compute_partial] that reads the mesh and
## returns {"data": GAMSFractureData, "remaining": GAMSShatterGeometry or null}.
static func build_partial(mesh: Mesh, impact_point: Vector3, radius: float, count: int,
		random_seed: int, uv_scale := 1.0) -> Dictionary:
	var res := compute_partial(GAMSShatterGeometry.from_mesh(mesh), impact_point, radius, count, random_seed, uv_scale)
	var cells: Array[GAMSShatterGeometry] = res["cells"]
	return {"data": from_cells(mesh, cells), "remaining": res["remaining"]}


## Turns cells from [method compute_cells] into fragment meshes (main thread).
static func from_cells(mesh: Mesh, cells: Array[GAMSShatterGeometry], repair := true) -> GAMSFractureData:
	return from_prepared(mesh, prepare_cells(cells, repair))


## Everything for building the fragment meshes that can run on a worker
## thread (with the native kernel: vertex/index/tangent arrays; otherwise the
## cells are passed through and the work happens in [method from_prepared]).
## Pieces made watertight before they become meshes (option of
## [member GAMSShatterableMesh3D.repair_pieces]); counts for profiling.
static var repair_stats := {"pieces": 0, "holes_filled": 0, "usec": 0}


## Welds, repairs T-junctions and closes holes in every piece (closed meshes).
static func repair_cells(cells: Array[GAMSShatterGeometry]) -> void:
	var t0 := Time.get_ticks_usec()
	var holes := 0
	for c in cells:
		var tol := maxf(1e-6, c.get_aabb().size.length() * 2e-5)
		holes += c.repair_watertight(tol, true)
	repair_stats["pieces"] = int(repair_stats["pieces"]) + cells.size()
	repair_stats["holes_filled"] = int(repair_stats["holes_filled"]) + holes
	repair_stats["usec"] = int(repair_stats["usec"]) + Time.get_ticks_usec() - t0


static func prepare_cells(cells: Array[GAMSShatterGeometry], repair := true) -> Dictionary:
	if repair:
		repair_cells(cells)
	if native_available() and not cells.any(func(c: GAMSShatterGeometry) -> bool: return c.open_surface):
		var dicts: Array = []
		for c in cells:
			dicts.append(c.to_dict())
		return {"native": ClassDB.class_call_static(&"GAMSShatterKernel", &"prepare_fragments", dicts)}
	return {"cells": cells}


## Main-thread part: creates the ArrayMesh resources.
static func from_prepared(mesh: Mesh, prepared: Dictionary) -> GAMSFractureData:
	var data := GAMSFractureData.new()
	data.source_mesh = mesh
	if prepared.has("native"):
		for f: Dictionary in prepared["native"]:
			var m := ArrayMesh.new()
			for arrays: Array in f["surfaces"]:
				m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			var ids: PackedInt32Array = f["interior_ids"]
			if not ids.is_empty():
				m.set_meta(GAMSShatterGeometry.INTERIOR_META, ids)
			# (Only closed pieces take the native path.) Without the mark the
			# piece is judged by its open edges the next time it is cut, and
			# its T-junctions can make it look like an open surface: then it
			# gets no caps and every further cut leaves a hole.
			m.set_meta(GAMSShatterGeometry.OPEN_META, false)
			data.meshes.append(m)
			data.surface_maps.append(f["surface_map"])
			data.offsets.append(f["offset"])
			data.volumes.append(f["volume"])
			data.hulls.append(f["hull"])
		return data
	var cells: Array[GAMSShatterGeometry] = prepared["cells"]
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
static func compound_hulls(cells: Array[GAMSShatterGeometry]) -> Array:
	var out: Array = []
	for cell in cells:
		if cell.get_volume() <= 1e-9:
			continue
		out.append(compound_hull_of(cell.translated(-cell.get_centroid())))
	return out


## Several convex hulls approximating a concave piece ([] if it is convex
## enough for one hull). [param geom] must be centred like the fragment mesh.
static func compound_hull_of(geom: GAMSShatterGeometry, parts := 8) -> Array:
	if geom.triangle_count() < 8 or geom.is_roughly_convex():
		return []
	if native_available() and ClassDB.class_has_method(&"GAMSShatterKernel", &"compound_hulls"):
		# The corners grouped by the nearest seed: far cheaper than cutting
		# the cells (pieces of a notched wall have thousands of triangles).
		var rng := RandomNumberGenerator.new()
		rng.seed = 4242
		var seeds := GAMSVoronoiFracture.generate_seeds(geom.get_aabb(), parts, rng, Vector3.INF, 0.0, 0.0, 0.8)
		return ClassDB.class_call_static(&"GAMSShatterKernel", &"compound_hulls", geom.positions, seeds)
	var sub := compute_cells(geom, parts, 4242, 1.0, Vector3.INF, 0.0, 0.0, 0.0, 0.8)
	if sub.size() < 2:
		return []
	var hulls: Array = []
	for c in sub:
		hulls.append(_hull_points(c))
	return hulls


static func _hull_points(geom: GAMSShatterGeometry) -> PackedVector3Array:
	# Deduplicate; the physics engine builds the actual hull.
	var seen := {}
	var pts := PackedVector3Array()
	for p in geom.positions:
		var k := GAMSShatterSlicer._weld_key(p)
		if not seen.has(k):
			seen[k] = true
			pts.append(p)
	return reduce_hull(pts)


## Keeps only the points that stick out furthest in one of ~160 directions,
## so a collision hull has at most that many corners (the physics engine
## builds hulls from every point it gets; that is slow with hundreds).
static func reduce_hull(pts: PackedVector3Array) -> PackedVector3Array:
	if pts.size() <= 64:
		return pts
	if native_available() and ClassDB.class_has_method(&"GAMSShatterKernel", &"reduce_hull"):
		return ClassDB.class_call_static(&"GAMSShatterKernel", &"reduce_hull", pts)
	var c := Vector3.ZERO
	for p in pts:
		c += p
	c /= pts.size()
	var pick := {}
	for d in _hull_dirs():
		var best := 0
		var best_d := -INF
		for i in pts.size():
			var v := (pts[i] - c).dot(d)
			if v > best_d:
				best_d = v
				best = i
		pick[best] = true
	var out := PackedVector3Array()
	for i: int in pick:
		out.append(pts[i])
	return out


static var _dirs := PackedVector3Array()


static func _hull_dirs() -> PackedVector3Array:
	if _dirs.is_empty():
		var n := 162
		var golden := PI * (3.0 - sqrt(5.0))
		for i in n:
			var y := 1.0 - (i + 0.5) * 2.0 / n
			var r := sqrt(maxf(0.0, 1.0 - y * y))
			_dirs.append(Vector3(cos(golden * i) * r, y, sin(golden * i) * r))
	return _dirs
