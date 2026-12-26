// Ways around the virtual graphics card of the test machine, chosen by XDM_LAB. For macOS's icon service:
//   archives   no ready-made shaders, over which it crashes      device   no graphics card at all
// For a browser, if the service cannot be helped:
//   dock       no pictures in the Dock and no icons of files
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
static BOOL on(const char *name) { const char *way = getenv("XDM_LAB"); return way && strstr(way, name); }
static BOOL refuse(id self, SEL name, NSURL *url, NSError **error) {
    if (error) *error = [NSError errorWithDomain:@"xdm.lab" code:1 userInfo:nil];
    return NO;
}
static void nothing(id self, SEL name) {}
static NSImage *blank(id self, SEL name, id what) { return [[NSImage alloc] initWithSize:NSMakeSize(32, 32)]; }
static void replace(const char *type, const char *name, IMP with) {
    Method method = class_getInstanceMethod(objc_getClass(type), sel_registerName(name));
    if (method) method_setImplementation(method, with);
    NSLog(@"xdm lab: %s %s", name, method ? "replaced" : "not found");
}
__attribute__((constructor)) static void begin(void) {
    if (on("archives")) replace("_MTLBinaryArchive", "loadFromURL:error:", (IMP)refuse);
    if (on("dock")) {
        replace("NSDockTile", "display", (IMP)nothing);
        for (NSString *name in @[@"iconForFile:", @"iconForFileType:", @"iconForContentType:"]) replace("NSWorkspace", name.UTF8String, (IMP)blank);
    }
}
static id<MTLDevice> card(void) { return on("device") ? nil : MTLCreateSystemDefaultDevice(); }
static NSArray<id<MTLDevice>> *cards(void) { return on("device") ? @[] : MTLCopyAllDevices(); }
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *what; } swaps[] = {
    { (const void *)card, (const void *)MTLCreateSystemDefaultDevice }, { (const void *)cards, (const void *)MTLCopyAllDevices } };
