# Choose a media file

`selectMediaFile` takes MP4 and HLS files. It gives the largest picture, then
the highest bitrate, within `maxWidth`, `maxHeight` and `maxBitrate` (kbps).
When no file is within all three, it gives the lowest bitrate among those
within the size limits, and else the smallest picture. It never gives a VPAID
or JavaScript file. `null` means there is nothing to play: report error 403.

An `AdSession` uses it with its defaults. To set the limits of the device, give the
session your own `selectFile`:

```dart
selectFile: (files) => selectMediaFile(files, maxHeight: 1080),
```
