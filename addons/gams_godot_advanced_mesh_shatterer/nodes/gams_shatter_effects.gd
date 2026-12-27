class_name GAMSShatterEffects
extends RefCounted
## Built-in break effects that need no assets: dust, splinters, shards and
## sparks as one-shot GPU particles, styled per material and per kind of
## damage (a crack only puffs, a full shatter bursts).

enum EffectMaterial { NONE, STONE, GLASS, WOOD, METAL, CERAMIC }

## [color, debris size, count, speed, gravity, lifetime, spark (unshaded glow)]
const STYLES := {
	EffectMaterial.STONE: [Color(0.66, 0.62, 0.56), 0.07, 40, 2.2, 5.0, 1.4, false],
	EffectMaterial.GLASS: [Color(0.8, 0.92, 1.0, 0.8), 0.035, 60, 3.5, 9.0, 1.0, true],
	EffectMaterial.WOOD: [Color(0.55, 0.38, 0.2), 0.05, 36, 2.6, 7.0, 1.2, false],
	EffectMaterial.METAL: [Color(1.0, 0.7, 0.3), 0.02, 50, 5.0, 9.8, 0.6, true],
	EffectMaterial.CERAMIC: [Color(0.92, 0.9, 0.86), 0.045, 44, 3.0, 8.0, 1.1, false],
}

## Amount multiplier per kind of damage.
const KIND_SCALE := {&"shatter": 1.0, &"partial": 0.6, &"collapse": 0.5, &"slice": 0.35, &"blunt": 0.25, &"crack": 0.2, &"deflect": 0.15, &"dent": 0.3, &"tear": 0.6, &"notch": 0.3, &"strain": 0.15, &"hinge": 0.3}

static var _cache := {}


## A one-shot particle burst, ready to be added to the scene. Frees itself.
static func create(mat: EffectMaterial, kind: StringName, strength := 1.0) -> GPUParticles3D:
	if mat == EffectMaterial.NONE or not STYLES.has(mat):
		return null
	var style: Array = STYLES[mat]
	var p := GPUParticles3D.new()
	p.one_shot = true
	p.explosiveness = 0.95
	var amount_scale: float = KIND_SCALE.get(kind, 0.5)
	p.amount = maxi(4, int(style[2] * amount_scale * clampf(0.6 + strength * 0.05, 0.6, 1.6)))
	p.lifetime = style[5]
	p.process_material = _process_material(mat)
	p.draw_pass_1 = _mesh(mat)
	p.emitting = true
	p.finished.connect(p.queue_free)
	# "finished" does not always come (e.g. a burst that never got drawn):
	# a timer makes sure the burst goes away. Left alone, bursts piled up
	# until the graphics card ran out of room.
	var timer := Timer.new()
	timer.wait_time = p.lifetime * 1.5 + 0.5
	timer.one_shot = true
	timer.autostart = true
	timer.timeout.connect(p.queue_free)
	p.add_child(timer)
	return p


static func _process_material(mat: EffectMaterial) -> ParticleProcessMaterial:
	var key := "pm%d" % mat
	if _cache.has(key):
		return _cache[key]
	var style: Array = STYLES[mat]
	var pm := ParticleProcessMaterial.new()
	pm.direction = Vector3.UP
	pm.spread = 180.0
	pm.initial_velocity_min = style[3] * 0.4
	pm.initial_velocity_max = style[3]
	pm.gravity = Vector3(0, -style[4], 0)
	pm.damping_min = 0.5
	pm.damping_max = 2.0
	pm.scale_min = 0.5
	pm.scale_max = 1.5
	pm.angular_velocity_min = -360.0
	pm.angular_velocity_max = 360.0
	var grad := Gradient.new()
	var c: Color = style[0]
	grad.offsets = PackedFloat32Array([0.0, 0.1, 1.0])
	grad.colors = PackedColorArray([Color(c, 0.0), Color(c, c.a), Color(c.darkened(0.2), 0.0)])
	var tex := GradientTexture1D.new()
	tex.gradient = grad
	pm.color_ramp = tex
	_cache[key] = pm
	return pm


static func _mesh(mat: EffectMaterial) -> Mesh:
	var key := "m%d" % mat
	if _cache.has(key):
		return _cache[key]
	var style: Array = STYLES[mat]
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	if style[6]:
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	else:
		m.roughness = 1.0
	var mesh: Mesh
	if mat == EffectMaterial.WOOD or mat == EffectMaterial.METAL:
		var box := BoxMesh.new() # splinters / spark streaks
		box.size = Vector3(style[1] * 0.4, style[1] * 0.4, style[1] * 3.0)
		mesh = box
	elif mat == EffectMaterial.GLASS:
		var quad := QuadMesh.new() # flat shards
		quad.size = Vector2(style[1] * 2.0, style[1] * 1.4)
		mesh = quad
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	else:
		var sphere := SphereMesh.new() # dust and grit
		sphere.radius = style[1]
		sphere.height = style[1] * 2.0
		sphere.radial_segments = 6
		sphere.rings = 3
		mesh = sphere
	mesh.surface_set_material(0, m)
	_cache[key] = mesh
	return mesh
