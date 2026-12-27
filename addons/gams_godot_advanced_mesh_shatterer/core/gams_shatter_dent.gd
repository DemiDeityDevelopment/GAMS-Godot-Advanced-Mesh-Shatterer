@tool
class_name GAMSShatterDent
extends RefCounted
## Plastic deformation (dents) of a closed mesh, without soft-body physics.
##
## [method build] subdivides the geometry until no triangle edge is longer
## than a given length (conforming: neighbours split shared edges the same
## way, so the surface stays closed), then indexes it. [method dent] pushes
## the vertices around a point inwards with a smooth falloff and fixes the
## normals there. Vertices at the same position always move together, so hard
## edges (split normals) and cut faces stay watertight and can still be cut
## or broken with the rest of the addon.

var positions := PackedVector3Array()
var normals := PackedVector3Array()
var uvs := PackedVector2Array()
## Accumulated displacement per vertex (to cap the dent depth).
var offsets := PackedVector3Array()
## Part of [member offsets] that springs back (see [method relax]).
var elastic := PackedVector3Array()
var _relaxing := PackedInt32Array()
## Three vertex indices per triangle.
var triangles := PackedInt32Array()
## Source surface per triangle (like [member GAMSShatterGeometry.surfaces]).
var triangle_surfaces := PackedInt32Array()
## Triangles using each vertex: vt_list[vt_offset[v] .. vt_offset[v + 1]].
var vt_offset := PackedInt32Array()
var vt_list := PackedInt32Array()
var interior_surface := 0
var winding_sign := -1.0


## Subdivides [param geom] (edges up to [param max_edge]) and indexes it.
func build(geom: GAMSShatterGeometry, max_edge: float, max_triangles := 40000) -> void:
	# As many triangles as the area needs (with room for the uneven split of
	# thin faces), not more: cut caps are long thin fans and would otherwise
	# be split into tens of thousands of slivers after a few cuts.
	max_triangles = mini(max_triangles, maxi(500, int(geom.get_area() / maxf(1e-8, max_edge * max_edge) * 8.0)))
	if GAMSFractureData.native_available() and ClassDB.class_has_method(&"GAMSShatterKernel", &"dent_mesh"):
		var d: Dictionary = ClassDB.class_call_static(&"GAMSShatterKernel", &"dent_mesh", geom.to_dict(), max_edge, max_triangles)
		positions = d["positions"]
		normals = d["normals"]
		uvs = d["uvs"]
		triangles = d["triangles"]
		triangle_surfaces = d["triangle_surfaces"]
		vt_offset = d["vt_offset"]
		vt_list = d["vt_list"]
		_surface_cache = d["surfaces"]
		interior_surface = d["interior_surface"]
		winding_sign = d["winding_sign"]
		offsets.resize(positions.size())
		offsets.fill(Vector3.ZERO)
		elastic.resize(positions.size())
		elastic.fill(Vector3.ZERO)
		_relaxing.clear()
		return
	var g := refine(geom, max_edge, max_triangles)
	interior_surface = g.interior_surface
	winding_sign = g.winding_sign
	positions.clear()
	normals.clear()
	uvs.clear()
	triangles.clear()
	triangle_surfaces.clear()
	# Vertices are shared when position, normal, uv and surface match. Lookup
	# by position (fast Vector3 keys), then compare the rest.
	var by_pos := {}
	var vsurf := PackedInt32Array()
	for t in g.triangle_count():
		var s := g.surfaces[t]
		for k in 3:
			var i := t * 3 + k
			var p := g.positions[i].snappedf(1e-5)
			var n := g.normals[i]
			var uv := g.uvs[i]
			var v := -1
			var list: Variant = by_pos.get(p)
			if list != null:
				for c: int in list:
					if vsurf[c] == s and normals[c].distance_squared_to(n) < 1e-6 and uvs[c].distance_squared_to(uv) < 1e-10:
						v = c
						break
			if v < 0:
				v = positions.size()
				positions.append(g.positions[i])
				normals.append(n)
				uvs.append(uv)
				vsurf.append(s)
				if list == null:
					by_pos[p] = PackedInt32Array([v])
				else:
					(list as PackedInt32Array).append(v)
					by_pos[p] = list
			triangles.append(v)
		triangle_surfaces.append(s)
	offsets.resize(positions.size())
	offsets.fill(Vector3.ZERO)
	elastic.resize(positions.size())
	elastic.fill(Vector3.ZERO)
	_relaxing.clear()
	var count := PackedInt32Array()
	count.resize(positions.size())
	count.fill(0)
	for v in triangles:
		count[v] += 1
	vt_offset.resize(positions.size() + 1)
	var acc := 0
	for v in positions.size():
		vt_offset[v] = acc
		acc += count[v]
	vt_offset[positions.size()] = acc
	vt_list.resize(acc)
	var fill := vt_offset.duplicate()
	for t in triangle_surfaces.size():
		for k in 3:
			var v := triangles[t * 3 + k]
			vt_list[fill[v]] = t
			fill[v] += 1
	# Per output surface: the vertices it uses and its local index buffer
	# (topology is fixed until the next build, so this is done once).
	_surface_cache.clear()
	for s in _surface_keys():
		var remap := {}
		var verts := PackedInt32Array()
		var idx := PackedInt32Array()
		for t in triangle_surfaces.size():
			if triangle_surfaces[t] != s:
				continue
			for k in 3:
				var v := triangles[t * 3 + k]
				var r: int = remap.get(v, -1)
				if r < 0:
					r = verts.size()
					remap[v] = r
					verts.append(v)
				idx.append(r)
		_surface_cache.append([s, verts, idx])


var _surface_cache: Array = []


## Splits triangles until no edge is longer than [param max_edge]. Whether an
## edge is split depends only on its length, and both neighbours see the same
## end positions, so they split it alike (no cracks).
static func refine(geom: GAMSShatterGeometry, max_edge: float, max_triangles := 40000) -> GAMSShatterGeometry:
	if GAMSFractureData.native_available():
		return GAMSShatterGeometry.from_dict(ClassDB.class_call_static(&"GAMSShatterKernel", &"refine",
				geom.to_dict(), max_edge, max_triangles))
	var limit := max_edge * max_edge
	# Triangles without long edges are final; only the rest is split again.
	var done := geom.make_empty_like()
	var work := geom
	for iteration in 12:
		var next := geom.make_empty_like()
		var pos := work.positions
		var last := iteration == 11 or done.triangle_count() + work.triangle_count() >= max_triangles
		for t in work.triangle_count():
			var i := t * 3
			var flags := 0
			if not last:
				if pos[i].distance_squared_to(pos[i + 1]) > limit:
					flags |= 1
				if pos[i + 1].distance_squared_to(pos[i + 2]) > limit:
					flags |= 2
				if pos[i + 2].distance_squared_to(pos[i]) > limit:
					flags |= 4
			if flags == 0:
				done.copy_triangle(work, t)
			else:
				_split(work, t, flags, next)
		if next.is_empty():
			break
		work = next
	return done


## Adds triangle [param t] of [param g] to [param out], split along the edges
## set in [param flags] (bit k = edge from corner k to corner k + 1).
static func _split(g: GAMSShatterGeometry, t: int, flags: int, out: GAMSShatterGeometry) -> void:
	var s := g.surfaces[t]
	var tag := g.tags[t]
	var p: Array[Vector3] = [g.positions[t * 3], g.positions[t * 3 + 1], g.positions[t * 3 + 2]]
	var n: Array[Vector3] = [g.normals[t * 3], g.normals[t * 3 + 1], g.normals[t * 3 + 2]]
	var u: Array[Vector2] = [g.uvs[t * 3], g.uvs[t * 3 + 1], g.uvs[t * 3 + 2]]
	var count := (flags & 1) + ((flags >> 1) & 1) + ((flags >> 2) & 1)
	if count == 0:
		out.copy_triangle(g, t)
		return
	# Midpoint of edge k (corner k to k + 1).
	var mid := func(k: int) -> Array:
		var j := (k + 1) % 3
		return [(p[k] + p[j]) * 0.5, (n[k] + n[j]).normalized(), (u[k] + u[j]) * 0.5]
	var add := func(x: Array, y: Array, z: Array) -> void:
		out.add_triangle(x[0], y[0], z[0], x[1], y[1], z[1], x[2], y[2], z[2], s, tag)
	var c := func(k: int) -> Array:
		return [p[k], n[k], u[k]]
	if count == 3:
		var m0: Array = mid.call(0)
		var m1: Array = mid.call(1)
		var m2: Array = mid.call(2)
		add.call(c.call(0), m0, m2)
		add.call(m0, c.call(1), m1)
		add.call(m2, m1, c.call(2))
		add.call(m0, m1, m2)
	elif count == 1:
		var k := 0 if flags & 1 else (1 if flags & 2 else 2)
		var m: Array = mid.call(k)
		add.call(c.call(k), m, c.call((k + 2) % 3))
		add.call(m, c.call((k + 1) % 3), c.call((k + 2) % 3))
	else:
		# Unmarked edge runs from corner cc to corner a; the others are split.
		var unmarked := 0 if not (flags & 1) else (1 if not (flags & 2) else 2)
		var cc := unmarked
		var a := (unmarked + 1) % 3
		var b := (unmarked + 2) % 3
		var m1: Array = mid.call(a) # edge a-b
		var m2: Array = mid.call(b) # edge b-cc
		add.call(m1, c.call(b), m2)
		add.call(c.call(a), m1, m2)
		add.call(c.call(a), m2, c.call(cc))


## Pushes the surface around [param point] inwards (against the local surface
## normal) by up to [param depth], fading out at [param radius]. No vertex
## moves further than [param max_depth] in total. Returns false if nothing
## was in reach.
func dent(point: Vector3, radius: float, depth: float, max_depth: float, springback := 0.0) -> bool:
	if positions.is_empty() or radius <= 0.0:
		return false
	# Direction: against the normal of the surface nearest to the point.
	var nearest := -1
	var best := INF
	for v in positions.size():
		var d := positions[v].distance_squared_to(point)
		if d < best:
			best = d
			nearest = v
	if nearest < 0 or best > radius * radius * 4.0:
		return false
	var ref := normals[nearest]
	var dir := Vector3.ZERO
	var near_r := radius * radius * 0.25
	for v in positions.size():
		if positions[v].distance_squared_to(point) <= near_r and normals[v].dot(ref) > 0.5:
			dir += normals[v]
	dir = -(dir.normalized() if dir.length_squared() > 1e-12 else ref)
	var touched := PackedInt32Array()
	var r2 := radius * radius
	for v in positions.size():
		var d2 := positions[v].distance_squared_to(point)
		if d2 >= r2:
			continue
		var f := 1.0 - d2 / r2
		f *= f
		var target := (offsets[v] + dir * depth * f).limit_length(max_depth)
		var delta := target - offsets[v]
		positions[v] += delta
		offsets[v] = target
		if springback > 0.0:
			if elastic[v] == Vector3.ZERO:
				_relaxing.append(v)
			elastic[v] += delta * springback
		touched.append(v)
	if touched.is_empty():
		return false
	_update_normals(touched)
	return true


## Lets the springy part of the dents go back by [param amount] (0..1).
## Returns false when nothing is springing back any more.
func relax(amount: float) -> bool:
	if _relaxing.is_empty():
		return false
	var still := PackedInt32Array()
	for v in _relaxing:
		var back := elastic[v] * amount
		if back.length_squared() < 1e-10 or amount >= 1.0:
			back = elastic[v]
		positions[v] -= back
		offsets[v] -= back
		elastic[v] -= back
		if elastic[v] != Vector3.ZERO:
			still.append(v)
	_update_normals(_relaxing)
	_relaxing = still
	return true


## True while dents are springing back.
func is_relaxing() -> bool:
	return not _relaxing.is_empty()


## Smooth normals for the moved vertices (and their neighbours).
func _update_normals(moved: PackedInt32Array) -> void:
	var verts := {}
	for v in moved:
		for e in range(vt_offset[v], vt_offset[v + 1]):
			var t := vt_list[e]
			for k in 3:
				verts[triangles[t * 3 + k]] = true
	for v: int in verts:
		var sum := Vector3.ZERO
		for e in range(vt_offset[v], vt_offset[v + 1]):
			var t := vt_list[e]
			var a := positions[triangles[t * 3]]
			var b := positions[triangles[t * 3 + 1]]
			var c := positions[triangles[t * 3 + 2]]
			sum += (b - a).cross(c - a) * winding_sign
		if sum.length_squared() > 1e-20:
			normals[v] = sum.normalized()


## The current (dented) shape as a triangle soup for cutting and breaking.
func to_geometry() -> GAMSShatterGeometry:
	var g := GAMSShatterGeometry.new()
	g.interior_surface = interior_surface
	g.winding_sign = winding_sign
	for t in triangle_surfaces.size():
		var i0 := triangles[t * 3]
		var i1 := triangles[t * 3 + 1]
		var i2 := triangles[t * 3 + 2]
		g.add_triangle(positions[i0], positions[i1], positions[i2], normals[i0], normals[i1], normals[i2],
				uvs[i0], uvs[i1], uvs[i2], triangle_surfaces[t])
	return g


## Source surface for each surface of [method to_mesh] (-1 = interior).
func get_output_surface_map() -> PackedInt32Array:
	var keys := _surface_keys()
	var out := PackedInt32Array()
	for s in keys:
		out.append(-1 if s == interior_surface else s)
	return out


func _surface_keys() -> Array:
	var used := {}
	for s in triangle_surfaces:
		used[s] = true
	var keys := used.keys()
	keys.sort()
	return keys


## Builds (or refills) an ArrayMesh with one surface per source surface.
func to_mesh(into: ArrayMesh = null) -> ArrayMesh:
	var mesh := into if into != null else ArrayMesh.new()
	mesh.clear_surfaces()
	var interior_ids := PackedInt32Array()
	for si in _surface_cache.size():
		var s: int = _surface_cache[si][0]
		var verts: PackedInt32Array = _surface_cache[si][1]
		var idx: PackedInt32Array = _surface_cache[si][2]
		var pv := PackedVector3Array()
		var nv := PackedVector3Array()
		var uv := PackedVector2Array()
		pv.resize(verts.size())
		nv.resize(verts.size())
		uv.resize(verts.size())
		for r in verts.size():
			var v := verts[r]
			pv[r] = positions[v]
			nv[r] = normals[v]
			uv[r] = uvs[v]
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = pv
		arrays[Mesh.ARRAY_NORMAL] = nv
		arrays[Mesh.ARRAY_TEX_UV] = uv
		arrays[Mesh.ARRAY_INDEX] = idx
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		if s == interior_surface:
			interior_ids.append(si)
	if interior_ids.is_empty():
		if mesh.has_meta(GAMSShatterGeometry.INTERIOR_META):
			mesh.remove_meta(GAMSShatterGeometry.INTERIOR_META)
	else:
		mesh.set_meta(GAMSShatterGeometry.INTERIOR_META, interior_ids)
	return mesh


func triangle_count() -> int:
	return triangle_surfaces.size()
