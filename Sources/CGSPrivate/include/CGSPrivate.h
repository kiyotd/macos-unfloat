#ifndef CGSPRIVATE_H
#define CGSPRIVATE_H

#include <CoreFoundation/CoreFoundation.h>

// Private CoreGraphics Services calls, resolved from CoreGraphics / SkyLight at link time.
// They are undocumented and can change in any macOS release.

typedef int CGSConnectionID;

CGSConnectionID CGSMainConnectionID(void);

// One dictionary per display: "Display Identifier", "Current Space", "Spaces". Returned +1 retained.
CFArrayRef CGSCopyManagedDisplaySpaces(CGSConnectionID cid);

// IDs of the Spaces the windows belong to (mask 7 = all Spaces). Returned +1 retained.
CFArrayRef CGSCopySpacesForWindows(CGSConnectionID cid, int mask, CFArrayRef windowIDs);

// Adds windows to Spaces. Only ever called on Unfloat's own invisible probe windows.
void CGSAddWindowsToSpaces(CGSConnectionID cid, CFArrayRef windowIDs, CFArrayRef spaceIDs);

#endif
