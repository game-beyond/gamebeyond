/* Windows-side Vulkan probe: does Wine's winevulkan expose the host MoltenVK
 * device to a PE application?
 *
 * scripts/lib/vulkan-probe.c answers the same question on the Unix side, where
 * the Khronos loader and the ICD are the only variables. This one runs as a PE
 * under our engine, so it answers the question that actually matters for DXVK:
 * whether vulkan-1.dll -> winevulkan.dll -> host loader -> MoltenVK survives
 * end to end.
 *
 * MoltenVK sets is_portability_driver, so a conformant loader hides it unless
 * the instance opts in. The probe therefore creates an instance twice --
 * without the opt-in and with it -- and reports both, because "zero devices"
 * means something different in each case.
 *
 * Everything is resolved with GetProcAddress; nothing links vulkan-1.lib, so
 * an engine without Vulkan reports a clean diagnostic instead of failing to
 * start. Exit code 44 on a completed probe, whatever it found.
 */
#define VK_NO_PROTOTYPES
#define VK_USE_PLATFORM_WIN32_KHR
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <vulkan/vulkan.h>

#define PROBE_OK 44

static PFN_vkGetInstanceProcAddr p_getproc;

static void *ip(VkInstance inst, const char *name) {
  return (void *)p_getproc(inst, name);
}

static const char *device_type(VkPhysicalDeviceType t) {
  switch (t) {
    case VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU: return "integrated-gpu";
    case VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU:   return "discrete-gpu";
    case VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU:    return "virtual-gpu";
    case VK_PHYSICAL_DEVICE_TYPE_CPU:            return "cpu";
    default:                                     return "other";
  }
}

/* returns the number of physical devices seen, or -1 if the instance failed */
static int enumerate(const char *label, int want_portability) {
  const char *exts[1] = { VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME };
  VkApplicationInfo app;
  VkInstanceCreateInfo ci;
  VkInstance inst = VK_NULL_HANDLE;
  PFN_vkCreateInstance c_create;
  PFN_vkEnumeratePhysicalDevices c_enum;
  PFN_vkGetPhysicalDeviceProperties c_props;
  PFN_vkDestroyInstance c_destroy;
  VkPhysicalDevice devices[16];
  uint32_t count = 0, i;
  VkResult r;

  memset(&app, 0, sizeof(app));
  app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
  app.pApplicationName = "gamebeyond-engine vkprobe";
  app.apiVersion = VK_API_VERSION_1_1;

  memset(&ci, 0, sizeof(ci));
  ci.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
  ci.pApplicationInfo = &app;
  if (want_portability) {
    ci.flags = VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
    ci.enabledExtensionCount = 1;
    ci.ppEnabledExtensionNames = exts;
  }

  c_create = (PFN_vkCreateInstance)ip(VK_NULL_HANDLE, "vkCreateInstance");
  if (!c_create) { printf("%s: vkCreateInstance unresolved\n", label); return -1; }

  r = c_create(&ci, NULL, &inst);
  if (r != VK_SUCCESS) {
    printf("%s: vkCreateInstance = VkResult %d\n", label, (int)r);
    return -1;
  }

  c_enum    = (PFN_vkEnumeratePhysicalDevices)ip(inst, "vkEnumeratePhysicalDevices");
  c_props   = (PFN_vkGetPhysicalDeviceProperties)ip(inst, "vkGetPhysicalDeviceProperties");
  c_destroy = (PFN_vkDestroyInstance)ip(inst, "vkDestroyInstance");
  if (!c_enum || !c_props) { printf("%s: device entry points unresolved\n", label); return -1; }

  count = 16;
  r = c_enum(inst, &count, devices);
  if (r != VK_SUCCESS && r != VK_INCOMPLETE) {
    printf("%s: vkEnumeratePhysicalDevices = VkResult %d\n", label, (int)r);
    if (c_destroy) c_destroy(inst, NULL);
    return -1;
  }
  printf("%s: %u physical device(s)\n", label, count);
  for (i = 0; i < count; i++) {
    VkPhysicalDeviceProperties p;
    c_props(devices[i], &p);
    printf("%s:   [%u] %s (%s) api %u.%u.%u driver 0x%08x vendor 0x%04x device 0x%04x\n",
           label, i, p.deviceName, device_type(p.deviceType),
           VK_VERSION_MAJOR(p.apiVersion), VK_VERSION_MINOR(p.apiVersion),
           VK_VERSION_PATCH(p.apiVersion),
           p.driverVersion, p.vendorID, p.deviceID);
  }
  if (c_destroy) c_destroy(inst, NULL);
  return (int)count;
}

int main(void) {
  HMODULE vk;
  PFN_vkEnumerateInstanceExtensionProperties c_exts;
  VkExtensionProperties props[128];
  uint32_t n = 128, i;
  int have_portability_ext = 0;
  int plain, opted;

  setvbuf(stdout, NULL, _IONBF, 0);
  printf("vkprobe: pointer-bits %d\n", (int)(sizeof(void *) * 8));

  vk = LoadLibraryA("vulkan-1.dll");
  if (!vk) { printf("vkprobe: vulkan-1.dll did not load (error %lu)\n", GetLastError()); return PROBE_OK; }
  printf("vkprobe: vulkan-1.dll loaded\n");

  p_getproc = (PFN_vkGetInstanceProcAddr)(void *)GetProcAddress(vk, "vkGetInstanceProcAddr");
  if (!p_getproc) { printf("vkprobe: vkGetInstanceProcAddr missing\n"); return PROBE_OK; }

  c_exts = (PFN_vkEnumerateInstanceExtensionProperties)ip(VK_NULL_HANDLE,
             "vkEnumerateInstanceExtensionProperties");
  if (c_exts && c_exts(NULL, &n, props) >= 0) {
    printf("vkprobe: %u instance extension(s)\n", n);
    for (i = 0; i < n; i++) {
      printf("vkprobe:   ext %s\n", props[i].extensionName);
      if (!strcmp(props[i].extensionName, VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME))
        have_portability_ext = 1;
    }
  } else {
    printf("vkprobe: instance extension enumeration failed\n");
  }
  printf("vkprobe: portability-enumeration advertised: %s\n", have_portability_ext ? "yes" : "no");

  plain = enumerate("plain", 0);
  opted = have_portability_ext ? enumerate("portability", 1)
                               : (printf("portability: skipped, extension not advertised\n"), -2);

  printf("vkprobe: verdict plain=%d portability=%d\n", plain, opted);
  printf("vkprobe: done\n");
  return PROBE_OK;
}
