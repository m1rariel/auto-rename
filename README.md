# AutoRename

A macOS 15+ menu bar utility. Apple Vision reads English and Russian text locally and suggests a filename from the most prominent text. Nothing is uploaded.

## Start

With Swift 6 and Xcode Command Line Tools installed, run `bash build.sh` and open `build/AutoRename.app`. The default is local ad hoc signing. Set SIGN_IDENTITY to use another signing identity.

- Choose one or more PNG, JPEG, HEIC or TIFF images. Review, edit, skip or stop. Only letters, numbers and spaces are kept, up to eight words. Existing files are never overwritten.
- To automate, cancel the file chooser and use the text viewfinder menu to select a folder. New files beginning with “Screenshot ”, “Screen Shot ” or “Снимок экрана ” are checked every three seconds and processed once stable. Existing files and subfolders are skipped. Unreadable images retain their names. Stop from the same menu or quit.
- Automatic names can reveal private text in Finder or synced folders. Only enable this for a folder where that is acceptable.
- Undo from the menu in reverse order during this session. Replaced or modified files are not renamed back. Move any conflicting file out of the way before retrying.

## Test

After building, run `swift test.swift` to generate two temporary images and test OCR, duplicate filenames and undo. Results can vary with Vision versions and installed languages.
