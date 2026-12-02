extends SceneTree
## Scene-level checks in the demo level: impacts, area damage, rewind,
## self-repair, save/load and navigation through a shot hole.
## Run: godot --headless --path <project> --script res://tests/scene_tests.gd

var _failures := 0
var _checks := 0
var _frame := 0
var _scene: Node
var _state: Dictionary
var _events: Array = []
var _laser_cut: Array = []
var _glass_bodies: Array = []
var _glass_merged := false
var _rubber_dent := 0.0
var _rebar_pieces: Array = []


func _aim_player_at(player: CharacterBody3D, target: Vector3) -> void:
	player.global_position = target + Vector3(0, -0.9, 1.6)
	player.rotation = Vector3.ZERO
	var head := player.get_node("Head") as Node3D
	var cam := player.get_node("Head/Camera3D") as Camera3D
	var d := target - cam.global_position
	head.rotation.x = atan2(d.y, Vector2(d.x, d.z).length())
var _tear_events_before := 0


func _max_offset(sm: ShatterableMesh3D) -> float:
	var m := 0.0
	if sm._dent != null:
		for o in sm._dent.offsets:
			m = maxf(m, o.length())
	return m


func _check(ok: bool, what: String) -> void:
	_checks += 1
	print("  ", "ok    " if ok else "FAIL  ", what)
	if not ok:
		_failures += 1


func _t(path: String) -> Node:
	return _scene.get_node(path)


## Resting pieces of a wall (with an obstacle) whose spot is not walkable.
func _nav_blocked_spots(region: NavigationRegion3D, wall: String) -> int:
	var blocked := 0
	for b: Variant in ShatterableMesh3D._active_fragments:
		if not is_instance_valid(b) or not (b as Node).has_node("NavObstacle"):
			continue
		var o: Variant = (b as Node).get_meta(&"ms_owner", null)
		if not is_instance_valid(o) or (o as Node).name != wall:
			continue
		var p := (b as Node3D).global_position
		var q := NavigationServer3D.map_get_closest_point(region.get_navigation_map(), Vector3(p.x, 0.0, p.z))
		if Vector2(q.x - p.x, q.z - p.z).length() > 0.05:
			blocked += 1
	return blocked


## Number of pieces of a wall that currently carry a navigation obstacle.
func _nav_obstacles(wall: String) -> int:
	return ShatterableMesh3D._active_fragments.filter(func(b: Variant) -> bool:
			if not is_instance_valid(b) or not (b as Node).has_node("NavObstacle"):
				return false
			var o: Variant = (b as Node).get_meta(&"ms_owner", null)
			return is_instance_valid(o) and (o as Node).name == wall).size()


func _physics_process(_delta: float) -> bool:
	_frame += 1
	if not _glass_bodies.is_empty() and not _glass_merged:
		# Merged: the remaining pane is shown as one piece and its fragments are hidden.
		var hidden := 0
		for b: Variant in _glass_bodies:
			if is_instance_valid(b) and not (b as Node3D).visible:
				hidden += 1
		var ghost := _scene.get_children().any(func(c: Node) -> bool:
				return c is MeshInstance3D and c.get_script() == null and (c as Node3D).visible and c != _scene.get_node_or_null("NavmeshView"))
		_glass_merged = ghost and hidden >= _glass_bodies.size() - 2
	match _frame:
		1:
			_scene = load("res://addons/mesh_shatterer/demo/demo_scene.tscn").instantiate()
			root.add_child(_scene)
			current_scene = _scene
		20:
			for n in _scene.get_tree().get_nodes_in_group(ShatterableMesh3D.ALL_GROUP):
				var sm := n as ShatterableMesh3D
				sm.broke.connect(func(kind: StringName, _p: Vector3, _s: float, _f: Array) -> void: _events.append([sm.name, kind]))
			var block := RigidBody3D.new()
			var col := CollisionShape3D.new()
			var shape := BoxShape3D.new()
			shape.size = Vector3(0.6, 0.6, 0.6)
			col.shape = shape
			block.add_child(col)
			block.add_child(ShatterImpactSource.new())
			block.mass = 80.0
			_scene.add_child(block)
			block.global_position = (_t("Targets/Crate") as Node3D).global_position + Vector3(0, 3.5, 0)
			var statue: ShatterableMesh3D = _t("Targets/RestoreStatue")
			statue.shatter(statue.global_position + Vector3(0, 0.3, 0.6), Vector3(0, 0, -10))
			var gw: ShatterableMesh3D = _t("Targets/ImpactWall")
			for x in [-0.4, 0.4]:
				for y in [-1.0, -0.4]:
					gw.shatter(gw.global_transform * Vector3(x, y, 0.2), Vector3(0, 0, -20))
			var dw: ShatterableMesh3D = _t("Targets/DebrisWall")
			for x in [-0.4, 0.4]:
				for y in [-1.0, -0.4]:
					dw.shatter(dw.global_transform * Vector3(x, y, 0.2), Vector3(0, 0, -20))
		90:
			_check(_events.has([&"Crate", &"shatter"]), "a falling heavy body breaks the crate (impact damage)")
			_events.clear()
			ShatterableMesh3D.explode_at(_scene, (_t("Targets/Sphere") as Node3D).global_position + Vector3(0, 0, 1.0), 2.5, 3.0, 8.0)
			_check(_events.has([&"Sphere", &"shatter"]), "explode_at breaks meshes in range")
			var statue: ShatterableMesh3D = _t("Targets/RestoreStatue")
			_check(statue._tracks.size() > 5, "rewind: piece motion is recorded")
			statue.restore()
			var orb: ShatterableMesh3D = _t("Targets/ImplosionOrb")
			orb.auto_restore_delay = 1.0
			orb.shatter()
		400:
			var statue: ShatterableMesh3D = _t("Targets/RestoreStatue")
			_check(not statue.is_shattered() and statue.visible, "rewind restores the statue")
			_check(not (_t("Targets/ImplosionOrb") as ShatterableMesh3D).is_shattered(), "self-repair after the delay")
			var region: NavigationRegion3D = _t("Targets")
			var path := NavigationServer3D.map_get_path(region.get_navigation_map(), Vector3(0, 0, -7.5), Vector3(0, 0, -1.5), true)
			_check(path.size() > 0 and path[path.size() - 1].distance_to(Vector3(0, 0.5, -1.5)) < 0.6,
					"navmesh is rebaked: a path leads through the shot hole")
			_check(_nav_obstacles("ImpactWall") == 0, "wall A: the navmesh ignores its rubble")
			# Physics differs a little between platforms (the rubble may or may not
			# plug the whole hole), so check the rubble spots themselves.
			_check(_nav_obstacles("DebrisWall") > 0 and _nav_blocked_spots(region, "DebrisWall") > 0,
					"wall B: its resting rubble is cut out of the navmesh")
			_state = bytes_to_var(var_to_bytes(ShatterableMesh3D.save_scene_state(_scene)))
			get_nodes_in_group(ShatterableMesh3D.RESTORE_GROUP).map(func(n: Node) -> Variant: return n.restore(0.0))
		410:
			ShatterableMesh3D.load_scene_state(_scene, _state)
		415:
			var gw: ShatterableMesh3D = _t("Targets/ImpactWall")
			_check(gw._base_geom != null and ShatterGeometry.from_mesh(gw.mesh).triangle_count() > 12,
					"load_scene_state brings the shot wall back")
			_check(ShatterableMesh3D.get_active_fragment_count() == (_state["pieces"] as Array).size(),
					"load_scene_state brings all loose pieces back")
			_check(ShatterableMesh3D._active_fragments.any(func(b: Variant) -> bool:
					return is_instance_valid(b) and (b as Node).has_meta(&"ms_nav_debris")),
					"loaded rubble of wall B still blocks the navmesh")
			var statue: ShatterableMesh3D = _t("Targets/RestoreStatue")
			_check(statue._restore_items.size() > 0 or not statue.is_shattered(), "loaded pieces know their home position")
			get_nodes_in_group(ShatterableMesh3D.RESTORE_GROUP).map(func(n: Node) -> Variant: return n.restore())
		700:
			var left := ShatterableMesh3D.get_active_fragment_count()
			_check(left == 0, "after loading, G (restore) brings every piece home (%d left)" % left)
			# Door frame: with the left post gone, the lintel above the gap must fall.
			var door: ShatterableMesh3D = _t("Targets/DoorFrame")
			door.random_seed = 3
			door.shatter(door.global_transform * Vector3(0, 2.6, 0.25))
			for k in 20:
				door.shatter(door.global_transform * Vector3(-0.95 + (k % 2) * 0.3, 0.1 + (k / 2) * 0.22, 0.25))
			var hanging := 0
			for i in door._chunk_nodes.size():
				if door._chunk_nodes[i] != null:
					var o: Vector3 = door._chunk_data.offsets[i]
					if o.y > 2.2 and o.x < -0.6:
						hanging += 1
			_check(hanging == 0, "door frame: no lintel piece hangs over the destroyed post")
		710:
			_events.clear()
			# Damage types: bullets glance off steel, blunt blows smash ice.
			var steel: ShatterableMesh3D = _t("Targets/SteelPlate")
			for k in 5:
				steel.hit(steel.global_position + Vector3(0, 0, 0.1), Vector3(0, 0, -30), 1.0, ShatterableMesh3D.DamageType.DAMAGE_PIERCING)
			_check(not steel.is_shattered() and steel.get_remaining_hit_points() == steel.hit_points
					and _events.has([&"SteelPlate", &"deflect"]), "damage types: bullets glance off the steel plate")
			steel.hit(steel.global_position + Vector3(0, 0, 0.1), Vector3(0, 0, -30), 1.0, ShatterableMesh3D.DamageType.DAMAGE_PIERCING, 4.0)
			_check(is_equal_approx(steel.get_remaining_hit_points(), steel.hit_points - 0.5),
					"damage types: a heavy bullet (strength 4 >= resistance 3) does half damage")
			ShatterableMesh3D.explode_at(_scene, steel.global_position + Vector3(0, 0, 0.1), 2.0, 3.0, 4.0)
			_check(steel.is_shattered(), "damage types: a grenade breaks the steel plate")
			var ice: ShatterableMesh3D = _t("Targets/IceBlock")
			ice.strike(Plane(Vector3.UP, ice.global_position.y), ice.global_position, 5.0, Vector3(0, 0, -2), 1.0)
			_check(ice.is_shattered(), "damage types: one blunt blow (dull blade) smashes the ice block")
			# Concave pieces got their compound collision in the background.
			var torus: ShatterableMesh3D = _t("Targets/Torus")
			_check(torus.fracture_data != null and torus.fracture_data.collision_parts.any(func(p: Variant) -> bool:
					return p is Array and not (p as Array).is_empty()), "torus: compound collision prepared in the background")
			# Cut marks.
			var beam: ShatterableMesh3D = _t("Targets/CutBeam")
			var cut := beam.slice(Plane(Vector3(0.2, 1, 0).normalized(), beam.global_position + Vector3(0, 0.3, 0)))
			var marks := beam.find_children("*", "Decal", false, false).size()
			for b in cut:
				marks += b.find_children("*", "Decal", false, false).size()
			_check(cut.size() > 0 and marks >= 2, "cut marks on both sides of the cut (%d)" % marks)
			var bar: ShatterableMesh3D = _t("Targets/LaserBar")
			_laser_cut = bar.slice(Plane(Vector3.UP, bar.global_position + Vector3(0, 0.2, 0)), Vector3(0, 0, -1))
			# LOD: the tower is > 8 m from the player's camera.
			(_t("Targets/LodTower") as ShatterableMesh3D).shatter()
			# Dents: the metal door bends in, and tears open after 6 hits on one spot.
			var door: ShatterableMesh3D = _t("Targets/MetalDoor")
			var spot := door.global_position + Vector3(0.2, 0.3, 0.04)
			door.hit(spot, Vector3(0, 0, -20), 1.0)
			var deepest := 0.0
			for o in door._dent.offsets:
				deepest = maxf(deepest, o.length())
			_check(_events.has([&"MetalDoor", &"dent"]) and deepest > 0.03 and not door.is_shattered(),
					"dents: a hit pushes the metal door in (%.3f)" % deepest)
			_tear_events_before = _events.count([&"MetalDoor", &"tear"])
			for k in 5:
				door.hit(spot, Vector3(0, 0, -20), 1.0)
			# Rebar: broken-off pieces hang on the rods; a grenade cuts the rods.
			var rw: ShatterableMesh3D = _t("Targets/RebarWall")
			_rebar_pieces = rw.hit(rw.global_position + Vector3(0.1, 0.2, 0.15), Vector3(0, 0, -20), 1.0)
			var pinned := _rebar_pieces.filter(func(b: RigidBody3D) -> bool: return b.get_node_or_null("RebarPin") != null).size()
			_check(pinned > _rebar_pieces.size() / 2, "rebar: broken-off pieces hang on the rods (%d of %d)" % [pinned, _rebar_pieces.size()])
			# Weak points: one hit there breaks, elsewhere the wall only cracks.
			var ww: ShatterableMesh3D = _t("Targets/WeakWall")
			var weak := ww.hit((ww.get_node("Weak0") as Node3D).global_position, Vector3(0, 0, -20), 1.0)
			var normal := ww.hit(ww.global_position + Vector3(0.3, 0.3, 0.12), Vector3(0, 0, -20), 1.0)
			_check(weak.size() > 0 and normal.is_empty(), "weak points: a weak spot breaks on the first hit, the rest only cracks")
			# Weight: pieces add up to the original's weight.
			var heavy := _scene.find_child("HeavyCrate", true, false) as ShatterableMesh3D
			var parts := heavy.shatter()
			var sum := 0.0
			for b in parts:
				sum += b.mass
			_check(absf(sum - 100.0) < 0.5, "weight: the pieces of the 100 kg crate weigh %.1f kg together" % sum)
			# Carrying: the player lifts a rigid test body, not the 400 kg block.
			var player := _t("DemoPlayer") as CharacterBody3D
			var light := (_scene.find_child("LightCrate", true, false) as ShatterableMesh3D).get_rigid_body()
			_aim_player_at(player, light.global_position)
			player.call("_grab_or_drop")
			_check(player.get("_held") == light, "carrying: T lifts the 20 kg crate")
			player.call("_grab_or_drop")
			var block := (_scene.find_child("SteelBlock", true, false) as ShatterableMesh3D).get_rigid_body()
			_aim_player_at(player, block.global_position)
			player.call("_grab_or_drop")
			_check(player.get("_held") == null, "carrying: the 400 kg block is too heavy")
			# Springy dents (rubber) and a sound slot.
			var rubber: ShatterableMesh3D = _t("Targets/RubberBlock")
			rubber.dent_sounds = [AudioStreamGenerator.new()] as Array[AudioStream]
			var players_before := _scene.find_children("*", "AudioStreamPlayer3D", false, false).size()
			rubber.hit(rubber.global_position + Vector3(0, 0.1, 0.5), Vector3(0, 0, -20), 1.0)
			_rubber_dent = _max_offset(rubber)
			_check(_scene.find_children("*", "AudioStreamPlayer3D", false, false).size() > players_before,
					"sounds: the dent plays the assigned dent sound")
			# Load: four 25 kg weights on the 120 kg plank are fine.
			var plank: ShatterableMesh3D = _t("Targets/Plank")
			for i in 4:
				var w: RigidBody3D = _t("Weight%d" % i)
				w.global_position = plank.global_position + Vector3(-0.9 + i * 0.6, 0.3, 0)
			# Rewind of a cut and then broken glass pane.
			var glass: ShatterableMesh3D = _t("Targets/GlassPane")
			glass.restore_style = ShatterableMesh3D.RestoreStyle.RESTORE_REWIND
			glass.auto_restore_delay = 0.0
			glass.slice(Plane(Vector3.UP, glass.global_position + Vector3(0, 0.2, 0)), Vector3(0, 0, -1))
		750:
			(_t("Targets/GlassPane") as ShatterableMesh3D).shatter()
		800:
			ShatterableMesh3D.explode_at(_scene, (_t("Targets/RebarWall") as Node3D).global_position + Vector3(0.1, 0.2, 0.4), 1.2, 3.0, 2.0)
		810:
			var still := _rebar_pieces.filter(func(b: Variant) -> bool:
					return is_instance_valid(b) and (b as Node).get_node_or_null("RebarPin") != null).size()
			_check(still < _rebar_pieces.size() / 2, "rebar: a grenade cuts the rods and the pieces drop (%d still hang)" % still)
		820:
			var rubber: ShatterableMesh3D = _t("Targets/RubberBlock")
			_check(_rubber_dent > 0.05 and _max_offset(rubber) < _rubber_dent * 0.3,
					"springy dents: the rubber dent springs back (%.3f -> %.3f)" % [_rubber_dent, _max_offset(rubber)])
			var plank: ShatterableMesh3D = _t("Targets/Plank")
			_check(not plank.is_shattered() and plank.get_current_load() > 90.0,
					"load: the plank carries 100 kg (%.0f kg)" % plank.get_current_load())
			var extra := RigidBody3D.new()
			var col := CollisionShape3D.new()
			var box := BoxShape3D.new()
			box.size = Vector3(0.4, 0.4, 0.4)
			col.shape = box
			extra.add_child(col)
			extra.mass = 30.0
			_scene.add_child(extra)
			extra.global_position = plank.global_position + Vector3(0, 0.8, 0)
			# Weak point: two hits at the door lock tear it open.
			var door: ShatterableMesh3D = _t("Targets/MetalDoor")
			_check(_events.has([&"MetalDoor", &"tear"]) and not door.is_shattered(),
					"dents: six hits on one spot tear a piece out of the door")
			_events.clear()
			var lock := (door.get_node("Lock") as Node3D).global_position
			door.hit(lock, Vector3(0, 0, -20), 1.0)
			door.hit(lock, Vector3(0, 0, -20), 1.0)
		900:
			var glow := -1.0
			for b in _laser_cut:
				if is_instance_valid(b):
					for d in b.find_children("*", "Decal", false, false):
						glow = (d as Decal).emission_energy
			_check(glow >= 0.0 and glow < 7.0, "laser cut: the glow cools down (%.1f)" % glow)
			var far := 0
			var frozen := 0
			for b: Variant in ShatterableMesh3D._active_fragments:
				if is_instance_valid(b) and (b as Node).has_meta(&"ms_far"):
					far += 1
					if (b as RigidBody3D).freeze:
						frozen += 1
			_check(far > 5 and frozen > 0, "LOD: far pieces are simplified (%d far, %d frozen)" % [far, frozen])
			var door: ShatterableMesh3D = _t("Targets/MetalDoor")
			_check(_events.has([&"MetalDoor", &"tear"]) and not door.is_shattered(),
					"weak point: two hits at the door lock tear it open")
			_check((_t("Targets/Plank") as ShatterableMesh3D).is_shattered(), "load: 130 kg break the plank")
			# Rebar: destroy the whole wall; bare rods must not keep pieces in the air.
			var rw: ShatterableMesh3D = _t("Targets/RebarWall")
			var rng := RandomNumberGenerator.new()
			rng.seed = 3
			for k in 60:
				rw.hit(rw.global_position + Vector3(rng.randf_range(-1.4, 1.4), rng.randf_range(-1.1, 1.2), 0.15), Vector3(0, 0, -20), 1.0)
			var glass: ShatterableMesh3D = _t("Targets/GlassPane")
			for it: Array in glass._restore_items:
				_glass_bodies.append(it[0])
			glass.restore()
		1200:
			_check(_glass_merged, "rewind: the glass fragments merge back into the cut pane before the cut heals")
			_check(not (_t("Targets/GlassPane") as ShatterableMesh3D).is_shattered(), "rewind: the cut and broken glass pane is whole again")
			var hanging := ShatterableMesh3D._active_fragments.filter(func(b: Variant) -> bool:
					return is_instance_valid(b) and (b as Node).get_node_or_null("RebarPin") != null).size()
			_check(hanging == 0, "rebar: without standing concrete the rods fall and hold nothing (%d hang)" % hanging)
			print("%d checks, %d failed" % [_checks, _failures])
			quit(1 if _failures > 0 else 0)
	return false
