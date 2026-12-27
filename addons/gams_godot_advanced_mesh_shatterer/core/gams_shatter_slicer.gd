@tool
class_name GAMSShatterSlicer
extends RefCounted
## Clips a closed [GAMSShatterGeometry] against a plane and closes the cut with a
## cap. The kept half is the one behind the plane (distance <= 0); the cap
## faces along the plane normal.

const EPSILON := 1e-6
## Quantization used to weld cut points into loops.
const WELD_SCALE := 1e5


## Returns the part of [param geom] behind [param plane], with a capped cut.
## Cap faces get [member GAMSShatterGeometry.interior_surface] and planar UVs
## scaled by [param uv_scale]; they are tagged with [param tag].
## With [param cap] false the cut is left open (used for surface-only work).
## [param max_bridge] limits how wide a gap in a cut outline may be bridged
## (keep it below the width of thin slots, e.g. notches).
static func clip(geom: GAMSShatterGeometry, plane: Plane, uv_scale := 1.0, tag := -1, cap := true,
		max_bridge := 0.05) -> GAMSShatterGeometry:
	var out := geom.make_empty_like()
	var seg_a := PackedVector3Array()
	var seg_b := PackedVector3Array()

	var tp: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
	var tn: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
	var tu: Array[Vector2] = [Vector2.ZERO, Vector2.ZERO, Vector2.ZERO]
	var td: Array[float] = [0.0, 0.0, 0.0]
	var to: Array[bool] = [false, false, false]

	for t in geom.triangle_count():
		var base := t * 3
		var n_out := 0
		for k in 3:
			tp[k] = geom.positions[base + k]
			td[k] = plane.distance_to(tp[k])
			to[k] = td[k] > EPSILON
			if to[k]:
				n_out += 1
		var surf := geom.surfaces[t]
		var ttag := geom.tags[t]
		if n_out == 0:
			out.add_triangle(tp[0], tp[1], tp[2],
					geom.normals[base], geom.normals[base + 1], geom.normals[base + 2],
					geom.uvs[base], geom.uvs[base + 1], geom.uvs[base + 2], surf, ttag)
			continue
		if n_out == 3:
			continue
		for k in 3:
			tn[k] = geom.normals[base + k]
			tu[k] = geom.uvs[base + k]

		# Sutherland-Hodgman on a single triangle: yields 3 or 4 vertices.
		var pp := PackedVector3Array()
		var pn := PackedVector3Array()
		var pu := PackedVector2Array()
		var cut := PackedVector3Array()
		for k in 3:
			var a := k
			var b := (k + 1) % 3
			if not to[a]:
				pp.append(tp[a])
				pn.append(tn[a])
				pu.append(tu[a])
			if to[a] != to[b]:
				# Always interpolate inside -> outside so shared edges of
				# neighbouring triangles produce bit-identical points.
				var i_in := a if not to[a] else b
				var i_out := b if i_in == a else a
				var f := td[i_in] / (td[i_in] - td[i_out])
				var p := tp[i_in].lerp(tp[i_out], f)
				pp.append(p)
				pn.append(tn[i_in].lerp(tn[i_out], f).normalized())
				pu.append(tu[i_in].lerp(tu[i_out], f))
				cut.append(p)
		for k in range(1, pp.size() - 1):
			out.add_triangle(pp[0], pp[k], pp[k + 1], pn[0], pn[k], pn[k + 1],
					pu[0], pu[k], pu[k + 1], surf, ttag)
		if cut.size() == 2:
			seg_a.append(cut[0])
			seg_b.append(cut[1])

	if cap and not out.is_empty() and not seg_a.is_empty():
		_add_cap(out, plane, seg_a, seg_b, uv_scale, tag, max_bridge)
	return out


static func _weld_key(p: Vector3) -> Vector3i:
	return Vector3i(roundi(p.x * WELD_SCALE), roundi(p.y * WELD_SCALE), roundi(p.z * WELD_SCALE))


## Chains the cut segments into closed loops, triangulates them (with holes)
## in the plane, and appends the cap triangles to [param geom].
static func _add_cap(geom: GAMSShatterGeometry, plane: Plane,
		seg_a: PackedVector3Array, seg_b: PackedVector3Array, uv_scale: float, tag: int,
		max_bridge := 0.05) -> void:
	var loops := _build_loops(seg_a, seg_b, max_bridge)
	if loops.is_empty():
		return
	var n := plane.normal
	var basis := plane_basis(n)
	var u: Vector3 = basis[0]
	var v: Vector3 = basis[1]
	var tris := triangulate_loops(loops, n, geom.winding_sign > 0.0)
	for k in range(0, tris.size(), 3):
		var p0 := tris[k]
		var p1 := tris[k + 1]
		var p2 := tris[k + 2]
		geom.add_triangle(p0, p1, p2, n, n, n,
				Vector2(p0.dot(u), p0.dot(v)) * uv_scale,
				Vector2(p1.dot(u), p1.dot(v)) * uv_scale,
				Vector2(p2.dot(u), p2.dot(v)) * uv_scale,
				geom.interior_surface, tag)


## In-plane axes [u, v] with u x v = n, so CCW in (u, v) faces +n.
static func plane_basis(n: Vector3) -> Array[Vector3]:
	var u := n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized()
	return [u, n.cross(u)]


## Triangulates closed planar loops (outer boundaries and holes, any
## orientation) lying in a plane with normal [param n]. Returns triangle
## corners, three per triangle, facing +n for the given winding convention.
static func triangulate_loops(loops: Array[PackedVector3Array], n: Vector3, want_ccw_tris: bool) -> PackedVector3Array:
	var result := PackedVector3Array()
	var basis := plane_basis(n)
	var u: Vector3 = basis[0]
	var v: Vector3 = basis[1]
	var polys: Array[PackedVector2Array] = []
	var polys3: Array[PackedVector3Array] = []
	for loop3: PackedVector3Array in loops:
		var p2 := PackedVector2Array()
		p2.resize(loop3.size())
		for i in loop3.size():
			p2[i] = Vector2(loop3[i].dot(u), loop3[i].dot(v))
		if absf(_signed_area(p2)) < 1e-12:
			continue
		polys.append(p2)
		polys3.append(loop3)

	# Nesting depth decides outer boundary (even) vs hole (odd).
	var count := polys.size()
	var depth := PackedInt32Array()
	depth.resize(count)
	var parent := PackedInt32Array()
	parent.resize(count)
	var areas := PackedFloat64Array()
	areas.resize(count)
	for i in count:
		areas[i] = absf(_signed_area(polys[i]))
	for i in count:
		parent[i] = -1
		var best_area := INF
		for j in count:
			if i == j or areas[j] <= areas[i]:
				continue
			if Geometry2D.is_point_in_polygon(polys[i][0], polys[j]):
				depth[i] += 1
				if areas[j] < best_area:
					best_area = areas[j]
					parent[i] = j

	# Orient outers CCW and holes CW, then merge holes into their outers.
	for i in count:
		var ccw := _signed_area(polys[i]) > 0.0
		var want_ccw := depth[i] % 2 == 0
		if ccw != want_ccw:
			# Packed arrays are values: reverse a copy and store it back.
			var r2 := polys[i]
			r2.reverse()
			polys[i] = r2
			var r3 := polys3[i]
			r3.reverse()
			polys3[i] = r3

	for i in count:
		if depth[i] % 2 != 0:
			continue
		var holes: Array[int] = []
		for j in count:
			if parent[j] == i and depth[j] % 2 == 1:
				holes.append(j)
		var outer2 := polys[i]
		var outer3 := polys3[i]
		if not holes.is_empty():
			var merged := _merge_holes(outer2, outer3, holes, polys, polys3)
			outer2 = merged[0]
			outer3 = merged[1]
		var idx := Geometry2D.triangulate_polygon(outer2)
		if idx.is_empty() and not holes.is_empty():
			# Fallback: ignore the holes rather than leave the cut open.
			outer2 = polys[i]
			outer3 = polys3[i]
			idx = Geometry2D.triangulate_polygon(outer2)
		# One turn for the whole polygon, by its total: turning single flat
		# triangles by their own (noise) sign folds them over their
		# neighbours, and the edge is then covered twice.
		var total := 0.0
		for k in range(0, idx.size(), 3):
			total += (outer2[idx[k + 1]] - outer2[idx[k]]).cross(outer2[idx[k + 2]] - outer2[idx[k]])
		var flip := (total > 0.0) != want_ccw_tris
		for k in range(0, idx.size(), 3):
			var a := idx[k]
			var b := idx[k + 1]
			var c := idx[k + 2]
			if flip:
				var tmp := b
				b = c
				c = tmp
			result.append(outer3[a])
			result.append(outer3[b])
			result.append(outer3[c])
	return result


static func _build_loops(seg_a: PackedVector3Array, seg_b: PackedVector3Array,
		max_bridge := 0.05) -> Array[PackedVector3Array]:
	# Cluster all segment ends: ends within LOOP_TOLERANCE are one corner.
	var pts := PackedVector3Array()
	pts.append_array(seg_a)
	pts.append_array(seg_b)
	var cluster := cluster_points(pts, LOOP_TOLERANCE)
	var n := seg_a.size()
	var adj := {}
	var pos := {}
	for i in n:
		var ka := Vector3i(cluster[i], 0, 0)
		var kb := Vector3i(cluster[n + i], 0, 0)
		if ka == kb:
			continue
		if not adj.has(ka):
			adj[ka] = []
			pos[ka] = seg_a[i]
		if not adj.has(kb):
			adj[kb] = []
			pos[kb] = seg_b[i]
		# A segment found twice (two sheets lying on each other) cancels out:
		# skipping only the copy left its ends odd and the cap was dropped.
		if (adj[ka] as Array).has(kb):
			(adj[ka] as Array).erase(kb)
			(adj[kb] as Array).erase(ka)
			continue
		(adj[ka] as Array).append(kb)
		(adj[kb] as Array).append(ka)
	_bridge_gaps(adj, pos, max_bridge)

	var loops: Array[PackedVector3Array] = []
	for start in adj.keys():
		while not (adj[start] as Array).is_empty():
			var loop := PackedVector3Array()
			var cur: Vector3i = start
			while true:
				loop.append(pos[cur])
				var nbrs: Array = adj[cur]
				if nbrs.is_empty():
					break
				var nxt: Vector3i = nbrs.pop_back()
				(adj[nxt] as Array).erase(cur)
				cur = nxt
				if cur == start:
					break
			if cur == start and loop.size() >= 3:
				loops.append(loop)
	return loops


## Cut points closer than this are treated as the same loop corner. Cuts of
## neighbouring triangles land on the same spot only up to float noise, and on
## an already fractured mesh up to tiny T-junction offsets, so exact welding
## would break cap loops apart.
const LOOP_TOLERANCE := 1e-4


## Sliver triangles lying in the cut plane give no cut segment, which leaves
## small gaps in a cap outline. Joins loose ends (odd degree) pairwise, nearest
## first, when they are close compared to the cap size.
static func _bridge_gaps(adj: Dictionary, pos: Dictionary, max_bridge := 0.05) -> void:
	var loose: Array = []
	var box := AABB()
	var first := true
	for k in adj:
		var p: Vector3 = pos[k]
		box = AABB(p, Vector3.ZERO) if first else box.expand(p)
		first = false
		if (adj[k] as Array).size() % 2 == 1:
			loose.append(k)
	if loose.size() < 2:
		return
	var max_gap := minf(box.size.length() * 0.02, max_bridge)
	var pairs: Array = []
	for i in loose.size():
		for j in range(i + 1, loose.size()):
			var d := (pos[loose[i]] as Vector3).distance_to(pos[loose[j]])
			if d <= max_gap:
				pairs.append([d, loose[i], loose[j]])
	pairs.sort_custom(func(x: Array, y: Array) -> bool: return x[0] < y[0])
	var used := {}
	for e in pairs:
		if used.has(e[1]) or used.has(e[2]):
			continue
		used[e[1]] = true
		used[e[2]] = true
		(adj[e[1]] as Array).append(e[2])
		(adj[e[2]] as Array).append(e[1])


## Groups points that are within [param tolerance] of each other (transitively).
## Returns, per point, the index of its group's representative point.
static func cluster_points(pts: PackedVector3Array, tolerance: float) -> PackedInt32Array:
	var parent := PackedInt32Array()
	parent.resize(pts.size())
	for i in pts.size():
		parent[i] = i
	var inv := 1.0 / tolerance
	var grid := {}
	for i in pts.size():
		var p := pts[i]
		var c := Vector3i(floori(p.x * inv), floori(p.y * inv), floori(p.z * inv))
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for dz in range(-1, 2):
					var cell := c + Vector3i(dx, dy, dz)
					if not grid.has(cell):
						continue
					for j: int in grid[cell]:
						if pts[j].distance_to(p) <= tolerance:
							var ri := i
							while parent[ri] != ri:
								ri = parent[ri]
							var rj := j
							while parent[rj] != rj:
								rj = parent[rj]
							if ri != rj:
								parent[ri] = rj
		if not grid.has(c):
			grid[c] = PackedInt32Array()
		var bucket: PackedInt32Array = grid[c]
		bucket.append(i)
		grid[c] = bucket
	for i in pts.size():
		var r := i
		while parent[r] != r:
			r = parent[r]
		parent[i] = r
	return parent


static func _signed_area(poly: PackedVector2Array) -> float:
	var a := 0.0
	var n := poly.size()
	for i in n:
		a += poly[i].cross(poly[(i + 1) % n])
	return a * 0.5


## Connects each hole to the outer polygon with a zero-width bridge so the
## result can be fed to an ear-clipping triangulator.
static func _merge_holes(outer2: PackedVector2Array, outer3: PackedVector3Array,
		holes: Array[int], polys: Array[PackedVector2Array], polys3: Array[PackedVector3Array]) -> Array:
	var o2 := outer2.duplicate()
	var o3 := outer3.duplicate()

	# Process holes from right to left (by their rightmost vertex).
	var order := holes.duplicate()
	order.sort_custom(func(a: int, b: int) -> bool:
		return _max_x_index_value(polys[a]) > _max_x_index_value(polys[b]))

	for hi in order:
		var h2: PackedVector2Array = polys[hi]
		var h3: PackedVector3Array = polys3[hi]
		var hm := 0
		for k in h2.size():
			if h2[k].x > h2[hm].x:
				hm = k
		var hp := h2[hm]

		# Pick the closest outer vertex whose bridge crosses no edge.
		var best := -1
		var best_d := INF
		for k in o2.size():
			var d := hp.distance_squared_to(o2[k])
			if d >= best_d:
				continue
			if _bridge_blocked(hp, o2[k], o2, holes, polys, hi):
				continue
			best = k
			best_d = d
		if best < 0:
			continue

		var n2 := PackedVector2Array()
		var n3 := PackedVector3Array()
		for k in best + 1:
			n2.append(o2[k])
			n3.append(o3[k])
		for k in h2.size() + 1:
			var j := (hm + k) % h2.size()
			n2.append(h2[j])
			n3.append(h3[j])
		for k in range(best, o2.size()):
			n2.append(o2[k])
			n3.append(o3[k])
		o2 = n2
		o3 = n3
	return [o2, o3]


static func _max_x_index_value(poly: PackedVector2Array) -> float:
	var m := -INF
	for p in poly:
		m = maxf(m, p.x)
	return m


static func _bridge_blocked(a: Vector2, b: Vector2, outer: PackedVector2Array,
		holes: Array[int], polys: Array[PackedVector2Array], _self_hole: int) -> bool:
	if _segment_hits_poly(a, b, outer):
		return true
	for h in holes:
		if _segment_hits_poly(a, b, polys[h]):
			return true
	return false


static func _segment_hits_poly(a: Vector2, b: Vector2, poly: PackedVector2Array) -> bool:
	var n := poly.size()
	for i in n:
		var c := poly[i]
		var d := poly[(i + 1) % n]
		# Edges sharing an endpoint with the bridge don't count as crossings.
		if c.is_equal_approx(a) or c.is_equal_approx(b) or d.is_equal_approx(a) or d.is_equal_approx(b):
			continue
		if Geometry2D.segment_intersects_segment(a, b, c, d) != null:
			return true
	return false
