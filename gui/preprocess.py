"""Turn a drawing into classifier input.

The canvas is an 8-bit "ink" image (Pillow mode "L"): 0 = background,
255 = full ink. Results are Pillow "L" images; .tobytes() gives the pixels
row by row, which is the order the firmware expects.

Two input formats are supported:

* mnist28 - 28x28, MNIST framing: the digit is fitted into a 20x20 box
  (aspect ratio kept), padded with a 4 px border and shifted so its centre of
  mass sits at (14, 14).
* optdigits8 - 8x8, UCI optdigits framing (what apps/nn_demo.c is trained
  on): the digit is fitted into a 32x32 bitmap, binarised, and each 4x4 block
  is counted (0..16). Values are scaled by 16 to the 0..255 range the
  firmware treats as Q8.

Only Pillow is used (no numpy), which keeps the packaged exe small.
"""

from PIL import Image, ImageChops

INK_THRESHOLD = 30


def _crop(ink):
    bbox = ink.point(lambda v: 255 if v > INK_THRESHOLD else 0).getbbox()
    return ink.crop(bbox) if bbox else None


def _fit(crop, box):
    """Resize so the longest side is `box` px, keeping the aspect ratio."""
    w, h = crop.size
    s = box / max(w, h)
    return crop.resize((max(1, round(w * s)), max(1, round(h * s))), Image.LANCZOS)


def _paste_centered(img, size):
    out = Image.new("L", (size, size), 0)
    out.paste(img, ((size - img.width) // 2, (size - img.height) // 2))
    return out


def to_mnist28(ink):
    crop = _crop(ink)
    if crop is None:
        return Image.new("L", (28, 28), 0)

    out = _paste_centered(_fit(crop, 20), 28)

    px = out.tobytes()
    total = sum(px)
    cy = sum(v * (i // 28) for i, v in enumerate(px)) / total
    cx = sum(v * (i % 28) for i, v in enumerate(px)) / total
    return ImageChops.offset(out, int(round(14 - cx)), int(round(14 - cy)))


def to_optdigits8(ink):
    crop = _crop(ink)
    if crop is None:
        return Image.new("L", (8, 8), 0)

    bitmap = _paste_centered(_fit(crop, 32), 32).tobytes()
    counts = bytearray(64)
    for i, v in enumerate(bitmap):
        if v > 127:
            counts[(i // 32 // 4) * 8 + (i % 32) // 4] += 1      # 0..16 per block
    return Image.frombytes("L", (8, 8), bytes(min(255, c * 16) for c in counts))


FORMATS = {
    "mnist28": to_mnist28,
    "optdigits8": to_optdigits8,
}
