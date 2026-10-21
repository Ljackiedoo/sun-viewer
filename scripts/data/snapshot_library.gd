class_name SnapshotLibrary
extends Node
## Finds snapshot folders, keeps them sorted in time and loads them in the
## background (WorkerThreadPool) with a small LRU cache so that stepping
## through a time series stays smooth in VR.

signal library_changed
signal snapshot_loaded(snapshot: Snapshot)
signal snapshot_failed(snapshot: Snapshot, reason: String)

## Shipped snapshots (read-only) and downloaded ones (writable).
const SEARCH_DIRS := ["res://data/snapshots", "user://snapshots"]
var snapshots: Array[Snapshot] = []
## Snapshots kept in memory (least recently used are unloaded beyond this),
## raised automatically to hold a pinned playback range.
var cache_size := 4
## Layers uploaded to the GPU as soon as a snapshot has loaded.
var prewarm_layers: Array = []

var _pinned := {}         # Snapshot -> true: never unloaded (playback range)

var _tasks := {}          # Snapshot -> WorkerThreadPool task id
var _cache: Array[Snapshot] = []   # most recently used last


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(user_snapshot_dir())
	rescan()


static func user_snapshot_dir() -> String:
	return ProjectSettings.globalize_path("user://snapshots")


func rescan() -> void:
	var by_id := {}
	for root in SEARCH_DIRS:
		var d := DirAccess.open(root)
		if d == null:
			continue
		for sub in d.get_directories():
			if sub.begins_with("."):
				continue
			var s := Snapshot.from_dir(root.path_join(sub))
			if s != null:
				by_id[s.id] = s           # later roots (user://) win over shipped data
	# Keep already-loaded instances so the cache stays valid.
	for old in snapshots:
		if by_id.has(old.id) and by_id[old.id].dir == old.dir:
			by_id[old.id] = old
	snapshots.assign(by_id.values())
	snapshots.sort_custom(func(a: Snapshot, b: Snapshot): return a.unix_time < b.unix_time)
	library_changed.emit()


func index_of_id(id: String) -> int:
	for i in snapshots.size():
		if snapshots[i].id == id:
			return i
	return -1


## Index of the snapshot closest in time to `unix_time`.
func nearest_index(unix_time: float) -> int:
	var best := -1
	var best_dt := INF
	for i in snapshots.size():
		var dt := absf(snapshots[i].unix_time - unix_time)
		if dt < best_dt:
			best_dt = dt
			best = i
	return best


## Request a snapshot. Emits snapshot_loaded (possibly immediately).
func request(index: int) -> void:
	if index < 0 or index >= snapshots.size():
		return
	var s := snapshots[index]
	if s.is_loaded:
		_touch(s)
		snapshot_loaded.emit(s)
	elif not _tasks.has(s):
		_tasks[s] = WorkerThreadPool.add_task(s.load_data, false, "load " + s.id)


## Start loading without announcing it (used to prefetch the next frame).
func prefetch(index: int) -> void:
	if index < 0 or index >= snapshots.size():
		return
	var s := snapshots[index]
	if not s.is_loaded and not _tasks.has(s):
		_tasks[s] = WorkerThreadPool.add_task(s.load_data, false, "prefetch " + s.id)


## Keep exactly these snapshots in memory no matter what (a playback range).
func pin(list: Array) -> void:
	_pinned.clear()
	for s in list:
		_pinned[s] = true
	cache_size = maxi(4, list.size() + 2)


func is_pinned(s: Snapshot) -> bool:
	return _pinned.has(s)


func is_ready(index: int) -> bool:
	return index >= 0 and index < snapshots.size() and snapshots[index].is_loaded


func _process(_delta: float) -> void:
	for s: Snapshot in _tasks.keys():
		var task: int = _tasks[s]
		if not WorkerThreadPool.is_task_completed(task):
			continue
		WorkerThreadPool.wait_for_task_completion(task)
		_tasks.erase(s)
		if s.is_loaded:
			s.create_textures(prewarm_layers)
			_touch(s)
			snapshot_loaded.emit(s)
		else:
			snapshot_failed.emit(s, s.load_error)


func _touch(s: Snapshot) -> void:
	_cache.erase(s)
	_cache.append(s)
	while _cache.size() > cache_size:
		var victim: Snapshot = null
		for c in _cache:
			if not _pinned.has(c):
				victim = c
				break
		if victim == null:
			break
		_cache.erase(victim)
		victim.unload()
