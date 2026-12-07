# Screenshot annotation acceptance

Verified on macOS 26.6.2, Apple M4, with a 1× display. The order details in the images are test fixtures.

| Step | What was verified | Evidence |
| --- | --- | --- |
| Repeated screenshot start | Repeated starts before and during a native drag leave framing available. A further start keeps the committed 680 × 390 pt region. | [Region after repeated starts](06-region-after-repeat.png) |
| Type on a region screenshot | A native Return key event inserts a second line. The short text box leaves the rest of the crop visible. | [Inline editing](01-region-typing.png) |
| Copy and restyle the selection | Ctrl+C and Ctrl+V duplicate the text. Dragging and changing the copy to blue 20 pt preserves the original red 14 pt text. The rectangle and arrow use the default 3 pt stroke. The arrow border extends 0.75 pt on each side. Existing annotations are selectable by clicking the mark. | [Selected copy](02-region-selected-copy.png) |
| Export the region | Return on the canvas finishes the edit. The file and an isolated macOS pasteboard both contain the same encoded PNG. | [870 × 465 PNG](03-region-export.png) |
| Work below the fold | On page two of a long image, Return inserts a newline, Command+Return commits the text, and Command+C and Command+V duplicate it. Dragging and changing the copy to 18 pt preserve the original. | [Long-image editor](04-long-image.png) |
| Export the whole long image | Both text blocks appear at their document coordinates in the full-height image. | [760 × 1260 PNG](05-long-export.png) |

ScreenCaptureKit captured the test's own native windows. The region workflow begins with a captured order window. The long-image workflow begins with a three-page fixture in the production long-image editor. Neither workflow needs to capture other applications. System-wide hotkey activation over another application was outside this machine's available Screen Recording and Accessibility permissions.

## Interaction timings

The region contained a rectangle, an arrow and two text annotations. Input and drag samples include synchronous AppKit display work in the debug test host. They exclude the display compositor and monitor scanout. Export samples include rendering the 870 × 465 crop and encoding it as PNG in memory. They exclude the filesystem and pasteboard. Times are in milliseconds. P95 is the nearest-rank percentile.

| Operation | Samples | Median | P95 | Maximum |
| --- | ---: | ---: | ---: | ---: |
| Insert a CJK character | 80 | 0.13 | 0.15 | 1.48 |
| Handle a drag update | 120 | 0.30 | 0.32 | 0.50 |
| Render and encode PNG | 30 | 2.87 | 3.08 | 3.32 |

[Raw timing samples](timings.json)

## Test scope and wall time

| Scope | Passed | Command wall time, including build and discovery |
| --- | ---: | ---: |
| Screenshot hotkey routing, coordinator, region and long-image windows, annotation models and styling, rendering and localization | 230 | 243.62 s |

## Reproduce

From the macOS client checkout on macOS 14.4 or later, run the following in a graphical session. Use a fresh directory for new captures.

```bash
TYPEFLUX_SCREENSHOT_SNAPSHOTS="$(mktemp -d)" make test SUITE="ScreenshotEditingAcceptanceTests"
```

The three window tests use the production panel controllers and route keyboard and pointer events through AppKit. The inline text, selected copy, repeated-start region and long-image views are window captures. The two export images come directly from the screenshot renderer.
