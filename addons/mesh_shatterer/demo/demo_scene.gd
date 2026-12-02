@tool
extends Node3D
## Demo level helper: builds the procedural test meshes (door frame, rock,
## two-material box), writes a label with the settings above every test body
## (in the editor too) and bakes the navigation mesh when the game starts.

const LABEL_HEIGHT := 0.45

var _labels := {}


func _enter_tree() -> void:
	# Before the children's _ready(), so they start with their mesh.
	_build_procedural_meshes()


func _ready() -> void:
	_make_labels.call_deferred()
	if Engine.is_editor_hint():
		return
	var region := get_node_or_null("Targets") as NavigationRegion3D
	if region != null:
		ShatterableMesh3D.rebake_navigation(region, 0.0)
	_build_help()
	var timer := Timer.new()
	timer.wait_time = 0.25
	timer.autostart = true
	timer.timeout.connect(_refresh_labels)
	add_child(timer)


const CONTROLS := [
	["WASD / Space", "move / jump"],
	["Mouse", "look"],
	["Left click", "shoot (throws a carried body)"],
	["F", "normal / heavy ammo"],
	["Right click", "sword, wheel tilts the cut"],
	["Q / R", "sword sharpness down / up"],
	["E", "grenade"],
	["T", "pick up / drop (up to 150 kg)"],
	["G", "restore everything"],
	["V", "show / hide weak points"],
	["H", "support graph of walls"],
	["N", "navigation mesh"],
	["K / L", "save / load destruction"],
	["F1", "hide / show this help"],
	["Esc", "release the mouse"],
]


## Fills the help panel: one row per key, so it fits small windows too.
func _build_help() -> void:
	var box := get_node_or_null("HUD/HelpPanel/Help") as VBoxContainer
	if box == null:
		return
	var title := Label.new()
	title.text = "Controls"
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", Color(1, 0.85, 0.4))
	box.add_child(title)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 0)
	box.add_child(grid)
	for row: Array in CONTROLS:
		var key := Label.new()
		key.text = row[0]
		key.add_theme_font_size_override("font_size", 13)
		key.add_theme_color_override("font_color", Color(0.6, 0.85, 1))
		grid.add_child(key)
		var action := Label.new()
		action.text = row[1]
		action.add_theme_font_size_override("font_size", 13)
		grid.add_child(action)
	var note := Label.new()
	note.text = "Labels above the test bodies show their settings.
More tests in the rows behind you."
	note.add_theme_font_size_override("font_size", 12)
	note.add_theme_color_override("font_color", Color(0.8, 0.8, 0.8))
	box.add_child(note)
	var panel := box.get_parent() as Control
	panel.reset_size()


func _shatterables() -> Array[ShatterableMesh3D]:
	var out: Array[ShatterableMesh3D] = []
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is ShatterableMesh3D and not (n.get_parent() is RigidBody3D and n.get_parent().has_meta(&"ms_fragment")):
			if n.has_meta(&"demo_title"):
				out.append(n)
		for c in n.get_children():
			if not (c is RigidBody3D and c.has_meta(&"ms_fragment")):
				stack.append(c)
	return out


func _make_labels() -> void:
	for sm in _shatterables():
		var label := Label3D.new()
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		label.font_size = 36
		label.outline_size = 10
		label.pixel_size = 0.0042
		label.modulate = Color(1, 1, 1)
		label.outline_modulate = Color(0, 0, 0, 0.85)
		label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
		label.text = _describe(sm)
		add_child(label) # not owned: never saved with the scene
		_labels[sm] = label
		_place(sm, label)


func _place(sm: ShatterableMesh3D, label: Label3D) -> void:
	var m := sm.mesh if sm.mesh != null else sm._source_mesh()
	if m == null:
		return
	var box := sm.global_transform * m.get_aabb()
	label.global_position = Vector3(box.get_center().x, box.end.y + LABEL_HEIGHT, box.get_center().z)


func _refresh_labels() -> void:
	var stats := get_node_or_null("HUD/StatusPanel/Lines/Stats") as Label
	if stats != null:
		var far := 0
		for b: Variant in ShatterableMesh3D._active_fragments:
			if is_instance_valid(b) and (b as Node).has_meta(&"ms_far"):
				far += 1
		stats.text = "Loose pieces: %d    simplified by LOD (far away): %d" % [ShatterableMesh3D.get_active_fragment_count(), far]
	for sm: Variant in _labels.keys():
		var label: Label3D = _labels[sm]
		if not is_instance_valid(sm):
			label.text = "(gone)"
			continue
		label.text = _describe(sm)
		if not sm.is_shattered():
			_place(sm, label)


static func _num(v: float) -> String:
	return ("%.1f" % v).trim_suffix(".0")


## A short summary of what this test body does.
func _describe(n: ShatterableMesh3D) -> String:
	var lines: Array[String] = []
	lines.append("[%s]" % String(n.get_meta(&"demo_title", n.name)))
	var bits: Array[String] = ["%d pieces" % n.fragment_count]
	if n.preset != ShatterableMesh3D.Preset.PRESET_CUSTOM:
		bits.append(String(ShatterableMesh3D.Preset.keys()[n.preset]).trim_prefix("PRESET_").capitalize())
	if not n.fracture_grain.is_equal_approx(Vector3.ONE):
		bits.append("grain %s" % n.fracture_grain)
	lines.append(", ".join(bits))
	if n.break_radius > 0.0:
		lines.append("breaks locally (r %.1f, %s)" % [n.break_radius,
				"chunks" if n.partial_mode == ShatterableMesh3D.PartialMode.PARTIAL_CHUNKS else "precise"])
	if n.body_mode == ShatterableMesh3D.BodyMode.BODY_RIGID:
		lines.append("rigid body" + (", breaks on impact > %.0f m/s" % n.break_impact_speed if n.break_impact_speed > 0.0 else ""))
	if n.hit_points > 1.0:
		lines.append("hit points %s / %s (cracks)" % [_num(n.get_remaining_hit_points()), _num(n.hit_points)])
	if n.explosion_speed < 0.0:
		lines.append("implosion" + (" + rebound" if n.implosion_rebound > 0.0 else "") +
				(" to axis" if n.explosion_origin == ShatterableMesh3D.ExplosionOrigin.ORIGIN_MESH_AXIS else ""))
	elif n.explosion_origin == ShatterableMesh3D.ExplosionOrigin.ORIGIN_MESH_CENTER:
		lines.append("explodes from centre (%.0f m/s)" % n.explosion_speed)
	if n.fragment_shatter_depth > 0:
		lines.append("pieces break again (%d levels)" % n.fragment_shatter_depth)
	if n.restorable:
		var r := "restore: " + ("rewind" if n.restore_style == ShatterableMesh3D.RestoreStyle.RESTORE_REWIND else "fly back")
		if n.auto_restore_delay > 0.0:
			r += ", self-repair after %.0f s" % n.auto_restore_delay
		lines.append(r)
	lines.append("cut resistance %.0f" % n.cut_resistance if n.cut_resistance > 0.0 else "any blade cuts it")
	var dmg: Array[String] = []
	for k in ["blunt", "sharp", "piercing", "explosive", "impact"]:
		var m: float = n.get(k + "_multiplier")
		var r: float = n.get(k + "_resistance")
		var txt := ""
		if m <= 0.0:
			txt = "%s immune" % k
		else:
			if not is_equal_approx(m, 1.0):
				txt = "%s x%s" % [k, _num(m)]
			if r > 0.0:
				txt = (txt if txt != "" else k) + " (needs strength %s)" % _num(r)
		if txt != "":
			dmg.append(txt)
	if not dmg.is_empty():
		lines.append("damage: " + ", ".join(dmg))
	if n.rebar:
		lines.append("rebar: %s, every %s m" % [String(ShatterRebar.Pattern.keys()[n.rebar_pattern]).trim_prefix("PATTERN_").to_lower(), _num(n.rebar_spacing.x)])
	if n.max_load > 0.0:
		lines.append("load %.0f / %.0f kg" % [n.get_current_load(), n.get_load_capacity()])
	lines.append("weight %s kg" % _num(snappedf(n.get_total_mass(), 0.1)))
	if n.deformable:
		lines.append("dents (tears after %s damage on one spot)" % _num(n.tear_damage) if n.tear_damage > 0.0 else "dents")
	if n.cut_marks:
		lines.append("cut marks" + (" (glowing)" if n.cut_glow_energy > 0.0 else ""))
	if n.lod_distance > 0.0:
		lines.append("LOD beyond %.0f m" % n.lod_distance)
	if n.has_meta(&"demo_hint"):
		lines.append(String(n.get_meta(&"demo_hint")))
	return "\n".join(lines)


#region Navigation mesh view

var _nav_view: MeshInstance3D


## Draws the baked navigation mesh (Godot's own debug view only appears when
## "Visible Navigation" is enabled before the game starts).
func toggle_navmesh_view() -> void:
	var region := get_node_or_null("Targets") as NavigationRegion3D
	if region == null:
		return
	if _nav_view != null:
		_nav_view.queue_free()
		_nav_view = null
		return
	_nav_view = MeshInstance3D.new()
	_nav_view.name = "NavmeshView"
	_nav_view.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.vertex_color_use_as_albedo = true
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_nav_view.material_override = mat
	add_child(_nav_view)
	_draw_navmesh(region)
	if not region.bake_finished.is_connected(_draw_navmesh.bind(region)):
		region.bake_finished.connect(_draw_navmesh.bind(region))


func _draw_navmesh(region: NavigationRegion3D) -> void:
	if _nav_view == null or region.navigation_mesh == null:
		return
	var nm := region.navigation_mesh
	var verts := nm.get_vertices()
	var im := ImmediateMesh.new()
	var lift := Vector3(0, 0.04, 0)
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in nm.get_polygon_count():
		var poly := nm.get_polygon(i)
		for k in range(1, poly.size() - 1):
			for v in [poly[0], poly[k], poly[k + 1]]:
				im.surface_set_color(Color(0.1, 0.8, 1.0, 0.28))
				im.surface_add_vertex(region.global_transform * verts[v] + lift)
	im.surface_end()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for i in nm.get_polygon_count():
		var poly := nm.get_polygon(i)
		for k in poly.size():
			im.surface_set_color(Color(0.1, 0.9, 1.0, 0.9))
			im.surface_add_vertex(region.global_transform * verts[poly[k]] + lift)
			im.surface_set_color(Color(0.1, 0.9, 1.0, 0.9))
			im.surface_add_vertex(region.global_transform * verts[poly[(k + 1) % poly.size()]] + lift)
	im.surface_end()
	_nav_view.mesh = im

#endregion


#region Procedural test meshes

func _build_procedural_meshes() -> void:
	for sm in _shatterables():
		if sm.mesh != null or not sm.has_meta(&"demo_procedural"):
			continue
		match String(sm.get_meta(&"demo_procedural")):
			"door_frame":
				sm.mesh = extrude_polygon(PackedVector2Array([Vector2(-1.3, 0), Vector2(-0.6, 0), Vector2(-0.6, 2.2),
						Vector2(0.6, 2.2), Vector2(0.6, 0), Vector2(1.3, 0), Vector2(1.3, 3.0), Vector2(-1.3, 3.0)]), 0.5)
			"two_materials":
				sm.mesh = _two_material_box()
			"rock":
				sm.mesh = _rock()


## A closed prism: [param outline] (counter-clockwise, XY plane) extruded
## along Z by [param depth]. One surface, flat normals.
static func extrude_polygon(outline: PackedVector2Array, depth: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var idx := Geometry2D.triangulate_polygon(outline)
	var zf := depth * 0.5
	for k in range(0, idx.size(), 3):
		var a := outline[idx[k]]
		var b := outline[idx[k + 1]]
		var c := outline[idx[k + 2]]
		_tri(st, Vector3(a.x, a.y, zf), Vector3(b.x, b.y, zf), Vector3(c.x, c.y, zf), Vector3.BACK)
		_tri(st, Vector3(a.x, a.y, -zf), Vector3(b.x, b.y, -zf), Vector3(c.x, c.y, -zf), Vector3.FORWARD)
	for i in outline.size():
		var p := outline[i]
		var q := outline[(i + 1) % outline.size()]
		var n := Vector3(q.y - p.y, p.x - q.x, 0).normalized() # outward for CCW outlines
		var p0 := Vector3(p.x, p.y, zf)
		var p1 := Vector3(q.x, q.y, zf)
		var p2 := Vector3(q.x, q.y, -zf)
		var p3 := Vector3(p.x, p.y, -zf)
		_tri(st, p0, p1, p2, n)
		_tri(st, p0, p2, p3, n)
	st.generate_tangents()
	return st.commit()


## Adds a triangle facing [param n] with Godot's clockwise winding.
static func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, n: Vector3) -> void:
	if (b - a).cross(c - a).dot(n) > 0.0:
		var t := b
		b = c
		c = t
	var u := n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized()
	var v := n.cross(u)
	for p in [a, b, c]:
		st.set_normal(n)
		st.set_uv(Vector2(p.dot(u), p.dot(v)))
		st.add_vertex(p)


## Box with wooden sides (surface 0) and metal caps (surface 1).
func _two_material_box() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var h := 0.55
	var faces := {
		Vector3.RIGHT: 0, Vector3.LEFT: 0, Vector3.BACK: 0, Vector3.FORWARD: 0, Vector3.UP: 1, Vector3.DOWN: 1,
	}
	for surface in 2:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for n: Vector3 in faces:
			if faces[n] != surface:
				continue
			var u := n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized()
			var v := n.cross(u)
			var c := n * h
			var p0 := c + (u + v) * h
			var p1 := c + (u - v) * h
			var p2 := c + (-u - v) * h
			var p3 := c + (-u + v) * h
			_tri(st, p0, p1, p2, n)
			_tri(st, p0, p2, p3, n)
		st.generate_tangents()
		st.commit(mesh)
	return mesh


## A lumpy rock: a sphere pushed in and out by noise (still watertight).
func _rock() -> ArrayMesh:
	var sphere := SphereMesh.new()
	sphere.radius = 0.7
	sphere.height = 1.2
	sphere.radial_segments = 24
	sphere.rings = 12
	var arrays := sphere.get_mesh_arrays()
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var noise := FastNoiseLite.new()
	noise.seed = 11
	noise.frequency = 1.6
	for i in verts.size():
		var p := verts[i]
		verts[i] = p * (1.0 + noise.get_noise_3dv(p) * 0.35)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = null
	arrays[Mesh.ARRAY_TANGENT] = null
	var st := SurfaceTool.new()
	st.create_from_arrays(arrays)
	st.generate_normals()
	st.generate_tangents()
	return st.commit()

#endregion
