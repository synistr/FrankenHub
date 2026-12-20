// FrankenHub.m: makes a jailbroken iPhone or iPad the Apple Home hub, loaded into homed by the
// jailbreak's tweak loader. Based on HomeRoost (https://github.com/phuanh004/homeroost),
// Apache-2.0, Copyright 2026 Anh Pham. See NOTICE for the changes made for iOS.
// Pure Objective-C runtime swizzling (no MobileSubstrate dependency).
// Scoped to the local HMDDeviceCapabilities singleton so remote non-hub devices stay untouched.

#import "Settings.h"
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

static os_log_t gLog = NULL;
static dispatch_once_t gLogOnce;
static dispatch_once_t gInstallOnce;
static dispatch_once_t gMutateLocalCapsOnce;
static id gLocalCaps = nil;
static __thread BOOL tInitializingLocalCaps = NO;
static __thread BOOL tSpoofAppleTVProductInfo = NO;
static id gSpoofedAppleTVProductInfo = nil;
static dispatch_once_t gSpoofProductInfoOnce;

static id (*gOrigDeviceCapabilities)(id, SEL) = NULL;
static id (*gOrigProductInfo)(id, SEL) = NULL;
static id (*gOrigCreateCurrentResidentCapabilities)(id, SEL) = NULL;
static id (*gOrigDomainDataPairsPayload)(id, SEL) = NULL;
static NSDictionary *gEmptyDDPPayload = nil;
static dispatch_once_t gEmptyDDPPayloadOnce;

typedef BOOL (*BoolIMP)(id, SEL);
typedef BOOL (*BundleLoadErrIMP)(id, SEL, NSError *__autoreleasing *);
typedef NSUInteger (*UIntIMP)(id, SEL);
typedef NSArray *(*FindResidentsIMP)(id, SEL, id, BOOL *);
typedef void (*SetHubStateIMP)(id, SEL, NSUInteger);
typedef void (*VoidIMP)(id, SEL);

static BoolIMP gOrigIsResidentCapable = NULL;
static BoolIMP gOrigIsRemoteGatewayCapable = NULL;
static BoolIMP gOrigSupportsHomeHub = NULL;
static BoolIMP gOrigSupportsResidentSelection = NULL;
static BoolIMP gOrigSupportsResidentActionSetStateEvaluation = NULL;
static BoolIMP gOrigSupportsResidentFirstAccessoryCommunication = NULL;
static BoolIMP gOrigSupportsResidentFirmwareUpdate = NULL;
static BoolIMP gOrigSupportsNativeMatter = NULL;
static BoolIMP gOrigSupportsEventLog = NULL;
static BoolIMP gOrigSupportsWakeOnLAN = NULL;

static BoolIMP gOrigLocalDSIsResidentCapable = NULL;
static BoolIMP gOrigRoarV3DSIsResidentCapable = NULL;
static BoolIMP gOrigRoarDSIsResidentCapable = NULL;
static BoolIMP gOrigHomeManagerIsResidentCapable = NULL;
static BoolIMP gOrigHomeManagerIsResidentEnabled = NULL;
static UIntIMP gOrigHomeManagerResidentEnabledState = NULL;

static BoolIMP gOrigBundleLoad = NULL;
static BundleLoadErrIMP gOrigBundleLoadAndReturnError = NULL;

static FindResidentsIMP gOrigFindResidents = NULL;
static SetHubStateIMP gOrigSetHomeHubState = NULL;
static VoidIMP gOrigStartActingAsResident = NULL;

static os_log_t hk_log(void) {
    dispatch_once(&gLogOnce, ^{
        gLog = os_log_create("org.frankenhub.tweak", "tweak");
    });
    return gLog;
}

// Read exactly once at launch so an in-flight save never changes into a delete.
static FHMode gMode;
static NSString *gHubName;
static NSString *const kProductVersion = @"18.5";

// Keep diagnostics in the system log. Never format Home objects, identifiers,
// user-provided strings or exception descriptions, even on failure.
static void hk_logf(BOOL isError, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static void hk_logf(BOOL isError, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (isError) os_log_error(hk_log(), "%{private}@", msg);
    else os_log(hk_log(), "%{private}@", msg);
}

static BOOL hk_bool_msg(id obj, const char *selName) {
    if (!obj) return NO;
    SEL sel = sel_registerName(selName);
    if (![obj respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}

static void hk_mutate_local_caps_model(id caps) {
    if (!caps) return;

    Ivar modelIvar = class_getInstanceVariable([caps class], "_objectModel");
    id model = modelIvar ? object_getIvar(caps, modelIvar) : nil;
    if (!model) {
        hk_logf(YES, @"[frankenhub] _objectModel ivar missing on local HMDDeviceCapabilities");
        return;
    }

    NSDictionary *validProps = nil;
    Class modelCls = [model class];
    SEL propsSel = sel_registerName("properties");
    if ([modelCls respondsToSelector:propsSel]) {
        @try {
            validProps = ((id (*)(id, SEL))objc_msgSend)(modelCls, propsSel);
        } @catch (NSException *ex) {
            hk_logf(YES, @"[frankenhub] +[HMDDeviceCapabilitiesModel properties] failed");
        }
    }

    NSArray<NSString *> *keys = @[
        @"residentCapable",
        @"remoteGatewayCapable",
        @"supportsHomeHub",
        @"supportsResidentFirstAccessoryCommunication",
        @"supportsResidentFirmwareUpdate",
        @"supportsWakeOnLAN",
        @"supportsCHIP",
        @"supportsModernTransport",
        @"supportsKeyTransferServer",
        @"supportsKeyTransferClient",
    ];

    for (NSString *key in keys) {
        if (validProps && validProps[key] == nil) continue;
        @try {
            [model setValue:@YES forKey:key];
        } @catch (NSException *ex) {
            hk_logf(YES, @"[frankenhub] unsupported capability");
        }
    }
}

static id hook_deviceCapabilities(id self, SEL _cmd) {
    BOOL previous = tInitializingLocalCaps;
    tInitializingLocalCaps = YES;
    id caps = nil;
    @try {
        caps = gOrigDeviceCapabilities(self, _cmd);
    } @finally {
        tInitializingLocalCaps = previous;
    }

    if (caps && !previous) {
        dispatch_once(&gMutateLocalCapsOnce, ^{
            gLocalCaps = caps;
            tInitializingLocalCaps = YES;
            @try {
                hk_mutate_local_caps_model(caps);
            } @finally {
                tInitializingLocalCaps = NO;
            }
        });
    }
    return caps;
}

static BOOL hk_is_local_caps(id self) {
    return (!tInitializingLocalCaps && gLocalCaps != nil && self == gLocalCaps);
}

#define DEFINE_LOCAL_CAP_HOOK(NAME, ORIG_VAR)                                \
    static BOOL NAME(id self, SEL _cmd) {                                    \
        if (hk_is_local_caps(self)) {                                        \
            return YES;                                                      \
        }                                                                    \
        return ORIG_VAR ? ORIG_VAR(self, _cmd) : NO;                         \
    }

DEFINE_LOCAL_CAP_HOOK(hook_isResidentCapable, gOrigIsResidentCapable)
DEFINE_LOCAL_CAP_HOOK(hook_isRemoteGatewayCapable, gOrigIsRemoteGatewayCapable)
DEFINE_LOCAL_CAP_HOOK(hook_supportsHomeHub, gOrigSupportsHomeHub)
DEFINE_LOCAL_CAP_HOOK(hook_supportsResidentSelection, gOrigSupportsResidentSelection)
DEFINE_LOCAL_CAP_HOOK(hook_supportsResidentActionSetStateEvaluation, gOrigSupportsResidentActionSetStateEvaluation)
DEFINE_LOCAL_CAP_HOOK(hook_supportsResidentFirstAccessoryCommunication, gOrigSupportsResidentFirstAccessoryCommunication)
DEFINE_LOCAL_CAP_HOOK(hook_supportsResidentFirmwareUpdate, gOrigSupportsResidentFirmwareUpdate)
DEFINE_LOCAL_CAP_HOOK(hook_supportsEventLog, gOrigSupportsEventLog)
DEFINE_LOCAL_CAP_HOOK(hook_supportsWakeOnLAN, gOrigSupportsWakeOnLAN)
DEFINE_LOCAL_CAP_HOOK(hook_supportsNativeMatter, gOrigSupportsNativeMatter)

// These data sources and manager queries describe the local device.
static BOOL hook_localEnabled(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return YES;
}

static NSUInteger hook_homeManager_residentEnabledState(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return 2;
}

static id hook_productInfo(id self, SEL _cmd) {
    if (!tSpoofAppleTVProductInfo) {
        return gOrigProductInfo ? gOrigProductInfo(self, _cmd) : nil;
    }
    dispatch_once(&gSpoofProductInfoOnce, ^{
        id realInfo = gOrigProductInfo ? gOrigProductInfo(self, _cmd) : nil;
        id ver = nil;
        Class swVerCls = objc_getClass("HMFSoftwareVersion");
        if (swVerCls) {
            NSString *verStr = kProductVersion;
            SEL initVerSel = sel_registerName("initWithVersionString:");
            id allocVer = ((id (*)(id, SEL))objc_msgSend)((id)swVerCls, sel_registerName("alloc"));
            if (allocVer && [allocVer respondsToSelector:initVerSel]) {
                ver = ((id (*)(id, SEL, id))objc_msgSend)(allocVer, initVerSel, verStr);
            }
        }
        if (!ver && [realInfo respondsToSelector:sel_registerName("softwareVersion")]) {
            ver = ((id (*)(id, SEL))objc_msgSend)(realInfo, sel_registerName("softwareVersion"));
        }
        id allocInfo = ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("alloc"));
        SEL initInfoSel = sel_registerName("initWithPlatform:class:softwareVersion:");
        if (!ver || ![allocInfo respondsToSelector:initInfoSel]) return;
        gSpoofedAppleTVProductInfo = ((id (*)(id, SEL, NSInteger, NSInteger, id))objc_msgSend)(
            allocInfo,
            initInfoSel,
            4, 4, ver);
    });
    return gSpoofedAppleTVProductInfo ? gSpoofedAppleTVProductInfo : (gOrigProductInfo ? gOrigProductInfo(self, _cmd) : nil);
}

static id hook_homeManager_createCurrentResidentCapabilities(id self, SEL _cmd) {
    BOOL previous = tSpoofAppleTVProductInfo;
    tSpoofAppleTVProductInfo = YES;
    @try {
        return gOrigCreateCurrentResidentCapabilities(self, _cmd);
    } @finally {
        tSpoofAppleTVProductInfo = previous;
    }
}

static void hk_safe_set_kvc(id obj, NSString *key, id val) {
    if (!obj || !key || !val) return;
    @try {
        [obj setValue:val forKey:key];
    } @catch (NSException *ex) {
        hk_logf(YES, @"[frankenhub] failed to set a record field");
    }
}

static void hk_sync_persisted_resident(id home, id currentDevice, NSData *rawCapData, NSString *devName) {
    if (!home || !currentDevice || gMode == FHOff) return;

    SEL uuidSel = sel_registerName("uuid");
    NSUUID *homeUUID = [home respondsToSelector:uuidSel] ? ((id (*)(id, SEL))objc_msgSend)(home, uuidSel) : nil;
    if (![homeUUID isKindOfClass:[NSUUID class]]) return;
    BOOL doRemove = gMode == FHRemove;

    Class rdCls = objc_getClass("HMDResidentDevice");
    Class hmcCtxCls = objc_getClass("HMCContext");
    if (!rdCls || !hmcCtxCls) return;

    SEL identSel = sel_registerName("identifier");
    NSUUID *devUUID = [currentDevice respondsToSelector:identSel] ? ((id (*)(id, SEL))objc_msgSend)(currentDevice, identSel) : nil;
    SEL deriveSel = sel_registerName("deriveUUIDFromHomeUUID:deviceUUID:");
    if (![devUUID isKindOfClass:NSUUID.class] || ![rdCls respondsToSelector:deriveSel]) return;

    NSUUID *residentUUID = ((id (*)(id, SEL, id, id))objc_msgSend)((id)rdCls, deriveSel, homeUUID, devUUID);
    if (![residentUUID isKindOfClass:NSUUID.class]) return;
    NSUUID *accessoryUUID = ((id (*)(id, SEL, id, id))objc_msgSend)((id)rdCls, deriveSel, residentUUID, devUUID);
    if (![accessoryUUID isKindOfClass:NSUUID.class] || [accessoryUUID isEqual:residentUUID]) return;

    SEL bsSel = sel_registerName("backingStore");
    id backingStore = [home respondsToSelector:bsSel] ? ((id (*)(id, SEL))objc_msgSend)(home, bsSel) : nil;
    SEL ctxSel = sel_registerName("context");
    id ctx = (backingStore && [backingStore respondsToSelector:ctxSel]) ? ((id (*)(id, SEL))objc_msgSend)(backingStore, ctxSel) : nil;
    SEL syncBlockSel = sel_registerName("unsafeSynchronousBlock:");
    SEL saveErrSel = sel_registerName("save:");
    SEL saveNoArgSel = sel_registerName("save");
    if (![ctx respondsToSelector:syncBlockSel] ||
        (![ctx respondsToSelector:saveErrSel] && ![ctx respondsToSelector:saveNoArgSel])) {
        hk_logf(YES, @"[frankenhub] backing store unavailable");
        return;
    }

    // One edit per home per launch. Saving the context can re-enter findResidents.
    static NSMutableSet<NSUUID *> *processed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ processed = [NSMutableSet set]; });
    @synchronized (processed) {
        if ([processed containsObject:homeUUID]) return;
        [processed addObject:homeUUID];
    }

    BOOL (^save)(void) = ^BOOL{
        if ([ctx respondsToSelector:saveErrSel]) {
            NSError *error = nil;
            return ((BOOL (*)(id, SEL, NSError *__autoreleasing *))objc_msgSend)(ctx, saveErrSel, &error);
        }
        return ((BOOL (*)(id, SEL))objc_msgSend)(ctx, saveNoArgSel);
    };

    void (^workBlock)(void) = ^{
        @try {
            SEL findHomeSel = sel_registerName("findHomeWithModelID:");
            id mkfHome = [hmcCtxCls respondsToSelector:findHomeSel]
                ? ((id (*)(id, SEL, id))objc_msgSend)((id)hmcCtxCls, findHomeSel, homeUUID)
                : nil;
            if (!mkfHome) {
                hk_logf(YES, @"[frankenhub] home unavailable");
                return;
            }

            if (doRemove) {
                SEL del = sel_registerName("deleteObject:");
                if (![ctx respondsToSelector:del]) return;
                // Resolve both collections before deleting. Never match a record
                // by name, array position or the model of the reported accessory.
                NSMutableArray *matches = [NSMutableArray array];
                for (id resident in [mkfHome valueForKey:@"residents"]) {
                    if ([residentUUID isEqual:[resident valueForKey:@"modelID"]])
                        [matches addObject:resident];
                }
                for (id accessory in [mkfHome valueForKey:@"accessories"]) {
                    if ([accessoryUUID isEqual:[accessory valueForKey:@"modelID"]])
                        [matches addObject:accessory];
                }
                if (!matches.count || matches.count > 2) return;
                for (id record in matches)
                    ((void (*)(id, SEL, id))objc_msgSend)(ctx, del, record);
                BOOL saved = save();
                hk_logf(!saved, @"[frankenhub] cleanup count=%lu saved=%d", (unsigned long)matches.count, saved);
                return;
            }

            // Persist / update MKFAppleMediaAccessory + MKFResident linked 1-to-1
            SEL matAccSel = sel_registerName("materializeOrCreateAccessoriesRelationOfTypeAppleMediaAccessoryWithModelID:createdNew:");
            SEL matResSel = sel_registerName("materializeOrCreateResidentsRelationWithModelID:createdNew:");
            if (![mkfHome respondsToSelector:matAccSel] || ![mkfHome respondsToSelector:matResSel]) {
                hk_logf(YES, @"[frankenhub] persist helper: materializeOrCreate selectors missing on MKFHome");
                return;
            }

            BOOL accCreated = NO;
            BOOL resCreated = NO;
            id mkfAcc = ((id (*)(id, SEL, id, BOOL *))objc_msgSend)(mkfHome, matAccSel, accessoryUUID, &accCreated);
            id mkfRes = ((id (*)(id, SEL, id, BOOL *))objc_msgSend)(mkfHome, matResSel, residentUUID, &resCreated);
            if (!mkfAcc || !mkfRes) {
                hk_logf(YES, @"[frankenhub] could not create the hub records");
                return;
            }

            // On a restart, keep the existing room, capability data and links.
            // A name change is the only requested edit to an existing pair.
            if (!accCreated && !resCreated) {
                if ([devName isEqual:[mkfRes valueForKey:@"name"]] &&
                    [devName isEqual:[mkfAcc valueForKey:@"configuredName"]]) return;
                NSDate *now = [NSDate date];
                hk_safe_set_kvc(mkfAcc, @"providedName", devName);
                hk_safe_set_kvc(mkfAcc, @"configuredName", devName);
                hk_safe_set_kvc(mkfRes, @"name", devName);
                hk_safe_set_kvc(mkfAcc, @"writerTimestamp", now);
                hk_safe_set_kvc(mkfRes, @"writerTimestamp", now);
                BOOL saved = save();
                hk_logf(!saved, @"[frankenhub] hub name saved=%d", saved);
                return;
            }

            NSString *verStr = kProductVersion;
            id swVer = nil;
            Class swVerCls = objc_getClass("HMFSoftwareVersion");
            if (swVerCls) {
                id allocVer = ((id (*)(id, SEL))objc_msgSend)((id)swVerCls, sel_registerName("alloc"));
                SEL initVerSel = sel_registerName("initWithVersionString:");
                if (allocVer && [allocVer respondsToSelector:initVerSel]) {
                    swVer = ((id (*)(id, SEL, id))objc_msgSend)(allocVer, initVerSel, verStr);
                }
            }

            SEL idsIdSel = sel_registerName("idsIdentifier");
            id idsIdentifier = [currentDevice respondsToSelector:idsIdSel] ? ((id (*)(id, SEL))objc_msgSend)(currentDevice, idsIdSel) : nil;
            SEL destSel = sel_registerName("remoteDestinationString");
            id idsDestination = [currentDevice respondsToSelector:destSel] ? ((id (*)(id, SEL))objc_msgSend)(currentDevice, destSel) : nil;

            id room = nil;
            SEL defRoomSel = sel_registerName("defaultRoom");
            if ([mkfHome respondsToSelector:defRoomSel]) {
                room = ((id (*)(id, SEL))objc_msgSend)(mkfHome, defRoomSel);
            }
            if (!room) {
                SEL roomsSel = sel_registerName("rooms");
                id rooms = [mkfHome respondsToSelector:roomsSel] ? ((id (*)(id, SEL))objc_msgSend)(mkfHome, roomsSel) : nil;
                if ([rooms respondsToSelector:@selector(firstObject)]) {
                    room = [rooms firstObject];
                }
            }

            NSDate *now = [NSDate date];
            hk_safe_set_kvc(mkfAcc, @"identifier", [accessoryUUID UUIDString]);
            hk_safe_set_kvc(mkfAcc, @"providedName", devName);
            hk_safe_set_kvc(mkfAcc, @"configuredName", devName);
            hk_safe_set_kvc(mkfAcc, @"manufacturer", @"Apple Inc.");
            hk_safe_set_kvc(mkfAcc, @"initialManufacturer", @"Apple Inc.");
            hk_safe_set_kvc(mkfAcc, @"model", @"MQD22LL/A");
            hk_safe_set_kvc(mkfAcc, @"initialModel", @"MQD22LL/A");
            hk_safe_set_kvc(mkfAcc, @"accessoryCategory", @24);
            hk_safe_set_kvc(mkfAcc, @"initialCategoryIdentifier", @24);
            hk_safe_set_kvc(mkfAcc, @"firmwareVersion", verStr);
            hk_safe_set_kvc(mkfAcc, @"softwareVersion", swVer);
            hk_safe_set_kvc(mkfAcc, @"idsIdentifier", idsIdentifier);
            hk_safe_set_kvc(mkfAcc, @"idsDestination", idsDestination);
            hk_safe_set_kvc(mkfAcc, @"accessoryCapabilities", rawCapData);
            if (accCreated) hk_safe_set_kvc(mkfAcc, @"room", room);
            hk_safe_set_kvc(mkfAcc, @"writerTimestamp", now);

            hk_safe_set_kvc(mkfRes, @"name", devName);
            hk_safe_set_kvc(mkfRes, @"idsIdentifier", idsIdentifier);
            hk_safe_set_kvc(mkfRes, @"idsDestination", idsDestination);
            hk_safe_set_kvc(mkfRes, @"residentCapabilities", rawCapData);
            hk_safe_set_kvc(mkfRes, @"reachable", @YES);
            hk_safe_set_kvc(mkfRes, @"appleMediaAccessory", mkfAcc);
            hk_safe_set_kvc(mkfRes, @"writerTimestamp", now);
            hk_safe_set_kvc(mkfAcc, @"resident", mkfRes);

            BOOL saved = save();
            hk_logf(!saved, @"[frankenhub] hub records saved=%d", saved);
        } @catch (NSException *ex) {
            hk_logf(YES, @"[frankenhub] hub record update failed");
        }
    };

    ((void (*)(id, SEL, void (^)(void)))objc_msgSend)(ctx, syncBlockSel, workBlock);
}

static NSArray *hook_roarBackingStore_findResidents(id self, SEL _cmd, id currentDevice, BOOL *outHasResidents) {
    if (!gOrigFindResidents) return @[];
    BOOL reported = NO;
    NSArray *orig = gOrigFindResidents(self, _cmd, currentDevice, outHasResidents ? &reported : NULL);
    if (outHasResidents) *outHasResidents = reported;
    if (!currentDevice) return orig;

    id home = nil;
    SEL homeSel = sel_registerName("home");
    if ([self respondsToSelector:homeSel]) {
        home = ((id (*)(id, SEL))objc_msgSend)(self, homeSel);
    }
    if (!home) return orig;
    BOOL hasSelf = NO;
    BOOL hasOther = NO;
    for (id resident in orig) {
        if (hk_bool_msg(resident, "isCurrentDevice")) hasSelf = YES;
        else hasOther = YES;
    }
    // A positive flag with an empty list is ambiguous. Avoid adding another hub.
    if (!orig.count && reported) hasOther = YES;
    FHAction action = fh_action(gMode, hk_bool_msg(home, "isOwnerUser"), hasSelf, hasOther);
    if (action == FHSkip) return orig;
    if (action == FHDeleteLocal) {
        hk_sync_persisted_resident(home, currentDevice, nil, nil);
        return orig;
    }

    NSData *rawCapData = nil;
    @try {
        SEL hmSel = sel_registerName("homeManager");
        id hm = [home respondsToSelector:hmSel] ? ((id (*)(id, SEL))objc_msgSend)(home, hmSel) : nil;
        SEL ccSel = sel_registerName("capabilitiesController");
        id cc = (hm && [hm respondsToSelector:ccSel]) ? ((id (*)(id, SEL))objc_msgSend)(hm, ccSel) : nil;
        SEL rcSel = sel_registerName("currentResidentCapabilities");
        id rc = (cc && [cc respondsToSelector:rcSel]) ? ((id (*)(id, SEL))objc_msgSend)(cc, rcSel) : nil;
        SEL pbSel = sel_registerName("pbCapabilities");
        id pb = (rc && [rc respondsToSelector:pbSel]) ? ((id (*)(id, SEL))objc_msgSend)(rc, pbSel) : nil;
        SEL dataSel = sel_registerName("data");
        if (pb && [pb respondsToSelector:dataSel]) {
            rawCapData = ((id (*)(id, SEL))objc_msgSend)(pb, dataSel);
        }
    } @catch (NSException *ex) {
        hk_logf(YES, @"[frankenhub] failed to read local capabilities");
    }

    NSString *devName = gHubName;
    if (action == FHRefresh) {
        hk_sync_persisted_resident(home, currentDevice, rawCapData, devName);
        return orig;
    }

    Class rdCls = objc_getClass("HMDResidentDevice");
    if (!rdCls) {
        return orig;
    }

    id res = nil;
    @try {
        id allocRD = ((id (*)(id, SEL))objc_msgSend)((id)rdCls, sel_registerName("alloc"));
        SEL initFullSel = sel_registerName("initWithDevice:home:name:rawCapabilities:messageAddress:deviceIRKData:");
        if (allocRD && [allocRD respondsToSelector:initFullSel]) {
            res = ((id (*)(id, SEL, id, id, id, id, id, id))objc_msgSend)(
                allocRD, initFullSel, currentDevice, home, devName, rawCapData, nil, nil);
        }
        if (res) {
            SEL identSel = sel_registerName("identifier");
            id existingId = [res respondsToSelector:identSel] ? ((id (*)(id, SEL))objc_msgSend)(res, identSel) : nil;
            if (!existingId) {
                SEL deriveSel = sel_registerName("deriveUUIDFromHomeUUID:deviceUUID:");
                SEL uuidSel = sel_registerName("uuid");
                id homeUUID = [home respondsToSelector:uuidSel] ? ((id (*)(id, SEL))objc_msgSend)(home, uuidSel) : nil;
                id devUUID = [currentDevice respondsToSelector:identSel] ? ((id (*)(id, SEL))objc_msgSend)(currentDevice, identSel) : nil;
                id derived = nil;
                if (homeUUID && devUUID && [rdCls respondsToSelector:deriveSel]) {
                    derived = ((id (*)(id, SEL, id, id))objc_msgSend)((id)rdCls, deriveSel, homeUUID, devUUID);
                }
                SEL setIdentSel = sel_registerName("setIdentifier:");
                if ((derived || devUUID) && [res respondsToSelector:setIdentSel]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(res, setIdentSel, derived ? derived : devUUID);
                }
            }
            SEL setEnSel = sel_registerName("setEnabled:");
            if ([res respondsToSelector:setEnSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(res, setEnSel, YES);
            SEL setReachSel = sel_registerName("setReachable:");
            if ([res respondsToSelector:setReachSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(res, setReachSel, YES);
            SEL setIdsReachSel = sel_registerName("setReachableByIDS:");
            if ([res respondsToSelector:setIdsReachSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(res, setIdsReachSel, YES);
        }
    } @catch (NSException *ex) {
        hk_logf(YES, @"[frankenhub] failed to construct a resident");
        return orig;
    }

    if (!res) {
        return orig;
    }

    hk_sync_persisted_resident(home, currentDevice, rawCapData, devName);
    if (outHasResidents) {
        *outHasResidents = YES;
    }
    SEL setHasAnySel = sel_registerName("setHasAnyResident:");
    if ([self respondsToSelector:setHasAnySel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(self, setHasAnySel, YES);
    }

    hk_logf(NO, @"[frankenhub] findResidents injected local HMDResidentDevice (origCount=%lu, isCurrent=%d, enabled=%d, reachable=%d, rawCapBytes=%lu)",
           (unsigned long)orig.count,
           hk_bool_msg(res, "isCurrentDevice"),
           hk_bool_msg(res, "isEnabled"),
           hk_bool_msg(res, "isReachable"),
           (unsigned long)(rawCapData ? rawCapData.length : 0));

    NSMutableArray *combined = [NSMutableArray arrayWithArray:orig ?: @[]];
    [combined addObject:res];
    return [combined copy];
}

static void hook_home_setHomeHubState(id self, SEL _cmd, NSUInteger state) {
    hk_logf(NO, @"[frankenhub] -[HMDHome setHomeHubState:%lu] (0=NotAvail, 1=Disconn, 2=Connected)", (unsigned long)state);
    if (gOrigSetHomeHubState) {
        gOrigSetHomeHubState(self, _cmd, state);
    }
}

static void hook_roarV3_startActingAsResident(id self, SEL _cmd) {
    hk_logf(NO, @"[frankenhub] -[HMDResidentDeviceManagerRoarV3 _startActingAsResident] entered!");
    if (gOrigStartActingAsResident) {
        gOrigStartActingAsResident(self, _cmd);
    }
}

// iOS 17.4.1 uses the earlier resident manager.
static void (*gOrigRoarSetActing)(id, SEL, BOOL) = NULL;

static void hook_roar_setActingAsResident(id self, SEL _cmd, BOOL acting) {
    hk_logf(NO, @"[frankenhub] -[HMDResidentDeviceManagerRoar setActingAsResident:%d]", acting);
    if (gOrigRoarSetActing) gOrigRoarSetActing(self, _cmd, acting);
}

static id hook_statusChannel_domainDataPairsPayload(id self, SEL _cmd) {
    id orig = gOrigDomainDataPairsPayload ? gOrigDomainDataPairsPayload(self, _cmd) : nil;
    if ([orig isKindOfClass:[NSDictionary class]] && [(NSDictionary *)orig count] > 0) {
        return orig;
    }
    dispatch_once(&gEmptyDDPPayloadOnce, ^{
        typedef CFDataRef (*OPACKEncoderFn)(CFTypeRef, uint32_t, int *);
        void *cu = dlopen("/System/Library/PrivateFrameworks/CoreUtils.framework/CoreUtils", RTLD_LAZY);
        OPACKEncoderFn encoder = cu ? (OPACKEncoderFn)dlsym(cu, "OPACKEncoderCreateData") : NULL;
        if (encoder) {
            int err = 0;
            CFDataRef cfData = encoder((__bridge CFTypeRef)@{}, 8, &err);
            if (cfData && err == 0) {
                NSData *data = CFBridgingRelease(cfData);
                gEmptyDDPPayload = @{@"ddp": data};
                hk_logf(NO, @"[frankenhub] built empty OPACK ddp payload (%lu bytes) for StatusKit", (unsigned long)data.length);
            } else if (cfData) {
                CFRelease(cfData);
                hk_logf(YES, @"[frankenhub] OPACKEncoderCreateData failed (err=%d)", err);
            }
        }
    });
    return gEmptyDDPPayload ? gEmptyDDPPayload : orig;
}

static BOOL hk_swizzle_instance(Class cls, const char *selName, IMP replacement, IMP *outOrig) {
    if (!cls) return NO;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        hk_logf(NO, @"[frankenhub] method not found: -[%s %s]", class_getName(cls), selName);
        return NO;
    }
    const char *types = method_getTypeEncoding(m);
    IMP orig = class_replaceMethod(cls, sel, replacement, types);
    if (!orig) {
        orig = method_getImplementation(m);
    }
    if (outOrig) *outOrig = orig;
    return YES;
}

static BOOL hk_swizzle_class(Class cls, const char *selName, IMP replacement, IMP *outOrig) {
    if (!cls) return NO;
    Class meta = object_getClass((id)cls);
    SEL sel = sel_registerName(selName);
    Method m = class_getClassMethod(cls, sel);
    if (!m) {
        hk_logf(NO, @"[frankenhub] method not found: +[%s %s]", class_getName(cls), selName);
        return NO;
    }
    const char *types = method_getTypeEncoding(m);
    IMP orig = class_replaceMethod(meta, sel, replacement, types);
    if (!orig) {
        orig = method_getImplementation(m);
    }
    if (outOrig) *outOrig = orig;
    return YES;
}

static void hk_install_hooks_if_ready(void) {
    Class capsCls = objc_getClass("HMDDeviceCapabilities");
    if (!capsCls) return;

    dispatch_once(&gInstallOnce, ^{
        int hooked = 0;

        Class roarBSCls = objc_getClass("HMDDefaultResidentDeviceManagerRoarBackingStore");
        if (!hk_swizzle_instance(roarBSCls, "findResidents:outHasResidents:", (IMP)hook_roarBackingStore_findResidents, (IMP *)&gOrigFindResidents)) return;
        hooked++;
        if (gMode == FHRemove) {
            hk_logf(NO, @"[frankenhub] cleanup installed %d hook(s)", hooked);
            return;
        }

        if (hk_swizzle_class(capsCls, "deviceCapabilities", (IMP)hook_deviceCapabilities, (IMP *)&gOrigDeviceCapabilities)) hooked++;
        if (hk_swizzle_instance(capsCls, "isResidentCapable", (IMP)hook_isResidentCapable, (IMP *)&gOrigIsResidentCapable)) hooked++;
        if (hk_swizzle_instance(capsCls, "isRemoteGatewayCapable", (IMP)hook_isRemoteGatewayCapable, (IMP *)&gOrigIsRemoteGatewayCapable)) hooked++;
        if (hk_swizzle_instance(capsCls, "supportsHomeHub", (IMP)hook_supportsHomeHub, (IMP *)&gOrigSupportsHomeHub)) hooked++;
        if (hk_swizzle_instance(capsCls, "supportsResidentSelection", (IMP)hook_supportsResidentSelection, (IMP *)&gOrigSupportsResidentSelection)) hooked++;
        if (hk_swizzle_instance(capsCls, "supportsResidentActionSetStateEvaluation", (IMP)hook_supportsResidentActionSetStateEvaluation, (IMP *)&gOrigSupportsResidentActionSetStateEvaluation)) hooked++;
        if (hk_swizzle_instance(capsCls, "supportsResidentFirstAccessoryCommunication", (IMP)hook_supportsResidentFirstAccessoryCommunication, (IMP *)&gOrigSupportsResidentFirstAccessoryCommunication)) hooked++;
        if (hk_swizzle_instance(capsCls, "supportsResidentFirmwareUpdate", (IMP)hook_supportsResidentFirmwareUpdate, (IMP *)&gOrigSupportsResidentFirmwareUpdate)) hooked++;
        if (hk_swizzle_instance(capsCls, "supportsNativeMatter", (IMP)hook_supportsNativeMatter, (IMP *)&gOrigSupportsNativeMatter)) hooked++;
        if (hk_swizzle_instance(capsCls, "supportsEventLog", (IMP)hook_supportsEventLog, (IMP *)&gOrigSupportsEventLog)) hooked++;
        if (hk_swizzle_instance(capsCls, "supportsWakeOnLAN", (IMP)hook_supportsWakeOnLAN, (IMP *)&gOrigSupportsWakeOnLAN)) hooked++;

        Class localDS = objc_getClass("HMDHomeLocalDeviceCapabilitiesDataSource");
        if (hk_swizzle_instance(localDS, "isResidentCapable", (IMP)hook_localEnabled, (IMP *)&gOrigLocalDSIsResidentCapable)) hooked++;

        Class roarV3DS = objc_getClass("HMDDefaultResidentDeviceManagerRoarV3DataSource");
        if (hk_swizzle_instance(roarV3DS, "isResidentCapable", (IMP)hook_localEnabled, (IMP *)&gOrigRoarV3DSIsResidentCapable)) hooked++;

        Class roarDS = objc_getClass("HMDDefaultResidentDeviceManagerRoarDataSource");
        if (hk_swizzle_instance(roarDS, "isResidentCapable", (IMP)hook_localEnabled, (IMP *)&gOrigRoarDSIsResidentCapable)) hooked++;

        Class hmCls = objc_getClass("HMDHomeManager");
        if (hk_swizzle_instance(hmCls, "isResidentCapable", (IMP)hook_localEnabled, (IMP *)&gOrigHomeManagerIsResidentCapable)) hooked++;
        if (hk_swizzle_instance(hmCls, "isResidentEnabled", (IMP)hook_localEnabled, (IMP *)&gOrigHomeManagerIsResidentEnabled)) hooked++;
        if (hk_swizzle_instance(hmCls, "residentEnabledState", (IMP)hook_homeManager_residentEnabledState, (IMP *)&gOrigHomeManagerResidentEnabledState)) hooked++;
        if (hk_swizzle_instance(hmCls, "createCurrentResidentCapabilities", (IMP)hook_homeManager_createCurrentResidentCapabilities, (IMP *)&gOrigCreateCurrentResidentCapabilities)) hooked++;

        Class pinfoCls = objc_getClass("HMFProductInfo");
        if (hk_swizzle_class(pinfoCls, "productInfo", (IMP)hook_productInfo, (IMP *)&gOrigProductInfo)) hooked++;

        Class homeCls = objc_getClass("HMDHome");
        if (hk_swizzle_instance(homeCls, "setHomeHubState:", (IMP)hook_home_setHomeHubState, (IMP *)&gOrigSetHomeHubState)) hooked++;

        Class roarV3Cls = objc_getClass("HMDResidentDeviceManagerRoarV3");
        if (hk_swizzle_instance(roarV3Cls, "_startActingAsResident", (IMP)hook_roarV3_startActingAsResident, (IMP *)&gOrigStartActingAsResident)) hooked++;

        Class roarCls = objc_getClass("HMDResidentDeviceManagerRoar");
        if (hk_swizzle_instance(roarCls, "setActingAsResident:", (IMP)hook_roar_setActingAsResident, (IMP *)&gOrigRoarSetActing)) hooked++;

        Class statusChanCls = objc_getClass("HMDResidentStatusChannel");
        if (hk_swizzle_instance(statusChanCls, "domainDataPairsPayload", (IMP)hook_statusChannel_domainDataPairsPayload, (IMP *)&gOrigDomainDataPairsPayload)) hooked++;

        hk_logf(NO, @"[frankenhub] installed %d hooks in pid=%d (%s)", hooked, getpid(), getprogname());
    });
}

static void hk_add_image_callback(const struct mach_header *mh, intptr_t vmaddr_slide) {
    (void)mh;
    (void)vmaddr_slide;
    hk_install_hooks_if_ready();
}

static BOOL hook_bundle_load(id self, SEL _cmd) {
    BOOL ok = gOrigBundleLoad ? gOrigBundleLoad(self, _cmd) : NO;
    if (ok) {
        hk_install_hooks_if_ready();
    }
    return ok;
}

static BOOL hook_bundle_loadAndReturnError(id self, SEL _cmd, NSError *__autoreleasing *error) {
    BOOL ok = gOrigBundleLoadAndReturnError ? gOrigBundleLoadAndReturnError(self, _cmd, error) : NO;
    if (ok) {
        hk_install_hooks_if_ready();
    }
    return ok;
}

__attribute__((constructor))
static void hk_init(void) {
    const char *prog = getprogname();
    if (!prog || strcmp(prog, "homed") != 0) {
        return;
    }

    if (access(FH_DISABLE_FILE, F_OK) == 0) return;
    NSDictionary *settings = fh_read_settings();
    gMode = fh_mode(settings);
    if (gMode == FHOff) return;
    gHubName = fh_name(settings[@"HubName"]);

    if (objc_getClass("HMDDeviceCapabilities") != nil) {
        hk_install_hooks_if_ready();
        return;
    }

    // Swizzle NSBundle load paths in case homed loads HomeKitDaemon via NSBundle
    Class bundleCls = [NSBundle class];
    hk_swizzle_instance(bundleCls, "load", (IMP)hook_bundle_load, (IMP *)&gOrigBundleLoad);
    hk_swizzle_instance(bundleCls, "loadAndReturnError:", (IMP)hook_bundle_loadAndReturnError, (IMP *)&gOrigBundleLoadAndReturnError);

    // Backup for images loaded via other mechanisms
    _dyld_register_func_for_add_image(hk_add_image_callback);
}
