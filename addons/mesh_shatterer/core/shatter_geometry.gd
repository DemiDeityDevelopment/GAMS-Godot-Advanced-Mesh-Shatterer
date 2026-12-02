@tool
class_name ShatterGeometry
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
## [method VoronoiFracture.pair_tag]).
var tags := PackedInt32Array()

## Number of surfaces of the source mesh. Cut faces use this index.
var interior_surface := 0
## Sign of dot(cross(b - a, c - a), normal) for front faces of the source mesh.
## Godot uses clockwise front faces, so this is usually -1.
var winding_sign := -1.0


func triangle_count() -> int:
	return surfaces.size()


func is_empty() -> bool:
	return surfaces.is_empty()


## Creates an empty geometry that shares this one's metadata.
func make_empty_like() -> ShatterGeometry:
	var g := ShatterGeometry.new()
	g.interior_surface = interior_surface
	g.winding_sign = winding_sign
	return g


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


## Appends a single triangle copied from [param src].
func copy_triangle(src: ShatterGeometry, t: int) -> void:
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
	var v := 0.0
	for i in range(0, positions.size(), 3):
		v += positions[i].dot(positions[i + 1].cross(positions[i + 2]))
	return v / 6.0 * winding_sign


## Volume centroid. Falls back to the vertex average for open/degenerate soups.
func get_centroid() -> Vector3:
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
	if ClassDB.class_exists(&"ShatterKernel") and FractureData.use_native:
		var w := ShatterGeometry.from_dict(ClassDB.class_call_static(&"ShatterKernel", &"weld_geometry", to_dict(), tolerance))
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


## Dictionary form used by the native ShatterKernel (C++).
func to_dict() -> Dictionary:
	return {
		"positions": positions, "normals": normals, "uvs": uvs,
		"surfaces": surfaces, "tags": tags,
		"interior_surface": interior_surface, "winding_sign": winding_sign,
	}


static func from_dict(d: Dictionary) -> ShatterGeometry:
	var g := ShatterGeometry.new()
	g.positions = d["positions"]
	g.normals = d["normals"]
	g.uvs = d["uvs"]
	g.surfaces = d["surfaces"]
	g.tags = d["tags"]
	g.interior_surface = d["interior_surface"]
	g.winding_sign = d["winding_sign"]
	return g


## Copy scaled per axis (normals transformed accordingly).
func scaled(factor: Vector3) -> ShatterGeometry:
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


func translated(offset: Vector3) -> ShatterGeometry:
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
static func from_mesh(mesh: Mesh) -> ShatterGeometry:
	var g := ShatterGeometry.new()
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
	if ClassDB.class_exists(&"ShatterKernel") and FractureData.use_native:
		var d: Dictionary = ClassDB.class_call_static(&"ShatterKernel", &"mesh_surfaces", to_dict())
		var m := ArrayMesh.new()
		for arrays: Array in d["surfaces"]:
			m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var ids: PackedInt32Array = d["interior_ids"]
		if not ids.is_empty():
			m.set_meta(INTERIOR_META, ids)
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
	return mesh
