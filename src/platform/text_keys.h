#pragma once
#import <AppKit/AppKit.h>

// The Edit menu is about the picture, so text being edited handles its own
// shortcuts. Returns whether it did.
static inline BOOL textKey(NSText *editor, NSEvent *e) {
    const NSEventModifierFlags mods = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
    NSString *key = e.charactersIgnoringModifiers.lowercaseString;
    if (mods == NSEventModifierFlagCommand) {
        if ([key isEqual:@"x"]) return [editor cut:nil], YES;
        if ([key isEqual:@"c"]) return [editor copy:nil], YES;
        if ([key isEqual:@"v"]) return [editor paste:nil], YES;
        if ([key isEqual:@"a"]) return [editor selectAll:nil], YES;
        if ([key isEqual:@"z"]) return [editor.undoManager undo], YES;
    }
    if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagShift) && [key isEqual:@"z"]) return [editor.undoManager redo], YES;
    return NO;
}
