class_name SlidingPuzzle
extends Control
## A sliding tile puzzle drawn from a single texture. The bottom-right tile is
## removed; click a tile next to the gap to slide it. Shuffled with random
## legal moves, so it is always solvable.

signal solved

var texture: Texture2D
var grid := 3
var _tiles: Array[int] = []  # _tiles[cell] = tile index; grid*grid-1 is the gap
var _solved := false
var moves := 0


func setup(p_texture: Texture2D, p_grid: int) -> void:
	texture = p_texture
	grid = p_grid
	_tiles.clear()
	for i in grid * grid:
		_tiles.append(i)
	_solved = false
	moves = 0
	var rng := RandomNumberGenerator.new()
	var last := -1
	for i in grid * grid * 30:
		var options := _neighbours(_gap())
		options.erase(last)
		var pick: int = options[rng.randi() % options.size()]
		last = _gap()
		_swap(pick)
	if _is_solved():
		_swap(_neighbours(_gap())[0])
	queue_redraw()


func is_solved() -> bool:
	return _solved


func _gap() -> int:
	return _tiles.find(grid * grid - 1)


func _neighbours(cell: int) -> Array[int]:
	var out: Array[int] = []
	var x := cell % grid
	var y := cell / grid
	if x > 0: out.append(cell - 1)
	if x < grid - 1: out.append(cell + 1)
	if y > 0: out.append(cell - grid)
	if y < grid - 1: out.append(cell + grid)
	return out


func _swap(cell: int) -> void:
	var g := _gap()
	_tiles[g] = _tiles[cell]
	_tiles[cell] = grid * grid - 1


func _is_solved() -> bool:
	for i in _tiles.size():
		if _tiles[i] != i:
			return false
	return true


func _board_rect() -> Rect2:
	var side := minf(size.x, size.y)
	return Rect2((size - Vector2(side, side)) / 2.0, Vector2(side, side))


func _gui_input(event: InputEvent) -> void:
	if _solved or texture == null:
		return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var board := _board_rect()
		if not board.has_point(event.position):
			return
		var cell_size := board.size.x / grid
		var local: Vector2 = event.position - board.position
		var cell := int(local.y / cell_size) * grid + int(local.x / cell_size)
		if cell in _neighbours(_gap()):
			_swap(cell)
			moves += 1
			if _is_solved():
				_solved = true
				solved.emit()
			queue_redraw()


func _draw() -> void:
	if texture == null:
		return
	var board := _board_rect()
	draw_rect(board, Color(0.08, 0.08, 0.12))
	if _solved:
		draw_texture_rect(texture, board, false)
		return
	var cell := board.size.x / grid
	var src := Vector2(texture.get_width(), texture.get_height()) / grid
	for i in _tiles.size():
		var t := _tiles[i]
		if t == grid * grid - 1:
			continue
		var dst := Rect2(board.position + Vector2(i % grid, i / grid) * cell, Vector2(cell, cell)).grow(-1.5)
		draw_texture_rect_region(texture, dst, Rect2(Vector2(t % grid, t / grid) * src, src))


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		queue_redraw()
