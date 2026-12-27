@tool
class_name GAMSShatterSimplify
extends RefCounted
## Reduces triangle count after cutting by re-triangulating flat regions.
##
## Repeated plane cuts split flat faces into many small triangles and add
## extra points along straight edges. This merges triangles that share
## surface, plane, normals and a consistent UV mapping into polygons, drops
## boundary points that are straight in every region touching them, and
## triangulates again. Every region is validated by area; if anything looks
## off, its original triangles are kept.

const NORMAL_QUANT := 2000.0
const DIST_QUANT := 20000.0
const PLANE_TOLERANCE := 1e-4
## A boundary point closer than this to the line through its neighbours counts
## as straight and may be dropped. Kept tiny: dropping a point that is
## slightly off moves the edge and breaks later cuts.
const COLLINEAR_TOLERANCE := 1e-7


class Region:
	var tris: Array = []
	var normal := Vector3.ZERO
	var d := 0.0
	var surface := 0
	var mergeable := true
	var attr_n := {}
	var attr_uv := {}
	var pos := {}
	## Boundary loops as arrays of weld keys.
	var loops: Array = []


## With a [param dirty] box only flat regions touching it are re-triangulated
## (everything else is assumed to be simplified already), which keeps repeated
## partial breaks fast.
static func merge_coplanar(g: GAMSShatterGeometry, dirty := AABB()) -> GAMSShatterGeometry:
	var regions := {}
	var degenerate: Array[int] = []
	for t in g.triangle_count():
		var i := t * 3
		var a := g.positions[i]
		var fn := (g.positions[i + 1] - a).cross(g.positions[i + 2] - a)
		if fn.length_squared() < 1e-12:
			degenerate.append(t)
			continue
		fn = fn.normalized() * g.winding_sign
		var d := fn.dot(a)
		var nk := Vector3i(roundi(fn.x * NORMAL_QUANT), roundi(fn.y * NORMAL_QUANT), roundi(fn.z * NORMAL_QUANT))
		var key := [g.surfaces[t], nk, roundi(d * DIST_QUANT)]
		if not regions.has(key):
			var r := Region.new()
			r.normal = fn
			r.d = d
			r.surface = g.surfaces[t]
			regions[key] = r
		(regions[key] as Region).tris.append(t)

	var out := g.make_empty_like()
	# Zero-area slivers close T-junctions; give them to the plane they lie in.
	for t in degenerate:
		var placed := false
		for key in regions:
			var r: Region = regions[key]
			if r.surface != g.surfaces[t]:
				continue
			var ok := true
			for k in 3:
				if absf(r.normal.dot(g.positions[t * 3 + k]) - r.d) > PLANE_TOLERANCE:
					ok = false
					break
			if ok:
				r.tris.append(t)
				placed = true
				break
		if not placed:
			out.copy_triangle(g, t)

	# Points used by triangles we output unchanged must all be kept.
	var essential := {}
	for t in out.triangle_count():
		for k in 3:
			essential[GAMSShatterSlicer._weld_key(out.positions[t * 3 + k])] = true

	var use_dirty := dirty.has_volume()
	for key in regions:
		var r: Region = regions[key]
		var touched := not use_dirty
		if use_dirty:
			for t in r.tris:
				var i: int = t * 3
				var tb := AABB(g.positions[i], Vector3.ZERO).expand(g.positions[i + 1]).expand(g.positions[i + 2])
				if dirty.intersects(tb.grow(1e-4)):
					touched = true
					break
		if not touched or r.tris.size() < 3 or not _build_boundary(g, r):
			r.mergeable = false
			for t in r.tris:
				for k in 3:
					essential[GAMSShatterSlicer._weld_key(g.positions[t * 3 + k])] = true

	# A boundary point is essential if it is a corner in any region.
	for key in regions:
		var r: Region = regions[key]
		if not r.mergeable:
			continue
		for loop: Array in r.loops:
			var n := loop.size()
			for i in n:
				var prev: Vector3 = r.pos[loop[(i - 1 + n) % n]]
				var cur: Vector3 = r.pos[loop[i]]
				var nxt: Vector3 = r.pos[loop[(i + 1) % n]]
				var e1 := cur - prev
				var e2 := nxt - cur
				var span := nxt - prev
				var off := e1.cross(span).length() / maxf(1e-12, span.length())
				if off > COLLINEAR_TOLERANCE or e1.dot(e2) <= 0.0:
					essential[loop[i]] = true

	for key in regions:
		var r: Region = regions[key]
		if not r.mergeable or not _emit_region(g, r, essential, out):
			for t in r.tris:
				out.copy_triangle(g, t)
	return out


## Finds the region's boundary loops. Returns false if it can't be merged.
static func _build_boundary(g: GAMSShatterGeometry, r: Region) -> bool:
	var tri_keys: Array = []
	for t in r.tris:
		var i: int = t * 3
		var keys: Array[Vector3i] = []
		for k in 3:
			var wk := GAMSShatterSlicer._weld_key(g.positions[i + k])
			keys.append(wk)
			if r.attr_n.has(wk):
				# Different normals/UVs at one point = seam or smoothing: don't merge.
				if not (r.attr_n[wk] as Vector3).is_equal_approx(g.normals[i + k]) \
						or (r.attr_uv[wk] as Vector2).distance_to(g.uvs[i + k]) > 1e-4:
					return false
			else:
				r.attr_n[wk] = g.normals[i + k]
				r.attr_uv[wk] = g.uvs[i + k]
				r.pos[wk] = g.positions[i + k]
		tri_keys.append(keys)

	# Count edges, splitting each at any region point lying on it, so
	# T-junctions inside the region cancel out instead of forming fake boundaries.
	# Points sorted along the region's longest axis, so each edge only tests
	# the points within its own range on that axis.
	var box := AABB(r.pos.values()[0], Vector3.ZERO)
	for p: Vector3 in r.pos.values():
		box = box.expand(p)
	var axis := box.get_longest_axis_index()
	var points: Array = []
	for k in r.pos:
		points.append([(r.pos[k] as Vector3)[axis], k])
	points.sort_custom(func(x: Array, y: Array) -> bool: return x[0] < y[0])
	# Directed edge balance: interior edges cancel (a->b and b->a), boundary
	# edges remain, oriented by the triangle winding. Edges are split at any
	# region point lying on them, so T-junctions inside the region cancel too.
	var net := {}
	for keys: Array in tri_keys:
		for k in 3:
			var ka: Vector3i = keys[k]
			var kb: Vector3i = keys[(k + 1) % 3]
			if ka == kb:
				continue
			var chain := _split_edge(ka, kb, points, r.pos, axis)
			for c in chain.size() - 1:
				var x: Vector3i = chain[c]
				var y: Vector3i = chain[c + 1]
				if str(x) < str(y):
					net[[x, y]] = int(net.get([x, y], 0)) + 1
				else:
					net[[y, x]] = int(net.get([y, x], 0)) - 1

	var out_edges := {}
	var edge_count := 0
	for ek in net:
		var v: int = net[ek]
		if v == 0:
			continue
		var from: Vector3i = ek[0] if v > 0 else ek[1]
		var to: Vector3i = ek[1] if v > 0 else ek[0]
		for rep in absi(v):
			if not out_edges.has(from):
				out_edges[from] = []
			(out_edges[from] as Array).append(to)
			edge_count += 1
	if edge_count == 0:
		return false

	# Follow edges into closed loops; split loops that touch themselves.
	while true:
		var start: Variant = null
		for k in out_edges:
			if not (out_edges[k] as Array).is_empty():
				start = k
				break
		if start == null:
			break
		var walk: Array = [start]
		var cur: Vector3i = start
		var steps := 0
		while true:
			var outs: Array = out_edges.get(cur, [])
			if outs.is_empty():
				return false # open boundary
			var nxt: Vector3i = outs.pop_back()
			steps += 1
			if steps > edge_count + 1:
				return false
			if nxt == start:
				break
			var seen_at := walk.find(nxt)
			if seen_at >= 0:
				# Pinch point: the part since the last visit is its own loop.
				var sub := walk.slice(seen_at)
				if sub.size() >= 3:
					r.loops.append(sub)
				walk = walk.slice(0, seen_at)
			walk.append(nxt)
			cur = nxt
		if walk.size() >= 3:
			r.loops.append(walk)
	return not r.loops.is_empty()


static func _split_edge(ka: Vector3i, kb: Vector3i, points: Array, pos: Dictionary, axis: int) -> Array:
	var a: Vector3 = pos[ka]
	var b: Vector3 = pos[kb]
	var ab := b - a
	var len2 := ab.length_squared()
	var inner: Array = []
	var lo := minf(a[axis], b[axis]) - 1e-5
	var hi := maxf(a[axis], b[axis]) + 1e-5
	var first := points.bsearch_custom(lo, func(e: Array, v: float) -> bool: return e[0] < v)
	for idx in range(first, points.size()):
		var e: Array = points[idx]
		if e[0] > hi:
			break
		var pk: Vector3i = e[1]
		if pk == ka or pk == kb:
			continue
		var p: Vector3 = pos[pk]
		var t := (p - a).dot(ab) / len2
		if t <= 1e-6 or t >= 1.0 - 1e-6:
			continue
		if (a + ab * t).distance_squared_to(p) < 1e-10:
			inner.append([t, pk])
	if inner.is_empty():
		return [ka, kb]
	inner.sort_custom(func(x: Array, y: Array) -> bool: return x[0] < y[0])
	var chain: Array = [ka]
	for e in inner:
		chain.append(e[1])
	chain.append(kb)
	return chain


## Triangulates the region from its essential boundary points into [param out].
static func _emit_region(g: GAMSShatterGeometry, r: Region, essential: Dictionary, out: GAMSShatterGeometry) -> bool:
	var area_before := 0.0
	for t in r.tris:
		var i: int = t * 3
		area_before += (g.positions[i + 1] - g.positions[i]).cross(g.positions[i + 2] - g.positions[i]).length() * 0.5

	var loops3: Array[PackedVector3Array] = []
	for loop: Array in r.loops:
		var l3 := PackedVector3Array()
		for k in loop:
			if essential.has(k):
				l3.append(r.pos[k])
		if l3.size() >= 3:
			loops3.append(l3)
	if loops3.is_empty():
		return false
	var res := GAMSShatterSlicer.triangulate_loops(loops3, r.normal, g.winding_sign > 0.0)
	if res.is_empty() or res.size() / 3 > r.tris.size():
		return false
	var area_after := 0.0
	for k in range(0, res.size(), 3):
		area_after += (res[k + 1] - res[k]).cross(res[k + 2] - res[k]).length() * 0.5
	if absf(area_after - area_before) > 1e-5 + area_before * 1e-3:
		return false
	for k in range(0, res.size(), 3):
		var k0 := GAMSShatterSlicer._weld_key(res[k])
		var k1 := GAMSShatterSlicer._weld_key(res[k + 1])
		var k2 := GAMSShatterSlicer._weld_key(res[k + 2])
		out.add_triangle(res[k], res[k + 1], res[k + 2],
				r.attr_n[k0], r.attr_n[k1], r.attr_n[k2],
				r.attr_uv[k0], r.attr_uv[k1], r.attr_uv[k2], r.surface)
	return true
