/* vanishing-output: a Mac output device that can be made default and then removed,
 * standing in for AirPods being put away. Needs only the Command Line Tools.
 *
 *   clang -o vanishing-output vanishing-output.c -framework CoreAudio -framework CoreFoundation
 *   ./vanishing-output
 *   ./vanishing-output --remove   destroy a leftover "Vanishing Output" (after a crash)
 *
 * It wraps the current default output in an aggregate device ("Vanishing Output"),
 * makes that the default output, waits for Enter, then destroys it, so macOS moves
 * the default back to the real device exactly as it does when a Bluetooth output leaves.
 */
#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <string.h>

static AudioObjectPropertyAddress global(AudioObjectPropertySelector selector)
{
    AudioObjectPropertyAddress addr = { selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    return addr;
}

static AudioDeviceID default_output(void)
{
    AudioObjectPropertyAddress addr = global(kAudioHardwarePropertyDefaultOutputDevice);
    AudioDeviceID id = kAudioObjectUnknown;
    UInt32 size = sizeof(id);
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, &id);
    return id;
}

static void print_default(const char *when)
{
    AudioObjectPropertyAddress addr = global(kAudioObjectPropertyName);
    AudioDeviceID id = default_output();
    CFStringRef name = NULL;
    UInt32 size = sizeof(name);
    char buffer[256] = "?";

    if (!AudioObjectGetPropertyData(id, &addr, 0, NULL, &size, &name) && name)
    {
        CFStringGetCString(name, buffer, sizeof(buffer), kCFStringEncodingUTF8);
        CFRelease(name);
    }
    printf("%s default output: %u %s\n", when, (unsigned int)id, buffer);
}

#define AGGREGATE_UID "local.test.vanishing-output"

static int remove_leftover(void)
{
    AudioObjectPropertyAddress addr = global(kAudioHardwarePropertyTranslateUIDToDevice);
    CFStringRef uid = CFSTR(AGGREGATE_UID);
    AudioDeviceID id = kAudioObjectUnknown;
    UInt32 size = sizeof(id);

    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, sizeof(uid), &uid, &size, &id)
            || id == kAudioObjectUnknown)
    {
        printf("no leftover aggregate\n");
        return 0;
    }
    printf("destroyed leftover %u: %d\n", (unsigned int)id, (int)AudioHardwareDestroyAggregateDevice(id));
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, false);
    print_default("after:");
    return 0;
}

int main(int argc, char **argv)
{
    AudioObjectPropertyAddress addr = global(kAudioDevicePropertyDeviceUID);
    AudioDeviceID real, aggregate = kAudioObjectUnknown;
    CFStringRef real_uid = NULL;
    UInt32 size = sizeof(real_uid);
    OSStatus status;

    if (argc > 1 && !strcmp(argv[1], "--remove")) return remove_leftover();
    real = default_output();
    print_default("start:");
    if (AudioObjectGetPropertyData(real, &addr, 0, NULL, &size, &real_uid) || !real_uid)
    {
        fprintf(stderr, "cannot read the default output's UID\n");
        return 1;
    }

    const void *sub_keys[] = { CFSTR(kAudioSubDeviceUIDKey) };
    const void *sub_values[] = { real_uid };
    CFDictionaryRef sub = CFDictionaryCreate(NULL, sub_keys, sub_values, 1,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFArrayRef subs = CFArrayCreate(NULL, (const void **)&sub, 1, &kCFTypeArrayCallBacks);
    const void *keys[] = { CFSTR(kAudioAggregateDeviceUIDKey), CFSTR(kAudioAggregateDeviceNameKey),
                           CFSTR(kAudioAggregateDeviceSubDeviceListKey), CFSTR(kAudioAggregateDeviceMainSubDeviceKey) };
    const void *values[] = { CFSTR(AGGREGATE_UID), CFSTR("Vanishing Output"), subs, real_uid };
    CFDictionaryRef description = CFDictionaryCreate(NULL, keys, values, 4,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);

    status = AudioHardwareCreateAggregateDevice(description, &aggregate);
    if (status)
    {
        fprintf(stderr, "AudioHardwareCreateAggregateDevice: %d\n", (int)status);
        return 1;
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, false);

    addr = global(kAudioHardwarePropertyDefaultOutputDevice);
    status = AudioObjectSetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, sizeof(aggregate), &aggregate);
    printf("set default to the aggregate: %d\n", (int)status);
    print_default("now:");
    printf("start the Wine session / audioprobe.exe now; press Enter to remove the device > ");
    fflush(stdout);
    getchar();

    status = AudioHardwareDestroyAggregateDevice(aggregate);
    printf("destroyed: %d\n", (int)status);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, false);
    print_default("after:");
    return 0;
}
