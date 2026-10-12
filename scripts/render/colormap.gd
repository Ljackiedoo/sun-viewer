class_name Colormap
extends RefCounted
## Colour lookup tables exported from matplotlib/sunpy
## (python/export_colormaps.py -> assets/colormaps/<name>.png, 256 x 1).

const DIR := "res://assets/colormaps/"

static var _images := {}


static func texture(name: String) -> Texture2D:
	return load(DIR + name + ".png")


## CPU-side lookup, t in [0, 1]. Returns sRGB colour.
static func sample(name: String, t: float) -> Color:
	var img: Image = _images.get(name)
	if img == null:
		img = texture(name).get_image()
		if img.is_compressed():
			img.decompress()
		_images[name] = img
	var x := clampi(int(t * (img.get_width() - 1) + 0.5), 0, img.get_width() - 1)
	return img.get_pixel(x, 0)
