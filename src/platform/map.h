#pragma once
#import <AppKit/AppKit.h>

// Shows a map over `parent` to pick a place on, beginning at `now`, which is
// "latitude, longitude" or anything else if there is none yet. `done` gets the
// place in the same form, and isn't called if the user cancels.
void pickPlace(NSWindow *parent, NSString *now, void (^done)(NSString *place));
