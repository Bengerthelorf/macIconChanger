---
title: Changing Icons
section: guide
order: 3
---


## Using the GUI

### Search Online

1. Select an app from the sidebar.
2. Browse icons from [macOSicons.com](https://macosicons.com/). To save your search allowance, turn off **Auto-load** and choose **Load Icons** when you need results.
3. Use the **Style** dropdown to filter by style (e.g., Liquid Glass).
4. Click an icon to preview it. The grid shows thumbnails. Opening a preview loads the full-resolution icon when available. While it loads, you can cancel or choose **Use Preview Image** to continue with the thumbnail.

![Searching for icons](/images/search-icons.png)

### Choose a Local File

Click **Choose Image…** (or press <kbd>Cmd</kbd>+<kbd>O</kbd>) to open a file picker. Supported formats: PNG, JPEG, ICNS, TIFF, HEIC, WebP, BMP, GIF, SVG.

### Drag & Drop

Drag an image file from Finder directly onto the app's icon area. A blue highlight will appear to confirm the drop zone.

![Drag and drop](/images/drag-drop.png)

### Preview, Crop, and Undo

Compare the current icon on the left with your selection on the right. Click **Crop** or drag an icon onto the crop button to preview a centered crop with rounded corners and padding. Choose **Remove Crop** to return to your original selection.

Choose **Apply Icon** or **Apply Cropped Icon**, or press <kbd>Return</kbd>. Before closing the confirmation sheet, choose **Undo** or press <kbd>Cmd</kbd>+<kbd>Z</kbd> to restore the previous icon.

### Restore Default Icon

To restore an app's original icon:
- Click the **Restore Default** button (or press <kbd>Cmd</kbd>+<kbd>Delete</kbd>)
- Or right-click the app in the sidebar and select **Restore Default Icon**

## Escape Squircle Jail (macOS Tahoe)

macOS 26 Tahoe forces all app icons into a squircle (rounded square) shape. Apps with non-conforming icons get shrunk and placed on a gray squircle background.

IconChanger can fix this by re-applying an app's own bundled icon as a custom icon, which bypasses macOS's squircle enforcement.

### Per App

Right-click an app in the sidebar and select **Escape Squircle Jail**.

### All Apps at Once

Click the **⋯** menu in the toolbar and select **Escape Squircle Jail (All Apps)**. This processes all apps that don't already have custom icons.

:::callout[tip]{kind="info"}
Custom icons set this way do **not** support macOS Tahoe's Clear, Tinted, or Dark icon modes — they remain static. This is a system limitation.
:::

::: info
Your background service will automatically re-apply icons after app updates, keeping them out of squircle jail.
:::

## Folder Icons

Choose **Folders** in the main window's **Filter** menu, then click **Add Folder** to select the folder you want to customize. The **Application Folders** list in Settings controls where IconChanger looks for apps.

Once a folder is added, it appears in the sidebar just like apps. You can search for icons, drag & drop images, or choose local files — the same workflow as changing app icons.

:::callout[tip]{kind="info"}
Folder names like "go" or "Downloads" may not return great search results from macOSicons.com. Use [aliases](./aliases) to set a more search-friendly name (e.g., alias "Documents" to "folder").
:::

## Icon Caching

When you apply a custom icon, it is automatically cached. This means:
- Your custom icons can be restored after app updates
- The background service can reapply them on a schedule
- You can export and import your icon configurations

Manage cached icons in **Settings** > **Icon Cache**.

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| <kbd>Cmd</kbd>+<kbd>F</kbd> | Search apps and folders on macOS 15 or later |
| <kbd>Control</kbd>+<kbd>Cmd</kbd>+<kbd>S</kbd> | Show or hide the sidebar |
| <kbd>Cmd</kbd>+<kbd>O</kbd> | Choose a local icon file |
| <kbd>Esc</kbd> | Cancel the preview |
| <kbd>Cmd</kbd>+<kbd>Z</kbd> | Undo the change in the confirmation sheet |
| <kbd>Cmd</kbd>+<kbd>Delete</kbd> | Restore default icon |
| <kbd>Cmd</kbd>+<kbd>R</kbd> | Refresh icon display |

## Tips

- If no icons are found for an app, try [setting an alias](./aliases) with a simpler name.
- The counter (e.g., "12/15") shows how many icons loaded successfully out of the total found.
- Icons are sorted by popularity (download count) by default.
