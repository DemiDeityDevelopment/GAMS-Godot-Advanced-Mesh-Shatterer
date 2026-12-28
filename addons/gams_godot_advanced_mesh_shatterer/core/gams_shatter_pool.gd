@tool
class_name GAMSShatterPool
extends RefCounted
## Object pool for the loose pieces of all [GAMSShatterableMesh3D] nodes.
##
## A piece is a RigidBody3D with a "Mesh" MeshInstance3D and an
## "ImpactSource" child (plus its collision shapes). When a piece is done
## (faded out, over the piece budget, flown home by a restore) it is not
## freed but reset and kept here; the next break takes it again and only
## swaps its mesh, shapes and settings. Pieces that can break or be cut
## again are full GAMSShatterableMesh3D nodes and are not pooled.
##
## Everything is static: one pool for the whole game. Turn it off with
## [code]GAMSShatterPool.enabled = false[/code] (or per mesh with
## [member GAMSShatterableMesh3D.use_piece_pool]) and pieces are created and freed
## as before. Your own pool: set [member custom_acquire] and
## [member custom_release]; [method reset_piece] cleans a piece for reuse.
## [codeblock]
## GAMSShatterPool.enabled = true      # on by default
## GAMSShatterPool.max_size = 512      # pieces kept at most (the rest are freed)
## GAMSShatterPool.prewarm(300)        # make 300 empty pieces now (loading screen)
## print(GAMSShatterPool.get_stats())  # {"free": .., "created": .., "reused": .., "released": ..}
## GAMSShatterPool.clear()             # free all kept pieces (e.g. level change)
## [/codeblock]

## Pool pieces at all. Off = every piece is created new and freed.
static var enabled := true
## Pieces kept at most; more are freed as before.
static var max_size := 512
## Your own pool: called instead of the built-in one to get a piece. Must
## return a RigidBody3D that is not in the tree (children "Mesh" and
## "ImpactSource" are added when missing).
static var custom_acquire: Callable
## Your own pool: called with a finished piece; return true if you took it
## (false = it is freed). Call [method reset_piece] before you reuse it.
static var custom_release: Callable

static var _free: Array[RigidBody3D] = []
# Waiting pieces live under this node (processing and physics off), so the
# engine frees them with the scene tree when the game ends.
static var _holder: Node
static var _created := 0
static var _reused := 0
static var _released := 0

const POOLED_META := &"ms_pooled"
const IN_POOL_META := &"ms_in_pool"
const GEN_META := &"ms_gen"
## Metas the pool keeps when it resets a piece.
const KEEP_METAS := [POOLED_META, GEN_META, IN_POOL_META]


## A piece ready to use (from the pool or new). It is not in the tree yet.
static func acquire() -> RigidBody3D:
	if custom_acquire.is_valid():
		var own := custom_acquire.call() as RigidBody3D
		if own != null:
			own.set_meta(POOLED_META, true)
			if own.get_node_or_null("ImpactSource") == null:
				var src := GAMSShatterImpactSource.new()
				src.name = "ImpactSource"
				own.add_child(src)
			if own.get_node_or_null("Mesh") == null:
				var mi := MeshInstance3D.new()
				mi.name = "Mesh"
				own.add_child(mi)
			return own
	while not _free.is_empty():
		# (A kept piece can be gone: freed with its scene, e.g. a level change.)
		var v: Variant = _free.pop_back()
		if is_instance_valid(v) and not (v as Node).is_queued_for_deletion():
			var b := v as RigidBody3D
			b.remove_meta(IN_POOL_META)
			if b.get_parent() != null:
				b.get_parent().remove_child(b)
			b.process_mode = Node.PROCESS_MODE_INHERIT
			_reused += 1
			return b
	_created += 1
	return _make()


## Gives a piece back. Returns false if it isn't a pool piece (then free it
## yourself). Removes it from the scene and resets it.
static func release(body: RigidBody3D) -> bool:
	if not enabled or body == null or not is_instance_valid(body) or not body.has_meta(POOLED_META):
		return false
	if body.has_meta(IN_POOL_META):
		return true
	if body.is_queued_for_deletion():
		return true # going anyway (its scene is being freed): keeping it would leave a dead entry
	GAMSShatterableMesh3D._active_fragments.erase(body)
	if custom_release.is_valid():
		body.set_meta(GEN_META, int(body.get_meta(GEN_META, 0)) + 1)
		return bool(custom_release.call(body))
	if _free.size() >= max_size:
		body.queue_free()
		return true
	_reset(body)
	_park(body)
	_free.append(body)
	_released += 1
	return true


## True for a piece that is sitting in the pool (not in use).
static func is_in_pool(body: Object) -> bool:
	return body != null and is_instance_valid(body) and (body as Object).has_meta(IN_POOL_META)


## Changes every time the piece goes back to the pool (callbacks for an
## earlier use compare it and do nothing).
static func generation(body: Object) -> int:
	return int((body as Object).get_meta(GEN_META, 0)) if body != null and is_instance_valid(body) else -1


## Makes [param count] empty pieces now, so the first breaks don't create any.
static func prewarm(count: int) -> void:
	for k in mini(count, max_size - _free.size()):
		var b := _make()
		_park(b)
		_free.append(b)
		_created += 1


## Frees every piece in the pool.
static func clear() -> void:
	for b in _free:
		if is_instance_valid(b):
			b.free()
	_free.clear()


## Numbers for profiling: pieces waiting in the pool, made new, taken again
## from the pool, and given back.
static func get_stats() -> Dictionary:
	return {"free": _free.size(), "created": _created, "reused": _reused, "released": _released}


static func _park(body: RigidBody3D) -> void:
	body.set_meta(IN_POOL_META, true)
	body.process_mode = Node.PROCESS_MODE_DISABLED
	if _holder == null or not is_instance_valid(_holder):
		_holder = Node.new()
		_holder.name = "GAMSShatterPool"
		_holder.process_mode = Node.PROCESS_MODE_DISABLED
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null:
			tree.root.add_child.call_deferred(_holder)
	_holder.add_child(body)


static func _make() -> RigidBody3D:
	var body := RigidBody3D.new()
	body.set_meta(POOLED_META, true)
	body.set_meta(GEN_META, 0)
	var src := GAMSShatterImpactSource.new()
	src.name = "ImpactSource"
	body.add_child(src)
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	body.add_child(mi)
	return body


## Cleans a piece for reuse (what the built-in pool does before parking it):
## removes it from the scene, its collision shapes and extra children, metas
## and signal connections, and zeroes its motion.
static func reset_piece(body: RigidBody3D) -> void:
	_reset(body)


static func _reset(body: RigidBody3D) -> void:
	body.set_meta(GEN_META, int(body.get_meta(GEN_META, 0)) + 1)
	var parent := body.get_parent()
	if parent != null:
		parent.remove_child(body)
	for c in body.get_children():
		if c.name != &"Mesh" and c.name != &"ImpactSource":
			body.remove_child(c)
			c.queue_free()
	var mi := body.get_node_or_null("Mesh") as MeshInstance3D
	if mi != null:
		mi.mesh = null
		mi.transform = Transform3D()
		mi.visible = true
		mi.visibility_range_end = 0.0
		mi.visibility_range_end_margin = 0.0
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	for m in body.get_meta_list():
		if not KEEP_METAS.has(m):
			body.remove_meta(m)
	for con in body.sleeping_state_changed.get_connections():
		body.sleeping_state_changed.disconnect(con["callable"])
	body.freeze = false
	body.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	body.linear_velocity = Vector3.ZERO
	body.angular_velocity = Vector3.ZERO
	body.collision_layer = 0
	body.collision_mask = 0
	body.gravity_scale = 1.0
	body.physics_material_override = null
	body.sleeping = false
	body.scale = Vector3.ONE
	body.name = "Piece"
