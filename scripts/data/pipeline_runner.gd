class_name PipelineRunner
extends Node
## Runs python/build_snapshot.py in a child process and relays its progress.
##
## Paths come from Project Settings (sun_viewer/pipeline/...) so they can be
## pointed at another Python install without touching code. The protocol is
## line based, see python/sunpipe/progress.py.

signal started
signal progress(fraction: float, message: String)
signal log_line(text: String)
signal snapshot_built(dir: String)
signal finished(success: bool)

const SETTING_PYTHON := "sun_viewer/pipeline/python_executable"
const SETTING_SCRIPT := "sun_viewer/pipeline/build_script"
const DEFAULT_PYTHON := "res://python/.venv/Scripts/python.exe"
const DEFAULT_SCRIPT := "res://python/build_snapshot.py"

var _pid := -1
var _thread: Thread
var _built_any := false


func is_running() -> bool:
	return _pid != -1


static func python_path() -> String:
	return ProjectSettings.globalize_path(ProjectSettings.get_setting(SETTING_PYTHON, DEFAULT_PYTHON))


static func script_path() -> String:
	return ProjectSettings.globalize_path(ProjectSettings.get_setting(SETTING_SCRIPT, DEFAULT_SCRIPT))


## Build `count` snapshots starting at `start` (UTC, "YYYY-MM-DDTHH:MM"),
## spaced by `step_hours`. Output goes to user://snapshots.
func build(start: String, count: int, step_hours: float, quick := false, hires := false) -> Error:
	if is_running():
		return ERR_BUSY
	var args := PackedStringArray(["-u", script_path(),
		"--start", start, "--count", str(count), "--step-hours", str(step_hours),
		"--out", SnapshotLibrary.user_snapshot_dir(), "--skip-existing"])
	if quick:
		args.append("--quick")
	if hires:
		args.append("--hires")
	if not FileAccess.file_exists(python_path()):
		log_line.emit("Python not found at %s.\nSet up the Python environment as described in README.md (Python setup), or point Project Settings > %s to another Python." % [python_path(), SETTING_PYTHON])
		finished.emit(false)
		return ERR_FILE_NOT_FOUND

	# Blocking pipes: the reader runs on its own thread and should wait for output.
	var proc := OS.execute_with_pipe(python_path(), args, true)
	if proc.is_empty():
		log_line.emit("Failed to start Python.")
		finished.emit(false)
		return ERR_CANT_CREATE
	_pid = proc["pid"]
	_built_any = false
	_thread = Thread.new()
	_thread.start(_read_output.bind(proc["stdio"]))
	started.emit()
	log_line.emit("> python " + " ".join(args))
	return OK


func cancel() -> void:
	if is_running():
		OS.kill(_pid)
		log_line.emit("Cancelled.")


func _read_output(stdio: FileAccess) -> void:
	# Runs on a worker thread; all signals are emitted on the main thread.
	# (build_snapshot.py sends stderr to stdout, so one pipe is enough.)
	while true:
		var line := stdio.get_line()
		if stdio.get_error() != OK and line.is_empty():
			break
		_handle_line.call_deferred(line)
	_on_exit.call_deferred()


func _handle_line(line: String) -> void:
	if line.begins_with("@@PROGRESS "):
		var parts := line.split(" ", true, 2)
		progress.emit(float(parts[1]), parts[2] if parts.size() > 2 else "")
	elif line.begins_with("@@DONE "):
		_built_any = true
		snapshot_built.emit(line.substr(7).strip_edges())
	elif line.begins_with("@@ERROR "):
		log_line.emit("ERROR: " + line.substr(8))
	elif not line.is_empty():
		log_line.emit(line)


func _on_exit() -> void:
	if _thread != null:
		_thread.wait_to_finish()
		_thread = null
	var code := OS.get_process_exit_code(_pid) if _pid != -1 else -1
	_pid = -1
	finished.emit(_built_any and code == 0)


func _exit_tree() -> void:
	cancel()
	if _thread != null and _thread.is_started():
		_thread.wait_to_finish()
