@tool
class_name GAMSShatterGeometry
extends RefCounted
## Triangle soup used internally by the fracturing pipeline.
##
## Every triangle owns three consecutive entries in [member positions],
## [member normals] and [member uvs], and one entry in [member surfaces].
## Surface indices refer to the source mesh's surfaces; the value
## [member interior_surface] marks faces created by cuts.

var positions := PackedVector3Array()
var normals := PackedVector3Array()
var uvs := PackedVector2Array()
var surfaces := PackedInt32Array()
## One per triangle: which cut created it. -1 for original surface faces,
## otherwise a caller-defined id (Voronoi uses the seed pair, see
## [method GAMSVoronoiFracture.pair_tag]).
var tags := PackedInt32Array()

## Number of surfaces of the source mesh. Cut faces use this index.
var interior_surface := 0
## Sign of dot(cross(b - a, c - a), normal) for front faces of the source mesh.
## Godot uses clockwise front faces, so this is usually -1.
var winding_sign := -1.0
## True for open surfaces without volume (a leaf, a cloth, a Möbius strip):
## cuts are not capped, and the volume is the area times [member SHELL_THICKNESS].
var open_surface := false

## Assumed thickness of open surfaces, for weight and similar.
static var SHELL_THICKNESS := 0.02
## Mesh meta caching whether a mesh is an open surface.
const OPEN_META := &"mesh_shatterer_open_surface"


func triangle_count() -> int:
	return surfaces.size()


func is_empty() -> bool:
	return surfaces.is_empty()


## Creates an empty geometry that shares this one's metadata.
func make_empty_like() -> GAMSShatterGeometry:
	var g := GAMSShatterGeometry.new()
	g.interior_surface = interior_surface
	g.winding_sign = winding_sign
	g.open_surface = open_surface
	return g


## A copy of this geometry.
func duplicate_geometry() -> GAMSShatterGeometry:
	var g := make_empty_like()
	g.positions = positions.duplicate()
	g.normals = normals.duplicate()
	g.uvs = uvs.duplicate()
	g.surfaces = surfaces.duplicate()
	g.tags = tags.duplicate()
	return g


## Surface area.
func get_area() -> float:
	var a := 0.0
	for i in range(0, positions.size(), 3):
		a += (positions[i + 1] - positions[i]).cross(positions[i + 2] - positions[i]).length()
	return a * 0.5


## False if the surface has borders (edges used by only one triangle).
## A few stray edges (float noise at seams) are tolerated.
func is_closed() -> bool:
	var count := {}
	for t in triangle_count():
		for k in 3:
			var a := GAMSShatterSlicer._weld_key(positions[t * 3 + k])
			var b := GAMSShatterSlicer._weld_key(positions[t * 3 + (k + 1) % 3])
			var key := [a, b] if a < b else [b, a]
			count[key] = int(count.get(key, 0)) + 1
	var open := 0
	for key: Array in count:
		if int(count[key]) == 1:
			open += 1
	if open <= maxi(2, count.size() / 200):
		return true
	if open > count.size() / 10:
		return false # a real border (a leaf, a strip)
	# Border edges can also be T-junctions of a closed mesh (after notches).
	# A real open surface encloses (almost) no volume.
	var v := 0.0
	for i in range(0, positions.size(), 3):
		v += positions[i].dot(positions[i + 1].cross(positions[i + 2]))
	v = absf(v / 6.0)
	return v > get_area() * get_aabb().get_shortest_axis_size() * 0.05


func add_triangle(p0: Vector3, p1: Vector3, p2: Vector3,
		n0: Vector3, n1: Vector3, n2: Vector3,
		uv0: Vector2, uv1: Vector2, uv2: Vector2, surface: int, tag := -1) -> void:
	positions.append(p0)
	positions.append(p1)
	positions.append(p2)
	normals.append(n0)
	normals.append(n1)
	normals.append(n2)
	uvs.append(uv0)
	uvs.append(uv1)
	uvs.append(uv2)
	surfaces.append(surface)
	tags.append(tag)


## Splits triangles whose edges have other triangles' corners lying on them
## (T-junctions, left by merging flat regions). Cuts through such a soup can't
## close their cap polygons and leave holes; after this every edge meets
## matching edges again. Returns the number of triangles that were split.
## [param region] (optional): only triangles touching this box are checked
## (where the last cut or break happened).
## Removes slivers: triangles thinner than [param tol] (corners on one line).
## They cover nothing, but every corner along their line would split them
## again and again.
## Triangles lower than this many tolerances count as slivers.
static var _SLIVER_HEIGHT := 1.0


func _drop_slivers(tol: float) -> void:
	var keep: PackedInt32Array = []
	for t in triangle_count():
		var a := positions[t * 3]
		var b := positions[t * 3 + 1]
		var c := positions[t * 3 + 2]
		var longest := maxf(a.distance_to(b), maxf(b.distance_to(c), c.distance_to(a)))
		# (Height under a few tolerances: invisible, but the T-junction fix
		# would pick its corners up on its neighbours' edges again and again.)
		if longest > tol and (b - a).cross(c - a).length() > longest * tol * _SLIVER_HEIGHT:
			keep.append(t)
	if keep.size() == triangle_count():
		return
	var out := make_empty_like()
	for t in keep:
		out.copy_triangle(self, t)
	positions = out.positions
	normals = out.normals
	uvs = out.uvs
	surfaces = out.surfaces
	tags = out.tags


func fix_t_junctions(tol := 1e-5, region := AABB()) -> int:
	var count := triangle_count()
	if count == 0:
		return 0
	if _native_repair():
		var before := count
		_take(ClassDB.class_call_static(&"GAMSShatterKernel", &"repair_geometry", to_dict(), tol, region, false))
		return triangle_count() - before
	_drop_slivers(tol)
	count = triangle_count()
	if count == 0:
		return 0
	var limited := region.has_volume()
	if limited:
		region = region.grow(tol * 10.0)
	# Flat slivers (lower than the tolerance) only stitch T-junctions shut;
	# the split below does that properly, and with both the result would
	# cover those edges twice.
	var kept := make_empty_like()
	var dropped := false
	for t in count:
		var a0 := positions[t * 3]
		var a1 := positions[t * 3 + 1]
		var a2 := positions[t * 3 + 2]
		var longest := maxf(a0.distance_to(a1), maxf(a1.distance_to(a2), a2.distance_to(a0)))
		var inside := not limited or region.has_point(a0) or region.has_point(a1) or region.has_point(a2)
		if inside and longest > 0.0 and (a1 - a0).cross(a2 - a0).length() < longest * tol:
			dropped = true
			continue
		kept.copy_triangle(self, t)
	if dropped:
		positions = kept.positions
		normals = kept.normals
		uvs = kept.uvs
		surfaces = kept.surfaces
		tags = kept.tags
		count = triangle_count()
		if count == 0:
			return 0
	# Unique corners in a grid of cells about two edges long.
	var edge_sum := 0.0
	for t in count:
		edge_sum += positions[t * 3].distance_to(positions[t * 3 + 1])
	# (Not much finer than 1/48 of the shape, so long edges stay cheap.)
	var cell := maxf(maxf(edge_sum / count * 2.0, get_aabb().size.length() / 48.0), tol * 100.0)
	var grid := {}
	var seen := {}
	for p in positions:
		if limited and not region.has_point(p):
			continue
		var key := Vector3i((p / tol).round())
		if seen.has(key):
			continue
		seen[key] = true
		var g := Vector3i((p / cell).floor())
		var bucket: Array = grid.get(g, [])
		if bucket.is_empty():
			grid[g] = bucket
		bucket.append(p)
	var out := make_empty_like()
	var split := 0
	for t in count:
		var corners := [positions[t * 3], positions[t * 3 + 1], positions[t * 3 + 2]]
		if limited:
			var tb := AABB(corners[0], Vector3.ZERO).expand(corners[1]).expand(corners[2])
			if not tb.intersects(region):
				out.copy_triangle(self, t)
				continue
		var on_edge: Array = [[], [], []]
		var any := false
		for e in 3:
			var a: Vector3 = corners[e]
			var b: Vector3 = corners[(e + 1) % 3]
			var ab := b - a
			var len2 := ab.length_squared()
			if len2 < tol * tol:
				continue
			# Walk along the edge and look in the cells around it.
			# (A point on the edge lies in a cell the edge passes through.)
			# Every point of the edge is within an eighth of a cell (plus the
			# tolerance) of a sample: the corners of that box name all cells
			# it can lie in, also those a diagonal edge only clips.
			var cells := {}
			var steps := maxi(1, ceili(sqrt(len2) / (cell * 0.25)))
			var reach := cell * 0.125 + tol * 2.0
			for k in steps + 1:
				var q := a + ab * (float(k) / steps)
				for dx in [-1.0, 1.0]:
					for dy in [-1.0, 1.0]:
						for dz in [-1.0, 1.0]:
							cells[Vector3i(((q + Vector3(dx, dy, dz) * reach) / cell).floor())] = true
			for g: Vector3i in cells:
				var bucket: Variant = grid.get(g)
				if bucket == null:
					continue
				for p: Vector3 in bucket:
					var s := (p - a).dot(ab) / len2
					if s <= 1e-4 or s >= 1.0 - 1e-4:
						continue
					# (Not more: slivers above the tolerance stay, and their
					# tips are no T-junctions.)
					if (a + ab * s).distance_squared_to(p) <= tol * tol:
						on_edge[e].append([s, p])
						any = true
		if not any:
			out.copy_triangle(self, t)
			continue
		# The triangle's outline with the extra points, split by ear clipping
		# (a fan from the centre or a corner flips small parts of slivers
		# whose extra points lie a hair outside, which leaves folds).
		var loop := PackedVector3Array()
		for e in 3:
			loop.append(corners[e])
			var pts: Array = on_edge[e]
			pts.sort_custom(func(x: Array, y: Array) -> bool: return x[0] < y[0])
			for q: Array in pts:
				if loop[loop.size() - 1].distance_squared_to(q[1]) > tol * tol:
					loop.append(q[1])
		while loop.size() > 3 and loop[loop.size() - 1].distance_squared_to(loop[0]) <= tol * tol:
			loop.remove_at(loop.size() - 1)
		var normal: Vector3 = (corners[1] - corners[0]).cross(corners[2] - corners[0])
		var parts := ear_clip_outline(loop, normal, tol * tol * 1e-3, tol) if loop.size() > 3 else []
		if parts.is_empty():
			out.copy_triangle(self, t)
			continue
		split += 1
		var tag := tags[t] if t < tags.size() else -1
		for tri: Array in parts:
			var p0 := loop[tri[0]]
			var p1 := loop[tri[1]]
			var p2 := loop[tri[2]]
			out.add_triangle(p0, p1, p2, _interp_normal(t, p0), _interp_normal(t, p1), _interp_normal(t, p2),
					_interp_uv(t, p0), _interp_uv(t, p1), _interp_uv(t, p2), surfaces[t], tag)
	positions = out.positions
	normals = out.normals
	uvs = out.uvs
	surfaces = out.surfaces
	tags = out.tags
	return split


## Ear clipping of a flat outline [param loop] (facing [param normal]): index
## triples, or empty if it can't be split cleanly (every point used, nothing
## twice). Ears flatter than [param eps] or lower than [param min_height] are
## not cut, nor ears with another outline point inside or on their edges.
static func ear_clip_outline(loop: PackedVector3Array, normal: Vector3, eps: float, min_height: float) -> Array:
	var n := loop.size()
	if n < 3:
		return []
	var axis := 0
	if absf(normal.y) > absf(normal[axis]):
		axis = 1
	if absf(normal.z) > absf(normal[axis]):
		axis = 2
	var ua := (axis + 1) % 3
	var va := (axis + 2) % 3
	var sgn := 1.0 if normal[axis] > 0.0 else -1.0
	var scale := normal.length() / maxf(1e-30, absf(normal[axis])) # 2D area -> 3D area
	var xs := PackedFloat64Array()
	var ys := PackedFloat64Array()
	for p in loop:
		xs.append(p[ua])
		ys.append(p[va])
	var area2 := func(a: int, b: int, c: int) -> float:
		return sgn * ((xs[b] - xs[a]) * (ys[c] - ys[a]) - (ys[b] - ys[a]) * (xs[c] - xs[a]))
	var len2d := func(a: int, b: int) -> float:
		return sqrt((xs[b] - xs[a]) * (xs[b] - xs[a]) + (ys[b] - ys[a]) * (ys[b] - ys[a]))
	var total := 0.0
	for k in n:
		var k1 := (k + 1) % n
		total += xs[k] * ys[k1] - xs[k1] * ys[k]
	total *= sgn
	if total <= eps:
		return []
	var on := min_height * 0.5 / scale
	var idx: Array[int] = []
	for k in n:
		idx.append(k)
	var out: Array = []
	var sum := 0.0
	while idx.size() > 3:
		var m := idx.size()
		var clipped := false
		for k in m:
			var ia := idx[(k + m - 1) % m]
			var ib := idx[k]
			var ic := idx[(k + 1) % m]
			var a2: float = area2.call(ia, ib, ic)
			if a2 <= eps:
				continue
			var longest := maxf(loop[ia].distance_to(loop[ib]), maxf(loop[ib].distance_to(loop[ic]), loop[ic].distance_to(loop[ia])))
			if a2 * scale < longest * min_height:
				continue
			var lab: float = len2d.call(ia, ib) * on
			var lbc: float = len2d.call(ib, ic) * on
			var lca: float = len2d.call(ic, ia) * on
			var inside := false
			for j in idx:
				if j == ia or j == ib or j == ic:
					continue
				var mh2 := min_height * min_height
				if loop[j].distance_squared_to(loop[ia]) <= mh2 or loop[j].distance_squared_to(loop[ib]) <= mh2 or loop[j].distance_squared_to(loop[ic]) <= mh2:
					continue
				if area2.call(ia, ib, j) > -lab and area2.call(ib, ic, j) > -lbc and area2.call(ic, ia, j) > -lca:
					inside = true
					break
			if inside:
				continue
			out.append([ia, ib, ic])
			sum += a2
			idx.remove_at(k)
			clipped = true
			break
		if not clipped:
			return [] # only straight runs left (or a fold)
	var a3: float = area2.call(idx[0], idx[1], idx[2])
	var lg := maxf(loop[idx[0]].distance_to(loop[idx[1]]), maxf(loop[idx[1]].distance_to(loop[idx[2]]), loop[idx[2]].distance_to(loop[idx[0]])))
	if not (a3 > eps and a3 * scale >= lg * min_height):
		return []
	out.append([idx[0], idx[1], idx[2]])
	sum += a3
	# All of the outline covered, nothing twice.
	return out if absf(sum - total) <= maxf(eps * n, total * 1e-3) else []


## Makes this piece watertight: welds corners closer than [param tol],
## repairs T-junctions and, with [param close_holes] (closed meshes only),
## fills edge loops that only one face uses with interior faces. Returns the
## number of holes that were filled. Worker-safe.
func repair_watertight(tol := 1e-5, close_holes := true, region := AABB()) -> int:
	if open_surface or is_empty():
		return 0
	if _native_repair():
		var d: Dictionary = ClassDB.class_call_static(&"GAMSShatterKernel", &"repair_geometry", to_dict(), tol, region, close_holes)
		_take(d)
		return int(d.get("holes_filled", 0))
	weld(tol)
	fix_t_junctions(tol, region)
	drop_stacked()
	return _close_holes(tol) if close_holes else 0


## Removes triangles on exactly the same three (welded) corners that cancel
## out: a pair facing opposite ways is a wall of no thickness (every edge keeps
## its balance). What is left over after cancelling stays.
func drop_stacked() -> void:
	var groups := {}
	var keys: Array = []
	var signs := PackedInt32Array()
	var count := triangle_count()
	keys.resize(count)
	signs.resize(count)
	var stacked := false
	for t in count:
		var v: Array[Vector3] = [positions[t * 3], positions[t * 3 + 1], positions[t * 3 + 2]]
		var m := 0
		if v[1] < v[m]: m = 1
		if v[2] < v[m]: m = 2
		var a := v[m]
		var b := v[(m + 1) % 3]
		var c := v[(m + 2) % 3]
		var sg := 1
		if c < b:
			var x := b
			b = c
			c = x
			sg = -1
		var k := [a, b, c]
		keys[t] = k
		signs[t] = sg
		var e: PackedInt32Array = groups.get(k, PackedInt32Array([0, 0]))
		e[0 if sg > 0 else 1] += 1
		groups[k] = e
		if e[0] + e[1] > 1:
			stacked = true
	if not stacked:
		return
	# The same face twice in the same direction: as many copies go as all
	# three of its edges have surplus for (see the native version).
	var limit := {}
	var bal := {}
	for k: Array in groups:
		var e0: PackedInt32Array = groups[k]
		if absi(e0[0] - e0[1]) > 1:
			if bal.is_empty():
				for t in count:
					for q in 3:
						var p0 := positions[t * 3 + q]
						var p1 := positions[t * 3 + (q + 1) % 3]
						var ek := [p0, p1] if p0 < p1 else [p1, p0]
						bal[ek] = int(bal.get(ek, 0)) + (1 if p0 < p1 else -1)
			var net0 := e0[0] - e0[1]
			var a0: Vector3 = k[0]
			var b0: Vector3 = k[1] if net0 > 0 else k[2]
			var c0: Vector3 = k[2] if net0 > 0 else k[1]
			var extra := 1 << 30
			for pair in [[a0, b0], [b0, c0], [c0, a0]]:
				var p0: Vector3 = pair[0]
				var p1: Vector3 = pair[1]
				var sur := int(bal.get([p0, p1], 0)) if p0 < p1 else -int(bal.get([p1, p0], 0))
				extra = mini(extra, sur)
			limit[k] = absi(net0) - clampi(extra, 0, absi(net0) - 1)
	var kept := {}
	var out := GAMSShatterGeometry.new()
	out.interior_surface = interior_surface
	out.winding_sign = winding_sign
	for t in count:
		var e: PackedInt32Array = groups[keys[t]]
		if e[0] + e[1] <= 1:
			out.copy_triangle(self, t)
			continue
		var net := e[0] - e[1]
		var have: int = kept.get(keys[t], 0)
		if net != 0 and signs[t] == signi(net) and have < int(limit.get(keys[t], absi(net))):
			kept[keys[t]] = have + 1
			out.copy_triangle(self, t)
	positions = out.positions
	normals = out.normals
	uvs = out.uvs
	surfaces = out.surfaces
	tags = out.tags


static func _native_repair() -> bool:
	return ClassDB.class_exists(&"GAMSShatterKernel") and GAMSFractureData.use_native \
			and ClassDB.class_has_method(&"GAMSShatterKernel", &"repair_geometry")


func _take(d: Dictionary) -> void:
	positions = d["positions"]
	normals = d["normals"]
	uvs = d["uvs"]
	surfaces = d["surfaces"]
	tags = d["tags"]


# Fills loops of edges used by one face only (GDScript version of the
# kernel's repair).
func _close_holes(tol: float) -> int:
	var key := func(p: Vector3) -> Vector3i: return Vector3i((p / tol).round())
	var count := {}
	var where := {}
	for t in triangle_count():
		for e in 3:
			var a := positions[t * 3 + e]
			var b := positions[t * 3 + (e + 1) % 3]
			var ka: Vector3i = key.call(a)
			var kb: Vector3i = key.call(b)
			if ka == kb:
				continue
			where[ka] = a
			where[kb] = b
			var k := [ka, kb]
			count[k] = int(count.get(k, 0)) + 1
	var nxt := {}
	var open := 0
	for k: Array in count:
		var extra: int = count[k] - int(count.get([k[1], k[0]], 0))
		for i in extra:
			var lst: Array = nxt.get(k[1], [])
			if lst.is_empty():
				nxt[k[1]] = lst
			lst.append(k[0])
			open += 1
	if open == 0:
		return 0
	var filled := 0
	for start: Vector3i in nxt.keys():
		while not (nxt[start] as Array).is_empty():
			var loop: Array[Vector3i] = []
			var cur := start
			var closed := false
			for guard in open + 1:
				var lst: Array = nxt.get(cur, [])
				if lst.is_empty():
					break
				var n: Vector3i = lst.pop_back()
				loop.append(cur)
				cur = n
				if cur == start:
					closed = true
					break
			if not closed or loop.size() < 3:
				continue
			# A loop through the same corner twice (two holes touching at a
			# point) is filled as its simple parts: one fan over both would
			# cover the edges to its centre twice.
			var parts: Array = []
			var stack: Array[Vector3i] = []
			var at := {}
			for k in loop:
				if at.has(k):
					var from: int = at[k]
					if stack.size() - from >= 3:
						parts.append(stack.slice(from))
					for r in range(from + 1, stack.size()):
						at.erase(stack[r])
					stack.resize(from + 1)
					continue
				at[k] = stack.size()
				stack.append(k)
			if stack.size() >= 3:
				parts.append(stack)
			for part: Array in parts:
				var centre := Vector3.ZERO
				for k in part:
					centre += where[k]
				centre /= part.size()
				var normal := Vector3.ZERO
				for i in part.size():
					normal += ((where[part[i]] as Vector3) - centre).cross((where[part[(i + 1) % part.size()]] as Vector3) - centre)
				# (The patch faces the loop's way; outward is that times the winding.)
				normal = normal.normalized() * winding_sign if normal.length_squared() > 1e-30 else Vector3.UP
				var au := normal.cross(Vector3.UP if absf(normal.y) < 0.9 else Vector3.RIGHT).normalized()
				var av := normal.cross(au)
				for i in part.size():
					var p0: Vector3 = where[part[i]]
					var p1: Vector3 = where[part[(i + 1) % part.size()]]
					add_triangle(p0, p1, centre, normal, normal, normal,
							Vector2(p0.dot(au), p0.dot(av)), Vector2(p1.dot(au), p1.dot(av)),
							Vector2(centre.dot(au), centre.dot(av)), interior_surface)
			filled += 1
	return filled


func _bary(t: int, p: Vector3) -> Vector3:
	var a := positions[t * 3]
	var b := positions[t * 3 + 1]
	var c := positions[t * 3 + 2]
	var v0 := b - a
	var v1 := c - a
	var v2 := p - a
	var d00 := v0.dot(v0)
	var d01 := v0.dot(v1)
	var d11 := v1.dot(v1)
	var d20 := v2.dot(v0)
	var d21 := v2.dot(v1)
	var den := d00 * d11 - d01 * d01
	if absf(den) < 1e-20:
		return Vector3(1, 0, 0)
	var v := (d11 * d20 - d01 * d21) / den
	var w := (d00 * d21 - d01 * d20) / den
	return Vector3(1.0 - v - w, v, w)


func _interp_normal(t: int, p: Vector3) -> Vector3:
	var w := _bary(t, p)
	var n := normals[t * 3] * w.x + normals[t * 3 + 1] * w.y + normals[t * 3 + 2] * w.z
	return n.normalized() if n.length_squared() > 1e-12 else normals[t * 3]


func _interp_uv(t: int, p: Vector3) -> Vector2:
	var w := _bary(t, p)
	return uvs[t * 3] * w.x + uvs[t * 3 + 1] * w.y + uvs[t * 3 + 2] * w.z


## Appends a single triangle copied from [param src].
func copy_triangle(src: GAMSShatterGeometry, t: int) -> void:
	var i := t * 3
	add_triangle(src.positions[i], src.positions[i + 1], src.positions[i + 2],
			src.normals[i], src.normals[i + 1], src.normals[i + 2],
			src.uvs[i], src.uvs[i + 1], src.uvs[i + 2], src.surfaces[t], src.tags[t])


func get_aabb() -> AABB:
	if positions.is_empty():
		return AABB()
	var box := AABB(positions[0], Vector3.ZERO)
	for p in positions:
		box = box.expand(p)
	return box


## Signed volume of the (closed) triangle soup, positive for a correctly
## wound closed mesh.
func get_volume() -> float:
	if open_surface:
		return get_area() * SHELL_THICKNESS
	var v := 0.0
	for i in range(0, positions.size(), 3):
		v += positions[i].dot(positions[i + 1].cross(positions[i + 2]))
	return v / 6.0 * winding_sign


## Volume centroid. Falls back to the vertex average for open/degenerate soups.
func get_centroid() -> Vector3:
	if open_surface:
		var area_sum := 0.0
		var c := Vector3.ZERO
		for i in range(0, positions.size(), 3):
			var ar := (positions[i + 1] - positions[i]).cross(positions[i + 2] - positions[i]).length()
			area_sum += ar
			c += (positions[i] + positions[i + 1] + positions[i + 2]) * ar / 3.0
		if area_sum > 1e-12:
			return c / area_sum
	var vol := 0.0
	var acc := Vector3.ZERO
	for i in range(0, positions.size(), 3):
		var a := positions[i]
		var b := positions[i + 1]
		var c := positions[i + 2]
		var tv := a.dot(b.cross(c))
		vol += tv
		acc += (a + b + c) * tv
	if absf(vol) > 1e-12:
		return acc / (4.0 * vol)
	var avg := Vector3.ZERO
	for p in positions:
		avg += p
	return avg / maxf(1.0, positions.size())


## Snaps points closer than [param tolerance] onto one position, so later
## cuts see a cleanly connected surface instead of float-noise duplicates.
## Triangles that collapse to a line or point are removed.
func weld(tolerance := 1e-4) -> void:
	if ClassDB.class_exists(&"GAMSShatterKernel") and GAMSFractureData.use_native:
		var w := GAMSShatterGeometry.from_dict(ClassDB.class_call_static(&"GAMSShatterKernel", &"weld_geometry", to_dict(), tolerance))
		positions = w.positions
		normals = w.normals
		uvs = w.uvs
		surfaces = w.surfaces
		tags = w.tags
		return
	var inv := 1.0 / tolerance
	var grid := {}
	var exact := {}
	for i in positions.size():
		var p := positions[i]
		# Fast path: a position seen before maps to the same welded point.
		var known: Variant = exact.get(p)
		if known != null:
			positions[i] = known
			continue
		var c := Vector3i(floori(p.x * inv), floori(p.y * inv), floori(p.z * inv))
		var snapped := false
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for dz in range(-1, 2):
					var cell := c + Vector3i(dx, dy, dz)
					if grid.has(cell):
						var q: Vector3 = grid[cell]
						if q.distance_to(p) <= tolerance:
							positions[i] = q
							exact[p] = q
							snapped = true
							break
				if snapped:
					break
			if snapped:
				break
		if not snapped:
			grid[c] = p
			exact[p] = p
	var out_p := PackedVector3Array()
	var out_n := PackedVector3Array()
	var out_uv := PackedVector2Array()
	var out_s := PackedInt32Array()
	var out_t := PackedInt32Array()
	for t in triangle_count():
		var i := t * 3
		if positions[i] == positions[i + 1] or positions[i + 1] == positions[i + 2] or positions[i] == positions[i + 2]:
			continue
		for k in 3:
			out_p.append(positions[i + k])
			out_n.append(normals[i + k])
			out_uv.append(uvs[i + k])
		out_s.append(surfaces[t])
		out_t.append(tags[t])
	positions = out_p
	normals = out_n
	uvs = out_uv
	surfaces = out_s
	tags = out_t


## Cheap convexity test: checks the planes of up to 96 faces spread over the
## whole surface against all points. False means the shape clearly bulges
## inwards somewhere (e.g. a torus or an arc of one).
func is_roughly_convex(tolerance := 1e-3) -> bool:
	if ClassDB.class_exists(&"GAMSShatterKernel") and GAMSFractureData.use_native \
			and ClassDB.class_has_method(&"GAMSShatterKernel", &"is_roughly_convex"):
		return ClassDB.class_call_static(&"GAMSShatterKernel", &"is_roughly_convex", positions, winding_sign, tolerance)
	var tol := tolerance * maxf(1e-3, get_aabb().size.length())
	var count := triangle_count()
	var stride := maxi(1, count / 96)
	for t in range(0, count, stride):
		var i := t * 3
		var n := (positions[i + 1] - positions[i]).cross(positions[i + 2] - positions[i])
		if n.length_squared() < 1e-14:
			continue
		var plane := Plane((n * winding_sign).normalized(), positions[i])
		for p in positions:
			if plane.distance_to(p) > tol:
				return false
	return true


## Dictionary form used by the native GAMSShatterKernel (C++).
func to_dict() -> Dictionary:
	return {
		"positions": positions, "normals": normals, "uvs": uvs,
		"surfaces": surfaces, "tags": tags,
		"interior_surface": interior_surface, "winding_sign": winding_sign,
	}


static func from_dict(d: Dictionary) -> GAMSShatterGeometry:
	var g := GAMSShatterGeometry.new()
	g.positions = d["positions"]
	g.normals = d["normals"]
	g.uvs = d["uvs"]
	g.surfaces = d["surfaces"]
	g.tags = d["tags"]
	g.interior_surface = d["interior_surface"]
	g.winding_sign = d["winding_sign"]
	return g


## Copy scaled per axis (normals transformed accordingly).
func scaled(factor: Vector3) -> GAMSShatterGeometry:
	var g := make_empty_like()
	g.positions = positions.duplicate()
	g.normals = normals.duplicate()
	var inv := Vector3.ONE / factor
	for i in g.positions.size():
		g.positions[i] *= factor
		g.normals[i] = (g.normals[i] * inv).normalized()
	g.uvs = uvs.duplicate()
	g.surfaces = surfaces.duplicate()
	g.tags = tags.duplicate()
	if factor.x * factor.y * factor.z < 0.0:
		g.winding_sign = -winding_sign
	return g


func translated(offset: Vector3) -> GAMSShatterGeometry:
	var g := make_empty_like()
	g.positions = positions.duplicate()
	for i in g.positions.size():
		g.positions[i] += offset
	g.normals = normals.duplicate()
	g.uvs = uvs.duplicate()
	g.surfaces = surfaces.duplicate()
	g.tags = tags.duplicate()
	return g


## Mesh metadata listing surfaces that already are interior faces from an
## earlier fracture; they are merged with new cuts instead of adding surfaces.
const INTERIOR_META := &"mesh_shatterer_interior_surfaces"


## Reads all triangle surfaces of [param mesh]. Non-triangle surfaces are skipped
## (they keep their index so materials still line up).
static func from_mesh(mesh: Mesh) -> GAMSShatterGeometry:
	var g := GAMSShatterGeometry.new()
	if mesh == null:
		return g
	g.interior_surface = mesh.get_surface_count()
	var interior_ids: PackedInt32Array = mesh.get_meta(INTERIOR_META, PackedInt32Array())
	var winding_acc := 0.0
	for s in mesh.get_surface_count():
		if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var arrays := mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if verts.is_empty():
			continue
		var norms: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL] if arrays[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
		var tex: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV] if arrays[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		if idx.is_empty():
			idx.resize(verts.size())
			for i in verts.size():
				idx[i] = i
		var has_n := norms.size() == verts.size()
		var has_uv := tex.size() == verts.size()
		for t in range(0, idx.size() - 2, 3):
			var i0 := idx[t]
			var i1 := idx[t + 1]
			var i2 := idx[t + 2]
			var a := verts[i0]
			var b := verts[i1]
			var c := verts[i2]
			var face := (b - a).cross(c - a)
			if face.length_squared() < 1e-20:
				continue
			var n0 := norms[i0] if has_n else Vector3.ZERO
			var n1 := norms[i1] if has_n else Vector3.ZERO
			var n2 := norms[i2] if has_n else Vector3.ZERO
			if has_n:
				winding_acc += face.dot(n0 + n1 + n2)
			g.add_triangle(a, b, c, n0, n1, n2,
					tex[i0] if has_uv else Vector2.ZERO,
					tex[i1] if has_uv else Vector2.ZERO,
					tex[i2] if has_uv else Vector2.ZERO,
					g.interior_surface if interior_ids.has(s) else s)
	if winding_acc != 0.0:
		g.winding_sign = signf(winding_acc)
	# Fill in missing normals with flat face normals.
	for t in g.triangle_count():
		var i := t * 3
		if g.normals[i] == Vector3.ZERO:
			var fn := (g.positions[i + 1] - g.positions[i]).cross(g.positions[i + 2] - g.positions[i]).normalized() * g.winding_sign
			g.normals[i] = fn
			g.normals[i + 1] = fn
			g.normals[i + 2] = fn
	if mesh.has_meta(OPEN_META):
		g.open_surface = bool(mesh.get_meta(OPEN_META))
	else:
		g.open_surface = not g.is_closed()
		if not Engine.is_editor_hint(): # don't write metadata into edited scenes
			mesh.set_meta(OPEN_META, g.open_surface)
	return g


## Source surface index for each surface that [method to_array_mesh] produces,
## in the same order. Interior (cut) faces map to -1.
func get_output_surface_map() -> PackedInt32Array:
	var used := {}
	for s in surfaces:
		used[s] = true
	var keys := used.keys()
	keys.sort()
	var out := PackedInt32Array()
	for s in keys:
		out.append(-1 if s == interior_surface else s)
	return out


## Builds an ArrayMesh. Output surfaces are ordered by source surface index,
## with the interior surface last (see [method get_output_surface_map]).
func to_array_mesh(generate_tangents := true) -> ArrayMesh:
	if ClassDB.class_exists(&"GAMSShatterKernel") and GAMSFractureData.use_native:
		var d: Dictionary = ClassDB.class_call_static(&"GAMSShatterKernel", &"mesh_surfaces", to_dict())
		var m := ArrayMesh.new()
		for arrays: Array in d["surfaces"]:
			m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var ids: PackedInt32Array = d["interior_ids"]
		if not ids.is_empty():
			m.set_meta(INTERIOR_META, ids)
		m.set_meta(OPEN_META, open_surface)
		return m
	var mesh := ArrayMesh.new()
	var buckets := {}
	for t in triangle_count():
		var s := surfaces[t]
		if not buckets.has(s):
			buckets[s] = []
		(buckets[s] as Array).append(t)
	var keys := buckets.keys()
	keys.sort()
	for s in keys:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for t in buckets[s]:
			for k in 3:
				var i: int = t * 3 + k
				st.set_normal(normals[i])
				st.set_uv(uvs[i])
				st.add_vertex(positions[i])
		st.index()
		if generate_tangents:
			st.generate_tangents()
		st.commit(mesh)
	var interior_ids := PackedInt32Array()
	for i in keys.size():
		if keys[i] == interior_surface:
			interior_ids.append(i)
	if not interior_ids.is_empty():
		mesh.set_meta(INTERIOR_META, interior_ids)
	mesh.set_meta(OPEN_META, open_surface)
	return mesh
