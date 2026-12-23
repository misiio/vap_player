# VAP Player

A Flutter plugin that plays VAP alpha videos: each video frame packs colour and alpha side by side, and the player recombines them into a transparent animation.

## Language

### Decoded frames

**Padded frame**:
The buffer a hardware decoder hands back for one video frame, which may be wider or taller than the video itself.
_Avoid_: Texture, decoder output, coded frame

**Visible region**:
The part of a padded frame that holds real video content; everything outside it is decoder padding.
_Avoid_: Display area, valid area, content rect

**Crop**:
The mapping from a padded frame onto its visible region, along width, height or both.
_Avoid_: Horizontal crop (crop may span both axes), texture transform, sample crop
