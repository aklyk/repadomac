#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach.h>
#include <stdio.h>
#include <string.h>

// iOS 6 keeps these registry APIs outside the phone SDK headers. The sample
// only reads IOService names/properties and never opens a device connection.
extern mach_port_t IORegistryGetRootEntry(mach_port_t port);
extern kern_return_t IORegistryEntryGetChildIterator(mach_port_t entry, const char *plane, mach_port_t *out);
extern mach_port_t IOIteratorNext(mach_port_t iterator);
extern kern_return_t IOObjectRelease(mach_port_t object);
extern kern_return_t IORegistryEntryGetName(mach_port_t entry, char name[128]);
extern kern_return_t IOObjectGetClass(mach_port_t entry, char name[128]);
extern kern_return_t IORegistryEntryCreateCFProperties(mach_port_t entry, CFMutableDictionaryRef *properties,
                                                       CFAllocatorRef allocator, uint32_t options);

static void scan(mach_port_t entry, int relevant) {
    char name[128] = {0}, cls[128] = {0};
    IORegistryEntryGetName(entry, name);
    IOObjectGetClass(entry, cls);
    relevant = relevant || strstr(name, "AppleVXD") || strstr(cls, "AppleVXD") ||
                           strstr(name, "AppleAVD") || strstr(cls, "AppleAVD");
    if (relevant) {
        CFMutableDictionaryRef properties = NULL;
        printf("Device %s class %s\n", name, cls);
        fflush(stdout);
        if (!IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) && properties) {
            CFShow(properties);
            CFRelease(properties);
        }
    }
    mach_port_t iterator = MACH_PORT_NULL;
    if (!IORegistryEntryGetChildIterator(entry, "IOService", &iterator)) {
        mach_port_t child;
        while ((child = IOIteratorNext(iterator))) {
            scan(child, relevant);
            IOObjectRelease(child);
        }
        IOObjectRelease(iterator);
    }
}

int main(void) {
    mach_port_t root = IORegistryGetRootEntry(MACH_PORT_NULL);
    if (!root) return 1;
    scan(root, 0);
    IOObjectRelease(root);
    return 0;
}
