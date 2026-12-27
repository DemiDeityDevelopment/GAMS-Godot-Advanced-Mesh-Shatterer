@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterSaveState
extends Resource
## Saved destruction state: intact parts, holes, cut halves, every loose piece
## (shape, material, position, velocity) and what [method GAMSShatterableMesh3D.restore]
## needs to rebuild everything afterwards (home positions, rewind recording).
##
## Pick one in a GAMSShatterableMesh3D's [member GAMSShatterableMesh3D.state_resource]
## to save that mesh alone, or capture a whole scene with [method capture].
## Save it as .res (binary, compressed) rather than .tres: it holds mesh data.

## The snapshot (see [method GAMSShatterableMesh3D.save_scene_state]).
@export var data := {}


func is_empty() -> bool:
	return data.is_empty()


## Captures every persistent GAMSShatterableMesh3D below [param scene_root].
func capture(scene_root: Node) -> void:
	data = GAMSShatterableMesh3D.save_scene_state(scene_root)
	emit_changed()


## Restores the captured state into [param scene_root] (the same scene).
func apply(scene_root: Node) -> void:
	if not data.is_empty():
		GAMSShatterableMesh3D.load_scene_state(scene_root, data)


## Writes this state to [param path] (use a .res path).
func save_to(path: String) -> Error:
	return ResourceSaver.save(self, path, ResourceSaver.FLAG_COMPRESS)


static func load_from(path: String) -> GAMSShatterSaveState:
	if not ResourceLoader.exists(path):
		return null
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as GAMSShatterSaveState
