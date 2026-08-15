@tool
extends EditorInspectorPlugin

const RBF_DRIVER_SCRIPT = preload("res://addons/rbf_driver_3d/rbf_driver_3d.gd")


func _can_handle(object: Object) -> bool:
	return object != null and object.get_script() == RBF_DRIVER_SCRIPT


func _parse_begin(object: Object) -> void:
	add_custom_control(RbfAutofillControls.new(object))


class RbfAutofillControls extends VBoxContainer:
	var _driver: Object
	var _result_label: Label
	var _radius_factor: SpinBox
	var _duplicate_tolerance: SpinBox


	func _init(driver: Object) -> void:
		_driver = driver
		name = "RBFDriver3D Utils"
		add_theme_constant_override("separation", 6)

		var title := Label.new()
		title.text = "RBFDriver3D Utils"
		title.add_theme_font_size_override("font_size", 15)
		add_child(title)

		var driven_bones_button := Button.new()
		driven_bones_button.text = "Auto Set Driven Bones"
		driven_bones_button.tooltip_text = "Replace driven bones with every location, rotation, or scale track in the pose animation, excluding driver bones."
		driven_bones_button.pressed.connect(_auto_set_driven_bones)
		add_child(driven_bones_button)

		var meshes_button := Button.new()
		meshes_button.text = "Detect Blend Shape Meshes"
		meshes_button.tooltip_text = "Replace the blend-shape mesh list with meshes whose shape keys change in the pose animation."
		meshes_button.pressed.connect(_detect_blend_shape_meshes)
		add_child(meshes_button)

		var duplicates_title := Label.new()
		duplicates_title.text = "Duplicate Poses"
		add_child(duplicates_title)

		_duplicate_tolerance = SpinBox.new()
		_duplicate_tolerance.min_value = 0.0
		_duplicate_tolerance.max_value = 100.0
		_duplicate_tolerance.step = 0.0001
		_duplicate_tolerance.value = 0.001
		_duplicate_tolerance.tooltip_text = "Near-identical poses are disabled. Uses scene units in Translate mode and degrees in Rotate mode."
		_add_labeled_control("Duplicate Tolerance", _duplicate_tolerance)

		var duplicates_button := Button.new()
		duplicates_button.text = "Disable Duplicate Poses"
		duplicates_button.tooltip_text = "Enable all samples, then disable every repeated driver pose after the first occurrence."
		duplicates_button.pressed.connect(_disable_duplicate_poses)
		add_child(duplicates_button)

		var smart_radius_title := Label.new()
		smart_radius_title.text = "Smart Radius"
		add_child(smart_radius_title)

		_radius_factor = SpinBox.new()
		_radius_factor.min_value = 0.0001
		_radius_factor.max_value = 100.0
		_radius_factor.step = 0.1
		_radius_factor.value = 1.0
		_radius_factor.tooltip_text = "Each active pose radius is its closest other active pose distance multiplied by this value."
		_add_labeled_control("Radius Factor", _radius_factor)

		var smart_radius_button := Button.new()
		smart_radius_button.text = "Smart Set Radii"
		smart_radius_button.tooltip_text = "Calculate a shared radius and multipliers from active poses only. Pose switches are unchanged."
		smart_radius_button.pressed.connect(_smart_set_radii)
		add_child(smart_radius_button)

		_result_label = Label.new()
		_result_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		add_child(_result_label)


	func _auto_set_driven_bones() -> void:
		if is_instance_valid(_driver) and _driver.has_method("auto_set_driven_bones"):
			_result_label.text = "Driven bones detected: %d" % int(_driver.call("auto_set_driven_bones"))


	func _detect_blend_shape_meshes() -> void:
		if is_instance_valid(_driver) and _driver.has_method("detect_blend_shape_meshes"):
			_result_label.text = "Blend-shape meshes detected: %d" % int(_driver.call("detect_blend_shape_meshes"))


	func _disable_duplicate_poses() -> void:
		if not is_instance_valid(_driver) or not _driver.has_method("disable_duplicate_poses"):
			return

		var result := _driver.call("disable_duplicate_poses", _duplicate_tolerance.value) as Dictionary
		EditorInterface.mark_scene_as_unsaved()
		var disabled_labels := PackedStringArray()

		for disabled_label in result.get("disabled_labels", []):
			disabled_labels.append(String(disabled_label))

		_result_label.text = "Duplicate poses: %d kept, %d disabled" % [
			int(result.get("kept", 0)),
			int(result.get("duplicates", 0))
		]

		if not disabled_labels.is_empty():
			_result_label.text += ". Disabled: " + ", ".join(disabled_labels)


	func _smart_set_radii() -> void:
		if not is_instance_valid(_driver) or not _driver.has_method("smart_set_radii"):
			return

		var result := _driver.call("smart_set_radii", _radius_factor.value) as Dictionary
		EditorInterface.mark_scene_as_unsaved()

		if not bool(result.get("success", false)):
			_result_label.text = "Smart radius needs at least two active pose samples."
			return

		_result_label.text = "Smart radii: %d active poses, shared radius %.4f" % [
			int(result["active"]),
			float(result["radius"])
		]


	func _add_labeled_control(label_text: String, control: Control) -> void:
		var row := HBoxContainer.new()
		var label := Label.new()
		label.text = label_text
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(label)
		control.custom_minimum_size.x = 110.0
		row.add_child(control)
		add_child(row)
