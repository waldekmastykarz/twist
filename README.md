<img src="docs/twist-icon.png" alt="Twist app icon: a tilted photo inside a crop frame" width="96">

# Twist

Twist is a native macOS app that rotates an image **10° counterclockwise**, suggests a crop, and lets you save a copy or replace the original. Images stay on your Mac.

## Install from source

Requires **macOS 26 or later** and **Xcode 26 or later** to build. There are no third-party dependencies.

```sh
git clone https://github.com/waldekmastykarz/twist.git
cd twist
./scripts/build.sh
open /Applications/Twist.app
```

The script installs or replaces `/Applications/Twist.app`. To try Twist without installing it, run `./scripts/build.sh --no-install` and then `open build/Twist.app`.

## Turn, frame, save

1. **Open an image.** Drop it onto the Twist window or Dock icon, press **⌘O**, or use Finder’s **Open With → Twist** or **Services → Twist**.
2. **Adjust the crop.** Twist expands the canvas to fit the rotated image and preselects a rectangle with no empty corners. Drag to move, resize, or draw a crop. Press **Return** to preview it or **⌘Z** to adjust it again.
3. **Save.** Press **⇧⌘S** to save a copy, or **⌘S** to overwrite the original when its format supports export.

Twist rotates at full resolution using FFT-based interpolation, then crops without resampling. It keeps the original format when macOS can write it and offers PNG otherwise. PNG preserves transparent corners; JPEG fills them with white and saves at maximum quality. Exports can retain photo metadata, including GPS coordinates.

## License

[MIT](LICENSE)
