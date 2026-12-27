// Between assistant.m and the Settings window.
#pragma once
#import <AppKit/AppKit.h>

extern NSString *const FCAssistantChanged; // one began to use the app
NSDate *fc_assistant_last_used(void);      // nil if none did since the app was opened
bool fc_assistant_has_claude(void);
void fc_assistant_add_to_claude(NSWindow *window);
// What other apps have to be told, as the JSON most of them take.
NSString *fc_assistant_setup(void);
