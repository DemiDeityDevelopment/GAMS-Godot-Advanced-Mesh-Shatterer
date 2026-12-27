@tool
class_name GAMSShatterNotch
extends RefCounted
## Cuts a notch (a thin box, e.g. the path of a blade that only goes in so
## far) out of a closed mesh. The result stays closed: the walls of the notch
## are added as inner faces. Several notches that enclose a part separate it
## (see [method GAMSFractureData.split_components]). Open surfaces simply lose the
## part inside the box.


## The six planes of a box (normals pointing outwards).
## [param center], [param axes] (three unit vectors) and [param half] (half sizes).
static func box_planes(center: Vector3, axes: Array[Vector3], half: Vector3) -> Array[Plane]:
	var planes: Array[Plane] = []
	for k in 3:
		var a: Vector3 = axes[k].normalized()
		planes.append(Plane(a, center + a * half[k]))
		planes.append(Plane(-a, center - a * half[k]))
	return planes


## [param geom] minus the convex box given by [param planes] (see
## [method box_planes]; [param corners] are the box's 8 corners). Returns the
## new geometry, or null if the box doesn't touch the mesh. Only triangles
## near the box are touched, so long or detailed meshes stay cheap.
static var WALL_CROP_MARGIN := 0.05
static var WALL_CROP_MIN := 0.05
static var COPLANAR_FIX := true


## [param planes] as [method carve] uses them: a box face with a whole face of
## [param geom] (near the box) lying in it is moved out by 1e-3.
static func moved_planes(geom: GAMSShatterGeometry, planes: Array[Plane], corners: PackedVector3Array) -> Array[Plane]:
	var nb := AABB(corners[0], Vector3.ZERO)
	for c in corners:
		nb = nb.expand(c)
	nb = nb.grow(nb.size.length() * 1e-3)
	var flat: Array[bool] = []
	flat.resize(planes.size())
	flat.fill(false)
	for t in geom.triangle_count():
		var i := t * 3
		var a := geom.positions[i]
		var b := geom.positions[i + 1]
		var c := geom.positions[i + 2]
		if not AABB(a, Vector3.ZERO).expand(b).expand(c).intersects(nb):
			continue
		for k in planes.size():
			var p := planes[k]
			if not flat[k] and absf(p.distance_to(a)) < 2e-4 and absf(p.distance_to(b)) < 2e-4 and absf(p.distance_to(c)) < 2e-4:
				flat[k] = true
	var out: Array[Plane] = []
	for k in planes.size():
		out.append(Plane(planes[k].normal, planes[k].d + 1e-3) if flat[k] and COPLANAR_FIX else planes[k])
	return out


## [param generous_crop]: crop more around the notch for the walls (better for
## finely subdivided meshes, e.g. deformable ones).
static func carve(geom: GAMSShatterGeometry, planes: Array[Plane], corners: PackedVector3Array,
		uv_scale := 1.0, tag := -3, generous_crop := false) -> GAMSShatterGeometry:
	if GAMSFractureData.native_available() and ClassDB.class_has_method(&"GAMSShatterKernel", &"carve"):
		var r: Variant = ClassDB.class_call_static(&"GAMSShatterKernel", &"carve", geom.to_dict(), planes, corners,
				uv_scale, tag, generous_crop, geom.open_surface)
		if r == null:
			return null
		var ng := GAMSShatterGeometry.from_dict(r)
		ng.open_surface = geom.open_surface
		return ng
	var nb := AABB(corners[0], Vector3.ZERO)
	for c in corners:
		nb = nb.expand(c)
	nb = nb.grow(nb.size.length() * 1e-3)
	if not geom.get_aabb().intersects(nb):
		return null
	# Split the triangles into those near the box and the rest.
	var near := geom.make_empty_like()
	var out := geom.make_empty_like()
	for t in geom.triangle_count():
		var i := t * 3
		var tb := AABB(geom.positions[i], Vector3.ZERO).expand(geom.positions[i + 1]).expand(geom.positions[i + 2])
		if tb.intersects(nb):
			near.copy_triangle(geom, t)
		else:
			out.copy_triangle(geom, t)
	if near.is_empty():
		return null
	# A box face lying exactly on an existing face (e.g. the end of an
	# earlier notch) leaves gaps in the cut outlines: move such a face out a hair.
	var moved: Array[Plane] = []
	var any_flat := false
	for p in planes:
		var flat := false
		for t in near.triangle_count():
			var i := t * 3
			if absf(p.distance_to(near.positions[i])) < 2e-4 and absf(p.distance_to(near.positions[i + 1])) < 2e-4 					and absf(p.distance_to(near.positions[i + 2])) < 2e-4:
				flat = true # a whole face lies in this plane
				break
		moved.append(Plane(p.normal, p.d + 1e-3) if flat and COPLANAR_FIX else p)
		any_flat = any_flat or flat
	planes = moved
	# 1. The surface outside the box, cut along the box faces (no caps).
	var rest := near
	for p in planes:
		_append(out, GAMSShatterSlicer.clip(rest, Plane(-p.normal, -p.d), uv_scale, -1, false))
		rest = GAMSShatterSlicer.clip(rest, p, uv_scale, -1, false)
		if rest.is_empty():
			break
	if rest.is_empty():
		return null # the box touched nothing
	# 2. The walls of the notch: the cross-section of the (locally cropped,
	#    closed) mesh on each box face, limited to that face, facing inwards.
	#    The crop size matters on awkward meshes: try a few and keep the one
	#    without holes in the walls.
	if not geom.open_surface:
		# Faces moved off an existing face: crop a bit more generously.
		var crop_margin := maxf(nb.size.length() * WALL_CROP_MARGIN, WALL_CROP_MIN if any_flat or generous_crop else 0.0)
		_add_walls(out, geom, planes, nb.grow(crop_margin), uv_scale, tag)
	# Corners where a box edge leaves the surface come out of several clips a
	# hair apart: weld them (relative to the size, as in the kernel).
	out.weld(clampf(geom.get_aabb().size.length() * 2.5e-4, 1e-4, 1e-3))
	return out


static func _add_walls(out: GAMSShatterGeometry, geom: GAMSShatterGeometry, planes: Array[Plane], crop: AABB,
		uv_scale: float, tag: int) -> void:
	var local := GAMSVoronoiFracture._crop(geom, crop, uv_scale)
	# Walls of earlier notches carry the same tag: they are not new walls.
	for t in local.tags.size():
		if local.tags[t] == tag:
			local.tags[t] = -1
	for i in planes.size():
		var p := planes[i]
		var outer := GAMSShatterSlicer.clip(local, Plane(-p.normal, -p.d), uv_scale, tag, true)
		var wall := outer.make_empty_like()
		for t in outer.triangle_count():
			if outer.tags[t] == tag and outer.surfaces[t] == outer.interior_surface:
				wall.copy_triangle(outer, t)
		for j in planes.size():
			if j != i and not wall.is_empty():
				wall = GAMSShatterSlicer.clip(wall, planes[j], uv_scale, -1, false)
		_append(out, wall)


## The 8 corners of a box (see [method box_planes]).
static func box_corners(center: Vector3, axes: Array[Vector3], half: Vector3) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			for sz in [-1.0, 1.0]:
				pts.append(center + axes[0].normalized() * half.x * sx + axes[1].normalized() * half.y * sy
						+ axes[2].normalized() * half.z * sz)
	return pts


## Length of border edges that no other border edge covers: 0 for a closed
## surface (T-junctions cancel out), the outline length of any hole otherwise.
## Used to detect a failed notch and try again.
static func leak_length(geom: GAMSShatterGeometry, near: AABB) -> float:
	var count := {}
	var ends := {}
	for t in geom.triangle_count():
		for k in 3:
			var a := geom.positions[t * 3 + k]
			var b := geom.positions[t * 3 + (k + 1) % 3]
			if not near.has_point(a) and not near.has_point(b):
				continue
			var ka := GAMSShatterSlicer._weld_key(a)
			var kb := GAMSShatterSlicer._weld_key(b)
			var key := [ka, kb] if ka < kb else [kb, ka]
			count[key] = int(count.get(key, 0)) + 1
			ends[key] = [a, b]
	var border: Array = []
	for key: Array in count:
		if int(count[key]) == 1:
			border.append(ends[key])
	var leak := 0.0
	for i in border.size():
		var a: Vector3 = border[i][0]
		var b: Vector3 = border[i][1]
		var len := a.distance_to(b)
		if len < 1e-6:
			continue
		var dir := (b - a) / len
		var covered := 0.0
		for j in border.size():
			if j == i:
				continue
			var c: Vector3 = border[j][0]
			var d: Vector3 = border[j][1]
			# Collinear with this edge?
			if (c - a).cross(dir).length() > 1e-4 or (d - a).cross(dir).length() > 1e-4:
				continue
			var t0 := clampf((c - a).dot(dir), 0.0, len)
			var t1 := clampf((d - a).dot(dir), 0.0, len)
			covered += absf(t1 - t0)
		if covered < len * 0.98:
			leak += len - covered
	return leak


static func _append(dst: GAMSShatterGeometry, src: GAMSShatterGeometry) -> void:
	dst.positions.append_array(src.positions)
	dst.normals.append_array(src.normals)
	dst.uvs.append_array(src.uvs)
	dst.surfaces.append_array(src.surfaces)
	dst.tags.append_array(src.tags)

