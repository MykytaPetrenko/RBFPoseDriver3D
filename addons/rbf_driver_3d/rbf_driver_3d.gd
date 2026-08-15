@tool
extends SkeletonModifier3D
class_name RbfPoseDriver3D

enum DriverMode {
	TRANSLATE,
	ROTATE
}

enum NormalizationMode {
	ABOVE_ONE = 1,
	ALWAYS = 2,
	NONE = 3
}

const MAX_DRIVER_BONES := 3  # More drivers -> less predictable result
const PROPERTY_USAGE_EDITOR_STORAGE := PROPERTY_USAGE_DEFAULT
const PROPERTY_USAGE_EDITOR_STORAGE_REFRESH := PROPERTY_USAGE_DEFAULT | PROPERTY_USAGE_UPDATE_ALL_IF_MODIFIED
const DEFAULT_ROTATION_RADIUS_DEGREES := 60.0


# User-entered properties.
# (edited in the inspector or restored from the scene file)
var animation_player_path: NodePath
var driver_mode: DriverMode = DriverMode.ROTATE
var radius: float = 1.0
var rotation_radius_degrees: float = DEFAULT_ROTATION_RADIUS_DEGREES
var normalization_mode: NormalizationMode = NormalizationMode.ALWAYS
var pose_sample_fps: float = 24.0
var driver_bone_count: int = 1
var driven_bone_count: int = 1
# Smooths only decreasing, normalized RBF weights. Increases remain immediate.
var decrease_lerp_enabled: bool = true
var decrease_lerp_speed: float = 8.0

var write_position: bool = true
var write_rotation: bool = true
var write_scale: bool = true
var write_blend_shapes: bool = true
# Kept for loading scenes saved with the former single-mesh property.
var blend_shape_mesh_path: NodePath
var blend_shape_mesh_count: int = 1
var blend_shape_mesh_paths: Array[NodePath] = []

var pose_animation_name: StringName

var driver_bones: Array[StringName] = []
var driven_bones: Array[StringName] = []
var sample_radius_multipliers: Array[float] = []
var sample_enabled: Array[bool] = []


# Internal state variables 
# (initialized and refreshed by this script)
var _pending_sample_radius_multipliers: Dictionary = {}
var _pending_sample_enabled: Dictionary = {}

var _skeleton: Skeleton3D
var _animation_player: AnimationPlayer
var _animation: Animation

var _animation_names_cache: Array[StringName] = []
var _bone_names_cache: Array[StringName] = []

var _driver_indices: Array[int] = []
var _driven_indices: Array[int] = []
var _blend_shape_targets: Array[Dictionary] = []

var _samples: Array[Dictionary] = []
var _sample_labels: Array[String] = []

# Runtime-only state for post-normalization decreasing-weight smoothing.
var _smoothed_weights: Array[float] = []

var _cache_is_valid := false

# Refreshes the editor dropdown caches when the inspector asks for properties.
# This can run before the full animation cache is built, so it resolves the player here.
func _refresh_editor_caches() -> void:
	if not Engine.is_editor_hint():
		return

	_skeleton = get_skeleton()
	_refresh_bone_names_cache()
	_animation_player = null

	if not animation_player_path.is_empty():
		_animation_player = get_node_or_null(animation_player_path) as AnimationPlayer

	_refresh_animation_names_cache()


# Caches animation names so the inspector can show them in the pose animation dropdown.
func _refresh_animation_names_cache() -> void:
	_animation_names_cache.clear()

	if _animation_player == null:
		return

	for animation_name in _animation_player.get_animation_list():
		_animation_names_cache.append(StringName(animation_name))


# Caches skeleton bone names so the inspector can show them in bone dropdowns.
func _refresh_bone_names_cache() -> void:
	_bone_names_cache.clear()

	if _skeleton == null:
		return

	for bone_index in range(_skeleton.get_bone_count()):
		_bone_names_cache.append(StringName(_skeleton.get_bone_name(bone_index)))


# Synchronizes the driver bones array size with the entered driver bone count.
func _resize_driver_bones() -> void:
	while driver_bones.size() < driver_bone_count:
		driver_bones.append(StringName())

	while driver_bones.size() > driver_bone_count:
		driver_bones.pop_back()


# Synchronizes the driven bones array size with the entered driven bone count.
func _resize_driven_bones() -> void:
	while driven_bones.size() < driven_bone_count:
		driven_bones.append(StringName())

	while driven_bones.size() > driven_bone_count:
		driven_bones.pop_back()


func _resize_blend_shape_mesh_paths() -> void:
	blend_shape_mesh_count = max(blend_shape_mesh_count, 0)

	while blend_shape_mesh_paths.size() < blend_shape_mesh_count:
		blend_shape_mesh_paths.append(NodePath())

	while blend_shape_mesh_paths.size() > blend_shape_mesh_count:
		blend_shape_mesh_paths.pop_back()

	if not blend_shape_mesh_path.is_empty() and not blend_shape_mesh_paths.is_empty() and blend_shape_mesh_paths[0].is_empty():
		blend_shape_mesh_paths[0] = blend_shape_mesh_path


# Defines custom inspector properties, similar to @export metadata but dynamic.
func _get_property_list() -> Array[Dictionary]:
	var properties: Array[Dictionary] = []

	_refresh_editor_caches()

	_append_node_path_property(properties, "animation_player_path", "AnimationPlayer", true)
	_append_string_name_enum_property(properties, "pose_animation_name", _animation_names_cache, true)
	_append_enum_property(properties, "driver_mode", ["Translate", "Rotate"], true)

	if driver_mode == DriverMode.ROTATE:
		_append_float_range_property(properties, "rotation_radius_degrees", 0.0001, 360.0, 0.01)
	else:
		_append_float_range_property(properties, "radius", 0.0001, 1000.0, 0.0001)

	_append_enum_property(properties, "normalization_mode", ["Above One:1", "Always:2", "None:3"])
	_append_float_range_property(properties, "pose_sample_fps", 1.0, 240.0, 1.0)
	_append_property_group(properties, "Decrease Lerp", "decrease_lerp_")
	_append_bool_property(properties, "decrease_lerp_enabled")

	if decrease_lerp_enabled:
		_append_float_range_property(properties, "decrease_lerp_speed", 0.01, 60.0, 0.01)

	_append_property_group(properties, "Driver Source", "driver_bones_")
	_append_int_range_property(properties, "driver_bones_Count", 0, 3, 1, true)
	_append_property_subgroup(properties, "Source Bones", "driver_bones_list_")

	for driver_index in range(driver_bone_count):
		var driver_property_name := "driver_bones_list_DriverBone" + str(driver_index + 1)
		_append_string_name_enum_property(properties, driver_property_name, _bone_names_cache)

	_append_property_group(properties, "Driver Output", "driven_bones_")
	_append_bool_property(properties, "driven_bones_Location")
	_append_bool_property(properties, "driven_bones_Rotation")
	_append_bool_property(properties, "driven_bones_Scale")
	_append_bool_property(properties, "driven_bones_ShapeKeys")
	_append_property_subgroup(properties, "Shape Key Meshes", "driven_bones_ShapeKeyMeshes_")
	_append_int_range_property(properties, "driven_bones_ShapeKeyMeshes_Count", 0, 256, 1, true)

	for mesh_index in range(blend_shape_mesh_count):
		_append_node_path_property(properties, "driven_bones_ShapeKeyMeshes_Mesh" + str(mesh_index + 1), "MeshInstance3D", true)

	_append_int_range_property(properties, "driven_bones_Count", 0, 256, 1, true)
	_append_property_subgroup(properties, "Output Bones", "driven_bones_list_")

	for driven_index in range(driven_bone_count):
		var driven_property_name := "driven_bones_list_DrivenBone" + str(driven_index + 1)
		_append_string_name_enum_property(properties, driven_property_name, _bone_names_cache)

	_append_property_group(properties, "Pose Samples", "pose_samples_")

	for sample_index in range(_sample_labels.size()):
		var sample_property_name := "pose_samples_" + _sample_labels[sample_index] + "_radius_multiplier"
		_append_float_range_property(properties, sample_property_name, 0.0001, 1000.0, 0.0001)

		sample_property_name = "pose_samples_" + _sample_labels[sample_index] + "_enabled"
		_append_bool_property(properties, sample_property_name)

	return properties


func _append_bool_property(properties: Array[Dictionary], property_name: String) -> void:
	properties.append({
		"name": property_name,
		"type": TYPE_BOOL,
		"usage": PROPERTY_USAGE_EDITOR_STORAGE
	})


func _append_int_range_property(properties: Array[Dictionary], property_name: String, min_value: int, max_value: int, step: int, refresh_on_change := false) -> void:
	properties.append({
		"name": property_name,
		"type": TYPE_INT,
		"usage": _get_editor_property_usage(refresh_on_change),
		"hint": PROPERTY_HINT_RANGE,
		"hint_string": _make_range_hint(min_value, max_value, step)
	})


func _append_float_range_property(properties: Array[Dictionary], property_name: String, min_value: float, max_value: float, step: float) -> void:
	properties.append({
		"name": property_name,
		"type": TYPE_FLOAT,
		"usage": PROPERTY_USAGE_EDITOR_STORAGE,
		"hint": PROPERTY_HINT_RANGE,
		"hint_string": _make_range_hint(min_value, max_value, step)
	})


func _append_enum_property(properties: Array[Dictionary], property_name: String, labels: Array[String], refresh_on_change := false) -> void:
	properties.append({
		"name": property_name,
		"type": TYPE_INT,
		"usage": _get_editor_property_usage(refresh_on_change),
		"hint": PROPERTY_HINT_ENUM,
		"hint_string": ",".join(labels)
	})


func _append_string_name_enum_property(properties: Array[Dictionary], property_name: String, values: Array[StringName], refresh_on_change := false) -> void:
	properties.append({
		"name": property_name,
		"type": TYPE_STRING_NAME,
		"usage": _get_editor_property_usage(refresh_on_change),
		"hint": PROPERTY_HINT_ENUM,
		"hint_string": _make_enum_hint_from_string_names(values)
	})


func _append_node_path_property(properties: Array[Dictionary], property_name: String, valid_types: String, refresh_on_change := false) -> void:
	properties.append({
		"name": property_name,
		"type": TYPE_NODE_PATH,
		"usage": _get_editor_property_usage(refresh_on_change),
		"hint": PROPERTY_HINT_NODE_PATH_VALID_TYPES,
		"hint_string": valid_types
	})


func _append_property_group(properties: Array[Dictionary], group_name: String, prefix: String) -> void:
	properties.append({
		"name": group_name,
		"type": TYPE_NIL,
		"usage": PROPERTY_USAGE_GROUP,
		"hint_string": prefix
	})


func _append_property_subgroup(properties: Array[Dictionary], group_name: String, prefix: String) -> void:
	properties.append({
		"name": group_name,
		"type": TYPE_NIL,
		"usage": PROPERTY_USAGE_SUBGROUP,
		"hint_string": prefix
	})


func _get_editor_property_usage(refresh_on_change: bool) -> int:
	if refresh_on_change:
		return PROPERTY_USAGE_EDITOR_STORAGE_REFRESH

	return PROPERTY_USAGE_EDITOR_STORAGE


# Returns values for custom inspector properties defined in _get_property_list().
func _get(property: StringName) -> Variant:
	var property_name := String(property)

	if property_name == "animation_player_path":
		return animation_player_path

	if property_name == "pose_animation_name":
		return pose_animation_name

	if property_name == "driver_mode":
		return driver_mode

	if property_name == "radius":
		return radius

	if property_name == "rotation_radius_degrees":
		return rotation_radius_degrees

	if property_name == "normalization_mode":
		return _sanitize_normalization_mode(int(normalization_mode))

	if property_name == "pose_sample_fps":
		return pose_sample_fps

	if property_name == "decrease_lerp_enabled":
		return decrease_lerp_enabled

	if property_name == "decrease_lerp_speed":
		return decrease_lerp_speed

	if property_name == "driver_bones_Count":
		return driver_bone_count

	if property_name.begins_with("driver_bones_list_DriverBone"):
		var driver_index := _extract_trailing_number_from_property_name(property_name) - 1

		if driver_index >= 0 and driver_index < driver_bones.size():
			return driver_bones[driver_index]

	if property_name == "driven_bones_Location" or property_name == "write_position":
		return write_position

	if property_name == "driven_bones_Rotation" or property_name == "write_rotation":
		return write_rotation

	if property_name == "driven_bones_Scale" or property_name == "write_scale":
		return write_scale

	if property_name == "driven_bones_ShapeKeys" or property_name == "write_blend_shapes":
		return write_blend_shapes

	if property_name == "driven_bones_ShapeKeyMesh" or property_name == "blend_shape_mesh_path":
		if not blend_shape_mesh_paths.is_empty():
			return blend_shape_mesh_paths[0]

		return blend_shape_mesh_path

	if property_name == "driven_bones_ShapeKeyMeshes_Count":
		return blend_shape_mesh_count

	if property_name.begins_with("driven_bones_ShapeKeyMeshes_Mesh"):
		var mesh_index := _extract_trailing_number_from_property_name(property_name) - 1

		if mesh_index >= 0 and mesh_index < blend_shape_mesh_paths.size():
			return blend_shape_mesh_paths[mesh_index]

	if property_name == "driven_bones_Count":
		return driven_bone_count

	if property_name.begins_with("driven_bones_list_DrivenBone"):
		var driven_index := _extract_trailing_number_from_property_name(property_name) - 1

		if driven_index >= 0 and driven_index < driven_bones.size():
			return driven_bones[driven_index]

	if property_name.begins_with("pose_samples_"):
		var sample_index := _get_sample_index_from_property(property_name)

		if sample_index >= 0:
			if property_name.ends_with("_radius_multiplier") and sample_index < sample_radius_multipliers.size():
				return sample_radius_multipliers[sample_index]

			if property_name.ends_with("_enabled") and sample_index < sample_enabled.size():
				return sample_enabled[sample_index]

	return null


# Applies changes from custom inspector properties and runs needed side effects.
func _set(property: StringName, value: Variant) -> bool:
	var property_name := String(property)

	if property_name == "animation_player_path":
		animation_player_path = value
		_rebuild_cache()
		return true

	if property_name == "pose_animation_name":
		pose_animation_name = StringName(value)
		_rebuild_cache()
		return true

	if property_name == "driver_mode":
		driver_mode = value
		_rebuild_cache()
		return true

	if property_name == "radius":
		var radius_value := maxf(float(value), 0.0001)

		if driver_mode == DriverMode.ROTATE:
			rotation_radius_degrees = rad_to_deg(radius_value)
		else:
			radius = radius_value

		return true

	if property_name == "rotation_radius_degrees":
		rotation_radius_degrees = maxf(float(value), 0.0001)
		return true

	if property_name == "normalization_mode":
		normalization_mode = _sanitize_normalization_mode(int(value))
		return true

	if property_name == "pose_sample_fps":
		pose_sample_fps = maxf(float(value), 1.0)
		_rebuild_cache()
		return true

	if property_name == "decrease_lerp_enabled":
		decrease_lerp_enabled = bool(value)
		_clear_weight_smoothing()
		_request_editor_refresh()
		return true

	if property_name == "decrease_lerp_speed":
		decrease_lerp_speed = maxf(float(value), 0.01)
		return true

	if property_name == "driver_bones_Count":
		driver_bone_count = clampi(int(value), 0, MAX_DRIVER_BONES)
		_resize_driver_bones()
		_request_editor_refresh()
		_rebuild_cache()
		return true

	if property_name.begins_with("driver_bones_list_DriverBone"):
		var driver_index := _extract_trailing_number_from_property_name(property_name) - 1

		if driver_index >= 0 and driver_index < driver_bones.size():
			driver_bones[driver_index] = StringName(value)
			_rebuild_cache()
			return true

	if property_name == "driven_bones_Location" or property_name == "write_position":
		write_position = bool(value)
		_clear_weight_smoothing()

		if not write_position:
			_reset_driven_positions()

		_request_editor_refresh()
		return true

	if property_name == "driven_bones_Rotation" or property_name == "write_rotation":
		write_rotation = bool(value)
		_clear_weight_smoothing()

		if not write_rotation:
			_reset_driven_rotations()

		_request_editor_refresh()
		return true

	if property_name == "driven_bones_Scale" or property_name == "write_scale":
		write_scale = bool(value)
		_clear_weight_smoothing()

		if not write_scale:
			_reset_driven_scales()

		_request_editor_refresh()
		return true

	if property_name == "driven_bones_ShapeKeys" or property_name == "write_blend_shapes":
		write_blend_shapes = bool(value)
		_clear_weight_smoothing()

		if not write_blend_shapes:
			_reset_blend_shapes()

		_request_editor_refresh()
		return true

	if property_name == "driven_bones_ShapeKeyMesh" or property_name == "blend_shape_mesh_path":
		blend_shape_mesh_path = value
		blend_shape_mesh_count = max(blend_shape_mesh_count, 1)
		_resize_blend_shape_mesh_paths()
		blend_shape_mesh_paths[0] = blend_shape_mesh_path
		_rebuild_cache()
		return true

	if property_name == "driven_bones_ShapeKeyMeshes_Count":
		blend_shape_mesh_count = max(int(value), 0)
		_resize_blend_shape_mesh_paths()
		_request_editor_refresh()
		_rebuild_cache()
		return true

	if property_name.begins_with("driven_bones_ShapeKeyMeshes_Mesh"):
		var mesh_index := _extract_trailing_number_from_property_name(property_name) - 1

		if mesh_index >= 0 and mesh_index < blend_shape_mesh_paths.size():
			blend_shape_mesh_paths[mesh_index] = value

			if mesh_index == 0:
				blend_shape_mesh_path = blend_shape_mesh_paths[0]

			_rebuild_cache()
			return true

		return false

	if property_name == "driven_bones_Count":
		driven_bone_count = max(int(value), 0)
		_resize_driven_bones()
		_request_editor_refresh()
		_rebuild_cache()
		return true

	if property_name.begins_with("driven_bones_list_DrivenBone"):
		var driven_index := _extract_trailing_number_from_property_name(property_name) - 1

		if driven_index >= 0 and driven_index < driven_bones.size():
			driven_bones[driven_index] = StringName(value)
			_rebuild_cache()
			return true

	if property_name.begins_with("pose_samples_"):
		var sample_index := _get_sample_index_from_property(property_name)

		if sample_index < 0:
			sample_index = _get_sample_index_from_stored_property_name(property_name)

		if sample_index >= 0:
			if property_name.ends_with("_radius_multiplier"):
				var multiplier_value := maxf(float(value), 0.0001)
				_pending_sample_radius_multipliers[sample_index] = multiplier_value

				if sample_index < sample_radius_multipliers.size():
					sample_radius_multipliers[sample_index] = multiplier_value
					_rebuild_cache()

				return true

			if property_name.ends_with("_enabled"):
				var enabled_value := bool(value)
				_pending_sample_enabled[sample_index] = enabled_value

				if sample_index < sample_enabled.size():
					sample_enabled[sample_index] = enabled_value
					_rebuild_cache()

				return true

	return false


func _ready() -> void:
	_resize_driver_bones()
	_resize_driven_bones()
	_resize_blend_shape_mesh_paths()
	_rebuild_cache()


# This method calls the main RBF interpolations steps
func _process_modification_with_delta(delta: float) -> void:
	if not _cache_is_valid:
		return

	if _samples.is_empty():
		return

	if _get_radius_in_distance_units() <= 0.000001:
		return

	# step 1: calculate raw sample weights from driver distance.
	var raw_weights := _calculate_weights()

	if raw_weights.is_empty():
		return

	# step 2: normalize raw weights into final blend weights.
	var weights := _normalize_weights(raw_weights)

	if weights.is_empty():
		return

	# Step 2b: post-normalization smoothing. An increasing weight is applied
	# immediately; a decreasing one lerps down but never below the RBF result.
	weights = _smooth_decreasing_weights(weights, delta)

	# step 3: apply the blended pose to driven bones and shape keys.
	_apply_driven_pose(weights)

	if write_blend_shapes:
		_apply_blend_shapes(weights)


func _extract_trailing_number_from_property_name(property_name: String) -> int:
	var number_text := ""

	for character_index in range(property_name.length() - 1, -1, -1):
		var character := property_name.substr(character_index, 1)

		if not character.is_valid_int():
			break

		number_text = character + number_text

	if number_text.is_empty():
		return -1

	return int(number_text)


func _get_sample_index_from_property(property_name: String) -> int:
	for sample_index in range(_sample_labels.size()):
		var radius_property_name := "pose_samples_" + _sample_labels[sample_index] + "_radius_multiplier"
		var enabled_property_name := "pose_samples_" + _sample_labels[sample_index] + "_enabled"

		if property_name == radius_property_name or property_name == enabled_property_name:
			return sample_index

	return -1


func _get_sample_index_from_stored_property_name(property_name: String) -> int:
	var label := property_name.trim_prefix("pose_samples_")

	if label.ends_with("_radius_multiplier"):
		label = label.trim_suffix("_radius_multiplier")
	elif label.ends_with("_enabled"):
		label = label.trim_suffix("_enabled")
	else:
		return -1

	if label.begins_with("Pose"):
		var index_text := label.trim_prefix("Pose")

		if index_text.is_valid_int():
			return int(index_text)

	return -1


func _sanitize_normalization_mode(value: int) -> NormalizationMode:
	if value == NormalizationMode.ABOVE_ONE:
		return NormalizationMode.ABOVE_ONE

	if value == NormalizationMode.NONE:
		return NormalizationMode.NONE

	return NormalizationMode.ALWAYS


func _get_radius_in_distance_units() -> float:
	if driver_mode == DriverMode.ROTATE:
		return deg_to_rad(rotation_radius_degrees)

	return radius


# Rebuilds skeleton, animation, bone index, and pose sample caches.
func _rebuild_cache() -> void:
	_clear_weight_smoothing()
	_resize_blend_shape_mesh_paths()
	_skeleton = get_skeleton()
	_animation_player = null
	_animation = null
	_animation_names_cache.clear()
	_cache_is_valid = false

	if _skeleton == null:
		return

	_refresh_bone_names_cache()

	if animation_player_path.is_empty():
		_request_editor_refresh()
		return

	_animation_player = get_node_or_null(animation_player_path) as AnimationPlayer

	if _animation_player == null:
		_request_editor_refresh()
		return

	_refresh_animation_names_cache()

	if pose_animation_name == StringName() and not _animation_names_cache.is_empty():
		pose_animation_name = _animation_names_cache[0]

	if not _animation_player.has_animation(pose_animation_name):
		_request_editor_refresh()
		return

	_animation = _animation_player.get_animation(pose_animation_name)

	if _animation == null:
		_request_editor_refresh()
		return

	_resolve_bones()
	_resolve_blend_shape_targets()
	_rebuild_pose_cache()
	_cache_is_valid = not _samples.is_empty()
	_request_editor_refresh()


func _sync_sample_settings() -> void:
	while sample_radius_multipliers.size() < _sample_labels.size():
		sample_radius_multipliers.append(1.0)

	while sample_radius_multipliers.size() > _sample_labels.size():
		sample_radius_multipliers.pop_back()

	while sample_enabled.size() < _sample_labels.size():
		sample_enabled.append(true)

	while sample_enabled.size() > _sample_labels.size():
		sample_enabled.pop_back()

	for sample_index in range(sample_radius_multipliers.size()):
		if _pending_sample_radius_multipliers.has(sample_index):
			sample_radius_multipliers[sample_index] = maxf(float(_pending_sample_radius_multipliers[sample_index]), 0.0001)

	for sample_index in range(sample_enabled.size()):
		if _pending_sample_enabled.has(sample_index):
			sample_enabled[sample_index] = bool(_pending_sample_enabled[sample_index])


func _request_editor_refresh() -> void:
	if Engine.is_editor_hint():
		notify_property_list_changed()
		_request_deferred_editor_refresh()


func _request_deferred_editor_refresh() -> void:
	if Engine.is_editor_hint() and not is_queued_for_deletion():
		call_deferred("notify_property_list_changed")


func _make_enum_hint_from_string_names(values: Array[StringName]) -> String:
	var parts: Array[String] = []

	for value in values:
		var text := String(value)

		if not text.is_empty():
			parts.append(text)

	return ",".join(parts)


func _make_range_hint(min_value: Variant, max_value: Variant, step: Variant) -> String:
	return str(min_value) + "," + str(max_value) + "," + str(step)


func _resolve_bones() -> void:
	_driver_indices.clear()
	_driven_indices.clear()

	if _skeleton == null:
		return

	for bone_name in driver_bones:
		if String(bone_name).is_empty():
			continue

		var bone_index := _skeleton.find_bone(String(bone_name))

		if bone_index >= 0:
			_driver_indices.append(bone_index)
		else:
			push_warning("RbfPoseDriver3D: driver bone not found: " + String(bone_name))

	for bone_name in driven_bones:
		if String(bone_name).is_empty():
			continue

		var bone_index := _skeleton.find_bone(String(bone_name))

		if bone_index >= 0:
			_driven_indices.append(bone_index)
		else:
			push_warning("RbfPoseDriver3D: driven bone not found: " + String(bone_name))


# Finds blend-shape tracks whose value changes in the selected pose animation.
# A static track is deliberately ignored: it is not a corrective driven by this RBF.
func _resolve_blend_shape_targets() -> void:
	_blend_shape_targets.clear()

	if _skeleton == null or _animation == null:
		return

	var meshes: Array[MeshInstance3D] = []
	_collect_descendant_meshes(_skeleton, meshes)
	var configured_meshes := _get_configured_blend_shape_meshes()

	for configured_mesh in configured_meshes:
		if not meshes.has(configured_mesh):
			meshes.append(configured_mesh)

	for track_index in range(_animation.get_track_count()):
		var track_type := _animation.track_get_type(track_index)

		if track_type != Animation.TYPE_BLEND_SHAPE and track_type != Animation.TYPE_VALUE:
			continue

		var track_path := _animation.track_get_path(track_index)
		var blend_shape_name := _get_blend_shape_name_from_track_path(track_path, track_type)

		if blend_shape_name.is_empty() or not _blend_shape_track_changes(track_index):
			continue

		var mesh := _find_mesh_for_blend_shape_track(track_path, blend_shape_name, meshes, configured_meshes)

		if mesh == null:
			continue

		var blend_shape_index := mesh.find_blend_shape_by_name(blend_shape_name)

		if blend_shape_index < 0:
			continue

		_blend_shape_targets.append({
			"mesh": mesh,
			"blend_shape_index": blend_shape_index,
			"track_index": track_index,
			"track_type": track_type,
			"base_value": mesh.get_blend_shape_value(blend_shape_index)
		})


func _collect_descendant_meshes(node: Node, meshes: Array[MeshInstance3D]) -> void:
	for child in node.get_children():
		if child is MeshInstance3D:
			meshes.append(child)

		_collect_descendant_meshes(child, meshes)


func _get_blend_shape_name_from_track_path(track_path: NodePath, track_type: int) -> StringName:
	var property_path := String(track_path.get_concatenated_subnames())
	var blend_shape_prefix := "blend_shapes/"

	# Imported glTF blend-shape tracks are `mesh:Key 1`. Unlike value tracks,
	# their subname is the shape-key name itself, not `blend_shapes/Key 1`.
	if track_type == Animation.TYPE_BLEND_SHAPE:
		return StringName(property_path.trim_prefix(blend_shape_prefix))

	var blend_shape_offset := property_path.find(blend_shape_prefix)

	if blend_shape_offset < 0:
		blend_shape_offset = String(track_path).find(blend_shape_prefix)

		if blend_shape_offset < 0:
			return StringName()

		property_path = String(track_path).substr(blend_shape_offset)

	return StringName(property_path.trim_prefix(blend_shape_prefix))


func _blend_shape_track_changes(track_index: int) -> bool:
	var key_count := _animation.track_get_key_count(track_index)

	if key_count < 2:
		return false

	var first_value := _get_blend_shape_key_value(track_index, 0)

	for key_index in range(1, key_count):
		if absf(_get_blend_shape_key_value(track_index, key_index) - first_value) > 0.000001:
			return true

	return false


func _get_blend_shape_key_value(track_index: int, key_index: int) -> float:
	var value: Variant = _animation.track_get_key_value(track_index, key_index)

	if value is float or value is int:
		return float(value)

	return 0.0


func _get_configured_blend_shape_meshes() -> Array[MeshInstance3D]:
	var meshes: Array[MeshInstance3D] = []

	for mesh_path in blend_shape_mesh_paths:
		if mesh_path.is_empty():
			continue

		var mesh := get_node_or_null(mesh_path) as MeshInstance3D

		if mesh != null and not meshes.has(mesh):
			meshes.append(mesh)

	return meshes


func _find_mesh_for_blend_shape_track(track_path: NodePath, blend_shape_name: StringName, meshes: Array[MeshInstance3D], configured_meshes: Array[MeshInstance3D]) -> MeshInstance3D:
	var candidate_meshes := configured_meshes

	if candidate_meshes.is_empty():
		candidate_meshes = meshes

	var target_path := NodePath(String(track_path.get_concatenated_names()))
	var animation_root := _get_animation_root()

	if animation_root != null:
		var target := animation_root.get_node_or_null(target_path) as MeshInstance3D

		if target != null and candidate_meshes.has(target) and target.find_blend_shape_by_name(blend_shape_name) >= 0:
			return target

	if _animation_player != null:
		var player_relative_target := _animation_player.get_node_or_null(target_path) as MeshInstance3D

		if player_relative_target != null and candidate_meshes.has(player_relative_target) and player_relative_target.find_blend_shape_by_name(blend_shape_name) >= 0:
			return player_relative_target

	for scope in [_skeleton, animation_root, _animation_player]:
		if scope == null:
			continue

		for mesh in candidate_meshes:
			if String(scope.get_path_to(mesh)) == String(target_path) and mesh.find_blend_shape_by_name(blend_shape_name) >= 0:
				return mesh

	# A track with an unresolvable path is safe only when exactly one candidate
	# owns its shape key. This avoids applying one mesh's corrective to another.
	var matching_meshes: Array[MeshInstance3D] = []

	for mesh in candidate_meshes:
		if mesh.find_blend_shape_by_name(blend_shape_name) >= 0:
			matching_meshes.append(mesh)

	if matching_meshes.size() == 1:
		return matching_meshes[0]

	return null


func _get_animation_root() -> Node:
	if _animation_player == null:
		return null

	var root_path := _animation_player.get_root_node()

	if root_path.is_empty():
		return _animation_player

	return _animation_player.get_node_or_null(root_path)


# Rebuilds animation pose samples used for runtime blending.
func _rebuild_pose_cache() -> void:
	_samples.clear()
	_sample_labels.clear()

	if _skeleton == null or _animation == null:
		return

	if _driver_indices.is_empty() or (_driven_indices.is_empty() and _blend_shape_targets.is_empty()):
		return

	var sample_times := _collect_sample_times()

	for sample_number in range(sample_times.size()):
		var sample_time := sample_times[sample_number]
		var sample := _make_animation_sample(sample_time)

		_samples.append(sample)
		_sample_labels.append("Pose" + str(sample_number))

	_sync_sample_settings()


func _make_animation_sample(sample_time: float) -> Dictionary:
	var sample := {
		"time": sample_time,
		"drivers": {},
		"driven": {},
		"blend_shapes": []
	}

	for bone_index in _driver_indices:
		sample["drivers"][bone_index] = _read_pose_from_animation(bone_index, sample_time)

	for bone_index in _driven_indices:
		sample["driven"][bone_index] = _read_pose_from_animation(bone_index, sample_time)

	for blend_shape_target in _blend_shape_targets:
		sample["blend_shapes"].append(_read_blend_shape_value(blend_shape_target, sample_time))

	return sample


func _collect_sample_times() -> Array[float]:
	var times: Array[float] = []

	if _animation == null:
		return times

	var sample_rate := maxf(pose_sample_fps, 1.0)
	var animation_length := maxf(_animation.length, 0.0)
	var last_frame := int(round(animation_length * sample_rate))

	for frame_index in range(last_frame + 1):
		var sample_time := float(frame_index) / sample_rate

		if sample_time > animation_length:
			sample_time = animation_length

		if not _has_close_time(times, sample_time):
			times.append(sample_time)

	return times

func _has_close_time(times: Array[float], value: float) -> bool:
	for time_value in times:
		if absf(time_value - value) <= 0.0001:
			return true

	return false


func _read_rest_pose_from_skeleton(bone_index: int) -> Dictionary:
	var rest := _skeleton.get_bone_rest(bone_index)

	return {
		"position": rest.origin,
		"rotation": rest.basis.get_rotation_quaternion().normalized(),
		"scale": rest.basis.get_scale()
	}


func _read_current_pose_from_skeleton(bone_index: int) -> Dictionary:
	return {
		"position": _skeleton.get_bone_pose_position(bone_index),
		"rotation": _skeleton.get_bone_pose_rotation(bone_index).normalized(),
		"scale": _skeleton.get_bone_pose_scale(bone_index)
	}


func _read_pose_from_animation(bone_index: int, time: float) -> Dictionary:
	var base_pose := _read_rest_pose_from_skeleton(bone_index)

	var position := base_pose["position"] as Vector3
	var rotation := base_pose["rotation"] as Quaternion
	var scale := base_pose["scale"] as Vector3

	var position_track := _find_bone_track(bone_index, Animation.TYPE_POSITION_3D)
	var rotation_track := _find_bone_track(bone_index, Animation.TYPE_ROTATION_3D)
	var scale_track := _find_bone_track(bone_index, Animation.TYPE_SCALE_3D)

	if position_track >= 0:
		position = _animation.position_track_interpolate(position_track, time)

	if rotation_track >= 0:
		rotation = _animation.rotation_track_interpolate(rotation_track, time).normalized()

	if scale_track >= 0:
		scale = _animation.scale_track_interpolate(scale_track, time)

	return {
		"position": position,
		"rotation": rotation,
		"scale": scale
	}


func _find_bone_track(bone_index: int, track_type: int) -> int:
	var bone_name := _skeleton.get_bone_name(bone_index)

	for track_index in range(_animation.get_track_count()):
		if _animation.track_get_type(track_index) != track_type:
			continue

		var track_path := String(_animation.track_get_path(track_index))

		if _track_path_targets_bone(track_path, bone_name):
			return track_index

	return -1


func _track_path_targets_bone(track_path: String, bone_name: String) -> bool:
	return track_path == bone_name or track_path.ends_with(":" + bone_name)


func _read_blend_shape_value(blend_shape_target: Dictionary, time: float) -> float:
	var track_index := int(blend_shape_target["track_index"])

	if int(blend_shape_target["track_type"]) == Animation.TYPE_BLEND_SHAPE:
		return _animation.blend_shape_track_interpolate(track_index, time)

	var value: Variant = _animation.value_track_interpolate(track_index, time)

	if value is float or value is int:
		return float(value)

	return 0.0


# MAIN_RBF_CODE step 1: calculate raw sample weights from driver distance.
func _calculate_weights() -> Array[float]:
	var raw_weights: Array[float] = []

	for sample_index in range(_samples.size()):
		if sample_index < sample_enabled.size() and not sample_enabled[sample_index]:
			raw_weights.append(0.0)
			continue

		var sample := _samples[sample_index]
		var sample_radius_multiplier := sample_radius_multipliers[sample_index]
		var effective_radius := _get_radius_in_distance_units() * maxf(sample_radius_multiplier, 0.0001)
		var distance := _calculate_sample_distance(sample)
		var normalized_distance := distance / effective_radius
		var raw_weight := exp(0.0 - normalized_distance * normalized_distance)

		raw_weights.append(raw_weight)

	return raw_weights


# MAIN_RBF_CODE step 2: normalize raw weights into final blend weights.
func _normalize_weights(raw_weights: Array[float]) -> Array[float]:
	var total_weight := 0.0
	var weights: Array[float] = []

	for raw_weight in raw_weights:
		total_weight += raw_weight

	var active_normalization_mode := _sanitize_normalization_mode(int(normalization_mode))

	if active_normalization_mode == NormalizationMode.NONE:
		return raw_weights

	if total_weight <= 0.000001:
		return []

	if active_normalization_mode == NormalizationMode.ABOVE_ONE:
		if total_weight <= 1.0:
			return raw_weights

		for raw_weight in raw_weights:
			weights.append(raw_weight / total_weight)

		return weights

	for raw_weight in raw_weights:
		weights.append(raw_weight / total_weight)

	return weights


# MAIN_RBF_CODE step 3: apply the blended pose to driven bones.
func _apply_driven_pose(weights: Array[float]) -> void:
	for bone_index in _driven_indices:
		var blended_pose := _blend_driven_bone_pose(bone_index, weights)

		if write_position:
			_skeleton.set_bone_pose_position(bone_index, blended_pose["position"])

		if write_rotation:
			_skeleton.set_bone_pose_rotation(bone_index, blended_pose["rotation"])

		if write_scale:
			_skeleton.set_bone_pose_scale(bone_index, blended_pose["scale"])


func _reset_driven_positions() -> void:
	if _skeleton == null:
		return

	for bone_index in _driven_indices:
		_skeleton.set_bone_pose_position(bone_index, (_read_rest_pose_from_skeleton(bone_index)["position"] as Vector3))


func _reset_driven_rotations() -> void:
	if _skeleton == null:
		return

	for bone_index in _driven_indices:
		_skeleton.set_bone_pose_rotation(bone_index, (_read_rest_pose_from_skeleton(bone_index)["rotation"] as Quaternion))


func _reset_driven_scales() -> void:
	if _skeleton == null:
		return

	for bone_index in _driven_indices:
		_skeleton.set_bone_pose_scale(bone_index, (_read_rest_pose_from_skeleton(bone_index)["scale"] as Vector3))


func _smooth_decreasing_weights(weights: Array[float], delta: float) -> Array[float]:
	if not decrease_lerp_enabled:
		_clear_weight_smoothing()
		return weights

	if _smoothed_weights.size() != weights.size():
		_smoothed_weights = weights.duplicate()
		return weights

	# Editor modifier updates can arrive with a zero delta, so use one nominal
	# 60 Hz step there instead of leaving a decreasing weight frozen forever.
	var step := delta if delta > 0.000001 else (1.0 / 60.0)
	var interpolation := clampf(decrease_lerp_speed * step, 0.0, 1.0)
	var smoothed_weights: Array[float] = []

	for weight_index in range(weights.size()):
		var new_rbf_normalized_value := weights[weight_index]
		var previous_value := _smoothed_weights[weight_index]
		var lerped_value := lerpf(previous_value, new_rbf_normalized_value, interpolation)
		# Increases are immediate. For decreases, max() keeps the smoothed
		# value from falling below the current normalized RBF value.
		var output_value := maxf(new_rbf_normalized_value, lerped_value)
		smoothed_weights.append(output_value)

	_smoothed_weights = smoothed_weights
	return smoothed_weights


func _clear_weight_smoothing() -> void:
	_smoothed_weights.clear()


func _apply_blend_shapes(weights: Array[float]) -> void:
	for blend_shape_target_index in range(_blend_shape_targets.size()):
		var blend_shape_target := _blend_shape_targets[blend_shape_target_index]
		var mesh := blend_shape_target["mesh"] as MeshInstance3D

		if mesh == null:
			continue

		var base_value := float(blend_shape_target["base_value"])
		var blended_delta := 0.0

		for sample_index in range(_samples.size()):
			if sample_index >= weights.size() or weights[sample_index] <= 0.000001:
				continue

			var sample_values := _samples[sample_index]["blend_shapes"] as Array

			if blend_shape_target_index < sample_values.size():
				blended_delta += (float(sample_values[blend_shape_target_index]) - base_value) * weights[sample_index]

		mesh.set_blend_shape_value(int(blend_shape_target["blend_shape_index"]), base_value + blended_delta)


func _reset_blend_shapes() -> void:
	for blend_shape_target in _blend_shape_targets:
		var mesh := blend_shape_target["mesh"] as MeshInstance3D

		if mesh != null:
			mesh.set_blend_shape_value(
				int(blend_shape_target["blend_shape_index"]),
				float(blend_shape_target["base_value"])
			)


# Restores every correction channel and disables it, so the reset remains
# visible instead of being immediately reapplied on the next modifier update.
func reset_corrections() -> void:
	write_position = false
	write_rotation = false
	write_scale = false
	write_blend_shapes = false
	_reset_driven_positions()
	_reset_driven_rotations()
	_reset_driven_scales()
	_reset_blend_shapes()
	_clear_weight_smoothing()
	_request_editor_refresh()


# Fills driven bones from every transform track in the pose animation, while
# deliberately excluding the configured driver bones.
func auto_set_driven_bones() -> int:
	_rebuild_cache()

	if _skeleton == null or _animation == null:
		return 0

	var driver_bone_names: Dictionary = {}

	for bone_name in driver_bones:
		if not String(bone_name).is_empty():
			driver_bone_names[String(bone_name)] = true

	var detected_bones: Array[StringName] = []

	for bone_index in range(_skeleton.get_bone_count()):
		var bone_name := _skeleton.get_bone_name(bone_index)

		if driver_bone_names.has(bone_name):
			continue

		if _find_bone_track(bone_index, Animation.TYPE_POSITION_3D) >= 0 \
				or _find_bone_track(bone_index, Animation.TYPE_ROTATION_3D) >= 0 \
				or _find_bone_track(bone_index, Animation.TYPE_SCALE_3D) >= 0:
			detected_bones.append(StringName(bone_name))

	driven_bones = detected_bones
	driven_bone_count = driven_bones.size()
	_rebuild_cache()
	_request_editor_refresh()
	return driven_bones.size()


# Disables every repeated driver pose and keeps the earliest occurrence.
# duplicate_tolerance uses scene units in Translate mode and degrees in Rotate.
func disable_duplicate_poses(duplicate_tolerance: float) -> Dictionary:
	_rebuild_cache()

	var disabled_labels: Array[String] = []
	var result := {
		"kept": 0,
		"duplicates": 0,
		"disabled_labels": disabled_labels,
		"success": false
	}

	if _samples.is_empty():
		return result

	var tolerance := maxf(duplicate_tolerance, 0.0)

	if driver_mode == DriverMode.ROTATE:
		tolerance = deg_to_rad(tolerance)

	# This action owns all enable switches: begin with every sample active,
	# then turn off each later occurrence of a duplicate driver pose.
	_pending_sample_enabled.clear()
	_sync_sample_settings()

	for sample_index in range(_samples.size()):
		sample_enabled[sample_index] = true
		_pending_sample_enabled[sample_index] = true

	var kept_indices: Array[int] = []

	for sample_index in range(_samples.size()):
		var is_duplicate := false

		for kept_index in kept_indices:
			var distance := _calculate_driver_pose_distance(_samples[sample_index], _samples[kept_index])

			if distance <= tolerance:
				is_duplicate = true
				break

		if is_duplicate:
			sample_enabled[sample_index] = false
			_pending_sample_enabled[sample_index] = false
			disabled_labels.append(_sample_labels[sample_index])
		else:
			kept_indices.append(sample_index)

	result["kept"] = kept_indices.size()
	result["duplicates"] = disabled_labels.size()
	result["success"] = true
	_clear_weight_smoothing()
	_request_editor_refresh()
	return result


# Finds per-pose radii only among currently active samples. It deliberately
# never modifies the pose enable switches.
func smart_set_radii(radius_factor: float) -> Dictionary:
	_rebuild_cache()

	var result := {
		"active": 0,
		"radius": 0.0,
		"success": false
	}
	var active_indices: Array[int] = []

	for sample_index in range(_samples.size()):
		if sample_enabled[sample_index]:
			active_indices.append(sample_index)

	result["active"] = active_indices.size()

	if active_indices.size() < 2:
		return result

	var factor := maxf(radius_factor, 0.0001)
	var individual_radii: Array[float] = []
	var radius_total := 0.0

	for sample_index in active_indices:
		var closest_distance := 1.0e20

		for other_index in active_indices:
			if other_index == sample_index:
				continue

			closest_distance = minf(
				closest_distance,
				_calculate_driver_pose_distance(_samples[sample_index], _samples[other_index])
			)

		var individual_radius := maxf(closest_distance * factor, 0.0001)
		individual_radii.append(individual_radius)
		radius_total += individual_radius

	var shared_radius := radius_total / float(individual_radii.size())

	for active_position in range(active_indices.size()):
		var sample_index := active_indices[active_position]
		var multiplier := individual_radii[active_position] / shared_radius
		sample_radius_multipliers[sample_index] = multiplier
		_pending_sample_radius_multipliers[sample_index] = multiplier

	if driver_mode == DriverMode.ROTATE:
		rotation_radius_degrees = rad_to_deg(shared_radius)
		result["radius"] = rotation_radius_degrees
	else:
		radius = shared_radius
		result["radius"] = radius

	_clear_weight_smoothing()
	result["success"] = true
	_request_editor_refresh()
	return result


# Fills the mesh list from changing blend-shape tracks in the pose animation.
func detect_blend_shape_meshes() -> int:
	_rebuild_cache()

	if _skeleton == null or _animation == null:
		return 0

	var available_meshes: Array[MeshInstance3D] = []
	_collect_descendant_meshes(_skeleton, available_meshes)
	var animation_root := _get_animation_root()

	if animation_root != null:
		var animation_root_meshes: Array[MeshInstance3D] = []
		_collect_descendant_meshes(animation_root, animation_root_meshes)

		for mesh in animation_root_meshes:
			if not available_meshes.has(mesh):
				available_meshes.append(mesh)

	var detected_meshes: Array[MeshInstance3D] = []

	for track_index in range(_animation.get_track_count()):
		var track_type := _animation.track_get_type(track_index)

		if track_type != Animation.TYPE_BLEND_SHAPE and track_type != Animation.TYPE_VALUE:
			continue

		var track_path := _animation.track_get_path(track_index)
		var blend_shape_name := _get_blend_shape_name_from_track_path(track_path, track_type)

		if blend_shape_name.is_empty() or not _blend_shape_track_changes(track_index):
			continue

		var mesh := _find_mesh_for_blend_shape_track(track_path, blend_shape_name, available_meshes, [])

		if mesh != null and not detected_meshes.has(mesh):
			detected_meshes.append(mesh)

	blend_shape_mesh_count = detected_meshes.size()
	blend_shape_mesh_paths.clear()

	for mesh in detected_meshes:
		blend_shape_mesh_paths.append(get_path_to(mesh))

	if blend_shape_mesh_paths.is_empty():
		blend_shape_mesh_path = NodePath()
	else:
		blend_shape_mesh_path = blend_shape_mesh_paths[0]

	_rebuild_cache()
	_request_editor_refresh()
	return blend_shape_mesh_paths.size()


# MAIN_RBF_CODE helper: blend one driven bone from weighted pose samples.
func _blend_driven_bone_pose(bone_index: int, weights: Array[float]) -> Dictionary:
	var rest_pose := _read_rest_pose_from_skeleton(bone_index)
	var rest_position := rest_pose["position"] as Vector3
	var rest_rotation := (rest_pose["rotation"] as Quaternion).normalized()
	var rest_scale := rest_pose["scale"] as Vector3

	var blended_position_delta := Vector3.ZERO
	var blended_rotation_delta_vector := Vector3.ZERO
	var blended_scale_delta := Vector3.ZERO

	for sample_index in range(_samples.size()):
		if sample_index >= weights.size():
			continue

		var weight := weights[sample_index]

		if weight <= 0.000001:
			continue

		var sample := _samples[sample_index]
		var pose := sample["driven"][bone_index] as Dictionary

		var sample_position := pose["position"] as Vector3
		var sample_rotation := (pose["rotation"] as Quaternion).normalized()
		var sample_scale := pose["scale"] as Vector3

		blended_position_delta += (sample_position - rest_position) * weight

		var sample_rotation_delta := rest_rotation.inverse() * sample_rotation
		blended_rotation_delta_vector += _quaternion_to_rotation_vector(sample_rotation_delta) * weight

		blended_scale_delta += (_safe_scale_ratio(sample_scale, rest_scale) - Vector3.ONE) * weight

	var final_position := rest_position + blended_position_delta
	var final_rotation_delta := _rotation_vector_to_quaternion(blended_rotation_delta_vector)
	var final_rotation := (rest_rotation * final_rotation_delta).normalized()
	var final_scale := rest_scale * (Vector3.ONE + blended_scale_delta)

	return {
		"position": final_position,
		"rotation": final_rotation,
		"scale": final_scale
	}


# Measures two stored driver poses with the same metric used by the RBF solver.
func _calculate_driver_pose_distance(first_sample: Dictionary, second_sample: Dictionary) -> float:
	var distance_squared := 0.0
	var first_drivers := first_sample["drivers"] as Dictionary
	var second_drivers := second_sample["drivers"] as Dictionary

	for bone_index in _driver_indices:
		var first_pose := first_drivers[bone_index] as Dictionary
		var second_pose := second_drivers[bone_index] as Dictionary
		var distance := 0.0

		if driver_mode == DriverMode.TRANSLATE:
			distance = (first_pose["position"] as Vector3).distance_to(second_pose["position"] as Vector3)
		else:
			distance = _quaternion_angle(
				first_pose["rotation"] as Quaternion,
				second_pose["rotation"] as Quaternion
			)

		distance_squared += distance * distance

	return sqrt(distance_squared)


# MAIN_RBF_CODE helper: measure current driver pose distance from one sample.
func _calculate_sample_distance(sample: Dictionary) -> float:
	var distance_squared := 0.0

	for bone_index in _driver_indices:
		var current_pose := _read_current_pose_from_skeleton(bone_index)
		var sample_pose := sample["drivers"][bone_index] as Dictionary

		if driver_mode == DriverMode.TRANSLATE:
			var current_position := current_pose["position"] as Vector3
			var sample_position := sample_pose["position"] as Vector3
			var distance := current_position.distance_to(sample_position)

			distance_squared += distance * distance
		else:
			var current_rotation := current_pose["rotation"] as Quaternion
			var sample_rotation := sample_pose["rotation"] as Quaternion
			var angle := _quaternion_angle(current_rotation, sample_rotation)

			distance_squared += angle * angle

	return sqrt(distance_squared)


# MAIN_RBF_CODE helper: angular distance between two rotations.
func _quaternion_angle(a: Quaternion, b: Quaternion) -> float:
	var dot_value := absf(a.normalized().dot(b.normalized()))

	dot_value = clampf(dot_value, 0.0, 1.0)

	return 2.0 * acos(dot_value)


# MAIN_RBF_CODE helper: scale delta with zero-safe division.
func _safe_scale_ratio(value: Vector3, base: Vector3) -> Vector3:
	return Vector3(
		_safe_divide(value.x, base.x, 1.0),
		_safe_divide(value.y, base.y, 1.0),
		_safe_divide(value.z, base.z, 1.0)
	)


func _safe_divide(value: float, divisor: float, fallback: float) -> float:
	if absf(divisor) <= 0.000001:
		return fallback

	return value / divisor


# MAIN_RBF_CODE helper: convert rotation delta to blendable vector form.
func _quaternion_to_rotation_vector(rotation: Quaternion) -> Vector3:
	var q := rotation.normalized()

	if q.w < 0.0:
		q = Quaternion(0.0 - q.x, 0.0 - q.y, 0.0 - q.z, 0.0 - q.w)

	var w := clampf(q.w, -1.0, 1.0)
	var angle := 2.0 * acos(w)
	var sin_half_angle := sqrt(maxf(0.0, 1.0 - w * w))

	if sin_half_angle <= 0.000001 or angle <= 0.000001:
		return Vector3.ZERO

	var axis := Vector3(q.x, q.y, q.z) / sin_half_angle

	return axis * angle


# MAIN_RBF_CODE helper: convert blended rotation vector back to a quaternion.
func _rotation_vector_to_quaternion(rotation_vector: Vector3) -> Quaternion:
	var angle := rotation_vector.length()

	if angle <= 0.000001:
		return Quaternion.IDENTITY

	var axis := rotation_vector / angle
	var half_angle := angle * 0.5
	var sin_half_angle := sin(half_angle)

	return Quaternion(axis.x * sin_half_angle, axis.y * sin_half_angle, axis.z * sin_half_angle, cos(half_angle)).normalized()
