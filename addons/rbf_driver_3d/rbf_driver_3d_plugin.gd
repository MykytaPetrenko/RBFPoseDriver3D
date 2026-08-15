@tool
extends EditorPlugin

const RbfDriverInspectorPlugin = preload("res://addons/rbf_driver_3d/rbf_driver_3d_inspector.gd")

var _inspector_plugin: EditorInspectorPlugin


func _enter_tree() -> void:
	_inspector_plugin = RbfDriverInspectorPlugin.new()
	add_inspector_plugin(_inspector_plugin)


func _exit_tree() -> void:
	if _inspector_plugin != null:
		remove_inspector_plugin(_inspector_plugin)
		_inspector_plugin = null
