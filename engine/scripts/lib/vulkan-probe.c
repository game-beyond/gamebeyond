/* Host-side proof that the Khronos Vulkan loader finds our MoltenVK ICD and
 * enumerates a real device. Deliberately not a Wine test: it links the same
 * libvulkan.1.dylib the engine links, so a result here is evidence about the
 * loader/ICD pair alone, with no engine variable in the way.
 *
 * MoltenVK declares is_portability_driver, so a conformant loader hides it
 * unless the instance opts in through VK_KHR_portability_enumeration. Without
 * these two lines the enumeration returns zero devices even when the ICD loaded
 * perfectly, which would be a misleading negative.
 *
 * Built and run by scripts/vulkan-probe.sh.
 */
#include <stdio.h>
#include <stdlib.h>
#include <vulkan/vulkan.h>

static const char *device_type(VkPhysicalDeviceType t) {
  switch (t) {
    case VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU: return "integrated-gpu";
    case VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU:   return "discrete-gpu";
    case VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU:    return "virtual-gpu";
    case VK_PHYSICAL_DEVICE_TYPE_CPU:            return "cpu";
    default:                                     return "other";
  }
}

int main(void) {
  const char *extensions[] = { VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME };
  VkApplicationInfo app = {
    .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
    .pApplicationName = "gamebeyond-engine vulkan-probe",
    .apiVersion = VK_API_VERSION_1_1,
  };
  VkInstanceCreateInfo create = {
    .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
    .flags = VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR,
    .pApplicationInfo = &app,
    .enabledExtensionCount = 1,
    .ppEnabledExtensionNames = extensions,
  };

  VkInstance instance;
  VkResult r = vkCreateInstance(&create, NULL, &instance);
  if (r != VK_SUCCESS) {
    printf("vkCreateInstance failed: VkResult %d\n", (int)r);
    return 2;
  }

  uint32_t count = 0;
  r = vkEnumeratePhysicalDevices(instance, &count, NULL);
  if (r != VK_SUCCESS) {
    printf("vkEnumeratePhysicalDevices failed: VkResult %d\n", (int)r);
    return 2;
  }
  printf("physical devices: %u\n", count);
  if (count == 0) {
    vkDestroyInstance(instance, NULL);
    return 1;
  }

  VkPhysicalDevice *devices = calloc(count, sizeof(*devices));
  if (!devices) return 2;
  vkEnumeratePhysicalDevices(instance, &count, devices);

  for (uint32_t i = 0; i < count; i++) {
    VkPhysicalDeviceDriverProperties driver = {
      .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES,
    };
    VkPhysicalDeviceProperties2 props = {
      .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
      .pNext = &driver,
    };
    vkGetPhysicalDeviceProperties2(devices[i], &props);
    const VkPhysicalDeviceProperties *p = &props.properties;
    printf("  [%u] %s (%s)\n", i, p->deviceName, device_type(p->deviceType));
    printf("       vulkan  %u.%u.%u\n", VK_VERSION_MAJOR(p->apiVersion),
           VK_VERSION_MINOR(p->apiVersion), VK_VERSION_PATCH(p->apiVersion));
    printf("       driver  %s %s\n", driver.driverName, driver.driverInfo);
  }

  free(devices);
  vkDestroyInstance(instance, NULL);
  return 0;
}
