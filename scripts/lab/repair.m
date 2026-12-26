// Keeps macOS's icon service from loading ready-made shaders, which crashes it on the graphics card of the virtual machine.
#import <Metal/Metal.h>
#import <objc/runtime.h>
static BOOL refuse(id self, SEL name, NSURL *url, NSError **error) {
    if (error) *error = [NSError errorWithDomain:@"xdm.lab" code:1 userInfo:nil];
    return NO;
}
__attribute__((constructor)) static void begin(void) {
    Method method = class_getInstanceMethod(objc_getClass("_MTLBinaryArchive"), sel_registerName("loadFromURL:error:"));
    if (method) method_setImplementation(method, (IMP)refuse);
    NSLog(@"xdm lab: %s", method ? "ready-made shaders are off" : "no such method");
}
