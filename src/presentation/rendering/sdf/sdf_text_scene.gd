extends RefCounted
class_name SdfTextScene

## Packs world-space text (Label3D) for the polygon-free raymarcher.
##
## Each label becomes a text plane traced by sdf_raymarch.gdshader; glyph
## coverage comes from the font's multichannel SDF atlas, so no quads are drawn.
## Supported Label3D properties: text (multi-line), font (an MSDF FontFile),
## font_size, pixel_size, modulate, outline_size, outline_modulate, billboard
## (disabled/enabled/Y), centred alignment, global transform.
##
## Layout version 1.
##   Label rows (LABEL_TEXELS RGBA32F texels each):
##     0..2  world-to-label affine matrix rows (label plane is z = 0, x right, y up)
##     3     text colour RGBA (sRGB)
##     4     outline colour RGBA (sRGB)
##     5     first glyph, glyph count, atlas pixels per label unit, outline width (atlas px)
##     6     label-space bounds: min x, min y, max x, max y
##   Glyph rows (GLYPH_TEXELS texels each):
##     0     label-space rect: min x, min y, max x, max y
##     1     atlas UV rect: u0, v0, u1, v1
##     2     atlas page, 0, 0, 0
## Derived each frame from presentation nodes; never persisted.

const LAYOUT_VERSION: int = 1
const LABEL_TEXELS: int = 8
const GLYPH_TEXELS: int = 4

var label_texture: ImageTexture
var glyph_texture: ImageTexture
var atlas: Texture2DArray
var label_count: int = 0
var glyph_count: int = 0
## MSDF distance range of the atlas, in atlas pixels (shared by all labels).
var pixel_range: float = 8.0
var _labels := PackedFloat32Array()
var _glyphs := PackedFloat32Array()
var _atlas_font: RID
var _atlas_signature: String = ""


func clear() -> void:
	_labels.clear()
	_glyphs.clear()
	label_count = 0
	glyph_count = 0


## Packs one label. `camera` orients billboards and may be null.
## Returns false for labels that cannot be traced (no MSDF font, empty text).
func add(label: Label3D, camera: Camera3D) -> bool:
	var font := label.font as FontFile
	if font == null or not font.multichannel_signed_distance_field or label.text.is_empty():
		return false
	var ts := TextServerManager.get_primary_interface()
	var rid: RID = font.get_rids()[0]
	var cache := Vector2i(font.msdf_size, 0)
	var scale := float(label.font_size) / float(font.msdf_size)
	var ps := label.pixel_size
	if _atlas_font != rid:
		_atlas_font = rid
		_atlas_signature = ""
	pixel_range = float(font.msdf_pixel_range)
	var ascent := ts.font_get_ascent(rid, cache.x) * scale
	var descent := ts.font_get_descent(rid, cache.x) * scale
	var line_height := ascent + descent + float(label.line_spacing)
	var lines := label.text.split("\n")
	var block_height := line_height * lines.size() - float(label.line_spacing)
	var first_glyph := glyph_count
	var bounds := Rect2()
	var has_bounds := false
	var pen_y := -block_height * 0.5 + ascent  # baseline of the first line, y down, pixels
	for line in lines:
		var width := 0.0
		var indices: Array[int] = []
		for i in line.length():
			var glyph := ts.font_get_glyph_index(rid, cache.x, line.unicode_at(i), 0)
			indices.append(glyph)
			width += ts.font_get_glyph_advance(rid, cache.x, glyph).x * scale
		var pen_x := -width * 0.5
		for glyph in indices:
			var size := ts.font_get_glyph_size(rid, cache, glyph)
			if size.x > 0.0 and size.y > 0.0:
				var offset := ts.font_get_glyph_offset(rid, cache, glyph)
				var uv := ts.font_get_glyph_uv_rect(rid, cache, glyph)
				var page := ts.font_get_glyph_texture_idx(rid, cache, glyph)
				var texture_size := ts.font_get_glyph_texture_size(rid, cache, glyph)
				# Pixel-space quad (y down) converted to label units (y up).
				var x0 := (pen_x + offset.x * scale) * ps
				var x1 := (pen_x + (offset.x + size.x) * scale) * ps
				var y0 := -(pen_y + (offset.y + size.y) * scale) * ps
				var y1 := -(pen_y + offset.y * scale) * ps
				var rect := Rect2(x0, y0, x1 - x0, y1 - y0)
				bounds = rect if not has_bounds else bounds.merge(rect)
				has_bounds = true
				_glyphs.append_array([
					x0, y0, x1, y1,
					uv.position.x / texture_size.x, uv.position.y / texture_size.y,
					uv.end.x / texture_size.x, uv.end.y / texture_size.y,
					float(page), 0.0, 0.0, 0.0,
					0.0, 0.0, 0.0, 0.0,
				])
				glyph_count += 1
			pen_x += ts.font_get_glyph_advance(rid, cache.x, glyph).x * scale
		pen_y += line_height
	if not has_bounds:
		return false
	var outline_px := float(label.outline_size) / scale if label.outline_modulate.a > 0.0 else 0.0
	var margin := (float(label.outline_size) * 0.5 + 2.0) * ps
	bounds = bounds.grow(margin)
	var world := _label_transform(label, camera)
	if is_zero_approx(world.basis.determinant()):
		glyph_count = first_glyph
		_glyphs.resize(glyph_count * GLYPH_TEXELS * 4)
		return false
	var inverse := world.affine_inverse()
	var b := inverse.basis
	var o := inverse.origin
	var c := label.modulate
	var oc := label.outline_modulate
	_labels.append_array([
		b.x.x, b.y.x, b.z.x, o.x,
		b.x.y, b.y.y, b.z.y, o.y,
		b.x.z, b.y.z, b.z.z, o.z,
		c.r, c.g, c.b, c.a,
		oc.r, oc.g, oc.b, oc.a,
		float(first_glyph), float(glyph_count - first_glyph), 1.0 / (scale * ps), outline_px,
		bounds.position.x, bounds.position.y, bounds.end.x, bounds.end.y,
		0.0, 0.0, 0.0, 0.0,
	])
	label_count += 1
	return true


## Uploads rows and, when glyphs were added to the font cache, the atlas pages.
func commit() -> void:
	label_texture = _upload(label_texture, _labels, LABEL_TEXELS, label_count)
	glyph_texture = _upload(glyph_texture, _glyphs, GLYPH_TEXELS, glyph_count)
	_refresh_atlas()


func label_row(index: int) -> PackedFloat32Array:
	return _labels.slice(index * LABEL_TEXELS * 4, (index + 1) * LABEL_TEXELS * 4)


func glyph_row(index: int) -> PackedFloat32Array:
	return _glyphs.slice(index * GLYPH_TEXELS * 4, (index + 1) * GLYPH_TEXELS * 4)


static func _label_transform(label: Label3D, camera: Camera3D) -> Transform3D:
	var world := label.global_transform
	if camera == null or label.billboard == BaseMaterial3D.BILLBOARD_DISABLED:
		return world
	var scale := world.basis.get_scale()
	var facing := camera.global_transform.basis
	if label.billboard == BaseMaterial3D.BILLBOARD_FIXED_Y:
		var forward := facing.z
		forward.y = 0.0
		if forward.length_squared() < 1e-8:
			forward = Vector3.BACK
		forward = forward.normalized()
		facing = Basis(Vector3.UP.cross(forward), Vector3.UP, forward)
	return Transform3D(facing.orthonormalized().scaled(scale), world.origin)


static func _upload(texture: ImageTexture, data: PackedFloat32Array, texels: int, rows: int) -> ImageTexture:
	var height := maxi(rows, 1)
	var bytes := data.duplicate()
	if rows == 0:
		bytes.resize(texels * 4)
		bytes.fill(0.0)
	var image := Image.create_from_data(texels, height, false, Image.FORMAT_RGBAF, bytes.to_byte_array())
	if texture != null and texture.get_height() == height:
		texture.update(image)
		return texture
	return ImageTexture.create_from_image(image)


func _refresh_atlas() -> void:
	if not _atlas_font.is_valid():
		if atlas == null:
			var blank := Image.create(4, 4, false, Image.FORMAT_RGBA8)
			atlas = Texture2DArray.new()
			atlas.create_from_images([blank])
		return
	var font_size := Vector2i(int(TextServerManager.get_primary_interface().font_get_msdf_size(_atlas_font)), 0)
	var ts := TextServerManager.get_primary_interface()
	var pages := ts.font_get_texture_count(_atlas_font, font_size)
	var glyphs := ts.font_get_glyph_list(_atlas_font, font_size).size()
	var signature := "%d:%d" % [pages, glyphs]
	if signature == _atlas_signature and atlas != null:
		return
	_atlas_signature = signature
	var images: Array[Image] = []
	for page in pages:
		var image := ts.font_get_texture_image(_atlas_font, font_size, page)
		if image.is_compressed():
			image.decompress()
		if image.get_format() != Image.FORMAT_RGBA8:
			image.convert(Image.FORMAT_RGBA8)
		if not images.is_empty() and image.get_size() != images[0].get_size():
			image.resize(images[0].get_width(), images[0].get_height(), Image.INTERPOLATE_NEAREST)
		images.append(image)
	if images.is_empty():
		images.append(Image.create(4, 4, false, Image.FORMAT_RGBA8))
	atlas = Texture2DArray.new()
	atlas.create_from_images(images)
