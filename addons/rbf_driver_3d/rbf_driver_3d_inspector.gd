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

		var smart_radius_title := Label.new()
		smart_radius_title.text = "Smart Radius"
		add_child(smart_radius_title)

		_radius_factor = SpinBox.new()
		_radius_factor.min_value = 0.0001
		_radius_factor.max_value = 100.0
		_radius_factor.step = 0.1
		_radius_factor.value = 2.0
		_radius_factor.tooltip_text = "Each pose radius is its closest other pose distance multiplied by this value."
		_add_labeled_control("Radius Factor", _radius_factor)

		_duplicate_tolerance = SpinBox.new()
		_duplicate_tolerance.min_value = 0.0
		_duplicate_tolerance.max_value = 100.0
		_duplicate_tolerance.step = 0.0001
		_duplicate_tolerance.value = 0.001
		_duplicate_tolerance.tooltip_text = "Near-identical poses are disabled. Uses scene units in Translate mode and degrees in Rotate mode."
		_add_labeled_control("Duplicate Tolerance", _duplicate_tolerance)

		var smart_radius_button := Button.new()
		smart_radius_button.text = "Smart Set Radii"
		smart_radius_button.tooltip_text = "Disable duplicate pose samples, then calculate a shared radius and per-pose radius multipliers."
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


	func _smart_set_radii() -> void:
		if not is_instance_valid(_driver) or not _driver.has_method("smart_set_radii"):
			return

		var result := _driver.call("smart_set_radii", _radius_factor.value, _duplicate_tolerance.value) as Dictionary

		if not bool(result.get("success", false)):
			_result_label.text = "Smart radius needs at least two distinct pose samples."
			return

		_result_label.text = "Smart radii: %d poses, %d duplicates disabled, shared radius %.4f" % [
			int(result["kept"]),
			int(result["duplicates"]),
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
