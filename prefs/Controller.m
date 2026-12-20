#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import "../src/Settings.h"

@interface FHSettingsController : PSListController
@end

@implementation FHSettingsController

- (NSMutableArray *)specifiers {
    if (_specifiers) return _specifiers;

    NSDictionary *settings = fh_read_settings();
    BOOL removing = fh_mode(settings) == FHRemove;
    PSSpecifier *intro = [PSSpecifier groupSpecifierWithName:@"Apple Home"];
    [intro setProperty:@"FrankenHub adds an Apple TV entry to iCloud for each home you own that has no other hub. Everyone in the home can see the hub name."
                forKey:@"footerText"];
    PSSpecifier *toggle = [PSSpecifier preferenceSpecifierNamed:@"Enabled" target:self
        set:@selector(setPreferenceValue:specifier:) get:@selector(readPreferenceValue:)
        detail:Nil cell:PSSwitchCell edit:Nil];
    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:@"Hub name"];
    [group setProperty:@"Tap the name to edit it. Restart the Home service (homed) after saving. Check Home Hubs & Bridges on another device."
                forKey:@"footerText"];
    PSSpecifier *name = [PSSpecifier preferenceSpecifierNamed:fh_name(settings[@"HubName"]) target:self
        set:NULL get:NULL detail:Nil cell:PSButtonCell edit:Nil];
    name.buttonAction = @selector(editName);

    PSSpecifier *cleanup = [PSSpecifier groupSpecifierWithName:@"Before uninstalling"];
    [cleanup setProperty:removing
        ? @"Removal is selected. Restart homed and wait for the hub to disappear from Home on another device. Then finish removal here."
        : @"Turning off the switch leaves the hub entry in iCloud. Use this button to remove it before uninstalling or signing out."
        forKey:@"footerText"];
    PSSpecifier *remove = [PSSpecifier preferenceSpecifierNamed:removing ? @"Finish Removal" : @"Remove Hub from Home…"
        target:self set:NULL get:NULL detail:Nil cell:PSButtonCell edit:Nil];
    remove.buttonAction = removing ? @selector(finishRemoval) : @selector(confirmRemoval);

    _specifiers = [@[intro, toggle, group, name, cleanup, remove] mutableCopy];
    return _specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    (void)specifier;
    NSDictionary *settings = fh_read_settings();
    return @(fh_mode(settings) == FHEnabled);
}

- (void)saveMode:(FHMode)mode name:(NSString *)name {
    NSString *value = mode == FHEnabled ? @"Enabled" : mode == FHRemove ? @"Remove" : @"Off";
    NSDictionary *settings = @{@"Mode": value, @"HubName": fh_name(name)};
    BOOL saved = [settings writeToFile:@FH_SETTINGS atomically:YES];
    _specifiers = nil;
    [self reloadSpecifiers];

    NSString *message = @"Restart homed to apply the change.";
    if (mode == FHRemove)
        message = @"Restart homed. Wait for the hub to disappear on another device before finishing removal.";
    if (!saved) message = @"Check the permissions of the FrankenHub settings directory. The change was not saved.";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:saved ? @"Settings Saved" : @"Couldn’t Save"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmMode:(FHMode)mode title:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        (void)action;
        [self reloadSpecifiers];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:mode == FHEnabled ? @"Enable" : @"Remove"
        style:mode == FHEnabled ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            (void)action;
            [self saveMode:mode name:fh_read_settings()[@"HubName"]];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    (void)specifier;
    if ([value boolValue]) {
        [self confirmMode:FHEnabled title:@"Enable FrankenHub?"
            message:@"This experimental tweak can change every home you own without another hub. It writes linked hub and Apple TV records to iCloud. Keep this device at home and signed in."];
    } else {
        [self saveMode:FHOff name:fh_read_settings()[@"HubName"]];
    }
}

- (void)editName {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Hub Name"
        message:@"Use up to 64 characters. A blank or longer name resets to FrankenHub."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = fh_name(fh_read_settings()[@"HubName"]);
        field.placeholder = @"FrankenHub";
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    UITextField *field = alert.textFields.firstObject;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        [self saveMode:fh_mode(fh_read_settings()) name:field.text];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmRemoval {
    [self confirmMode:FHRemove title:@"Remove Hub from Home?"
        message:@"This disables FrankenHub and requests deletion of this device’s hub and Apple TV records from every home you own. Remote access and automations may stop."];
}

- (void)finishRemoval {
    [self saveMode:FHOff name:fh_read_settings()[@"HubName"]];
}
@end
