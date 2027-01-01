// The views that the program and its picture are in.
#pragma once
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

@interface EditorView : NSView <CALayerDelegate>
@property(nonatomic) BOOL dirty;
@property(nonatomic) NSCursor *cursor;
@end

extern EditorView *view;        // the program
extern EditorView *pictureView; // only the picture, over a whole screen, while that is wanted
extern bool pictureCovers;      // it is on the program's screen, and all there is to see
extern __weak EditorView *eventView; // where the last one was
extern bool penErases; // the end of the pen that came near last is its eraser

/// Where dialogs belong.
NSWindow *front(void);
/// One of the two has the keyboard, and no dialog or other window.
bool haveKeys(void);
