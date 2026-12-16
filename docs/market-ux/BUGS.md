# Findings outside this UI change

## Existing logo can disappear after leaving setup without saving

Static evidence at 831b7fa, lib/screens/business_setup_screen.dart. _load assigns business.logoPath to _logoPath. _pickLogo deletes the prior file after writing the replacement. _removeLogo deletes the file synchronously. Both happen before _save updates the business record. Back or a failed save can leave the stored path pointing to a missing file. No user files were touched or deletion attempted. Reproduce only on a disposable test profile. A separate fix should keep the old file until a successful save and clean up only temporary replacements on discard.

## Fixed in this branch

A failed _load used to dismiss the spinner and leave the default setup form editable even if an existing business could not be read. The catch now offers Retry and Back. No write occurs from that state.
