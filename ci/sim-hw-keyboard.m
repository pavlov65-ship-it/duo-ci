// sim-hw-keyboard UDID on|off: connect or disconnect the simulated hardware keyboard of a booted simulator.
// With Xcode 27 (Device Hub instead of Simulator.app) the com.apple.iphonesimulator ConnectHardwareKeyboard
// preference is not what the device follows; CoreSimulator's SimDevice has a private setter for it:
//   -[SimDevice setHardwareKeyboardEnabled:(BOOL) keyboardType:(unsigned char) error:(NSError **)] -> BOOL
// The method's type encoding is checked before the call, so a changed signature fails loudly instead of
// passing arguments in the wrong registers. Build: clang -fobjc-arc -framework Foundation sim-hw-keyboard.m
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>

static int die(NSString *msg) { fprintf(stderr, "sim-hw-keyboard: %s\n", msg.UTF8String); return 1; }

static BOOL encodingIs(Method m, const char *want) {
    const char *got = m ? method_getTypeEncoding(m) : NULL;
    if (!got || strcmp(got, want) != 0) {
        fprintf(stderr, "sim-hw-keyboard: unexpected encoding %s (want %s)\n", got ? got : "(none)", want);
        return NO;
    }
    return YES;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return die(@"usage: sim-hw-keyboard UDID on|off");
        NSString *udid = [NSString stringWithUTF8String:argv[1]].uppercaseString;
        BOOL on = strcmp(argv[2], "on") == 0;
        if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW))
            return die(@"cannot load CoreSimulator");
        Class ctxClass = NSClassFromString(@"SimServiceContext"), devClass = NSClassFromString(@"SimDevice");
        if (!ctxClass || !devClass) return die(@"SimServiceContext / SimDevice missing");

        NSPipe *pipe = [NSPipe pipe];
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcode-select"];
        task.arguments = @[@"-p"];
        task.standardOutput = pipe;
        if (![task launchAndReturnError:nil]) return die(@"xcode-select failed");
        [task waitUntilExit];
        NSString *dev = [[NSString alloc] initWithData:pipe.fileHandleForReading.readDataToEndOfFile encoding:NSUTF8StringEncoding];
        dev = [dev stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];

        SEL sCtx = NSSelectorFromString(@"sharedServiceContextForDeveloperDir:error:");
        SEL sSet = NSSelectorFromString(@"defaultDeviceSetWithError:");
        SEL sKbd = NSSelectorFromString(@"setHardwareKeyboardEnabled:keyboardType:error:");
        if (!encodingIs(class_getClassMethod(ctxClass, sCtx), "@32@0:8@16^@24")) return 1;
        if (!encodingIs(class_getInstanceMethod(ctxClass, sSet), "@24@0:8^@16")) return 1;
        if (!encodingIs(class_getInstanceMethod(devClass, sKbd), "B32@0:8B16C20^@24")) return 1;

        NSError *err = nil;
        id ctx = ((id (*)(Class, SEL, NSString *, NSError **))objc_msgSend)(ctxClass, sCtx, dev, &err);
        if (!ctx) return die([NSString stringWithFormat:@"no service context: %@", err]);
        id set = ((id (*)(id, SEL, NSError **))objc_msgSend)(ctx, sSet, &err);
        if (!set) return die([NSString stringWithFormat:@"no device set: %@", err]);
        id device = nil;
        for (id d in [set valueForKey:@"devices"]) {
            if ([[[d valueForKey:@"UDID"] UUIDString] isEqualToString:udid]) { device = d; break; }
        }
        if (!device) return die([NSString stringWithFormat:@"no device %@", udid]);
        BOOL ok = ((BOOL (*)(id, SEL, BOOL, unsigned char, NSError **))objc_msgSend)(device, sKbd, on, 0, &err);
        if (!ok) return die([NSString stringWithFormat:@"setHardwareKeyboardEnabled failed: %@", err]);
        printf("sim-hw-keyboard: %s hardware keyboard %s\n", udid.UTF8String, on ? "connected" : "disconnected");
        return 0;
    }
}
