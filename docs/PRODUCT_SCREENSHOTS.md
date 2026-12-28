# Product screenshot capture

The 24 original PNGs live in `assets/product/`. The README and screenshot
gallery load JPEG copies from `assets/product/previews/` and link each preview
to its full-resolution PNG.
They are native production views rendered at Retina resolution, arranged on a
consistent presentation background. This is an isolated UI render, not a capture
of the developer’s desktop or a recording of live recognition.

The original fixtures used synthetic workspace content, model results and audio.
To update the gallery, replace the original PNGs and regenerate the JPEG previews.

## Lightweight previews

After generating or replacing the original screenshots, run:

```sh
python3 scripts/generate_product_previews.py
```

The script uses macOS `sips`, preserves the PNG originals, and writes 1600-pixel-wide
JPEG previews at quality 78. Previews keep the original aspect ratio. Review text
readability after compression. Both READMEs and the gallery use linked images:
`[![Description](path/to/previews/image.jpg)](path/to/image.png)`.
