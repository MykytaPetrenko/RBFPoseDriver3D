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

		_result_label = Label.new()
		_result_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		add_child(_result_label)


	func _auto_set_driven_bones() -> void:
		if is_instance_valid(_driver) and _driver.has_method("auto_set_driven_bones"):
			_result_label.text = "Driven bones detected: %d" % int(_driver.call("auto_set_driven_bones"))


	func _detect_blend_shape_meshes() -> void:
		if is_instance_valid(_driver) and _driver.has_method("detect_blend_shape_meshes"):
			_result_label.text = "Blend-shape meshes detected: %d" % int(_driver.call("detect_blend_shape_meshes"))
