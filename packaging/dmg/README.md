# DMG安装界面

`build-dmg.sh`把`install.tiff`和`finder-layout.DS_Store`放进DMG。打开映像时，Finder会显示蓝紫色背景和拖拽箭头，左侧是GeminiApprover，右侧是「应用程序」，下方依次显示中文使用说明、英文README.txt和LICENSE。

- `install.tiff`包含660×420及1320×840两套位图，供普通显示器和Retina显示器使用。DMG里放在`/.background/install.tiff`。
- `finder-layout.DS_Store`保存Finder的图标位置、窗口尺寸和背景引用。引用绑定到`GeminiApprover`卷名和上述路径。调整DMG文件名或版本号时，可以继续使用同一套布局。
- `set-guide-icon.swift`给DMG里的使用说明设置小号文档图标。双击文件时仍由用户的默认文本编辑器打开。
- 普通打包直接使用仓库里的文件。调整图标位置或窗口尺寸时，修改`generate-layout.py`并重新生成布局。

```sh
python3 -m pip install ds-store==1.3.4 mac-alias==2.2.4
python3 packaging/dmg/generate-layout.py
```

背景使用内置图片生成工具制作。以下是生成提示词。

> Use case: ui-mockup. Asset type: background artwork for a real macOS Finder DMG drag-to-install window, landscape canvas about 1.57:1. Make only the background art. Compose a refined pale icy-blue and periwinkle glass landscape, in the style of a quiet contemporary macOS wallpaper, with flowing sculpted translucent silk/glass ribbons crossing the very bottom and curling out toward the upper corners. Edges softly lit, paper-smooth finish, low saturation. The central 75% of the canvas has a soft and near-uniform very light blue-violet field, with a brighter softly diffused horizon. The real foreground Finder app icon and Applications folder icon will be placed at 27% and 73% of width, both at 51% of height. Keep generous perfectly quiet space around those locations and beneath them for actual icon labels. At exactly canvas center place a single clean slim medium slate-blue right-pointing arrow, roughly 11% of canvas width, made of a straight horizontal line and a simple two-stroke chevron, with clear legibility. The arrow signals dragging from left to right. The ribbons stay visually behind and away from this arrow, primarily along the bottom quarter. Restrained Apple-like industrial design, precise composition, spacious, softly luminous. Full bleed artwork, no Finder window frame, no foreground app or folder icons, no letters, no words, no second arrow, no labels, no logos, no watermark. Fully opaque.
