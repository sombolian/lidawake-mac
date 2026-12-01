#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import "VirtualDisplay.h"

// Core Graphics supplies these selectors at runtime on supported macOS versions.
@interface NSObject (LidAwakeDisplay)
- (instancetype)initWithDescriptor:(id)descriptor;
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
- (CGDirectDisplayID)displayID;
- (BOOL)applySettings:(id)settings;
- (void)setQueue:(dispatch_queue_t)queue;
- (void)setName:(NSString *)name;
- (void)setMaxPixelsWide:(unsigned int)width;
- (void)setMaxPixelsHigh:(unsigned int)height;
- (void)setSizeInMillimeters:(CGSize)size;
- (void)setVendorID:(unsigned int)vendor;
- (void)setProductID:(unsigned int)product;
- (void)setSerialNum:(unsigned int)serial;
- (void)setSerialNumber:(unsigned int)serial;
- (void)setModes:(NSArray *)modes;
@end

BOOL LidAwakeCanCreateDisplay(void) {
    return NSClassFromString(@"CGVirtualDisplay") &&
        NSClassFromString(@"CGVirtualDisplayDescriptor") &&
        NSClassFromString(@"CGVirtualDisplaySettings") &&
        NSClassFromString(@"CGVirtualDisplayMode");
}

void *LidAwakeCreateDisplay(void) {
    if (!LidAwakeCanCreateDisplay()) return NULL;
    @try {
        Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
        Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
        Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
        Class displayClass = NSClassFromString(@"CGVirtualDisplay");

        const unsigned int width = 1440, height = 900;
        id descriptor = [[descriptorClass alloc] init];
        [descriptor setQueue:dispatch_get_main_queue()];
        [descriptor setName:@"LidAwake Agent Display"];
        [descriptor setMaxPixelsWide:width];
        [descriptor setMaxPixelsHigh:height];
        [descriptor setSizeInMillimeters:CGSizeMake(318, 199)];
        [descriptor setVendorID:0x4C41];
        [descriptor setProductID:0x0001];
        if ([descriptor respondsToSelector:@selector(setSerialNum:)]) [descriptor setSerialNum:20];
        if ([descriptor respondsToSelector:@selector(setSerialNumber:)]) [descriptor setSerialNumber:20];

        id settings = [[settingsClass alloc] init];
        id mode = [[modeClass alloc] initWithWidth:width height:height refreshRate:60];
        id display = [[displayClass alloc] initWithDescriptor:descriptor];
        if (!settings || !mode || !display) return NULL;
        [settings setModes:@[mode]];
        if (![display applySettings:settings] || [display displayID] == 0) return NULL;
        return (__bridge_retained void *)display;
    } @catch (__unused NSException *exception) {
        return NULL;
    }
}

void LidAwakeRemoveDisplay(void *display) {
    if (display) CFRelease(display);
}
