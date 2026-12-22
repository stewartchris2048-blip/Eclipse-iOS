#include <stdio.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#import <Foundation/Foundation.h>

static bool xemu_ios_metal_hud_requested(void)
{
    const char *env = getenv("XEMU_IOS_METAL_HUD");
    if (env && env[0] && strcmp(env, "0") != 0) {
        return true;
    }

    return [[NSUserDefaults standardUserDefaults] boolForKey:@"DukeXMetalHUDEnabled"];
}

__attribute__((constructor))
static void xemu_ios_configure_metal_hud_early(void)
{
    /*
     * Metal reads HUD environment very early. Keep this in a constructor so
     * the variables exist before SwiftUI, MoltenVK, or CAMetalLayer startup.
     */
    // MoltenVK may read these before the core entry point is called.
    BOOL queued = [[NSUserDefaults standardUserDefaults] boolForKey:@"EclipseQueuedMetal"];
    setenv("MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS", queued ? "0" : "1", 1);
    setenv("MVK_CONFIG_PREFILL_METAL_COMMAND_BUFFERS", "0", 1);
    if (!xemu_ios_metal_hud_requested()) {
        unsetenv("MTL_HUD_ENABLED");
        unsetenv("MTL_HUD_LOG_ENABLED");
        unsetenv("MTL_HUD_LOGGING_ENABLED");
        unsetenv("MTL_HUD_LOG_SHADER_ENABLED");
        unsetenv("MTL_HUD_ENCODER_TIMING_ENABLED");
        unsetenv("MTL_HUD_SHOW_ZERO_METRICS");
        unsetenv("MTL_HUD_OPACITY");

        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"MetalHudEnabled"];
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"MetalHUDForceEnabled"];
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"MetalForceHudEnabled"];
        [[NSUserDefaults standardUserDefaults] synchronize];

        fprintf(stderr, "xemu_ios: early Metal HUD environment disabled\n");
        fflush(stderr);
        return;
    }

    setenv("MTL_HUD_ENABLED", "1", 1);
    setenv("MTL_HUD_LOG_ENABLED", "1", 1);
    setenv("MTL_HUD_LOGGING_ENABLED", "1", 1);
    setenv("MTL_HUD_LOG_SHADER_ENABLED", "1", 1);
    setenv("MTL_HUD_ENCODER_TIMING_ENABLED", "1", 1);
    setenv("MTL_HUD_SHOW_ZERO_METRICS", "1", 1);
    setenv("MTL_HUD_OPACITY", "1.0", 1);

    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MetalHudEnabled"];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MetalHUDForceEnabled"];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"MetalForceHudEnabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    fprintf(stderr, "xemu_ios: early Metal HUD environment configured\n");
    fflush(stderr);
}

#import <sys/sysctl.h>
#import <unistd.h>
#import <dlfcn.h>

// Keep private iOS extension APIs isolated from the Swift frontend.
// A missing API leaves the existing external method available.
@protocol EclipseExtension
+ (id)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
- (void)setRequestCompletionBlock:(void (^)(id, NSArray *))block;
- (void)setRequestCancellationBlock:(void (^)(id, NSError *))block;
- (void)setRequestInterruptionBlock:(void (^)(id))block;
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(id))completion;
- (void)cancelExtensionRequestWithIdentifier:(id)identifier;
@end

BOOL EclipseCanDebug(void) {
    CFTypeRef (*create)(CFAllocatorRef) = dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
    CFTypeRef (*copy)(CFTypeRef, CFStringRef, CFErrorRef *) = dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
    if (!create || !copy) return NO;
    CFTypeRef task = create(NULL);
    if (!task) return NO;
    CFTypeRef flag = copy(task, CFSTR("get-task-allow"), NULL);
    BOOL allowed = flag == kCFBooleanTrue;
    if (flag) CFRelease(flag);
    CFRelease(task);
    return allowed;
}

BOOL EclipseAttached(void) {
    struct kinfo_proc proc = {0};
    size_t len = sizeof(proc);
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    return sysctl(mib, 4, &proc, &len, NULL, 0) == 0 &&
           len == sizeof(proc) && (proc.kp_proc.p_flag & P_TRACED) != 0;
}

static id<EclipseExtension> helper;
static id requestID;
static NSUInteger generation;

void EclipseCancelHelper(void) {
    generation++;
    if (requestID && [(id)helper respondsToSelector:@selector(cancelExtensionRequestWithIdentifier:)]) {
        [helper cancelExtensionRequestWithIdentifier:requestID];
    }
    requestID = nil;
    helper = nil;
}

void EclipseRunHelper(NSData *pairing, NSString *operation, void (^result)(NSString *)) {
    if (helper) { result(@"The JIT helper is busy."); return; }
    NSURL *url = [NSBundle.mainBundle.builtInPlugInsURL URLByAppendingPathComponent:@"EclipseJIT.appex"];
    NSString *identifier = url ? [NSBundle bundleWithURL:url].bundleIdentifier : nil;
    Class<EclipseExtension> cls = (Class<EclipseExtension>)NSClassFromString(@"NSExtension");
    if (!identifier || ![(id)cls respondsToSelector:@selector(extensionWithIdentifier:error:)]) {
        result(@"Helper unavailable. Keep app extensions when signing the IPA.");
        return;
    }
    NSError *error = nil;
    id instance = [cls extensionWithIdentifier:identifier error:&error];
    if (![instance respondsToSelector:@selector(beginExtensionRequestWithInputItems:completion:)] ||
        ![instance respondsToSelector:@selector(setRequestCompletionBlock:)] ||
        ![instance respondsToSelector:@selector(setRequestCancellationBlock:)] ||
        ![instance respondsToSelector:@selector(setRequestInterruptionBlock:)]) {
        result(error.localizedDescription ?: @"This iOS build could not open the JIT extension.");
        return;
    }
    helper = instance;
    NSUInteger token = ++generation;
    void (^finish)(NSString *) = ^(NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (token != generation) return;
            generation++;
            helper = nil;
            requestID = nil;
            result(message);
        });
    };
    [helper setRequestCompletionBlock:^(id request, NSArray *items) {
        NSExtensionItem *reply = items.firstObject;
        finish([reply.userInfo[@"success"] boolValue] ? nil :
               (reply.userInfo[@"error"] ?: @"The JIT helper did not return a result."));
    }];
    [helper setRequestCancellationBlock:^(id request, NSError *reason) {
        finish(reason.localizedDescription ?: @"JIT request cancelled.");
    }];
    [helper setRequestInterruptionBlock:^(id request) { finish(@"JIT helper interrupted."); }];
    NSExtensionItem *item = [NSExtensionItem new];
    item.userInfo = @{@"operation":operation, @"pairing":pairing, @"pid":@(getpid())};
    [helper beginExtensionRequestWithInputItems:@[item] completion:^(id request) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (token != generation) return;
            if (!request) finish(@"JIT helper failed to start.");
            else requestID = request;
        });
    }];
}
