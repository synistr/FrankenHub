#pragma once
#import <Foundation/Foundation.h>
#import "Policy.h"

#ifndef FH_PREFIX
#error Define FH_PREFIX for the package layout
#endif

#define FH_DIR FH_PREFIX "/etc/frankenhub"
#define FH_SETTINGS FH_DIR "/Settings.plist"
#define FH_DISABLE_FILE FH_DIR "/disable"

static inline NSDictionary *fh_read_settings(void) {
    return [NSDictionary dictionaryWithContentsOfFile:@FH_SETTINGS] ?: @{};
}

static inline FHMode fh_mode(NSDictionary *settings) {
    id mode = settings[@"Mode"];
    if ([@"Enabled" isEqual:mode]) return FHEnabled;
    if ([@"Remove" isEqual:mode]) return FHRemove;
    return FHOff;
}

static inline NSString *fh_name(id input) {
    if (![input isKindOfClass:NSString.class]) return @"FrankenHub";
    NSString *name = [input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return name.length && name.length <= 64 ? name : @"FrankenHub";
}
