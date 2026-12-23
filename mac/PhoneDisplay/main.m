// An extra display for this Mac, which exists as long as this program runs. The phone shows it (ExtraDisplay.swift).
//
//     PhoneDisplay <name> <width> <height>     in points; it has twice as many pixels, like a Retina display
//
// Prints "display <id>", or "error <why>". It ends when its standard input closes, so also when the app is gone.
//
// macOS has no public way to add a display. These classes in CoreGraphics are what other apps for this use as well.
// It's a program of its own because macOS may keep such a display until the program that made it ends.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic) dispatch_queue_t queue;
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsWide, maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int vendorID, productID, serialNum;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(retain, nonatomic) NSArray *modes;
@property(nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(readonly, nonatomic) CGDirectDisplayID displayID;
@end

static int give_up(const char *why) {
    printf("error %s\n", why);
    return 1;
}

int main(int argc, const char *argv[]) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    @autoreleasepool {
        if (argc != 4) return give_up("usage: PhoneDisplay <name> <width> <height>");
        int width = atoi(argv[2]), height = atoi(argv[3]);
        if (width < 100 || height < 100 || width > 8192 || height > 8192) return give_up("size");
        // Looked up by name, so a macOS without them gives an answer instead of a crash.
        Class Descriptor = NSClassFromString(@"CGVirtualDisplayDescriptor"), Display = NSClassFromString(@"CGVirtualDisplay");
        Class Settings = NSClassFromString(@"CGVirtualDisplaySettings"), Mode = NSClassFromString(@"CGVirtualDisplayMode");
        if (!Descriptor || !Display || !Settings || !Mode) return give_up("this macOS has no virtual displays");
        CGVirtualDisplay *display = nil;
        @try {
            CGVirtualDisplayDescriptor *d = [Descriptor new];
            if ([d respondsToSelector:@selector(setDispatchQueue:)]) [d setDispatchQueue:dispatch_get_main_queue()];
            else d.queue = dispatch_get_main_queue();
            d.name = [NSString stringWithUTF8String:argv[1]] ?: @"Phone";
            d.maxPixelsWide = width * 2;
            d.maxPixelsHigh = height * 2;
            d.sizeInMillimeters = CGSizeMake(width * 25.4 / 110, height * 25.4 / 110);
            // macOS remembers by these where the display was. It also remembers the mode, so each size is a display of its own.
            d.vendorID = 0xD0D0;
            d.productID = 0x5EC0;
            d.serialNum = ((unsigned)width << 16) | (unsigned)height;
            // sRGB, which is what the video carries.
            d.redPrimary = CGPointMake(0.640, 0.330);
            d.greenPrimary = CGPointMake(0.300, 0.600);
            d.bluePrimary = CGPointMake(0.150, 0.060);
            d.whitePoint = CGPointMake(0.3127, 0.3290);
            display = [[Display alloc] initWithDescriptor:d];
            if (!display) return give_up("macOS made no display");
            CGVirtualDisplaySettings *s = [Settings new];
            s.hiDPI = 1;
            s.modes = @[[[Mode alloc] initWithWidth:width height:height refreshRate:60]];
            if (![display applySettings:s]) return give_up("macOS refused the size");
        } @catch (NSException *e) {
            return give_up(e.reason.UTF8String ?: "exception");
        }
        printf("display %u\n", display.displayID);
        [NSThread detachNewThreadWithBlock:^{
            char rest[64];
            while (read(STDIN_FILENO, rest, sizeof rest) > 0) {}
            exit(0);
        }];
        [NSRunLoop.mainRunLoop addPort:[NSPort port] forMode:NSDefaultRunLoopMode];
        while (display) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:NSDate.distantFuture];
    }
    return 0;
}
