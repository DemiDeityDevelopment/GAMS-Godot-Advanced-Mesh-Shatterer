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
var _web: Array = []
var _inv_web: Array = []
var _inv_center := Vector3.ZERO
var _inv_outer_first := false
var _watch_notch_rewind := false
var _loose_part: GAMSShatterableMesh3D
var _notch_rewind_seen := false


func _home_dist(b: RigidBody3D) -> float:
	return b.global_position.distance_to(_inv_center)
var _rebar_pieces: Array = []


func _aim_player_at(player: CharacterBody3D, target: Vector3) -> void:
	player.global_position = target + Vector3(0, -0.9, 1.6)
	player.rotation = Vector3.ZERO
	var head := player.get_node("Head") as Node3D
	var cam := player.get_node("Head/Camera3D") as Camera3D
	var d := target - cam.global_position
	head.rotation.x = atan2(d.y, Vector2(d.x, d.z).length())
var _tear_events_before := 0


func _max_offset(sm: GAMSShatterableMesh3D) -> float:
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
	for b: Variant in GAMSShatterableMesh3D._active_fragments:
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
	return GAMSShatterableMesh3D._active_fragments.filter(func(b: Variant) -> bool:
			if not is_instance_valid(b) or not (b as Node).has_node("NavObstacle"):
				return false
			var o: Variant = (b as Node).get_meta(&"ms_owner", null)
			return is_instance_valid(o) and (o as Node).name == wall).size()


func _physics_process(_delta: float) -> bool:
	_frame += 1
	if _watch_notch_rewind:
		var blk: GAMSShatterableMesh3D = _t("Targets/CarveBlock")
		var ghost := _scene.get_children().any(func(c: Node) -> bool:
				return c is MeshInstance3D and c.get_script() == null and (c as Node3D).visible and c.name.begins_with("@MeshInstance3D"))
		if ghost and not blk.visible:
			_notch_rewind_seen = true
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
			_scene = load("res://addons/gams_godot_advanced_mesh_shatterer/demo/demo_scene.tscn").instantiate()
			# The conveyor belts make new pieces all the time (own test:
			# tests/tool_tests.gd); here they would only disturb the counts.
			for n in ["ConveyorBlade", "ConveyorHammer", "ConveyorNotch", "ConveyorGang", "ConveyorFactory", "ConveyorKnives", "BladeClash", "SharpFaces"]:
				var c := _scene.get_node_or_null(n)
				if c != null:
					_scene.remove_child(c)
					c.free()
			root.add_child(_scene)
			current_scene = _scene
			# The breaching walker (T84) shoots its wall all the time; its
			# pieces would push older ones out of the piece budget.
			var breacher := _scene.find_child("BreachWalker", true, false)
			if breacher != null:
				breacher.process_mode = Node.PROCESS_MODE_DISABLED
		20:
			for n in _scene.get_tree().get_nodes_in_group(GAMSShatterableMesh3D.ALL_GROUP):
				var sm := n as GAMSShatterableMesh3D
				sm.broke.connect(func(kind: StringName, _p: Vector3, _s: float, _f: Array) -> void: _events.append([sm.name, kind]))
			var block := RigidBody3D.new()
			var col := CollisionShape3D.new()
			var shape := BoxShape3D.new()
			shape.size = Vector3(0.6, 0.6, 0.6)
			col.shape = shape
			block.add_child(col)
			block.add_child(GAMSShatterImpactSource.new())
			block.mass = 80.0
			_scene.add_child(block)
			block.global_position = (_t("Targets/Crate") as Node3D).global_position + Vector3(0, 3.5, 0)
			var statue: GAMSShatterableMesh3D = _t("Targets/RestoreStatue")
			statue.shatter(statue.global_position + Vector3(0, 0.3, 0.6), Vector3(0, 0, -10))
			var gw: GAMSShatterableMesh3D = _t("Targets/ImpactWall")
			for x in [-0.4, 0.4]:
				for y in [-1.0, -0.4]:
					gw.shatter(gw.global_transform * Vector3(x, y, 0.2), Vector3(0, 0, -20))
			var dw: GAMSShatterableMesh3D = _t("Targets/DebrisWall")
			for x in [-0.4, 0.4]:
				for y in [-1.0, -0.4]:
					dw.shatter(dw.global_transform * Vector3(x, y, 0.2), Vector3(0, 0, -20))
		90:
			_check(_events.has([&"Crate", &"shatter"]), "a falling heavy body breaks the crate (impact damage)")
			_events.clear()
			GAMSShatterableMesh3D.explode_at(_scene, (_t("Targets/Sphere") as Node3D).global_position + Vector3(0, 0, 1.0), 2.5, 3.0, 8.0)
			_check(_events.has([&"Sphere", &"shatter"]), "explode_at breaks meshes in range")
			var statue: GAMSShatterableMesh3D = _t("Targets/RestoreStatue")
			_check(statue._tracks.size() > 5, "rewind: piece motion is recorded")
			statue.restore()
			var orb: GAMSShatterableMesh3D = _t("Targets/ImplosionOrb")
			orb.auto_restore_delay = 1.0
			orb.shatter()
		400:
			var statue: GAMSShatterableMesh3D = _t("Targets/RestoreStatue")
			_check(not statue.is_shattered() and statue.visible, "rewind restores the statue")
			_check(not (_t("Targets/ImplosionOrb") as GAMSShatterableMesh3D).is_shattered(), "self-repair after the delay")
			var region: NavigationRegion3D = _t("Targets")
			var path := NavigationServer3D.map_get_path(region.get_navigation_map(), Vector3(0, 0, -7.5), Vector3(0, 0, -1.5), true)
			_check(path.size() > 0 and path[path.size() - 1].distance_to(Vector3(0, 0.5, -1.5)) < 0.6,
					"navmesh is rebaked: a path leads through the shot hole")
			_check(_nav_obstacles("ImpactWall") == 0, "wall A: the navmesh ignores its rubble")
			# Physics differs a little between platforms (the rubble may or may not
			# plug the whole hole), so check the rubble spots themselves.
			_check(_nav_obstacles("DebrisWall") > 0 and _nav_blocked_spots(region, "DebrisWall") > 0,
					"wall B: its resting rubble is cut out of the navmesh")
			_state = bytes_to_var(var_to_bytes(GAMSShatterableMesh3D.save_scene_state(_scene)))
			get_nodes_in_group(GAMSShatterableMesh3D.RESTORE_GROUP).map(func(n: Node) -> Variant: return n.restore(0.0))
		410:
			GAMSShatterableMesh3D.load_scene_state(_scene, _state)
		415:
			var gw: GAMSShatterableMesh3D = _t("Targets/ImpactWall")
			_check(gw._base_geom != null and GAMSShatterGeometry.from_mesh(gw.mesh).triangle_count() > 12,
					"load_scene_state brings the shot wall back")
			_check(GAMSShatterableMesh3D.get_active_fragment_count() == (_state["pieces"] as Array).size(),
					"load_scene_state brings all loose pieces back")
			_check(GAMSShatterableMesh3D._active_fragments.any(func(b: Variant) -> bool:
					return is_instance_valid(b) and (b as Node).has_meta(&"ms_nav_debris")),
					"loaded rubble of wall B still blocks the navmesh")
			var statue: GAMSShatterableMesh3D = _t("Targets/RestoreStatue")
			_check(statue._restore_items.size() > 0 or not statue.is_shattered(), "loaded pieces know their home position")
			get_nodes_in_group(GAMSShatterableMesh3D.RESTORE_GROUP).map(func(n: Node) -> Variant: return n.restore())
		700:
			# (The falling ball goes back up and breaks again when it lands; the
			# shooting walker shoots its wall open again right away.)
			var left := GAMSShatterableMesh3D._active_fragments.filter(func(b: Variant) -> bool:
				if not is_instance_valid(b) or (b as Node).is_queued_for_deletion() or (b as Node).has_meta(&"ms_fading"):
					return false
				var o: Variant = (b as Node).get_meta(&"ms_owner", null)
				return not (is_instance_valid(o) and (o as Node).name in ["DropBall"])).size()
			_check(left == 0, "after loading, G (restore) brings every piece home (%d left)" % left)
			# Door frame: with the left post gone, the lintel above the gap must fall.
			var door: GAMSShatterableMesh3D = _t("Targets/DoorFrame")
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
			var steel: GAMSShatterableMesh3D = _t("Targets/SteelPlate")
			for k in 5:
				steel.hit(steel.global_position + Vector3(0, 0, 0.1), Vector3(0, 0, -30), 1.0, GAMSShatterableMesh3D.DamageType.DAMAGE_PIERCING)
			_check(not steel.is_shattered() and steel.get_remaining_hit_points() == steel.hit_points
					and _events.has([&"SteelPlate", &"deflect"]), "damage types: bullets glance off the steel plate")
			steel.hit(steel.global_position + Vector3(0, 0, 0.1), Vector3(0, 0, -30), 1.0, GAMSShatterableMesh3D.DamageType.DAMAGE_PIERCING, 4.0)
			_check(is_equal_approx(steel.get_remaining_hit_points(), steel.hit_points - 0.5),
					"damage types: a heavy bullet (strength 4 >= resistance 3) does half damage")
			GAMSShatterableMesh3D.explode_at(_scene, steel.global_position + Vector3(0, 0, 0.1), 2.0, 3.0, 4.0)
			_check(steel.is_shattered(), "damage types: a grenade breaks the steel plate")
			var ice: GAMSShatterableMesh3D = _t("Targets/IceBlock")
			ice.strike(Plane(Vector3.UP, ice.global_position.y), ice.global_position, 5.0, Vector3(0, 0, -2), 1.0)
			_check(ice.is_shattered(), "damage types: one blunt blow (dull blade) smashes the ice block")
			# Concave pieces got their compound collision in the background.
			var torus: GAMSShatterableMesh3D = _t("Targets/Torus")
			_check(torus.fracture_data != null and torus.fracture_data.collision_parts.any(func(p: Variant) -> bool:
					return p is Array and not (p as Array).is_empty()), "torus: compound collision prepared in the background")
			# Cut marks.
			var beam: GAMSShatterableMesh3D = _t("Targets/CutBeam")
			var cut := beam.slice(Plane(Vector3(0.2, 1, 0).normalized(), beam.global_position + Vector3(0, 0.3, 0)))
			var marks := beam.find_children("*", "Decal", false, false).size()
			for b in cut:
				marks += b.find_children("*", "Decal", false, false).size()
			_check(cut.size() > 0 and marks >= 2, "cut marks on both sides of the cut (%d)" % marks)
			var bar: GAMSShatterableMesh3D = _t("Targets/LaserBar")
			_laser_cut = bar.slice(Plane(Vector3.UP, bar.global_position + Vector3(0, 0.2, 0)), Vector3(0, 0, -1))
			# LOD: the tower is > 8 m from the player's camera.
			(_t("Targets/LodTower") as GAMSShatterableMesh3D).shatter()
			# Dents: the metal door bends in, and tears open after 6 hits on one spot.
			var door: GAMSShatterableMesh3D = _t("Targets/MetalDoor")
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
			# Notches: two vertical notches and a horizontal one cut a corner out.
			var blk: GAMSShatterableMesh3D = _t("Targets/CarveBlock")
			var c := blk.global_position
			var n1 := blk.notch(Plane(Vector3.RIGHT, c + Vector3(0.2, 0, 0)), c + Vector3(0.2, 0.6, 0), Vector3.DOWN, 0.5, 1.4, 0.03)
			_check(n1.is_empty() and blk._base_geom != null and not blk.is_shattered(), "notch: a notch stays in the mesh without cutting it through")
			blk.notch(Plane(Vector3.BACK, c + Vector3(0, 0, 0.2)), c + Vector3(0, 0.6, 0.2), Vector3.DOWN, 0.5, 1.4, 0.03)
			var cut_out := blk.notch(Plane(Vector3.UP, c + Vector3(0, 0.15, 0)), c + Vector3(0.7, 0.15, 0.35), Vector3.LEFT, 0.5, 0.8, 0.03)
			_check(cut_out.size() > 0 and not blk.is_shattered(), "notch: crossing notches cut a piece out (%d)" % cut_out.size())
			var piece_sm := cut_out[0].get_node_or_null("Mesh") as GAMSShatterableMesh3D if not cut_out.is_empty() else null
			_check(piece_sm != null and piece_sm.shatterable, "notch: the cut-out piece can still be broken")
			# Inverse spider web: the outer shards go first.
			var inv_win: GAMSShatterableMesh3D = _t("Targets/InverseWindow")
			_inv_web = inv_win.hit(inv_win.global_position + Vector3(-0.2, 0.1, 0.03), Vector3(0, 0, -30), 1.0)
			_inv_center = inv_win.global_position + Vector3(-0.2, 0.1, 0.0)
			# Moebius bands: cut along the middle, one notch per frame.
			_scene.call("cut_mobius_bands")
			# Spider web: the window's shards stay in place first.
			var win: GAMSShatterableMesh3D = _t("Targets/SpiderWindow")
			_web = win.hit(win.global_position + Vector3(0.3, 0.2, 0.03), Vector3(0, 0, -30), 1.0, GAMSShatterableMesh3D.DamageType.DAMAGE_PIERCING)
			_check(_web.size() > 10 and _web.all(func(b: RigidBody3D) -> bool: return b.freeze),
					"spider web: %d shards stay in the frame at first" % _web.size())
			# Bullet holes.
			var board: GAMSShatterableMesh3D = _t("Targets/WoodBoard")
			for k in 3:
				board.hit(board.global_position + Vector3(-0.4 + k * 0.3, 0.1, 0.05), Vector3(0, 0, -30), 1.0, GAMSShatterableMesh3D.DamageType.DAMAGE_PIERCING)
			_check(board._holes.size() == 3 and not board.is_shattered(), "bullet holes: three shots, three holes")
			# Hinges: shooting both hinges tears the door off without breaking it.
			var hdoor := _scene.find_child("HingedDoor", true, false) as GAMSShatterableMesh3D
			for h in ["HingeTop", "HingeBottom"]:
				for k in 3:
					hdoor.hit((hdoor.get_node(h) as Node3D).global_position, Vector3(0, 0, -30), 1.0)
			_check(not hdoor.is_shattered() and hdoor.get_children().filter(func(n: Node) -> bool:
					return n is GAMSShatterHinge and (n as GAMSShatterHinge).is_attached()).is_empty(), "hinges: shot hinges tear off, the door stays whole")
			# Blast wave: light boxes fly, heavy ones barely move.
			GAMSShatterableMesh3D.explode_at(_scene, (_t("ShockBox0") as Node3D).global_position + Vector3(-0.4, 0.05, 0.6), 1.0, 3.0, 8.0)
			var v_light := (_t("ShockBox0") as RigidBody3D).linear_velocity.length()
			var v_heavy := (_t("ShockBox3") as RigidBody3D).linear_velocity.length()
			_check(v_light > 3.0 * v_heavy and v_light > 2.0, "blast wave: a 2 kg box flies (%.1f m/s), a 10 kg one less (%.1f m/s)" % [v_light, v_heavy])
			# Material resource, fragment signal and physics material.
			var pipe := _scene.find_child("Pipe", true, false) as GAMSShatterableMesh3D
			_check(pipe.cut_resistance == 9.0 and pipe.fragment_physics_material != null, "material: the pipe took its values from metal.tres")
			var spawned := [0]
			pipe.fragment_spawned.connect(func(_b: RigidBody3D) -> void: spawned[0] += 1)
			var pipe_parts := pipe.shatter()
			_check(spawned[0] == pipe_parts.size() and pipe_parts.size() > 3, "signal: fragment_spawned for every piece (%d)" % spawned[0])
			_check(pipe_parts[0].physics_material_override == pipe.fragment_physics_material, "physics material: pieces get it")
			# New shapes break into closed pieces whose weights add up.
			for shape in ["Bowl", "Gear", "HollowBox"]:
				var sm := _scene.find_child(shape, true, false) as GAMSShatterableMesh3D
				var total := sm.get_total_mass()
				var sum := 0.0
				for b in sm.shatter():
					sum += b.mass
				_check(absf(sum - total) < total * 0.02, "shape %s: pieces weigh %.1f of %.1f kg" % [shape, sum, total])
			# Arch: without one foot the rest tips over (centre of mass check).
			var arch := _scene.find_child("Arch", true, false) as GAMSShatterableMesh3D
			var arch_parts := arch.hit(arch.global_position + Vector3(-1.15, 0.3, 0.25), Vector3(0, 0, -20), 1.0)
			# (Chunks that fall together come down as one part, so count what is left.)
			var standing := arch._chunk_nodes.filter(func(c: Variant) -> bool: return c != null).size()
			_check(arch_parts.size() > 0 and standing < arch._chunk_nodes.size() * 0.6,
					"topple: without its left foot the arch falls (%d of %d chunks left)" % [standing, arch._chunk_nodes.size()])
			# Table: two legs on one side gone, the top tips over.
			(_scene.find_child("TableLeg0", true, false) as GAMSShatterableMesh3D).shatter()
			(_scene.find_child("TableLeg2", true, false) as GAMSShatterableMesh3D).shatter()
			# Bridge: shooting a joint tears it.
			var bplank := _scene.find_child("BridgePlank2", true, false) as GAMSShatterableMesh3D
			var joint := _scene.find_child("BridgeJoint3", true, false) as GAMSShatterJoint
			for k in 2:
				bplank.hit(joint.global_position, Vector3(0, 0, -20), 1.5)
			_check(not joint.is_holding(), "joints: shot at, the bridge joint tears")
			# Editor preview (works in game too).
			var sphere_prev := _t("Targets/Torus") as GAMSShatterableMesh3D
			sphere_prev.preview_break()
			_check(sphere_prev._break_preview != null and sphere_prev._break_preview.get_child_count() > 3 and not sphere_prev.is_shattered(),
					"preview: Preview Break shows the pieces without breaking the mesh")
			# Rebar: broken-off pieces hang on the rods; a grenade cuts the rods.
			var rw: GAMSShatterableMesh3D = _t("Targets/RebarWall")
			_rebar_pieces = rw.hit(rw.global_position + Vector3(0.1, 0.2, 0.15), Vector3(0, 0, -20), 1.0)
			var pinned := _rebar_pieces.filter(func(b: RigidBody3D) -> bool: return b.get_node_or_null("RebarPin") != null).size()
			_check(pinned > _rebar_pieces.size() / 2, "rebar: broken-off pieces hang on the rods (%d of %d)" % [pinned, _rebar_pieces.size()])
			# Rebar: a part cut off takes the rods inside it along.
			var rw2 := GAMSShatterableMesh3D.new()
			rw2.profile = rw.profile
			_scene.add_child(rw2)
			rw2.global_position = Vector3(60, 1.25, 60)
			var cut_off := rw2.slice(Plane(Vector3(0.35, 1, 0).normalized(), Vector3(60, 1.4, 60)))
			var with_rods := cut_off.filter(func(b: RigidBody3D) -> bool:
					var r := b.get_node_or_null("Rebar") as MultiMeshInstance3D
					return r != null and r.multimesh.instance_count > 4).size()
			_check(with_rods > 0, "rebar: a part cut off carries the rods inside it (%d of %d parts)" % [with_rods, cut_off.size()])
			for b in cut_off:
				b.queue_free()
			rw2.queue_free()
			# Explosion: breaks the wall over its whole reach, not at one spot.
			var bw := GAMSShatterableMesh3D.new()
			var bwm := BoxMesh.new()
			bwm.size = Vector3(3, 2.5, 0.3)
			bw.mesh = bwm
			bw.break_radius = 0.35
			bw.fragment_count = 120
			bw.support_check = true
			bw.partial_mode = GAMSShatterableMesh3D.PartialMode.PARTIAL_CHUNKS
			_scene.add_child(bw)
			bw.global_position = Vector3(-60, 1.25, 60)
			var shell := RigidBody3D.new()
			var src := GAMSShatterImpactSource.new()
			src.explode_on_impact = true
			src.explosion_radius = 1.8
			src.explosion_effect = false
			shell.add_child(src)
			_scene.add_child(shell)
			shell.global_position = Vector3(-60, 1.3, 61)
			var blown := src.explode()
			var left := bw._chunk_nodes.filter(func(c: Variant) -> bool: return c != null).size()
			_check(blown.size() >= 15 and left < bw._chunk_nodes.size() - 15,
					"explosion: an explosive shell breaks the wall over its reach (%d pieces, %d of %d chunks left)" % [blown.size(), left, bw._chunk_nodes.size()])
			for b in blown:
				if is_instance_valid(b):
					b.queue_free()
			bw.queue_free()
			# Explosion against implosion: the stronger one wins, piece by piece.
			var imp_weak := GAMSShatterableMesh3D.new()
			var imp_strong := GAMSShatterableMesh3D.new()
			var pulled_weak := 0
			var away_strong := 0
			for k in 2:
				var im: GAMSShatterableMesh3D = imp_weak if k == 0 else imp_strong
				im.mesh = BoxMesh.new()
				im.explosion_speed = -6.0
				im.implosion_time = 0.45
				im.fragment_count = 12
				_scene.add_child(im)
				im.global_position = Vector3(-70 + k * 10, 0.5, 70)
				var bp := im.global_position + Vector3(0, 0, 1.5)
				for body in im.blast(bp, 2.0, 3.0, 2.0 if k == 0 else 30.0):
					if k == 0 and body.linear_velocity.dot(im.global_position - body.global_position) > 0.0:
						pulled_weak += 1
					if k == 1 and body.gravity_scale > 0.0 and body.linear_velocity.dot(body.global_position - bp) > 0.5:
						away_strong += 1
					body.queue_free()
			_check(pulled_weak >= 10 and away_strong >= 5,
					"explosion vs implosion: a weak blast loses (%d pieces pulled in), a strong one wins (%d fly off)" % [pulled_weak, away_strong])
			# Weak points: one hit there breaks, elsewhere the wall only cracks.
			var ww: GAMSShatterableMesh3D = _t("Targets/WeakWall")
			var weak := ww.hit((ww.get_node("Weak0") as Node3D).global_position, Vector3(0, 0, -20), 1.0)
			var normal := ww.hit(ww.global_position + Vector3(0.3, 0.3, 0.12), Vector3(0, 0, -20), 1.0)
			_check(weak.size() > 0 and normal.is_empty(), "weak points: a weak spot breaks on the first hit, the rest only cracks")
			# Weight: pieces add up to the original's weight.
			var heavy := _scene.find_child("HeavyCrate", true, false) as GAMSShatterableMesh3D
			var parts := heavy.shatter()
			var sum := 0.0
			for b in parts:
				sum += b.mass
			_check(absf(sum - 100.0) < 0.5, "weight: the pieces of the 100 kg crate weigh %.1f kg together" % sum)
			# Carrying: the player lifts any rigid test body, even the 400 kg block.
			var player := _t("DemoPlayer") as CharacterBody3D
			var light := (_scene.find_child("LightCrate", true, false) as GAMSShatterableMesh3D).get_rigid_body()
			_aim_player_at(player, light.global_position)
			player.call("_grab_or_drop")
			_check(player.get("_held") == light, "carrying: T lifts the 20 kg crate")
			player.call("_grab_or_drop")
			var block := (_scene.find_child("SteelBlock", true, false) as GAMSShatterableMesh3D).get_rigid_body()
			_aim_player_at(player, block.global_position)
			player.call("_grab_or_drop")
			_check(player.get("_held") == block, "carrying: T lifts the 400 kg block too")
			player.call("_grab_or_drop")
			# Springy dents (rubber) and a sound slot.
			var rubber: GAMSShatterableMesh3D = _t("Targets/RubberBlock")
			rubber.dent_sounds = [AudioStreamGenerator.new()] as Array[AudioStream]
			var players_before := _scene.find_children("*", "AudioStreamPlayer3D", false, false).size()
			rubber.hit(rubber.global_position + Vector3(0, 0.1, 0.5), Vector3(0, 0, -20), 1.0)
			_rubber_dent = _max_offset(rubber)
			_check(_scene.find_children("*", "AudioStreamPlayer3D", false, false).size() > players_before,
					"sounds: the dent plays the assigned dent sound")
			# Load: four 25 kg weights on the 120 kg plank are fine (plain total
			# here; the demo plank weighs by position, tested below).
			var plank: GAMSShatterableMesh3D = _t("Targets/Plank")
			plank.load_leverage = false
			for i in 4:
				var w: RigidBody3D = _t("Weight%d" % i)
				w.global_position = plank.global_position + Vector3(-0.9 + i * 0.6, 0.3, 0)
			# By position: 75 kg near a support of the 60 kg plank hold; 100 kg
			# at the free end of the diving board (250 kg) break it.
			var weak_plank: GAMSShatterableMesh3D = _t("Targets/PlankWeak")
			var board_dive: GAMSShatterableMesh3D = _t("Targets/DivingBoard")
			for i in 3:
				var w: RigidBody3D = (_t("Weight0") as RigidBody3D).duplicate()
				w.name = "LeverWeight%d" % i
				_scene.add_child(w)
				w.global_position = weak_plank.global_position + Vector3(1.2, 0.3 + i * 0.42, 0)
			for i in 4:
				var w: RigidBody3D = (_t("Weight0") as RigidBody3D).duplicate()
				w.name = "DiveWeight%d" % i
				_scene.add_child(w)
				w.global_position = board_dive.global_position + Vector3(1.6, 0.3 + i * 0.42, 0)
			# Rewind of a cut and then broken glass pane.
			var glass: GAMSShatterableMesh3D = _t("Targets/GlassPane")
			glass.restore_style = GAMSShatterableMesh3D.RestoreStyle.RESTORE_REWIND
			glass.auto_restore_delay = 0.0
			glass.slice(Plane(Vector3.UP, glass.global_position + Vector3(0, 0.2, 0)), Vector3(0, 0, -1))
		750:
			(_t("Targets/GlassPane") as GAMSShatterableMesh3D).shatter()
		800:
			GAMSShatterableMesh3D.explode_at(_scene, (_t("Targets/RebarWall") as Node3D).global_position + Vector3(0.1, 0.2, 0.4), 1.2, 3.0, 2.0)
		810:
			var still := _rebar_pieces.filter(func(b: Variant) -> bool:
					return is_instance_valid(b) and (b as Node).get_node_or_null("RebarPin") != null).size()
			_check(still < _rebar_pieces.size() / 2, "rebar: a grenade cuts the rods and the pieces drop (%d still hang)" % still)
		760:
			# Inverse web: among the first shards to fall, the outer ones dominate.
			var valid := _inv_web.filter(func(b: Variant) -> bool: return is_instance_valid(b))
			valid.sort_custom(func(a: RigidBody3D, b: RigidBody3D) -> bool: return _home_dist(a) < _home_dist(b))
			var quarter := maxi(1, valid.size() / 4)
			var inner_free := valid.slice(0, quarter).filter(func(b: RigidBody3D) -> bool: return not b.freeze).size()
			var outer_free := valid.slice(valid.size() - quarter).filter(func(b: RigidBody3D) -> bool: return not b.freeze).size()
			_inv_outer_first = outer_free > inner_free
		820:
			var top := (_scene.find_child("TableTop", true, false) as GAMSShatterableMesh3D).get_rigid_body()
			_check(top.global_basis.y.angle_to(Vector3.UP) > 0.2, "table: without two legs the top tips over")
			var plank3 := (_scene.find_child("BridgePlank3", true, false) as GAMSShatterableMesh3D).get_rigid_body()
			_check(plank3.global_position.y < 0.8, "joints: the loose bridge planks hang down")
			var hdoor := _scene.find_child("HingedDoor", true, false) as GAMSShatterableMesh3D
			_check(hdoor.get_rigid_body().global_position.y < 0.6, "hinges: the door falls over without its hinges")
			var rubber: GAMSShatterableMesh3D = _t("Targets/RubberBlock")
			_check(_rubber_dent > 0.05 and _max_offset(rubber) < _rubber_dent * 0.3,
					"springy dents: the rubber dent springs back (%.3f -> %.3f)" % [_rubber_dent, _max_offset(rubber)])
			var plank: GAMSShatterableMesh3D = _t("Targets/Plank")
			_check(not plank.is_shattered() and plank.get_current_load() > 90.0,
					"load: the plank carries 100 kg (%.0f kg)" % plank.get_current_load())
			var weak_plank: GAMSShatterableMesh3D = _t("Targets/PlankWeak")
			_check(not weak_plank.is_shattered() and weak_plank.get_current_load() < 60.0,
					"load by position: 75 kg near a support don't break the 60 kg plank (%.0f kg felt)" % weak_plank.get_current_load())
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
			var door: GAMSShatterableMesh3D = _t("Targets/MetalDoor")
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
			# 150 kg in the left span of the plank on three supports: it breaks
			# only up to the middle support (break_to_support). (After the laser
			# check: its many pieces would push the oldest ones out.)
			var three: GAMSShatterableMesh3D = _t("Targets/LongPlank3")
			var span_block := RigidBody3D.new()
			span_block.name = "HeavyBlock"
			span_block.mass = 150.0
			var block_col := CollisionShape3D.new()
			var block_shape := BoxShape3D.new()
			block_shape.size = Vector3(0.4, 0.3, 0.4)
			block_col.shape = block_shape
			span_block.add_child(block_col)
			_scene.add_child(span_block)
			span_block.global_position = three.global_transform * Vector3(-2.0, 0.25, 0)
			# A weight on the pressure plate sets off the barrel behind it.
			var plate_weight := (_t("Weight0") as RigidBody3D).duplicate() as RigidBody3D
			plate_weight.name = "PlateWeight"
			_scene.add_child(plate_weight)
			plate_weight.global_position = (_t("Targets/PressurePlate") as Node3D).global_position + Vector3(0, 0.4, 0)
			var far := 0
			var frozen := 0
			for b: Variant in GAMSShatterableMesh3D._active_fragments:
				if is_instance_valid(b) and (b as Node).has_meta(&"ms_far"):
					far += 1
					if (b as RigidBody3D).freeze:
						frozen += 1
			_check(far > 5 and frozen > 0, "LOD: far pieces are simplified (%d far, %d frozen)" % [far, frozen])
			var door: GAMSShatterableMesh3D = _t("Targets/MetalDoor")
			# The tear is cut in the background: on a busy machine it can still be running.
			while door.is_breaking():
				door._finish_partial()
			_check(_events.has([&"MetalDoor", &"tear"]) and not door.is_shattered(),
					"weak point: two hits at the door lock tear it open")
			for band in ["MobiusThick", "MobiusThin"]:
				var mb: GAMSShatterableMesh3D = _t("Targets/" + band)
				var parts := GAMSFractureData.split_components(mb._base_geom) if mb._base_geom != null else []
				_check(not mb.is_shattered() and parts.size() == 1,
						"moebius (%s): cut along the middle it stays ONE band" % ("thick" if band == "MobiusThick" else "thin, open surface"))
			_check(_inv_outer_first, "inverse spider web: the outer shards fall out first")
			# Save / load: bullet holes and notches come back.
			var board: GAMSShatterableMesh3D = _t("Targets/WoodBoard")
			var blk: GAMSShatterableMesh3D = _t("Targets/CarveBlock")
			var vol_before: float = blk._base_geom.get_volume()
			var holes_before := board._holes.size()
			var snap: Dictionary = bytes_to_var(var_to_bytes(GAMSShatterableMesh3D.save_scene_state(_scene, [board, blk])))
			board.restore(0.0)
			blk.restore(0.0)
			GAMSShatterableMesh3D.load_scene_state(_scene, snap)
			_check(board._holes.size() == holes_before and holes_before > 0, "save/load: bullet holes come back (%d)" % board._holes.size())
			_check(blk._base_geom != null and absf(blk._base_geom.get_volume() - vol_before) < 1e-4,
					"save/load: the notched shape comes back")
			# Rigid bodies go home on restore, and their pose is saved.
			var crate := _scene.find_child("HeavyCrate", true, false) as GAMSShatterableMesh3D
			if crate.is_shattered():
				crate = _scene.find_child("SteelBlock", true, false) as GAMSShatterableMesh3D
			var cb := crate.get_rigid_body()
			cb.global_position = crate.home_position + Vector3(1.5, 0.0, 0.7)
			var moved_to := cb.global_position
			var snap2: Dictionary = bytes_to_var(var_to_bytes(GAMSShatterableMesh3D.save_scene_state(_scene, [crate])))
			crate.restore(0.0)
			_check(cb.global_position.distance_to(crate.home_position) < 0.01, "home: restore brings a moved rigid body back to its place")
			GAMSShatterableMesh3D.load_scene_state(_scene, snap2)
			_check(cb.global_position.distance_to(moved_to) < 0.01, "home: save/load keeps where the rigid body was")
			# Rewind: notches heal in reverse order.
			blk.restore(0.0)
			blk.restore_style = GAMSShatterableMesh3D.RestoreStyle.RESTORE_REWIND
			var c := blk.global_position
			blk.notch(Plane(Vector3.RIGHT, c + Vector3(0.2, 0, 0)), c + Vector3(0.2, 0.6, 0), Vector3.DOWN, 0.5, 1.4, 0.03)
			blk.notch(Plane(Vector3.BACK, c + Vector3(0, 0, 0.2)), c + Vector3(0, 0.6, 0.2), Vector3.DOWN, 0.5, 1.4, 0.03)
			blk.restore()
			_watch_notch_rewind = true
			var still_held := _web.filter(func(b: Variant) -> bool: return is_instance_valid(b) and (b as RigidBody3D).freeze).size()
			_check(still_held < _web.size(), "spider web: the shards fall out one after another (%d of %d still held)" % [still_held, _web.size()])
			_check(not (_t("Targets/Plank") as GAMSShatterableMesh3D).is_shattered() and _events.has([&"Plank", &"strain"]),
					"load: an overloaded plank creaks first (delayed collapse)")
			# Rebar: destroy the whole wall; bare rods must not keep pieces in the air.
			var rw: GAMSShatterableMesh3D = _t("Targets/RebarWall")
			var rng := RandomNumberGenerator.new()
			rng.seed = 3
			for k in 60:
				rw.hit(rw.global_position + Vector3(rng.randf_range(-1.4, 1.4), rng.randf_range(-1.1, 1.2), 0.15), Vector3(0, 0, -20), 1.0)
			var glass: GAMSShatterableMesh3D = _t("Targets/GlassPane")
			for it: Array in glass._restore_items:
				_glass_bodies.append(it[0])
			glass.restore()
		905:
			# Bridge B (joints on both edges): weight on one side doesn't twist it.
			var b2 := (_scene.find_child("Bridge2Plank1", true, false) as GAMSShatterableMesh3D).get_rigid_body()
			var weight := RigidBody3D.new()
			weight.name = "EdgeWeight"
			weight.mass = 80.0
			var wc := CollisionShape3D.new()
			var ws := BoxShape3D.new()
			ws.size = Vector3(0.3, 0.3, 0.2)
			wc.shape = ws
			weight.add_child(wc)
			_scene.add_child(weight)
			weight.global_position = b2.global_position + b2.global_basis.z * 0.28 + Vector3(0, 0.25, 0)
		990:
			var b2 := (_scene.find_child("Bridge2Plank1", true, false) as GAMSShatterableMesh3D).get_rigid_body()
			var roll := absf(rad_to_deg(asin(clampf(b2.global_basis.z.y, -1.0, 1.0))))
			_check(roll < 8.0, "bridge B: 80 kg on one edge barely twists the plank (%.1f deg)" % roll)
			_scene.get_node("EdgeWeight").queue_free()
		1000:
			# Morph: the cube breaks, restore turns its pieces into a sphere.
			var mc: GAMSShatterableMesh3D = _t("Targets/MorphCube")
			mc.shatter(mc.global_position + Vector3(0, 0, 0.6), Vector3(0, 0, -4))
		1010:
			var mc: GAMSShatterableMesh3D = _t("Targets/MorphCube")
			_check(mc.is_shattered() and mc.get_restorable_fragments().size() > 4, "morph: the cube is broken")
			mc.restore()
			_check((mc.get_node("Morph") as GAMSShatterMorph).is_morphing(), "morph: restore starts the morph")
		1020:
			# Bridge: cracked, spinning planks that fell off come back straight
			# and are joined again where they belong.
			for k in 5:
				(_scene.find_child("BridgeJoint%d" % k, true, false) as GAMSShatterJoint).tear()
			for i in 4:
				var pl := _scene.find_child("BridgePlank%d" % i, true, false) as GAMSShatterableMesh3D
				pl.hit(pl.global_position + Vector3(0.3, 0.05, 0), Vector3(0, -5, -5), 1.0)
				if pl.get_rigid_body() != null:
					pl.get_rigid_body().angular_velocity = Vector3(5, -4, 6) * (1 if i % 2 == 0 else -1)
		1090:
			for i in 4:
				(_scene.find_child("BridgePlank%d" % i, true, false) as GAMSShatterableMesh3D).restore()
		1190:
			# (Joined planks sag a little: up to about 0.15 m and 10 degrees.)
			var worst := 0.0
			var tilt := 0.0
			for i in 4:
				var pl := _scene.find_child("BridgePlank%d" % i, true, false) as GAMSShatterableMesh3D
				worst = maxf(worst, pl.get_rigid_body().global_position.distance_to(pl.home_position))
				tilt = maxf(tilt, rad_to_deg(pl.get_rigid_body().global_basis.y.angle_to(Vector3.UP)))
			var held := 0
			for k in 5:
				if (_scene.find_child("BridgeJoint%d" % k, true, false) as GAMSShatterJoint).is_holding():
					held += 1
			_check(worst < 0.25 and tilt < 20.0 and held == 5,
					"bridge: fallen, spinning planks come back in place and are joined again (%.2f m off, %.0f deg, %d/5 joints)" % [worst, tilt, held])
		1100:
			# Notches cut a corner with its joint out of a bridge-B plank:
			# that joint tears, the one at the other edge holds.
			var pl := _scene.find_child("Bridge2Plank1", true, false) as GAMSShatterableMesh3D
			var b := pl.get_rigid_body()
			var bx := b.global_basis.x.normalized()
			var bz := b.global_basis.z.normalized()
			var p1 := b.global_position + bx * (-0.59 + 0.15) + bz * 0.4
			pl.notch(Plane(bx, p1), p1, -bz, 0.3, 0.3, 0.03)
			var p2 := b.global_position + bx * -0.59 + bz * 0.1
			pl.notch(Plane(bz, p2), p2, bx, 0.15, 0.3, 0.03)
			var jr := _scene.find_child("Bridge2Joint1R", true, false) as GAMSShatterJoint
			var jl := _scene.find_child("Bridge2Joint1L", true, false) as GAMSShatterJoint
			_check(not jr.is_holding() and jl.is_holding(), "joints: a corner cut out with notches takes its joint with it, the other edge holds")
		1120:
			# Grid pattern: a sphere breaks into cubes.
			var ps: GAMSShatterableMesh3D = _t("Targets/PatternSphere")
			var cubes := 0
			for body in ps.shatter():
				var sz := (body.get_node("Mesh") as MeshInstance3D).mesh.get_aabb().size
				if absf(sz.x - 0.3) < 0.01 and absf(sz.y - 0.3) < 0.01 and absf(sz.z - 0.3) < 0.01:
					cubes += 1
			_check(cubes >= 20, "patterns: the sphere breaks into cubes (%d exact 0.3 m cubes)" % cubes)
			# Anchor regions: a bar hanging from the ceiling keeps its top part.
			var bar: GAMSShatterableMesh3D = _t("Targets/AnchorBar")
			var falling := bar.slice(Plane(Vector3.UP, bar.global_position.y), Vector3.ZERO)
			_check(falling.size() == 1 and not bar.is_shattered() and bar.visible,
					"anchors: cut, the hanging bar's lower part falls and the top keeps hanging")
			var shelf: GAMSShatterableMesh3D = _t("Targets/AnchorShelf")
			var off := shelf.slice(Plane(Vector3.RIGHT, shelf.global_position.x), Vector3.ZERO)
			_check(off.is_empty() and not shelf.is_shattered(), "anchors: a shelf cut in two stays on the wall with both halves")
		1130:
			# Brick pattern wall: one hit takes a few bricks, not the whole wall.
			var bw: GAMSShatterableMesh3D = _t("Targets/PatternBricks")
			var got := bw.hit(bw.global_position + Vector3(0, 0, 0.15), Vector3(0, 0, -15), 1.0)
			_check(got.size() > 0 and got.size() <= 8, "bricks: one hit knocks out a few bricks (%d)" % got.size())
			# Break styles: crumble takes a bit off, splinter then breaks the rest its own way.
			var sb: GAMSShatterableMesh3D = _t("Targets/StyledBlock")
			var crumbs := sb.hit(sb.global_position + Vector3(0, 0.5, 0.45), Vector3(0, 0, -10), 2.0,
					GAMSShatterableMesh3D.DamageType.DAMAGE_GENERIC, -1.0, &"crumble")
			_check(not sb.is_shattered() and sb.fragment_count == 16 and sb.break_radius == 0.0,
					"break styles: a style is used for its hit only (the mesh's settings stay)")
			var splinters := sb.shatter(sb.global_position, Vector3.ZERO, &"splinter")
			_check(splinters.size() == 9, "break styles: the next hit breaks what is left in another style (%d pieces)" % splinters.size())
		1135:
			# A part cut off the brick wall keeps breaking brick by brick once loose.
			var bw2: GAMSShatterableMesh3D = _t("Targets/PatternBricks")
			bw2.restore(0.0)
			var cut := bw2.slice(Plane(Vector3(1, 1, 0).normalized(), bw2.global_position + Vector3(0.6, 0.2, 0)), Vector3.ZERO)
			_loose_part = (cut[0].get_node("Mesh") as GAMSShatterableMesh3D) if not cut.is_empty() else null
		1180:
			var ok := false
			if _loose_part != null and is_instance_valid(_loose_part):
				var got := _loose_part.hit(_loose_part.global_position, Vector3(0, 0, -10), 2.0)
				ok = got.size() > 0 and got.size() <= 10 and not _loose_part.is_shattered()
			_check(ok, "loose parts: a cut-off part of the wall still breaks a few bricks at a time")
		1140:
			# Link strength: a small hole holds, a big one makes the wall sag in.
			var mw: GAMSShatterableMesh3D = _t("Targets/MortarWall")
			for k in 4:
				mw.hit(mw.global_position + Vector3(-0.9 + k * 0.06, -0.55, 0.15), Vector3(0, 0, -10), 2.0)
			var small := mw._chunk_nodes.filter(func(c: Variant) -> bool: return c != null).size()
			for k in 12:
				mw.hit(mw.global_position + Vector3(-0.66 + k * 0.06, -0.55, 0.15), Vector3(0, 0, -10), 2.0)
			var big := mw._chunk_nodes.filter(func(c: Variant) -> bool: return c != null).size()
			_check(small >= 55 and big < 40, "link strength: a small hole holds (%d left), a big one makes the wall sag in (%d left)" % [small, big])
		1200:
			_check(_glass_merged, "rewind: the glass fragments merge back into the cut pane before the cut heals")
			_check(not (_t("Targets/GlassPane") as GAMSShatterableMesh3D).is_shattered(), "rewind: the cut and broken glass pane is whole again")
			_check((_t("Targets/Plank") as GAMSShatterableMesh3D).is_shattered(), "load: 130 kg break the plank after the delay")
			_check((_t("Targets/DivingBoard") as GAMSShatterableMesh3D).is_shattered(),
					"load by position: 100 kg on the free end break the diving board")
			var three: GAMSShatterableMesh3D = _t("Targets/LongPlank3")
			var whole_span := _scene.get_tree().root.find_children("*", "GAMSShatterableMesh3D", true, false).filter(
					func(p: GAMSShatterableMesh3D) -> bool: return p != three and p._restore_root == three and p.is_visible_in_tree() \
							and not p.is_shattered() and p.mesh.get_aabb().size.x > 4.0 and p.global_position.y > 0.9)
			_check(three.is_shattered() and whole_span.size() == 1,
					"break to support: the overloaded span breaks, the other one stays whole on its supports")
			_check((_t("Targets/PlateBarrel") as GAMSShatterableMesh3D).is_shattered(),
					"pressure plate: a weight on the plate blows up the barrel")
			var blk2: GAMSShatterableMesh3D = _t("Targets/CarveBlock")
			_check(_notch_rewind_seen and not blk2._is_damaged(), "rewind: the notches heal step by step and the block is whole again")
			var hanging := GAMSShatterableMesh3D._active_fragments.filter(func(b: Variant) -> bool:
					return is_instance_valid(b) and (b as Node).get_node_or_null("RebarPin") != null).size()
			_check(hanging == 0, "rebar: without standing concrete the rods fall and hold nothing (%d hang)" % hanging)
	# The morph first works out its pieces in the background (a fraction of
	# a second, many frames here): check it once it is done.
	if _frame >= 1200:
		var mc: GAMSShatterableMesh3D = _t("Targets/MorphCube")
		if (mc.get_node("Morph") as GAMSShatterMorph).is_morphing() and _frame < 1600:
			return false
		_check(mc.mesh is SphereMesh and not mc.is_shattered() and mc.visible,
				"morph: the pieces became a whole sphere")
		_check(mc.shatter().size() > 4, "morph: the sphere breaks again")
		print("%d checks, %d failed" % [_checks, _failures])
		quit(1 if _failures > 0 else 0)
		return true
	return false
