# De-Notch Wallpaper

A native macOS Finder Quick Action that prepares wallpapers for notched MacBooks:

1. Detects your notched display's aspect ratio and notch height dynamically (`NSScreen.safeAreaInsets.top`).
2. Center-crops the image to the exact region macOS's default **Fill Screen** wallpaper scaling uses.
3. Overlays an opaque black top bar matching the notch height.
4. Adds smooth black rounded corners right below the black bar and at the bottom screen corners.
5. Saves the result right next to the original file as `<name>_denotched.png` (no background app needed).

## Install

```zsh
./install.sh
```

Then right-click any image in Finder and choose **Quick Actions → De-Notch Wallpaper** (or **Services → De-Notch Wallpaper**).

> If macOS asks or you don't see it immediately under Quick Actions, check **System Settings → General → Login Items & Extensions → Finder** (or **Keyboard → Keyboard Shortcuts → Services → Pictures / Files and Folders**) and ensure **De-Notch Wallpaper** is enabled.

## CLI Usage (Optional)

You can also run the compiled binary directly:

```zsh
./build/denotch path/to/wallpaper.jpg
./build/denotch --set-wallpaper path/to/wallpaper.jpg
./build/denotch --help
```

## Uninstall

```zsh
./uninstall.sh
```
